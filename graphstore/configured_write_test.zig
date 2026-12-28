//! configured_listed_in_base_and_delta: a graph that carries the rows of table `configured` (from_buck2.zig's `Graph.configured`) is written
//! with `configured` at version 1 in its schema, between `attrs` and `edges`, as a base and as a delta; one that carries none is written as
//! before, with the five tables alone. A delta on a base that does not list it holds each row as new; one with no configured rows on a base
//! that does tombstones each of the base's, so no configured target of the base is read at the new trunk; a base that lists it at another
//! version is refused (`BaseSchema`). Each allocation of the writes, refused in turn, is `OutOfMemory`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const ct = @import("configured_table.zig");
const table = @import("table.zig");
const keys = @import("keys.zig");
const R = @import("reader.zig");
const os = @import("object_store.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

/// The rows of a configured graph of the targets `names` (each `c//p:<name>`), the target `changed` given another engine version: a node row
/// and a target row each, sorted by key, in `a`.
fn rowsOf(a: Allocator, names: []const []const u8, changed: ?[]const u8) ![]const table.Entry {
    var out: std.ArrayList(table.Entry) = .empty;
    for (names) |n| {
        const label = try std.fmt.allocPrint(a, "c//p:{s}", .{n});
        const configured = try std.fmt.allocPrint(a, "{s} (c//cfg:l#00ff)", .{label});
        const engine = if (changed != null and std.mem.eql(u8, changed.?, n)) "engine 2" else "engine 1";
        const node: ct.Node = .{ .configured = configured, .label = label, .rule = "c//d.bzl:r", .config_keys = @splat(0), .configuration = .{ .name = "c//cfg:l", .hash = "00ff" }, .engine = engine };
        try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.node_row, keys.h64(configured))), .value = try ct.encodeNode(a, node) });
        try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.target_row, keys.h64(label))), .value = try ct.encodeTarget(a, .{ .label = label, .configured = configured }) });
    }
    std.mem.sort(table.Entry, out.items, {}, struct {
        fn less(_: void, x: table.Entry, y: table.Entry) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
    return out.items;
}

/// The schema of the manifest `d`, as `name:version` joined by spaces.
fn schemaText(a: Allocator, store: os.ObjectStore, d: mf.Digest) ![]const u8 {
    var m = try mf.read(t.allocator, store, B.space, d);
    defer m.deinit();
    var out: std.ArrayList(u8) = .empty;
    for (m.manifest.schema, 0..) |s, i| try out.print(a, "{s}{s}:{d}", .{ if (i == 0) "" else " ", s.table, s.version });
    return out.items;
}

/// The labels of the configured nodes a reader of the manifest `d` reads: the label of each target row, sorted, each followed by a space.
fn targetsAt(a: Allocator, store: os.ObjectStore, d: mf.Digest) ![]const u8 {
    var r = try R.GraphReader.open(t.allocator, store, B.space, .{ .manifest = d });
    defer r.deinit();
    var s = try r.scan(ct.name, &.{ct.target_row}, &.{ct.target_row + 1});
    defer s.deinit();
    var found: std.ArrayList([]const u8) = .empty;
    while (try s.next()) |e| try found.append(a, try a.dupe(u8, (try ct.decodeTarget(e.value)).label));
    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    var out: std.ArrayList(u8) = .empty;
    for (found.items) |l| try out.print(a, "{s} ", .{l});
    return out.items;
}

const five = "attrs:1 edges:1 edges_rev:1 files:1 targets:1";
const six = "attrs:1 configured:1 edges:1 edges_rev:1 files:1 targets:1";

test "configured_listed_in_base_and_delta: a base lists table configured and writes its rows; a graph without them is written as before" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();

    var with: G.MemStore = .{};
    defer with.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    g.configured = try rowsOf(a, &.{ "a", "b" }, null);
    const w = try fb.writeBase(t.allocator, with.store(), B.space, 1, &g);
    try t.expectEqual(fb.Count{ .rows = 4 }, w.configured);
    try t.expectEqualStrings(six, try schemaText(a, with.store(), w.digest));
    try t.expectEqualStrings("c//p:a c//p:b ", try targetsAt(a, with.store(), w.digest));
    // The five tables are those of the graph written without table configured: the same dump.
    var without: G.MemStore = .{};
    defer without.deinit();
    g.configured = null;
    const plain = try fb.writeBase(t.allocator, without.store(), B.space, 1, &g);
    try t.expectEqual(fb.Count{}, plain.configured);
    try t.expectEqualStrings(five, try schemaText(a, without.store(), plain.digest));
    const d1 = try B.dumpAt(t.allocator, with.store(), w.digest);
    defer t.allocator.free(d1);
    const d2 = try B.dumpAt(t.allocator, without.store(), plain.digest);
    defer t.allocator.free(d2);
    try t.expectEqualStrings(d2, d1);
    try t.expectEqual(w.counts, plain.counts);

    // No configured row, the table still listed: a producer that configures its targets and kept none. No table of it is written.
    var empty: G.MemStore = .{};
    defer empty.deinit();
    g.configured = &.{};
    const e = try fb.writeBase(t.allocator, empty.store(), B.space, 1, &g);
    try t.expectEqualStrings(six, try schemaText(a, empty.store(), e.digest));
    var m = try mf.read(t.allocator, empty.store(), B.space, e.digest);
    defer m.deinit();
    for (m.manifest.tables) |tr| try t.expect(!std.mem.eql(u8, tr.name, ct.name));
    try t.expectEqualStrings("", try targetsAt(a, empty.store(), e.digest));
}

