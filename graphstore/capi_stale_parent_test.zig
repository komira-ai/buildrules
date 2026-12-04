//! stale_parent_commit_refused_head_unchanged: a commit moves the head only from the manifest its builder started from. Two builders from
//! the head: the first commit moves the head; the second is `GS_E_STALE_PARENT` (`gs_last_error` "StaleParent"), writes nothing (the store
//! holds the same files with the same bytes), and leaves its builder open, refusing again. A builder from an older manifest than the head is
//! refused the same way; so is a first manifest of a space that has a head, a second first manifest after one committed, and a builder from
//! a manifest of a space that has no head. When the head
//! moves between the commit's read of it and its write (a race, played by the in-memory store, for a head that existed and for one that did
//! not), the head stays the winner's and the commit is `StaleParent`; when the winner wrote this very manifest, the commit succeeds. Red if
//! the last writer wins (a head written over a head the writer did not start from), or a refused commit writes a manifest or a head.
const std = @import("std");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const wr = @import("writer.zig");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

test "stale_parent_commit_refused_head_unchanged: of two builders from one head, the second commit is refused and writes nothing" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;

    const delta_a = try C.writeLayer(&api, store, &.{.{ .key = "key00001", .value = "\x00a" }});
    const delta_b = try C.writeLayer(&api, store, &.{.{ .key = "key00001", .value = "\x00b" }});
    const a = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    const b = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    try C.expectCode(.ok, C.push(&api, a, "multi", delta_a, 0, capi.layer_delta));
    try C.expectCode(.ok, C.push(&api, b, "multi", delta_b, 0, capi.layer_delta));

    var da: mf.Digest = undefined;
    try C.expectCode(.ok, C.commit(&api, a, &da));
    try t.expectEqual(hd.Head{ .trunk = 3, .manifest = da }, try C.headOf(s.tmp.dir, C.space));

    var before = try C.Snapshot.take(s.tmp.dir);
    defer before.deinit();
    var db: mf.Digest = @splat(0x55);
    try C.expectCode(.stale_parent, C.commit(&api, b, &db));
    try t.expectEqualStrings("StaleParent", std.mem.span(capi.lastError()));
    // The out digest is written only on GS_OK; the builder is still open, and refused again.
    try t.expectEqualSlices(u8, &@as(mf.Digest, @splat(0x55)), &db);
    try C.expectCode(.stale_parent, C.commit(&api, b, &db));
    var after = try C.Snapshot.take(s.tmp.dir);
    defer after.deinit();
    try before.expectSame(&after);
    try t.expectEqual(hd.Head{ .trunk = 3, .manifest = da }, try C.headOf(s.tmp.dir, C.space));
    try C.close(&api, b);
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

test "stale_parent_commit_refused_head_unchanged: an older parent, and a first manifest over a head, are refused" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var before = try C.Snapshot.take(s.tmp.dir);
    defer before.deinit();
    var d: mf.Digest = undefined;

    // Trunk 1 is not the head (trunk 2 is): its next trunk would be 2 again.
    const old = try C.manifestFrom(&api, store, C.space, s.graph.trunk1);
    try C.expectCode(.stale_parent, C.commit(&api, old, &d));
    try C.close(&api, old);
    const first = try C.manifestFirst(&api, store, C.space, 9);
    try C.expectCode(.stale_parent, C.commit(&api, first, &d));
    try C.close(&api, first);
    var after = try C.Snapshot.take(s.tmp.dir);
    defer after.deinit();
    try before.expectSame(&after);

    // A space with no head takes one first manifest; a second is refused, and the head stays the first's.
    const one = try C.manifestFirst(&api, store, "other", 9);
    try C.expectCode(.ok, C.commit(&api, one, &d));
    const two = try C.manifestFirst(&api, store, "other", 9);
    try C.setTable(&api, two, "t", 1);
    var d2: mf.Digest = undefined;
    try C.expectCode(.stale_parent, C.commit(&api, two, &d2));
    try C.close(&api, two);
    try t.expectEqual(hd.Head{ .trunk = 9, .manifest = d }, try C.headOf(s.tmp.dir, "other"));

    // A builder from a manifest of a space that has no head: the head is not its parent, so it is refused and nothing is written.
    var ds = os.DirStore.init(t.allocator, s.tmp.dir);
    const orphan = try mf.put(t.allocator, ds.store(), "headless", &.{ .trunk = 4, .tables = &.{}, .schema = &.{} });
    var before_orphan = try C.Snapshot.take(s.tmp.dir);
    defer before_orphan.deinit();
    const from_orphan = try C.manifestFrom(&api, store, "headless", orphan);
    try C.expectCode(.stale_parent, C.commit(&api, from_orphan, &d2));
    try C.close(&api, from_orphan);
    var after_orphan = try C.Snapshot.take(s.tmp.dir);
    defer after_orphan.deinit();
    try before_orphan.expectSame(&after_orphan);
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

/// The head another writer puts in place just before the commit's first write (the race), and where.
var race_key: []const u8 = "";
var race_bytes: []const u8 = "";

fn moveHead(s: *G.MemStore) void {
    s.set(race_key, race_bytes) catch @panic("the race's head was not set");
}

test "stale_parent_commit_refused_head_unchanged: a head moved during the commit stays the winner's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const base = try G.putTable(arena.allocator(), st, "deps", .base, 1, &.{.{ .key = "a", .value = "\x00a" }});
    const p = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{base}, .schema = &.{.{ .table = "deps", .version = 1 }} });
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = p });
    var kb: [mf.max_name_len + 16]u8 = undefined;
    race_key = try hd.headKey(&kb, "main");

    // The winner moved the head to another trunk 2: this commit is stale, and the head is the winner's.
    var winner: [hd.max_head_len]u8 = undefined;
    const other = hd.Head{ .trunk = 2, .manifest = @splat(0x77) };
    race_bytes = hd.encode(&winner, other);
    var m = try wr.ManifestBuilder.from(t.allocator, st, "main", p);
    defer m.deinit();
    try m.setTable("files", 1);
    ms.before_write = moveHead;
    try t.expectError(error.StaleParent, m.commit(st));
    try t.expectEqual(other, (try hd.read(t.allocator, st, "main")).head);

    // The head back at the parent; then the winner writes this very manifest: the commit succeeds, with its digest.
    var hb: [hd.max_head_len]u8 = undefined;
    try ms.set(race_key, hd.encode(&hb, .{ .trunk = 1, .manifest = p }));
    const mine = m.manifest();
    const bytes = try mf.encode(t.allocator, &mine);
    defer t.allocator.free(bytes);
    const same = hd.Head{ .trunk = 2, .manifest = os.tagOf(bytes) };
    race_bytes = hd.encode(&winner, same);
    ms.before_write = moveHead;
    try t.expectEqualSlices(u8, &same.manifest, &try m.commit(st));
    try t.expectEqual(same, (try hd.read(t.allocator, st, "main")).head);

    // A first manifest whose space gets a head while it commits: stale, and the head is the one that got there first.
    var kb2: [mf.max_name_len + 16]u8 = undefined;
    race_key = try hd.headKey(&kb2, "fresh");
    race_bytes = hd.encode(&winner, other);
    var f = try wr.ManifestBuilder.first(t.allocator, "fresh", 2);
    defer f.deinit();
    ms.before_write = moveHead;
    try t.expectError(error.StaleParent, f.commit(st));
    try t.expectEqual(other, (try hd.read(t.allocator, st, "fresh")).head);
}
