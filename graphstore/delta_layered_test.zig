//! delta_layered_equals_scratch: a base at trunk 1 and a delta to trunk 2, read through the layered reader, equal a base built from scratch at
//! trunk 2, compared on the canonical dump of every table (graph_tables.zig `dump`). The delta holds only the rows that changed and a tombstone
//! for each row that is gone; a delta with no change writes no table. Red if a changed row is left out of the delta, an unchanged one is
//! written again, or a removed row is not covered by a tombstone.
const std = @import("std");
const mf = @import("manifest.zig");
const fb = @import("from_buck2.zig");
const gt = @import("graph_tables.zig");
const G = @import("graph_testkit.zig");
const B = @import("buck2_testkit.zig");
const t = std.testing;

test "delta_layered_equals_scratch: base 1 and the delta to 2 read as a base built at 2, and the base still reads as trunk 1" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var layered: G.MemStore = .{};
    defer layered.deinit();
    var g1 = try B.build(t.allocator, B.subset, x.repo);
    defer g1.deinit();
    const base = try fb.writeBase(t.allocator, layered.store(), B.space, 1, &g1);
    try t.expectEqual([_]fb.Count{ .{ .rows = 19 }, .{ .rows = 17 }, .{ .rows = 17 }, .{ .rows = 18 }, .{ .rows = 13 } }, base.counts);

    try x.at(2);
    var g2 = try B.build(t.allocator, B.next, x.repo);
    defer g2.deinit();
    const delta = try fb.writeDelta(t.allocator, layered.store(), B.space, 2, &g2, base.digest);
    try t.expectEqual([_]fb.Count{
        .{ .rows = 5, .tombstones = 1 }, // attrs: graph, site:test, from_buck2_test, the packages graphstore and cli; cli:main.zig
        .{ .rows = 3, .tombstones = 1 }, // edges: from_buck2_test's three; site:test -> cli:main.zig
        .{ .rows = 3, .tombstones = 1 }, // edges_rev: the same, reversed
        .{ .rows = 5, .tombstones = 1 }, // files: three new, table.zig's bytes, main.zig's owners; gone.zig
        .{ .rows = 4, .tombstones = 1 }, // targets: from_buck2_test, graph, zig_next, site:test; cli:main.zig
    }, delta.counts);

    var scratch: G.MemStore = .{};
    defer scratch.deinit();
    const s2 = try fb.writeBase(t.allocator, scratch.store(), B.space, 2, &g2);
    const want2 = try B.dumpAt(t.allocator, scratch.store(), s2.digest);
    defer t.allocator.free(want2);
    const got2 = try B.dumpAt(t.allocator, layered.store(), delta.digest);
    defer t.allocator.free(got2);
    try t.expectEqualStrings(want2, got2);

    var scratch1: G.MemStore = .{};
    defer scratch1.deinit();
    try x.at(1);
    var g1b = try B.build(t.allocator, B.subset, x.repo);
    defer g1b.deinit();
    const s1 = try fb.writeBase(t.allocator, scratch1.store(), B.space, 1, &g1b);
    const want1 = try B.dumpAt(t.allocator, scratch1.store(), s1.digest);
    defer t.allocator.free(want1);
    const got1 = try B.dumpAt(t.allocator, layered.store(), base.digest);
    defer t.allocator.free(got1);
    try t.expectEqualStrings(want1, got1);
    try t.expect(!std.mem.eql(u8, want1, want2));

    // The delta's manifest: trunk 2 on trunk 1, its five deltas (level 0) newest, then the base's five tables (level 1).
    var d = try mf.read(t.allocator, layered.store(), B.space, delta.digest);
    defer d.deinit();
    const m = d.manifest;
    try t.expectEqual(@as(u64, 2), m.trunk);
    try t.expectEqual(@as(?u64, 1), m.parent_trunk);
    try t.expectEqualSlices(u8, &base.digest, &m.parent_manifest.?);
    try t.expectEqual(@as(usize, 10), m.tables.len);
    for (m.tables[0..5], gt.names) |tr, name| {
        try t.expectEqualStrings(name, tr.name);
        try t.expectEqual(mf.TableKind.delta, tr.kind);
        try t.expectEqual(fb.delta_level, tr.level);
    }
    for (m.tables[5..], gt.names) |tr, name| {
        try t.expectEqualStrings(name, tr.name);
        try t.expectEqual(mf.TableKind.base, tr.kind);
        try t.expectEqual(fb.base_level, tr.level);
    }
    try t.expectEqual(@as(usize, 5), m.schema.len);
    for (m.schema, gt.schema) |p, q| {
        try t.expectEqualStrings(q.table, p.table);
        try t.expectEqual(q.version, p.version);
    }
}

