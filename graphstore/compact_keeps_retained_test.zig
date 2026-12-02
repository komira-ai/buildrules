//! compaction_keeps_row_visible_to_retained_trunk: a retained trunk R sees k = v1 from table T; later trunks put a tombstone of k, or a newer
//! value, on top, and the newest manifest M0 is compacted with R named as retained. The output no longer holds v1 (the tombstone goes, no
//! deeper table covers k; the newer value shadows it), yet a reader at R still reads k = v1 and every other answer R gave, a reader at M0
//! still gives M0's answers, and a reader at the replacement manifest M1 gives M0's answers (k absent, or k = v2). A retained digest that
//! names no manifest (`NotFound`) or bytes that do not hash to it (`ManifestDigest`) makes the compaction fail before it writes anything.
//! Red if a compaction deletes or rewrites an input table a retained trunk lists, or writes before it has resolved every retained digest.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const T = @import("table.zig");
const R = @import("reader.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const cfg = C.Config{ .level = 0, .l0_tables = 3, .table_bytes = 1 << 20 };
const v1 = "\x00v1";
const v2 = "\x00v2";
const keys = [_][]const u8{ "j", "k", "l", "z" };
const spans = [_]K.Span{ .{ .start = "", .end = null }, .{ .start = "k", .end = "l" } };

/// Table T of the retained trunk: j, k = v1, l.
fn tableT(a: std.mem.Allocator, store: os.ObjectStore) !mf.TableRef {
    return K.put(a, store, 0, &.{ .{ .key = "j", .value = "\x00j1" }, .{ .key = "k", .value = v1 }, .{ .key = "l", .value = "\x00l1" } });
}

fn tableA(a: std.mem.Allocator, store: os.ObjectStore) !mf.TableRef {
    return K.put(a, store, 0, &.{.{ .key = "k", .value = &T.tombstone }});
}

fn expectKeys(out: []const T.Entry, want: []const []const u8) !void {
    try t.expectEqual(want.len, out.len);
    for (want, out) |w, e| try t.expectEqualStrings(w, e.key);
}

test "compaction_keeps_row_visible_to_retained_trunk: a tombstone of k leaves the output, yet R still reads k = v1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const tt = try tableT(a, s);
    const ta = try tableA(a, s);
    const tb = try K.put(a, s, 0, &.{.{ .key = "l", .value = "\x00l2" }});
    const r = try K.manifest(s, 1, null, &.{tt});
    const mid = try K.manifest(s, 2, r, &.{ ta, tt });
    const m0 = try K.manifest(s, 3, mid, &.{ tb, ta, tt });

    var at_r = try K.Answers.record(s, r, &keys, &spans);
    defer at_r.deinit();
    var at_m0 = try K.Answers.record(s, m0, &keys, &spans);
    defer at_m0.deinit();
    try t.expectEqualStrings(v1, at_r.gets[1].?);
    try t.expectEqual(@as(?[]const u8, null), at_m0.gets[1]);

    const out = (try C.compact(t.allocator, s, K.space, m0, cfg, &.{ r, mid })).?;
    try t.expect(!out.reused);

    // M1 holds one base table at level 1 whose rows are j and l = l2: no k, neither the tombstone nor v1.
    var m1 = try mf.read(t.allocator, s, K.space, out.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 1), m1.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m1.manifest.tables[0].level);
    try t.expectEqual(mf.TableKind.base, m1.manifest.tables[0].kind);
    const rows = try K.entriesOf(a, s, m1.manifest.tables[0]);
    try expectKeys(rows, &.{ "j", "l" });
    try t.expectEqualStrings("\x00l2", rows[1].value);

    // R still reads v1; M0 and M1 give the answers recorded at M0 (k absent); the trunk between is unchanged too.
    try at_r.expectAt(s, r, &keys, &spans);
    try at_m0.expectAt(s, m0, &keys, &spans);
    try at_m0.expectAt(s, out.manifest, &keys, &spans);
    var rd = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = r });
    defer rd.deinit();
    try t.expectEqualStrings(v1, (try rd.get("deps", "k")).?);
    var rd1 = try R.GraphReader.open(t.allocator, s, K.space, .{ .manifest = out.manifest });
    defer rd1.deinit();
    try t.expectEqual(@as(?[]const u8, null), try rd1.get("deps", "k"));
}

