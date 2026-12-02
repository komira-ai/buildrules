//! compaction_drops_shadowed_row_when_no_trunk_needs_it: two level-0 tables hold key k with an older and a newer value and a tombstoned key
//! j; compacted with no table below the target, the output holds k = the newer value only and no j at all (neither the tombstone nor the
//! older row), and a reader at the replacement manifest gives k = the newer value and no j. An older row of a key under a newer tombstone
//! goes too. Red if the merge keeps an older value of a key a newer input holds, or keeps a tombstone (or the row under it) nothing needs.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const T = @import("table.zig");
const R = @import("reader.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const cfg = C.Config{ .level = 0, .l0_tables = 2, .table_bytes = 1 << 20 };
const v_old = "\x00old";
const v_new = "\x00new";

const Opened = struct { m1: mf.Decoded, digest: mf.Digest, rows: []T.Entry };

fn compactOne(a: std.mem.Allocator, s: os.ObjectStore, m0: mf.Digest) !Opened {
    const out = (try C.compact(t.allocator, s, K.space, m0, cfg, &.{})).?;
    var m1 = try mf.read(t.allocator, s, K.space, out.manifest);
    errdefer m1.deinit();
    try t.expectEqual(@as(usize, 1), m1.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m1.manifest.tables[0].level);
    try t.expectEqual(mf.TableKind.base, m1.manifest.tables[0].kind);
    return .{ .m1 = m1, .digest = out.manifest, .rows = try K.entriesOf(a, s, m1.manifest.tables[0]) };
}

test "compaction_drops_shadowed_row_when_no_trunk_needs_it: the older value and a tombstoned key leave the output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const older = try K.put(a, s, 0, &.{ .{ .key = "j", .value = "\x00j1" }, .{ .key = "k", .value = v_old }, .{ .key = "m", .value = "\x00m1" } });
    const newer = try K.put(a, s, 0, &.{ .{ .key = "j", .value = &T.tombstone }, .{ .key = "k", .value = v_new } });
    const m0 = try K.manifest(s, 2, try K.manifest(s, 1, null, &.{older}), &.{ newer, older });

    var o = try compactOne(a, s, m0);
    defer o.m1.deinit();
    try t.expectEqual(@as(usize, 2), o.rows.len);
    try t.expectEqualStrings("k", o.rows[0].key);
    try t.expectEqualStrings(v_new, o.rows[0].value);
    try t.expectEqualStrings("m", o.rows[1].key);
    try t.expectEqualStrings("\x00m1", o.rows[1].value);
    for (o.rows) |e| try t.expect(!std.mem.eql(u8, e.value, v_old) and !std.mem.eql(u8, e.value, &T.tombstone));

    const keys = [_][]const u8{ "j", "k", "m" };
    const spans = [_]K.Span{.{ .start = "", .end = null }};
    var at_m0 = try K.Answers.record(s, m0, &keys, &spans);
    defer at_m0.deinit();
    try at_m0.expectAt(s, o.digest, &keys, &spans);
    var rd = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = m0 });
    defer rd.deinit();
    try t.expectEqualStrings(v_new, (try rd.get("deps", "k")).?);
    try t.expectEqual(@as(?[]const u8, null), try rd.get("deps", "j"));
}

test "compaction_drops_shadowed_row_when_no_trunk_needs_it: the older row of a key under a newer tombstone is dropped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const older = try K.put(a, s, 0, &.{ .{ .key = "a", .value = "\x00a1" }, .{ .key = "k", .value = v_old } });
    const newer = try K.put(a, s, 0, &.{.{ .key = "k", .value = &T.tombstone }});
    const m0 = try K.manifest(s, 2, try K.manifest(s, 1, null, &.{older}), &.{ newer, older });

    var o = try compactOne(a, s, m0);
    defer o.m1.deinit();
    try t.expectEqual(@as(usize, 1), o.rows.len);
    try t.expectEqualStrings("a", o.rows[0].key);

    var rd = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = o.digest });
    defer rd.deinit();
    try t.expectEqual(@as(?[]const u8, null), try rd.get("deps", "k"));
    try t.expectEqualStrings("\x00a1", (try rd.get("deps", "a")).?);
}

test "compaction_drops_shadowed_row_when_no_trunk_needs_it: when every row is shadowed or tombstoned no output table is written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const older = try K.put(a, s, 0, &.{.{ .key = "k", .value = v_old }});
    const newer = try K.put(a, s, 0, &.{.{ .key = "k", .value = &T.tombstone }});
    const m0 = try K.manifest(s, 2, try K.manifest(s, 1, null, &.{older}), &.{ newer, older });
    const out = (try C.compact(t.allocator, s, K.space, m0, cfg, &.{})).?;
    var m1 = try mf.read(t.allocator, s, K.space, out.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 0), m1.manifest.tables.len);
    var rd = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = out.manifest });
    defer rd.deinit();
    try t.expectEqual(@as(?[]const u8, null), try rd.get("deps", "k"));
}