test "delta_layered_equals_scratch: a delta with nothing changed writes no table and reads as its base" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    const base = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g);
    const objects = ms.objects.count();
    const same = try fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g, base.digest);
    try t.expectEqual([_]fb.Count{.{}} ** 5, same.counts);
    // Only the new manifest; the head object is replaced, not added.
    try t.expectEqual(objects + 1, ms.objects.count());
    const a = try B.dumpAt(t.allocator, ms.store(), base.digest);
    defer t.allocator.free(a);
    const b = try B.dumpAt(t.allocator, ms.store(), same.digest);
    defer t.allocator.free(b);
    try t.expectEqualStrings(a, b);
}

test "delta_layered_equals_scratch: a delta's trunk must be the one after its base's, and its base must hold the tables at version 1" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    const base = try fb.writeBase(t.allocator, ms.store(), B.space, 5, &g);
    try t.expectError(error.TrunkOrder, fb.writeDelta(t.allocator, ms.store(), B.space, 5, &g, base.digest));
    try t.expectError(error.TrunkOrder, fb.writeDelta(t.allocator, ms.store(), B.space, 4, &g, base.digest));
    // A gap: refused before anything is written.
    const objects = ms.objects.count();
    try t.expectError(error.TrunkOrder, fb.writeDelta(t.allocator, ms.store(), B.space, 7, &g, base.digest));
    try t.expectEqual(objects, ms.objects.count());

    // A manifest of other tables, one with one of the four at another version, and one with `attrs` at another version.
    const other = try mf.put(t.allocator, ms.store(), B.space, &.{ .trunk = 1, .tables = &.{}, .schema = &.{.{ .table = "deps", .version = 1 }} });
    try t.expectError(error.BaseSchema, fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g, other));
    var v2 = gt.schema;
    v2[2].version = 2;
    const newer = try mf.put(t.allocator, ms.store(), B.space, &.{ .trunk = 1, .tables = &.{}, .schema = &v2 });
    try t.expectError(error.BaseSchema, fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g, newer));
    var attrs2 = gt.schema;
    attrs2[@intFromEnum(gt.Id.attrs)].version = 2;
    const later = try mf.put(t.allocator, ms.store(), B.space, &.{ .trunk = 1, .tables = &.{}, .schema = &attrs2 });
    try t.expectError(error.BaseSchema, fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g, later));
}

test "delta_layered_equals_scratch: a base written before `attrs` was added takes a delta, whose `attrs` rows are all new" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g = try B.build(t.allocator, B.subset, x.repo);
    defer g.deinit();
    // The base as a producer without `attrs` wrote it: the four tables, and a schema that does not list `attrs`.
    var four = g;
    four.rows[@intFromEnum(gt.Id.attrs)] = four.rows[@intFromEnum(gt.Id.attrs)][0..0];
    const full = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &four);
    var d = try mf.read(t.allocator, ms.store(), B.space, full.digest);
    defer d.deinit();
    const old = try mf.put(t.allocator, ms.store(), B.space, &.{ .trunk = 1, .tables = d.manifest.tables, .schema = gt.schema[1..] });
    const delta = try fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g, old);
    try t.expectEqual([_]fb.Count{ .{ .rows = 19 }, .{}, .{}, .{}, .{} }, delta.counts);

    var scratch: G.MemStore = .{};
    defer scratch.deinit();
    const s = try fb.writeBase(t.allocator, scratch.store(), B.space, 1, &g);
    const want = try B.dumpAt(t.allocator, scratch.store(), s.digest);
    defer t.allocator.free(want);
    const got = try B.dumpAt(t.allocator, ms.store(), delta.digest);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

