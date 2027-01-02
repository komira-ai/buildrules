//! `evaluate` and `packages` (evaluate.zig) over kit_test.zig's checkout: the packages it reads (BUCK files of the root cell, not ignored, in
//! no other cell, in the order of their paths), their targets as uquery prints them, the attributes declared as sets, Buck2's configuration,
//! a package that fails with Buck2's message for an attribute of the wrong type, a package's memory freed before the next, and a tree that
//! cannot be listed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const evaluate = @import("evaluate.zig");
const compare = @import("compare.zig");
const rule = @import("rule");
const kit = @import("kit_test.zig");
const t = std.testing;

fn run(a: Allocator, gpa: Allocator, f: *kit.Fixture, settings: []const rule.buck2_config.Setting, why: *[]const u8) !evaluate.Evaluated {
    return evaluate.evaluate(a, .{ .gpa = gpa, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts, .buck2_config = settings }, why);
}

/// The value of the attribute `name` of `label` in the printed targets `json`, as compact JSON; `absent` when it is not there.
fn attribute(a: Allocator, json: []const u8, label: []const u8, name: []const u8) ![]const u8 {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    const node = v.object.get(label) orelse return "absent";
    const value = node.object.get(name) orelse return "absent";
    return std.json.Stringify.valueAlloc(a, value, .{});
}

/// Expects `want` packages to have failed; when another number did, each failed package and its message is printed, so that the log says
/// why.
fn expectFailed(got: evaluate.Evaluated, want: usize) !void {
    if (got.failed.len == want) return;
    for (got.failed) |f| std.debug.print("failed: {s}\n{s}\n", .{ f.package, f.message });
    return t.expectEqual(want, got.failed.len);
}

test "check_corpus evaluate: the BUCK packages of the root cell are evaluated, not a RULES file, an ignored directory or another cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    var why: []const u8 = "";
    const got = try run(a, t.allocator, &f, &.{}, &why);
    try t.expectEqual(@as(usize, 2), got.packages);
    try expectFailed(got, 0);
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, got.json, .{});
    try t.expectEqual(@as(usize, 2), v.object.count());
    try t.expectEqualStrings("root//:a", v.object.keys()[0]);
    try t.expectEqualStrings("root//pkg:b", v.object.keys()[1]);
    try t.expectEqualStrings("\"x\"", try attribute(a, got.json, "root//:a", "out"));
    try t.expectEqualStrings("[\"2\",\"1\"]", try attribute(a, got.json, "root//:a", "srcs"));
    try t.expectEqualStrings("[\"b\",\"a\"]", try attribute(a, got.json, "root//:a", "names"));
}

test "check_corpus evaluate: packages lists the directories of the root cell that hold a BUCK file, in the order of their paths, and refuses a tree it cannot list" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    // `zed` and `aaa` are written in the reverse of the order they are listed in; `lib/BUCK` is another cell's, `skip/BUCK` is ignored and
    // `pkg/RULES` is not a BUCK file.
    try f.init(a, &(kit.files ++ [_][2][]const u8{
        .{ "zed/BUCK", "" },
        .{ "aaa/BUCK", "" },
    }));
    var why: []const u8 = "";
    const o: evaluate.Options = .{ .gpa = t.allocator, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts };
    const got = try evaluate.packages(a, o, &why);
    try t.expectEqual(@as(usize, 4), got.len);
    for ([_][]const u8{ "", "aaa", "pkg", "zed" }, got) |path, cp| {
        try t.expectEqualStrings("root", cp.cell);
        try t.expectEqualStrings(path, cp.path);
    }
    var broken: kit.ListFails = .{ .inner = f.repo.tree() };
    var refused = o;
    refused.repository = broken.asTree();
    try t.expectError(error.Refused, evaluate.packages(a, refused, &why));
    try t.expectEqualStrings("cannot list ``: the directory cannot be listed", why);
}

test "check_corpus evaluate: an attribute declared with attrs.set is recorded as a set for each target of the rule, and no other attribute" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    var why: []const u8 = "";
    const got = try run(a, t.allocator, &f, &.{}, &why);
    try expectFailed(got, 0);
    try t.expect(got.sets.has("root//:a", "names"));
    try t.expect(got.sets.has("root//pkg:b", "names"));
    try t.expect(!got.sets.has("root//:a", "srcs"));
    try t.expect(!got.sets.has("root//:a", "out"));
    try t.expect(!got.sets.has("root//:z", "names"));
}

