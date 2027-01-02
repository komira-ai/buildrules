//! delta.zig over a base graph held in memory, which the tests alter row by row: a delta that no edit touches, the rows of a base that this
//! engine does not make, the base rows it cannot read or finds a package without, and the packages the edits add or remove.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const base = @import("base.zig");
const delta = @import("delta.zig");
const kit = @import("kit_test.zig");
const produce = @import("produce.zig");
const at = bg.attrs;
const ct = bg.configured;
const vt = bg.validity;
const table = bg.graph.table;
const h64 = table.keys.h64;
const t = std.testing;

/// What a full run and a delta over `b` with no edit make of the checkout `f`: both graphs are held, and must be the same rows.
fn expectNoEditIsFull(a: Allocator, f: *kit.Fixture, b: base.Base, cfg: ?produce.Configure) !void {
    var why: []const u8 = "";
    var full = try produce.full(a, f.options(t.allocator, cfg), &why);
    defer full.graph.deinit();
    var made = try delta.delta(a, f.options(t.allocator, cfg), b, &.{}, &why);
    defer made.graph.deinit();
    try kit.expectSameGraph(&full.graph, &made.graph);
    try t.expectEqual(full.packages, made.packages);
    try t.expectEqual(@as(usize, 0), made.evaluated);
    try t.expectEqual(made.packages, made.reused);
}

test "delta: with no edit every package of the base graph is reused, and the graph is the one a full run makes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    try expectNoEditIsFull(a, &f, try kit.baseOf(a, &f, null), null);
    try expectNoEditIsFull(a, &f, try kit.baseOf(a, &f, kit.configure), kit.configure);
}

