//! `evaluate` (evaluate.zig) over kit_test.zig's checkout: the packages it reads (BUCK files of the root cell, not ignored, in no other
//! cell), their targets as uquery prints them, the attributes declared as sets, Buck2's configuration, a package that fails with Buck2's
//! message for an attribute of the wrong type, and a tree that cannot be listed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const evaluate = @import("evaluate.zig");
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