test "check_corpus evaluate: read_config answers the value Buck2 was given for the section and key, else the call's default" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    var why: []const u8 = "";
    const plain = try run(a, t.allocator, &f, &.{}, &why);
    try expectFailed(plain, 0);
    try t.expectEqualStrings("\"dflt\"", try attribute(a, plain.json, "root//pkg:b", "out"));
    const given = try run(a, t.allocator, &f, &.{.{ .section = "sec", .key = "key", .value = "given" }}, &why);
    try t.expectEqualStrings("\"given\"", try attribute(a, given.json, "root//pkg:b", "out"));
}

/// Whether `text` holds each of `parts`, in their order.
fn holdsInOrder(text: []const u8, parts: []const []const u8) bool {
    var at: usize = 0;
    for (parts) |p| {
        const i = std.mem.indexOfPos(u8, text, at, p) orelse return false;
        at = i + p.len;
    }
    return true;
}

test "check_corpus evaluate: a target giving an attribute a value of the wrong type fails its package with Buck2's message, and the other packages are evaluated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    // A rule whose `out` has no default, as the rule of Buck2's test declares its string attribute.
    const bad = [_][2][]const u8{
        .{ "bad/defs.bzl", "def _impl(ctx):\n    return []\n\nstrict = rule(impl = _impl, attrs = {\"out\": attrs.string()})\n" },
        .{ "bad/BUCK", "load(\":defs.bzl\", \"strict\")\nstrict(name = \"c\", out = 1)\n" },
    };
    try f.init(a, &(kit.files ++ bad));
    var why: []const u8 = "";
    const got = try run(a, t.allocator, &f, &.{}, &why);
    try t.expectEqual(@as(usize, 3), got.packages);
    try expectFailed(got, 1);
    try t.expectEqualStrings("root//bad", got.failed[0].package);
    // Buck2's lines for the same target (its interpreter's golden test_select_fail.golden.stderr gives them for a string attribute
    // given a value of another type): the build file, the attribute and its type, the value, and the type expected and got.
    const buck2_lines = [_][]const u8{
        "Error evaluating build file: `root//bad",
        "Error coercing attribute `out` of type `attrs.string()`",
        "Error coercing 1",
        "Expected `str`, but got `int (repr: 1)`",
    };
    if (!holdsInOrder(got.failed[0].message, &buck2_lines)) {
        std.debug.print("the engine's message:\n{s}\n", .{got.failed[0].message});
        return error.TestUnexpectedResult;
    }
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, got.json, .{});
    try t.expectEqual(@as(usize, 2), v.object.count());
}

test "check_corpus evaluate: a rule whose dependency requires RunInfo, as rules of Buck2's prelude declare one, loads, and its targets are evaluated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    // prelude//target_stats/target_stats_tools.bzl declares `attrs.exec_dep(providers = [RunInfo])`, which every BUCK file of a checkout
    // that loads the prelude reads.
    const tools = [_][2][]const u8{
        .{ "tools/defs.bzl", "def _impl(ctx):\n    return []\n\nrun_tool = rule(impl = _impl, attrs = {\"tool\": attrs.exec_dep(providers = [RunInfo])})\n" },
        .{ "tools/BUCK", "load(\":defs.bzl\", \"run_tool\")\nrun_tool(name = \"t\", tool = \"//tools:x\")\n" },
    };
    try f.init(a, &(kit.files ++ tools));
    var why: []const u8 = "";
    const got = try run(a, t.allocator, &f, &.{}, &why);
    try expectFailed(got, 0);
    try t.expect(!std.mem.eql(u8, "absent", try attribute(a, got.json, "root//tools:t", "tool")));
}

