//! The waves of a pattern (waves.zig) over graphs in memory: the worked example's three packages in three waves, a dependency two targets
//! share planned once, a package and a recursive pattern, a sub-target, a cycle, and a target the graph does not hold.
const std = @import("std");
const query = @import("query");
const waves = @import("waves.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;

fn plan(a: std.mem.Allocator, specs: []const kit.Spec, pattern: @import("labels").Pattern, failure: *query.graph.Failure) !waves.Plan {
    const m = try kit.memory(a, specs);
    return waves.plan(a, m.view(), pattern, failure);
}

fn labelsOf(a: std.mem.Allocator, p: waves.Plan) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (p.targets) |x| try out.print(a, "{d}:{s} ", .{ x.wave, x.label });
    return out.items;
}

test "waves: the worked example's three packages are three waves, each target's dependencies in the waves before it (defect: a target planned with or before its dependency)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: query.graph.Failure = .{};
    const p = try plan(a, &.{
        .{ .label = "root//app:app", .deps = &.{ "root//lib:lib", "root//base:base" } },
        .{ .label = "root//lib:lib", .deps = &.{"root//base:base"} },
        .{ .label = "root//base:base" },
    }, .{ .target = kit.label("root//app:app") }, &failure);
    try t.expectEqual(@as(u32, 3), p.waves);
    try t.expectEqualStrings("0:root//base:base 1:root//lib:lib 2:root//app:app ", try labelsOf(a, p));
    try t.expectEqualSlices(u32, &.{2}, p.named);
    try t.expectEqualSlices(u32, &.{ 1, 0 }, p.targets[2].deps);
    try t.expectEqualSlices(u32, &.{0}, p.targets[1].deps);
    try t.expectEqual(@as(usize, 0), p.targets[0].deps.len);
}

test "waves: a dependency two targets share is planned once, a wave is sorted by label, and a package names its targets in the order of its file (defect: a target planned twice)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: query.graph.Failure = .{};
    const specs = [_]kit.Spec{
        .{ .label = "root//p:z", .deps = &.{"root//q:shared"} },
        .{ .label = "root//p:y", .deps = &.{"root//q:shared"} },
        .{ .label = "root//q:shared" },
        .{ .label = "root//q/deep:d" },
    };
    const p = try plan(a, &specs, .{ .package = .{ .cell = "root", .path = "p" } }, &failure);
    try t.expectEqualStrings("0:root//q:shared 1:root//p:y 1:root//p:z ", try labelsOf(a, p));
    try t.expectEqualSlices(u32, &.{ 2, 1 }, p.named);
    const all = try plan(a, &specs, .{ .recursive = .{ .cell = "root", .path = "q" } }, &failure);
    try t.expectEqualStrings("0:root//q/deep:d 0:root//q:shared ", try labelsOf(a, all));
}

test "waves: a sub-target is planned as its target (defect: a sub-target planned as a second target)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: query.graph.Failure = .{};
    var l = kit.label("root//p:x");
    l.sub = &.{"out"};
    const p = try plan(a, &.{.{ .label = "root//p:x" }}, .{ .target = l }, &failure);
    try t.expectEqualStrings("0:root//p:x ", try labelsOf(a, p));
    try t.expectEqual(@as(usize, 0), p.targets[0].id.label.sub.len);
}

test "waves: a cycle and a target the graph does not hold are refused, naming them (defect: a cycle planned in some order)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: query.graph.Failure = .{};
    const cycle = [_]kit.Spec{
        .{ .label = "root//p:x", .deps = &.{"root//p:y"} },
        .{ .label = "root//p:y", .deps = &.{"root//p:x"} },
    };
    try t.expectError(error.QueryFailed, plan(a, &cycle, .{ .target = kit.label("root//p:y") }, &failure));
    try t.expectEqualStrings("a dependency cycle through root//p:y leaves no order to build in", failure.chain[0]);
    failure = .{};
    try t.expectError(error.QueryFailed, plan(a, &cycle, .{ .target = kit.label("root//p:nope") }, &failure));
    try t.expect(failure.chain.len > 0);
    // A dependency the graph does not hold refuses the plan too.
    failure = .{};
    try t.expectError(error.QueryFailed, plan(a, &.{.{ .label = "root//p:x", .deps = &.{"root//r:gone"} }}, .{ .target = kit.label("root//p:x") }, &failure));
}
