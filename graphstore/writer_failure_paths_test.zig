//! writer_errors_propagate: a store call that fails anywhere in a write (the layer's put, the parent's and the layer's reads, the commit's
//! read of the head, its put of the manifest, its replace or create of the head, and the read after a lost race) fails the write with that
//! call's error, and the head stays where it was; the write runs to the end once no call fails. A commit repeated after it succeeded finds
//! the head at its manifest and writes nothing. Red if a store error is lost or renamed, or a failed write moves the head.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const wr = @import("writer.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

/// Space `main` with table `deps` at trunk 1 (rows a and b) and the head on it; returns the manifest's digest.
fn setup(ms: *G.MemStore, a: Allocator) !mf.Digest {
    const st = ms.store();
    const base = try G.putTable(a, st, "deps", .base, 1, &.{ .{ .key = "a", .value = "\x00a" }, .{ .key = "b", .value = "\x00b" } });
    const p = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{base}, .schema = &.{.{ .table = "deps", .version = 1 }} });
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = p });
    return p;
}

/// A delta of deps from the head `p`, committed: six store calls.
fn deltaFlow(st: os.ObjectStore, p: mf.Digest) !mf.Digest {
    var tb = wr.TableBuilder.init(t.allocator);
    defer tb.deinit();
    try tb.put("b", "\x00B");
    try tb.put("c", "\x00c");
    const layer = try tb.finish(st);
    var m = try wr.ManifestBuilder.from(t.allocator, st, "main", p);
    defer m.deinit();
    try m.pushLayer(st, "deps", layer, 0, .delta);
    return m.commit(st);
}

/// The head of `space`, read with no failure set; null when there is none.
fn headNow(ms: *G.MemStore, space: []const u8) !?hd.Head {
    ms.fail_at = 0;
    const r = hd.read(t.allocator, ms.store(), space) catch |e| return if (e == error.NotFound) null else e;
    return r.head;
}

test "writer_errors_propagate: a store call that fails anywhere in a delta's write is that call's error, and the head stays" {
    var k: usize = 1;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var ms = G.MemStore{};
        defer ms.deinit();
        const p = try setup(&ms, arena.allocator());
        ms.fail_at = ms.calls + k;
        const r = deltaFlow(ms.store(), p);
        const head = (try headNow(&ms, "main")).?;
        if (r) |d| {
            try t.expectEqual(hd.Head{ .trunk = 2, .manifest = d }, head);
            break;
        } else |e| {
            try t.expectEqual(error.InjectedStoreFailure, e);
            try t.expectEqual(hd.Head{ .trunk = 1, .manifest = p }, head);
        }
    }
    // The layer's put, the parent's get, the layer's get, the head's get, the manifest's put, the head's replace.
    try t.expectEqual(@as(usize, 7), k);
}

test "writer_errors_propagate: a store call that fails anywhere in a first manifest's commit is that call's error, and no head is made" {
    var k: usize = 1;
    while (true) : (k += 1) {
        var ms = G.MemStore{};
        defer ms.deinit();
        var m = try wr.ManifestBuilder.first(t.allocator, "fresh", 4);
        defer m.deinit();
        try m.setTable("deps", 1);
        ms.fail_at = k;
        const r = m.commit(ms.store());
        const head = try headNow(&ms, "fresh");
        if (r) |d| {
            try t.expectEqual(hd.Head{ .trunk = 4, .manifest = d }, head.?);
            break;
        } else |e| {
            try t.expectEqual(error.InjectedStoreFailure, e);
            try t.expectEqual(@as(?hd.Head, null), head);
        }
    }
    // The head's get, the manifest's put, the head's create.
    try t.expectEqual(@as(usize, 4), k);
}

var race_key: []const u8 = "";
var race_bytes: []const u8 = "";

fn moveHead(s: *G.MemStore) void {
    s.set(race_key, race_bytes) catch @panic("the race's head was not set");
}

test "writer_errors_propagate: the read after a lost race fails with its error, and the head is the winner's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const p = try setup(&ms, arena.allocator());
    var m = try wr.ManifestBuilder.from(t.allocator, st, "main", p);
    defer m.deinit();
    try m.setTable("files", 1);
    var kb: [mf.max_name_len + 16]u8 = undefined;
    race_key = try hd.headKey(&kb, "main");
    var hb: [hd.max_head_len]u8 = undefined;
    const winner = hd.Head{ .trunk = 2, .manifest = @splat(0x42) };
    race_bytes = hd.encode(&hb, winner);
    ms.before_write = moveHead;
    // The head's get, the manifest's put, the replace (which loses), then the read that fails.
    ms.fail_at = ms.calls + 4;
    try t.expectError(error.InjectedStoreFailure, m.commit(st));
    try t.expectEqual(winner, (try headNow(&ms, "main")).?);
}

test "writer_errors_propagate: a commit repeated after it succeeded writes nothing and gives the same digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ms = G.MemStore{};
    defer ms.deinit();
    const st = ms.store();
    const p = try setup(&ms, arena.allocator());
    var m = try wr.ManifestBuilder.from(t.allocator, st, "main", p);
    defer m.deinit();
    try m.setTable("files", 1);
    const d = try m.commit(st);
    const creates = ms.creates;
    const replaces = ms.replaces;
    try t.expectEqualSlices(u8, &d, &try m.commit(st));
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(replaces, ms.replaces);
    try t.expectEqual(hd.Head{ .trunk = 2, .manifest = d }, (try headNow(&ms, "main")).?);
}