test "configured_listed_in_base_and_delta: a delta adds, changes and tombstones configured rows, and lists the table when either graph does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var s: G.MemStore = .{};
    defer s.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();

    // Trunk 1 records no configured target; trunk 2 does: every row is new.
    const t1 = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
    g.configured = try rowsOf(a, &.{ "a", "b", "c" }, null);
    const t2 = try fb.writeDelta(t.allocator, s.store(), B.space, 2, &g, t1.digest);
    try t.expectEqual(fb.Count{ .rows = 6 }, t2.configured);
    try t.expectEqualStrings(six, try schemaText(a, s.store(), t2.digest));
    try t.expectEqualStrings("c//p:a c//p:b c//p:c ", try targetsAt(a, s.store(), t2.digest));

    // Trunk 3: `a` the same, `b` changed, `c` gone and `d` new: one node row changed, two rows new, two tombstones.
    g.configured = try rowsOf(a, &.{ "a", "b", "d" }, "b");
    const t3 = try fb.writeDelta(t.allocator, s.store(), B.space, 3, &g, t2.digest);
    try t.expectEqual(fb.Count{ .rows = 3, .tombstones = 2 }, t3.configured);
    try t.expectEqualStrings("c//p:a c//p:b c//p:d ", try targetsAt(a, s.store(), t3.digest));

    // Trunk 4, the same rows: no table of configured is written, and it is still listed.
    const t4 = try fb.writeDelta(t.allocator, s.store(), B.space, 4, &g, t3.digest);
    try t.expectEqual(fb.Count{}, t4.configured);
    try t.expectEqualStrings(six, try schemaText(a, s.store(), t4.digest));
    var m4 = try mf.read(t.allocator, s.store(), B.space, t4.digest);
    defer m4.deinit();
    var m3 = try mf.read(t.allocator, s.store(), B.space, t3.digest);
    defer m3.deinit();
    try t.expectEqual(m3.manifest.tables.len, m4.manifest.tables.len);

    // Trunk 5 from a producer that records none: each row of trunk 4 has a tombstone, and a reader at trunk 5 reads no configured target.
    g.configured = null;
    const t5 = try fb.writeDelta(t.allocator, s.store(), B.space, 5, &g, t4.digest);
    try t.expectEqual(fb.Count{ .tombstones = 6 }, t5.configured);
    try t.expectEqualStrings(six, try schemaText(a, s.store(), t5.digest));
    try t.expectEqualStrings("", try targetsAt(a, s.store(), t5.digest));
    // Trunk 4 still reads as it was written.
    try t.expectEqualStrings("c//p:a c//p:b c//p:d ", try targetsAt(a, s.store(), t4.digest));
}

test "configured_listed_in_base_and_delta: a base that lists table configured at another version is refused" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var s: G.MemStore = .{};
    defer s.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    const t1 = try fb.writeBase(t.allocator, s.store(), B.space, 1, &g);
    var m1 = try mf.read(t.allocator, s.store(), B.space, t1.digest);
    defer m1.deinit();
    const schema = [_]mf.SchemaEntry{ gt.schema[0], .{ .table = ct.name, .version = 2 } } ++ gt.schema[1..].*;
    const m: mf.Manifest = .{ .trunk = 1, .tables = m1.manifest.tables, .schema = &schema };
    const d = try mf.put(t.allocator, s.store(), B.space, &m);
    try t.expectError(error.BaseSchema, fb.writeDelta(t.allocator, s.store(), B.space, 2, &g, d));
}

fn writeBoth(gpa: Allocator, g: *fb.Graph) anyerror!void {
    var s: G.MemStore = .{};
    defer s.deinit();
    const keep = g.configured;
    defer g.configured = keep;
    const base = try fb.writeBase(gpa, s.store(), B.space, 1, g);
    const delta = try fb.writeDelta(gpa, s.store(), B.space, 2, g, base.digest);
    g.configured = null;
    _ = try fb.writeDelta(gpa, s.store(), B.space, 3, g, delta.digest);
}

test "configured_listed_in_base_and_delta: each allocation of a base, a delta and a delta that drops the table, refused in turn, is OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    g.configured = try rowsOf(arena.allocator(), &.{ "a", "b" }, null);
    try B.sweepOom(&g, writeBoth);
}