/// An allocator over `under` that keeps the most bytes it held at once.
const Peak = struct {
    under: Allocator,
    live: usize = 0,
    most: usize = 0,

    fn allocator(p: *Peak) Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grew(p: *Peak, from: usize, to: usize) void {
        p.live = p.live - from + to;
        p.most = @max(p.most, p.live);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const m = p.under.rawAlloc(len, alignment, ret) orelse return null;
        p.grew(0, len);
        return m;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        if (!p.under.rawResize(memory, alignment, len, ret)) return false;
        p.grew(memory.len, len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const m = p.under.rawRemap(memory, alignment, len, ret) orelse return null;
        p.grew(memory.len, len);
        return m;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        p.under.rawFree(memory, alignment, ret);
        p.grew(memory.len, 0);
    }
};

/// The most bytes the evaluation of kit_test.zig's checkout with `extra` more packages of the rule `thing` holds at once over its `gpa`.
fn peakWith(comptime extra: usize) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var more: [extra][2][]const u8 = undefined;
    for (&more, 0..) |*m, i| m.* = .{ try std.fmt.allocPrint(a, "more{d}/BUCK", .{i}), "load(\"//:defs.bzl\", \"thing\")\nthing(name = \"m\")\n" };
    var f: kit.Fixture = undefined;
    try f.init(a, &(kit.files ++ more));
    var peak: Peak = .{ .under = t.allocator };
    var why: []const u8 = "";
    const got = try run(a, peak.allocator(), &f, &.{}, &why);
    try t.expectEqual(@as(usize, 2 + extra), got.packages);
    try expectFailed(got, 0);
    try t.expectEqual(@as(usize, 0), peak.live);
    return peak.most;
}

test "check_corpus evaluate: a package's memory is freed before the next is evaluated, so more packages hold no more at once" {
    // Each package loads its rules afresh, as each of a checkout loads Buck2's prelude: held until the end, the packages of a checkout do
    // not fit in memory.
    const few = try peakWith(1);
    const many = try peakWith(13);
    try t.expect(many < 2 * few);
}

test "check_corpus evaluate: a checkout whose directories cannot be listed is refused with the directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.files);
    var broken: kit.ListFails = .{ .inner = f.repo.tree() };
    var why: []const u8 = "";
    try t.expectError(error.Refused, evaluate.evaluate(a, .{ .gpa = t.allocator, .rules = f.rules, .resolver = f.resolver, .repository = broken.asTree(), .external = &f.mounts }, &why));
    try t.expectEqualStrings("cannot list ``: the directory cannot be listed", why);
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &(kit.files ++ [_][2][]const u8{.{ "bad/BUCK", "fail(\"bad\")\n" }}));
        var why: []const u8 = "";
        const got = try evaluate.evaluate(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts }, &why);
        // Every run makes the same allocations up to the one refused, the reading of the result included; an evaluation that ran out of
        // memory fails its package, so only a run with nothing refused is held to the result.
        const names = try attribute(a, got.json, "root//:a", "names");
        if (refused) return;
        try t.expectEqual(@as(usize, 3), got.packages);
        try expectFailed(got, 1);
        try t.expect(got.sets.has("root//:a", "names"));
        try t.expectEqualStrings("[\"b\",\"a\"]", names);
    }
};

test "check_corpus evaluate: with each allocation refused in turn, the evaluation runs out of memory or gives the packages" {
    try kit.sweep({}, Swept.run);
}

const SweptUnlisted = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &kit.files);
        var broken: kit.ListFails = .{ .inner = f.repo.tree() };
        var why: []const u8 = "";
        if (evaluate.evaluate(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = broken.asTree(), .external = &f.mounts }, &why)) |_| {
            return error.TestUnexpectedResult;
        } else |e| if (e != error.Refused) return e;
        if (refused) return;
        try t.expectEqualStrings("cannot list ``: the directory cannot be listed", why);
    }
};

test "check_corpus evaluate: with each allocation refused in turn, a checkout that cannot be listed runs out of memory or is refused" {
    try kit.sweep({}, SweptUnlisted.run);
}

const SweptPackage = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var f: kit.Fixture = undefined;
        try f.init(a, &kit.files);
        var targets: std.json.ObjectMap = .init(a);
        var failed: std.ArrayList(compare.Failed) = .empty;
        var sets: compare.Sets = .{};
        const o: evaluate.Options = .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts };
        try evaluate.printPackage(a, a, o, try evaluate.natives(a), .{ .cell = "root", .path = "" }, &targets, &failed, &sets);
        // A package that ran out of memory while it was evaluated fails: only a run with nothing refused is held to the result.
        if (refused) return;
        try t.expectEqual(@as(usize, 0), failed.items.len);
        try t.expect(targets.get("root//:a") != null);
        try t.expect(sets.has("root//:a", "names"));
    }
};

test "check_corpus evaluate: with each allocation of a package's own refused in turn, its evaluation, conversion and printing run out of memory or give its targets" {
    try kit.sweep({}, SweptPackage.run);
}
