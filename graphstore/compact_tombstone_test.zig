//! tombstone_survives_until_bottom_level: a level-2 table holds k = v2; level-0 tables hold a tombstone of k. Compacting level 0 into 1 keeps
//! the tombstone in the level-1 output (raw value 0xFF), since a deeper table covers k, and reads and scans at the replacement manifest M1
//! hide k. Compacting level 1 into 2 on M1 merges the tombstone with v2 and drops both: the level-2 output holds neither, reads still hide
//! k. A tombstone whose key lies outside every deeper table's range goes even at a non-bottom level, one at either bound of that range stays.
//! Red if a tombstone goes while a deeper table holds the key (v2 comes back), stays at the bottom, or the range rule is not by key.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const T = @import("table.zig");
const R = @import("reader.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const v2 = "\x00v2";
const keys = [_][]const u8{ "a", "b", "k", "m", "z" };
const spans = [_]K.Span{ .{ .start = "", .end = null }, .{ .start = "j", .end = "l" }, .{ .start = "k", .end = null } };

fn expectTomb(e: T.Entry, key: []const u8) !void {
    try t.expectEqualStrings(key, e.key);
    try t.expectEqualSlices(u8, &T.tombstone, e.value);
}

fn expectLive(e: T.Entry, key: []const u8, value: []const u8) !void {
    try t.expectEqualStrings(key, e.key);
    try t.expectEqualStrings(value, e.value);
}

test "tombstone_survives_until_bottom_level: level 0 into 1 keeps the tombstone, level 1 into 2 drops it with v2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const deep = try G.putTable(a, s, "deps", .base, 2, &.{ .{ .key = "a", .value = "\x00a2" }, .{ .key = "k", .value = v2 }, .{ .key = "m", .value = "\x00m2" } });
    const l0a = try K.put(a, s, 0, &.{.{ .key = "k", .value = &T.tombstone }});
    const l0b = try K.put(a, s, 0, &.{.{ .key = "b", .value = "\x00b0" }});
    const m0 = try K.manifest(s, 1, null, &.{ l0b, l0a, deep });

    var want = try K.Answers.record(s, m0, &keys, &spans);
    defer want.deinit();
    try t.expectEqual(@as(?[]const u8, null), want.gets[2]);
    try t.expectEqualStrings("\x00m2", want.gets[3].?);

    // Level 0 into 1.
    const o1 = (try C.compact(t.allocator, s, K.space, m0, .{ .level = 0, .l0_tables = 2, .table_bytes = 1 << 20 }, &.{})).?;
    var m1 = try mf.read(t.allocator, s, K.space, o1.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 2), m1.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m1.manifest.tables[0].level);
    try t.expectEqual(mf.TableKind.delta, m1.manifest.tables[0].kind);
    try t.expectEqual(@as(u32, 2), m1.manifest.tables[1].level);
    try t.expectEqual(mf.TableKind.base, m1.manifest.tables[1].kind);
    const l1 = try K.entriesOf(a, s, m1.manifest.tables[0]);
    try t.expectEqual(@as(usize, 2), l1.len);
    try expectLive(l1[0], "b", "\x00b0");
    try expectTomb(l1[1], "k");
    try want.expectAt(s, o1.manifest, &keys, &spans);
    {
        var rd = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = o1.manifest });
        defer rd.deinit();
        try t.expectEqual(@as(?[]const u8, null), try rd.get("deps", "k"));
        var sc = try rd.scan("deps", "j", "l");
        defer sc.deinit();
        try t.expectEqual(@as(?T.Entry, null), try sc.next());
    }

    // Level 1 into 2: the level-2 table is merged in, k goes at the bottom.
    const o2 = (try C.compact(t.allocator, s, K.space, o1.manifest, .{ .level = 1, .level_bytes = 1, .table_bytes = 1 << 20 }, &.{})).?;
    var m2 = try mf.read(t.allocator, s, K.space, o2.manifest);
    defer m2.deinit();
    try t.expectEqual(@as(usize, 1), m2.manifest.tables.len);
    try t.expectEqual(@as(u32, 2), m2.manifest.tables[0].level);
    try t.expectEqual(mf.TableKind.base, m2.manifest.tables[0].kind);
    const l2 = try K.entriesOf(a, s, m2.manifest.tables[0]);
    try t.expectEqual(@as(usize, 3), l2.len);
    try expectLive(l2[0], "a", "\x00a2");
    try expectLive(l2[1], "b", "\x00b0");
    try expectLive(l2[2], "m", "\x00m2");
    try want.expectAt(s, o2.manifest, &keys, &spans);
    // The earlier manifests still read as they did.
    try want.expectAt(s, o1.manifest, &keys, &spans);
    try want.expectAt(s, m0, &keys, &spans);
}

test "tombstone_survives_until_bottom_level: a tombstone outside every deeper table's range goes at a non-bottom level, one at a bound stays" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    // The level-2 table covers m..p. Tombstones: a (below it), m and p (its two bounds), q (above it).
    const deep = try G.putTable(a, s, "deps", .base, 2, &.{ .{ .key = "m", .value = "\x00m2" }, .{ .key = "n", .value = "\x00n2" }, .{ .key = "p", .value = "\x00p2" } });
    const l0a = try K.put(a, s, 0, &.{ .{ .key = "a", .value = &T.tombstone }, .{ .key = "m", .value = &T.tombstone }, .{ .key = "q", .value = &T.tombstone } });
    const l0b = try K.put(a, s, 0, &.{ .{ .key = "c", .value = "\x00c0" }, .{ .key = "p", .value = &T.tombstone } });
    const m0 = try K.manifest(s, 1, null, &.{ l0b, l0a, deep });
    const ks = [_][]const u8{ "a", "c", "m", "n", "p", "q" };
    const sp = [_]K.Span{.{ .start = "", .end = null }};
    var want = try K.Answers.record(s, m0, &ks, &sp);
    defer want.deinit();
    try t.expectEqualStrings("\x00n2", want.gets[3].?);
    try t.expectEqual(@as(?[]const u8, null), want.gets[2]);

    const o = (try C.compact(t.allocator, s, K.space, m0, .{ .level = 0, .l0_tables = 2, .table_bytes = 1 << 20 }, &.{})).?;
    var m1 = try mf.read(t.allocator, s, K.space, o.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 2), m1.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m1.manifest.tables[0].level);
    const rows = try K.entriesOf(a, s, m1.manifest.tables[0]);
    try t.expectEqual(@as(usize, 3), rows.len);
    try expectLive(rows[0], "c", "\x00c0");
    try expectTomb(rows[1], "m");
    try expectTomb(rows[2], "p");
    try want.expectAt(s, o.manifest, &ks, &sp);
}

test "tombstone_survives_until_bottom_level: with no deeper table every tombstone goes at once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const l0a = try K.put(a, s, 0, &.{.{ .key = "k", .value = &T.tombstone }});
    const l0b = try K.put(a, s, 0, &.{.{ .key = "b", .value = "\x00b0" }});
    const m0 = try K.manifest(s, 1, null, &.{ l0b, l0a });
    const o = (try C.compact(t.allocator, s, K.space, m0, .{ .level = 0, .l0_tables = 2, .table_bytes = 1 << 20 }, &.{})).?;
    var m1 = try mf.read(t.allocator, s, K.space, o.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 1), m1.manifest.tables.len);
    const rows = try K.entriesOf(a, s, m1.manifest.tables[0]);
    try t.expectEqual(@as(usize, 1), rows.len);
    try expectLive(rows[0], "b", "\x00b0");
}