test "delta: rows of the base's table configured that this engine does not make are dropped, as a rebuild would not make them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    var b = try kit.baseOf(a, &f, kit.configure);
    // A row of a kind a later engine adds (its key has the right length and another first byte), and one of another key length.
    var other_kind: [ct.key_len]u8 = @splat(7);
    other_kind[0] = 9;
    const rows = try std.mem.concat(a, table.Entry, &.{ b.configured.?, &.{
        .{ .key = &other_kind, .value = "later" },
        .{ .key = "short", .value = "later" },
    } });
    std.mem.sort(table.Entry, rows, {}, struct {
        fn less(_: void, x: table.Entry, y: table.Entry) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
    b.configured = rows;
    try expectNoEditIsFull(a, &f, b, kit.configure);
}

/// The refusal `delta` makes of the base `b` over the checkout `f` with no edit, as text.
fn refusal(a: Allocator, f: *kit.Fixture, b: base.Base) ![]const u8 {
    var why: []const u8 = "";
    var made = delta.delta(a, f.options(t.allocator, kit.configure), b, &.{}, &why) catch |e| {
        if (e != error.Refused) return e;
        return why;
    };
    made.graph.deinit();
    return error.TestUnexpectedResult;
}

/// A base graph altered so that `delta` refuses it, and the reason: all of `why` when `exact`, else what the reason starts with.
const Case = struct { graph: base.Base, why: []const u8, exact: bool = false };

/// `b`, the base graph of kit_test.zig's `world` with table `configured`, altered in each way a delta refuses a base: a row it cannot
/// read, a package whose rows it finds missing, and a package it cannot place.
fn refused(a: Allocator, b: base.Base) ![]const Case {
    var out: std.ArrayList(Case) = .empty;
    const q_validity = vt.key(h64("root//q"));

    // A `validity` row that is no row.
    var bad = b;
    bad.validity = try kit.tampered(a, b.validity, &q_validity, "\xff");
    try out.append(a, .{ .graph = bad, .why = "a `validity` row of the base graph cannot be read: " });

    // A package that is no `cell//path`, and one of a cell RULES.toml does not declare.
    bad.validity = try kit.tampered(a, b.validity, &q_validity, try vt.encodePackage(a, .{ .package = "nodir", .build_file = "BUCK", .outcome = .{ .failed = "m" } }));
    try out.append(a, .{ .graph = bad, .why = "the base graph has a package `nodir` that is no `cell//path`", .exact = true });
    bad.validity = try kit.tampered(a, b.validity, &q_validity, try vt.encodePackage(a, .{ .package = "nope//x", .build_file = "x/BUCK", .outcome = .{ .failed = "m" } }));
    try out.append(a, .{ .graph = bad, .why = "the base graph has the package `nope//x`, whose cell RULES.toml does not declare", .exact = true });

    // A package the base holds no `attrs` package row of.
    bad = b;
    bad.attrs = try kit.tampered(a, b.attrs, &at.key(at.package_row, h64("root//q")), null);
    try out.append(a, .{ .graph = bad, .why = "the base graph has no `attrs` row of the package `root//q`", .exact = true });

    // A target of a package that the base holds no `targets` row of, and no `attrs` node row of.
    bad = b;
    bad.targets = try kit.tampered(a, try kit.tampered(a, b.targets, &h64("root//q:top"), null), &h64("root//q:solo"), null);
    try out.append(a, .{ .graph = bad, .why = "the base graph has no `targets` row of `root//q:" });
    bad = b;
    bad.attrs = try kit.tampered(a, try kit.tampered(a, b.attrs, &at.key(at.node_row, h64("root//q:top")), null), &at.key(at.node_row, h64("root//q:solo")), null);
    try out.append(a, .{ .graph = bad, .why = "the base graph has no `attrs` row of `root//q:" });

    // A `targets` row that is no row.
    bad = b;
    bad.targets = try kit.tampered(a, try kit.tampered(a, b.targets, &h64("root//q:top"), "\xff"), &h64("root//q:solo"), "\xff");
    try out.append(a, .{ .graph = bad, .why = "a `targets` row of the base graph cannot be read: " });

    // A row of table `configured` that is no row: a node row, and a target row.
    var node_key: ?[]const u8 = null;
    var target_key: ?[]const u8 = null;
    for (b.configured.?) |e| {
        if (e.key[0] == ct.node_row and node_key == null) node_key = e.key;
        if (e.key[0] == ct.target_row and target_key == null) target_key = e.key;
    }
    bad = b;
    bad.configured = try kit.tampered(a, b.configured.?, node_key.?, "\xff");
    try out.append(a, .{ .graph = bad, .why = "a node row of the `configured` table of the base graph cannot be read: " });
    bad.configured = try kit.tampered(a, b.configured.?, target_key.?, "\xff");
    try out.append(a, .{ .graph = bad, .why = "a target row of the `configured` table of the base graph cannot be read: " });
    return out.items;
}

/// `reason` is the one `c` says: all of it, or the start of it.
fn expectReason(c: Case, reason: []const u8) !void {
    if (c.exact) return t.expectEqualStrings(c.why, reason);
    try t.expectEqualStrings(c.why, reason[0..@min(c.why.len, reason.len)]);
}

test "delta: a base with a row it cannot read, or whose packages it cannot place, is refused, naming what it found" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    for (try refused(a, try kit.baseOf(a, &f, kit.configure))) |c| try expectReason(c, try refusal(a, &f, c.graph));
}

