//! Which tests a request runs (selection.zig), over targets the target job built (kit_test.zig): a test named, a `test_suite`'s members
//! (a nested suite's too) each once, a target's `tests` followed only when asked, the labels that keep a test or leave it out, and each
//! refusal, naming the target.
const std = @import("std");
const selection = @import("selection.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The short names of the tests `select` gives for the targets `shorts` with the filter `f`.
fn picked(k: *kit.Kit, shorts: []const []const u8, f: selection.Filter) ![]const []const u8 {
    var r: selection.Refusal = .{};
    const requested = try k.a.alloc([]const u8, shorts.len);
    for (shorts, requested) |s, *l| l.* = if (k.find(s)) |n| n.label else s;
    const nodes = selection.select(k.a, k.graph(), requested, f, &r) catch |e| {
        if (e == error.Refused) std.debug.print("refused: {s}\n", .{r.message});
        return e;
    };
    const out = try k.a.alloc([]const u8, nodes.len);
    for (nodes, out) |n, *o| {
        o.* = for (k.nodes.items) |x| {
            if (std.mem.eql(u8, x.node.label, n.label)) break x.short;
        } else return error.TestUnexpectedResult;
    }
    return out;
}

fn refusalOf(k: *kit.Kit, requested: []const []const u8, f: selection.Filter) ![]const u8 {
    var r: selection.Refusal = .{};
    _ = selection.select(k.a, k.graph(), requested, f, &r) catch |e| {
        if (e == error.Refused) return r.message;
        return e;
    };
    return error.TestUnexpectedResult;
}

fn expectPicked(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "selection: a test named is selected; a target that is not a test gives none" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try expectPicked(&.{"//t:t1"}, try picked(k, &.{"//t:t1"}, .{}));
    try expectPicked(&.{}, try picked(k, &.{ "//t:lib", "//t:bare", "//t:tool" }, .{}));
}

test "selection: a test_suite gives each member once, a nested suite's too, in the order first reached (defect: a member run twice)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try expectPicked(&.{ "//t:t1", "//t:t2" }, try picked(k, &.{"//t:all"}, .{}));
    // outer = [all, t1, t3]; all = [t1, t2]: t1 is reached twice.
    try expectPicked(&.{ "//t:t1", "//t:t2", "//t:t3" }, try picked(k, &.{"//t:outer"}, .{}));
    // t2 named first keeps its place; outer then adds t1 and t3; all adds nothing new.
    try expectPicked(&.{ "//t:t2", "//t:t1", "//t:t3" }, try picked(k, &.{ "//t:t2", "//t:outer", "//t:all" }, .{}));
}

test "selection: a target's tests are followed only with include_tests, a suite among them expanded" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try expectPicked(&.{}, try picked(k, &.{"//t:lib"}, .{}));
    // lib's tests = [t2, all]; all = [t1, t2].
    try expectPicked(&.{ "//t:t2", "//t:t1" }, try picked(k, &.{"//t:lib"}, .{ .include_tests = true }));
    try expectPicked(&.{}, try picked(k, &.{"//t:bare"}, .{ .include_tests = true }));
}

test "selection: labels keep a test that has one of them, exclude leaves out a test that has one, and exclude wins" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    // t1 [unit], t2 [slow, timeout=9], t3 [unit, flaky].
    const all = [_][]const u8{"//t:outer"};
    try expectPicked(&.{ "//t:t1", "//t:t3" }, try picked(k, &all, .{ .labels = &.{"unit"} }));
    try expectPicked(&.{"//t:t2"}, try picked(k, &all, .{ .exclude = &.{"unit"} }));
    try expectPicked(&.{"//t:t1"}, try picked(k, &all, .{ .labels = &.{ "unit", "slow" }, .exclude = &.{ "flaky", "slow" } }));
    try expectPicked(&.{"//t:t2"}, try picked(k, &all, .{ .labels = &.{"timeout=9"} }));
    try expectPicked(&.{}, try picked(k, &all, .{ .labels = &.{"none"} }));
    // A test named is filtered as one reached.
    try expectPicked(&.{}, try picked(k, &.{"//t:t2"}, .{ .exclude = &.{"slow"} }));
}

test "selection: a target with no result is refused by name, and so is one reached through a suite or a tests attribute" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try t.expectEqualStrings("`//t:gone` has no result: the runner tests only targets that were built", try refusalOf(k, &.{"//t:gone"}, .{}));
    var hollow = k.node("//t:all");
    hollow.label = "//t:hollow";
    hollow.deps = &.{"//t:gone"};
    try k.put("//t:hollow", hollow);
    try t.expectEqualStrings(
        "`//t:gone`, a member of the test_suite `//t:hollow`, has no result: the runner tests only targets that were built",
        try refusalOf(k, &.{"//t:hollow"}, .{}),
    );
    var loose = k.node("//t:bare");
    loose.label = "//t:loose";
    loose.tests = &.{"//t:gone"};
    try k.put("//t:loose", loose);
    try t.expectEqualStrings(
        "`//t:gone`, named in the `tests` of `//t:loose`, has no result: the runner tests only targets that were built",
        try refusalOf(k, &.{"//t:loose"}, .{ .include_tests = true }),
    );
}

test "selection: a suite member or a tests entry that is not a test is refused by name (defect: a library run as a test)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`, a member of the test_suite `{s}`, is not a test: it gives no ExternalRunnerTestInfo", .{ k.label("//t:tool"), k.label("//t:mixed") }),
        try refusalOf(k, &.{k.label("//t:mixed")}, .{}),
    );
    var wrong = k.node("//t:bare");
    wrong.label = "//t:wrong";
    wrong.tests = &.{k.label("//t:bare")};
    try k.put("//t:wrong", wrong);
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`, named in the `tests` of `//t:wrong`, is not a test: it gives no ExternalRunnerTestInfo", .{k.label("//t:bare")}),
        try refusalOf(k, &.{"//t:wrong"}, .{ .include_tests = true }),
    );
}

test "selection: an allocation that fails while tests are selected is out of memory, at each allocation in turn" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    var hollow = k.node("//t:all");
    hollow.label = "//t:hollow";
    hollow.deps = &.{"//t:gone"};
    try k.put("//t:hollow", hollow);
    var loose = k.node("//t:bare");
    loose.label = "//t:loose";
    loose.tests = &.{"//t:gone"};
    try k.put("//t:loose", loose);
    const cases = [_]struct { []const []const u8, selection.Filter }{
        .{ &.{ k.label("//t:outer"), k.label("//t:lib") }, .{ .include_tests = true, .labels = &.{"unit"} } },
        .{ &.{k.label("//t:mixed")}, .{} },
        .{ &.{"//t:gone"}, .{} },
        .{ &.{k.label("//t:lib")}, .{ .include_tests = true } },
        .{ &.{"//t:hollow"}, .{} },
        .{ &.{"//t:loose"}, .{ .include_tests = true } },
    };
    for (cases) |c| {
        var index: usize = 0;
        while (true) : (index += 1) {
            defer kit.saturateCounters();
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
            var r: selection.Refusal = .{};
            if (selection.select(failing.allocator(), k.graph(), c[0], c[1], &r)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |e| {
                if (e == error.Refused and !failing.has_induced_failure) break;
                try t.expectEqual(error.OutOfMemory, e);
            }
        }
    }
}