test "compaction_keeps_row_visible_to_retained_trunk: a newer value of k replaces v1 in the output, R still reads v1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();

    const tt = try tableT(a, s);
    const ta = try tableA(a, s);
    const tc = try K.put(a, s, 0, &.{.{ .key = "k", .value = v2 }});
    const r = try K.manifest(s, 1, null, &.{tt});
    const mid = try K.manifest(s, 2, r, &.{ ta, tt });
    const m0 = try K.manifest(s, 3, mid, &.{ tc, ta, tt });

    var at_r = try K.Answers.record(s, r, &keys, &spans);
    defer at_r.deinit();
    var at_m0 = try K.Answers.record(s, m0, &keys, &spans);
    defer at_m0.deinit();
    try t.expectEqualStrings(v2, at_m0.gets[1].?);

    const out = (try C.compact(t.allocator, s, K.space, m0, cfg, &.{r})).?;
    var m1 = try mf.read(t.allocator, s, K.space, out.manifest);
    defer m1.deinit();
    try t.expectEqual(@as(usize, 1), m1.manifest.tables.len);
    const rows = try K.entriesOf(a, s, m1.manifest.tables[0]);
    try expectKeys(rows, &.{ "j", "k", "l" });
    try t.expectEqualStrings(v2, rows[1].value);
    try t.expectEqualStrings("\x00l1", rows[2].value);

    try at_r.expectAt(s, r, &keys, &spans);
    try at_m0.expectAt(s, out.manifest, &keys, &spans);
    try at_m0.expectAt(s, m0, &keys, &spans);
}

/// The four-table space shared by the refusal tests: returns M0, which meets the level-0 trigger.
fn space3(a: std.mem.Allocator, s: os.ObjectStore) !struct { r: mf.Digest, m0: mf.Digest } {
    const tt = try tableT(a, s);
    const ta = try tableA(a, s);
    const tb = try K.put(a, s, 0, &.{.{ .key = "l", .value = "\x00l2" }});
    const r = try K.manifest(s, 1, null, &.{tt});
    return .{ .r = r, .m0 = try K.manifest(s, 2, r, &.{ tb, ta, tt }) };
}

test "compaction_keeps_row_visible_to_retained_trunk: a retained digest with no manifest fails before any write" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();
    const sp = try space3(arena.allocator(), s);

    const missing: mf.Digest = @splat(0xab);
    const creates = ms.creates;
    const objects = ms.objects.count();
    try t.expectError(error.NotFound, C.compact(t.allocator, s, K.space, sp.m0, cfg, &.{ sp.r, missing }));
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects, ms.objects.count());
    try t.expectEqual(@as(usize, 0), ms.replaces);

    // Without the bad digest the same compaction runs, so the refusal was the retained digest's.
    const out = (try C.compact(t.allocator, s, K.space, sp.m0, cfg, &.{sp.r})).?;
    try t.expect(ms.creates > creates);
    try t.expect(!out.reused);
}

test "compaction_keeps_row_visible_to_retained_trunk: a retained digest whose bytes do not hash to it fails before any write" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const s = ms.store();
    const sp = try space3(arena.allocator(), s);

    const forged: mf.Digest = @splat(0xcd);
    var kb: [mf.max_name_len + 80]u8 = undefined;
    try ms.set(try mf.manifestKey(&kb, K.space, forged), "{\"not\":\"a manifest of that digest\"}");
    const creates = ms.creates;
    const objects = ms.objects.count();
    try t.expectError(error.ManifestDigest, C.compact(t.allocator, s, K.space, sp.m0, cfg, &.{ forged, sp.r }));
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects, ms.objects.count());
    try t.expectEqual(@as(usize, 0), ms.replaces);
}