const SweptRefusals = struct {
    f: *kit.Fixture,
    cases: []const Case,

    fn run(s: SweptRefusals, a: Allocator, refused_run: bool) !void {
        for (s.cases) |c| {
            var why: []const u8 = "";
            if (delta.delta(a, s.f.options(a, kit.configure), c.graph, &.{}, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
            if (!refused_run) try expectReason(c, why);
        }
    }
};

test "delta: with each allocation refused in turn, a base that is refused is refused, or the delta runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    try kit.sweep(SweptRefusals{ .f = &f, .cases = try refused(a, try kit.baseOf(a, &f, kit.configure)) }, SweptRefusals.run);
}

test "delta: build files an edit names that add no package add none, and the one that does is evaluated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    // `n/BUCK` is new and named twice. `skip/BUCK` is in an ignored directory, `other/BUCK` is another cell's, `docs/notes.txt` is no build
    // file, `d/BUCK` is not in the tree, `e/BUCK` is a directory, and `docs/BUCKET` is a file named like one. No package comes of them.
    var after = try kit.adding(a, before, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\")\n");
    after = try kit.adding(a, after, "e/BUCK/x", "x\n");
    after = try kit.adding(a, after, "docs/BUCKET", "x\n");
    const edited = [_][]const u8{ "n/BUCK", "skip/BUCK", "other/BUCK", "docs/notes.txt", "d/BUCK", "e/BUCK", "docs/BUCKET", "n/BUCK" };
    const s = try kit.scenario(a, before, after, &edited, kit.configure);
    try t.expectEqual(@as(usize, 5), s.packages);
    try t.expectEqual(@as(usize, 1), s.evaluated);
    try t.expectEqual(@as(usize, 4), s.reused);
}

test "delta: a build file that an edit replaces by a directory removes its package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.adding(a, try kit.removing(a, before, "q/BUCK"), "q/BUCK/x", "x\n");
    const s = try kit.scenario(a, before, after, &.{ "q/BUCK", "q/BUCK/x" }, kit.configure);
    try t.expectEqual(@as(usize, 3), s.packages);
    try t.expectEqual(@as(usize, 0), s.evaluated);
}

test "delta: a base that lists its packages' configured rows, with the delta made for another engine, configures every target again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    const older: produce.Configure = .{ .platform = kit.linux, .engine = "engine 0" };
    const b = try kit.baseOf(a, &f, older);
    // The engine is a part of every row: a row made by another is made again, whatever the edits.
    var why: []const u8 = "";
    var full = try produce.full(a, f.options(t.allocator, kit.configure), &why);
    defer full.graph.deinit();
    var made = try delta.delta(a, f.options(t.allocator, kit.configure), b, &.{}, &why);
    defer made.graph.deinit();
    try kit.expectSameGraph(&full.graph, &made.graph);
}

test "delta: a delta with no table configured on a base that has one leaves the base's rows out of the graph" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    const b = try kit.baseOf(a, &f, kit.configure);
    var why: []const u8 = "";
    var made = try delta.delta(a, f.options(t.allocator, null), b, &.{}, &why);
    defer made.graph.deinit();
    try t.expect(made.graph.configured == null);
}

test "delta: a stat that runs out of memory is out of memory, for the build file of a package of the base and for one an edit adds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    var old: kit.Fixture = undefined;
    try old.init(a, before);
    const b = try kit.baseOf(a, &old, null);
    var new: kit.Fixture = undefined;
    try new.init(a, try kit.adding(a, before, "n/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"fresh\")\n"));
    for ([_][]const u8{ "n/BUCK", "p/BUCK" }) |path| {
        var fault: kit.Fault = .{ .inner = new.repo.tree(), .oom = path };
        var o = new.options(t.allocator, null);
        o.repository = fault.asTree();
        var why: []const u8 = "";
        try t.expectError(error.OutOfMemory, delta.delta(a, o, b, &.{ "n/BUCK", "p/BUCK" }, &why));
    }
}

test "delta: an edit of the build file of the root package evaluates that package again, and adds no package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try kit.world(a);
    const after = try kit.replacing(a, before, "BUCK", kit.root_build ++ "lib(name = \"more\", deps = [\"//q:top\"])\n");
    const s = try kit.scenario(a, before, after, &.{"BUCK"}, kit.configure);
    try t.expectEqual(@as(usize, 4), s.packages);
    try t.expectEqual(@as(usize, 1), s.evaluated);
    try t.expectEqual(@as(usize, 3), s.reused);
}
