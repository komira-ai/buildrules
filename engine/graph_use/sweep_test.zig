//! A run that is refused an allocation runs out of memory or gives its result: the producer and the delta, with each allocation they make
//! refused in turn (kit_test.zig's `sweep`), over a small checkout, with and without table `configured`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const base = @import("base.zig");
const delta = @import("delta.zig");
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const t = std.testing;

const Full = struct {
    f: *kit.Fixture,
    cfg: ?produce.Configure,

    fn run(ctx: Full, a: Allocator, refused: bool) !void {
        var why: []const u8 = "";
        var made = try produce.full(a, ctx.f.options(a, ctx.cfg), &why);
        defer made.graph.deinit();
        // A package that ran out of memory while it was evaluated fails: only a run with nothing refused is held to the result.
        if (refused) return;
        try t.expectEqual(@as(usize, 3), made.packages);
        try t.expectEqual(@as(usize, 1), made.failed.len);
        try t.expectEqual(ctx.cfg != null, made.graph.configured != null);
    }
};

test "sweep: with each allocation refused in turn, the graph of a checkout runs out of memory or is made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    try kit.sweep(Full{ .f = &f, .cfg = null }, Full.run);
    try kit.sweep(Full{ .f = &f, .cfg = kit.configure }, Full.run);
}

const Delta = struct {
    /// The checkout after the edits.
    f: *kit.Fixture,
    b: base.Base,
    edited: []const []const u8,
    cfg: ?produce.Configure,
    /// How many packages the delta evaluates.
    evaluated: usize,

    fn run(ctx: Delta, a: Allocator, refused: bool) !void {
        var why: []const u8 = "";
        var made = try delta.delta(a, ctx.f.options(a, ctx.cfg), ctx.b, ctx.edited, &why);
        defer made.graph.deinit();
        if (refused) return;
        try t.expectEqual(ctx.evaluated, made.evaluated);
    }
};

/// The sweep of the delta from the checkout `before` to `after` on the paths `edited`.
fn sweepDelta(a: Allocator, before: []const kit.File, after: []const kit.File, edited: []const []const u8, cfg: ?produce.Configure, evaluated: usize) !void {
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    const b = try kit.baseOf(a, &old, cfg);
    var new: kit.Fixture = undefined;
    try new.init(a, after);
    try kit.sweep(Delta{ .f = &new, .b = b, .edited = edited, .cfg = cfg, .evaluated = evaluated }, Delta.run);
}

test "sweep: with each allocation refused in turn, a delta that edits a build file runs out of memory or is made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    const m = "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"a\", srcs = [\"a.c\"])\nlib(name = \"b\", deps = [\":a\"])\nlib(name = \"c\", deps = [\":b\"])\n";
    const after = try kit.replacing(a, before, "m/BUCK", m);
    try sweepDelta(a, before, after, &.{"m/BUCK"}, kit.configure, 2);
    try sweepDelta(a, before, after, &.{"m/BUCK"}, null, 2);
}

test "sweep: with each allocation refused in turn, a delta that edits a source, adds a package and leaves a failed one failed runs out of memory or is made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    var after = try kit.replacing(a, before, "m/a.c", "int b;\n");
    after = try kit.adding(a, after, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\", deps = [\"//m:b\"])\n");
    // `x` failed in the base: it is evaluated again, and fails again; `n` is new; `m` keeps its rows.
    try sweepDelta(a, before, after, &.{ "m/a.c", "n/BUCK" }, kit.configure, 2);
}

test "sweep: with each allocation refused in turn, a delta that removes a package and one that edits no file run out of memory or are made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    const after = try kit.removing(a, before, "m/BUCK");
    try sweepDelta(a, before, after, &.{"m/BUCK"}, kit.configure, 1);
    try sweepDelta(a, before, before, &.{}, kit.configure, 1);
}

test "sweep: with each allocation refused in turn, a delta that edits RULES.toml runs out of memory or makes the graph in full" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.mini(a);
    const rules = try std.mem.concat(a, u8, &.{ kit.textOf(before, "RULES.toml").?, "# nothing else changes\n" });
    const after = try kit.replacing(a, before, "RULES.toml", rules);
    try sweepDelta(a, before, after, &.{"RULES.toml"}, kit.configure, 3);
}