test "delta_layered_equals_scratch: from an empty graph every row is new, and to an empty graph every row is a tombstone" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var empty = try B.build(t.allocator, "{}", x.repo);
    defer empty.deinit();
    var g1 = try B.build(t.allocator, B.subset, x.repo);
    defer g1.deinit();

    var up: G.MemStore = .{};
    defer up.deinit();
    const e0 = try fb.writeBase(t.allocator, up.store(), B.space, 1, &empty);
    try t.expectEqual([_]fb.Count{ .{}, .{}, .{}, .{}, .{} }, e0.counts);
    const grown = try fb.writeDelta(t.allocator, up.store(), B.space, 2, &g1, e0.digest);
    try t.expectEqual([_]fb.Count{ .{ .rows = 19 }, .{ .rows = 17 }, .{ .rows = 17 }, .{ .rows = 18 }, .{ .rows = 13 } }, grown.counts);
    var scratch: G.MemStore = .{};
    defer scratch.deinit();
    const s = try fb.writeBase(t.allocator, scratch.store(), B.space, 1, &g1);
    const want = try B.dumpAt(t.allocator, scratch.store(), s.digest);
    defer t.allocator.free(want);
    const got = try B.dumpAt(t.allocator, up.store(), grown.digest);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);

    var down: G.MemStore = .{};
    defer down.deinit();
    const b1 = try fb.writeBase(t.allocator, down.store(), B.space, 1, &g1);
    const emptied = try fb.writeDelta(t.allocator, down.store(), B.space, 2, &empty, b1.digest);
    try t.expectEqual([_]fb.Count{ .{ .tombstones = 19 }, .{ .tombstones = 17 }, .{ .tombstones = 17 }, .{ .tombstones = 18 }, .{ .tombstones = 13 } }, emptied.counts);
    const none = try B.dumpAt(t.allocator, down.store(), emptied.digest);
    defer t.allocator.free(none);
    try t.expectEqualStrings("", none);
}

test "delta_layered_equals_scratch: a delta on a delta reads as a base built from scratch, and lists the new deltas, then every table of its base" {
    var x = try B.Tmp.init(1);
    defer x.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var g1 = try B.build(t.allocator, B.subset, x.repo);
    defer g1.deinit();
    var g2 = try B.build(t.allocator, B.next, x.repo);
    defer g2.deinit();
    const b1 = try fb.writeBase(t.allocator, ms.store(), B.space, 1, &g1);
    const d2 = try fb.writeDelta(t.allocator, ms.store(), B.space, 2, &g2, b1.digest);
    // Trunk 3 is trunk 1's graph again: the second delta undoes the first.
    const d3 = try fb.writeDelta(t.allocator, ms.store(), B.space, 3, &g1, d2.digest);
    // An edge's value is the label of its other end, so each edge the first delta added the second removes, and the other way round.
    const edges = @intFromEnum(gt.Id.edges);
    const edges_rev = @intFromEnum(gt.Id.edges_rev);
    for (edges..edges_rev + 1) |i| try t.expectEqual(fb.Count{ .rows = d2.counts[i].tombstones, .tombstones = d2.counts[i].rows }, d3.counts[i]);

    var scratch: G.MemStore = .{};
    defer scratch.deinit();
    const s1 = try fb.writeBase(t.allocator, scratch.store(), B.space, 1, &g1);
    const want = try B.dumpAt(t.allocator, scratch.store(), s1.digest);
    defer t.allocator.free(want);
    const got = try B.dumpAt(t.allocator, ms.store(), d3.digest);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);

    var m2 = try mf.read(t.allocator, ms.store(), B.space, d2.digest);
    defer m2.deinit();
    var m3 = try mf.read(t.allocator, ms.store(), B.space, d3.digest);
    defer m3.deinit();
    try t.expectEqual(@as(?u64, 2), m3.manifest.parent_trunk);
    try t.expectEqual(@as(usize, 5 + m2.manifest.tables.len), m3.manifest.tables.len);
    for (m3.manifest.tables[0..5]) |r| try t.expectEqual(mf.TableKind.delta, r.kind);
    for (m3.manifest.tables[5..], m2.manifest.tables) |r, old| try t.expectEqualStrings(old.key, r.key);
}
