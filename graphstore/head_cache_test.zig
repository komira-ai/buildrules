//! same_answer_from_cached_head_and_at_digest: a reader opened through a `HeadCache` and one opened at the digest the cached head names give
//! the same answers, and a reader at the live head agrees once the cache has caught up. On a fake clock: within the cache life (2 seconds
//! unless set) the cache answers without reading the head even after the head moved; at the end of the life, after the clock went back, or for
//! another space it reads the head again. Red if the cache outlives its life or answers for the wrong space.
const std = @import("std");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};

const FakeClock = struct {
    ns: i128 = 1_000,

    fn now(ctx: ?*anyopaque) i128 {
        const c: *FakeClock = @ptrCast(@alignCast(ctx.?));
        return c.ns;
    }

    fn clock(c: *FakeClock) hd.Clock {
        return .{ .ctx = c, .nowFn = now };
    }
};

fn valueAt(st: anytype, at: R.At) ![]u8 {
    var r = try R.GraphReader.open(t.allocator, st, "main", at);
    defer r.deinit();
    return t.allocator.dupe(u8, (try r.get("deps", "k")).?);
}

fn expectSameAnswer(st: anytype, cache: *hd.HeadCache, digest: mf.Digest, want: []const u8) !void {
    const via_cache = try valueAt(st, .{ .cached_head = cache });
    defer t.allocator.free(via_cache);
    const via_digest = try valueAt(st, .{ .manifest = digest });
    defer t.allocator.free(via_digest);
    try t.expectEqualSlices(u8, want, via_cache);
    try t.expectEqualSlices(u8, via_digest, via_cache);
}

test "same_answer_from_cached_head_and_at_digest: the cache and the digest agree, and the cache lives its life and no longer" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    const v1 = try G.putTable(a, st, "deps", .base, 1, &.{.{ .key = "k", .value = "\x00one" }});
    const v2 = try G.putTable(a, st, "deps", .delta, 0, &.{.{ .key = "k", .value = "\x00two" }});
    const d1 = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{v1}, .schema = &schema });
    const d2 = try mf.put(t.allocator, st, "main", &.{ .trunk = 2, .parent_trunk = 1, .parent_manifest = d1, .tables = &.{ v2, v1 }, .schema = &schema });
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = d1 });

    var clock: FakeClock = .{};
    var cache: hd.HeadCache = .{ .clock = clock.clock() };
    try t.expectEqual(hd.default_cache_life_ns, cache.life_ns);
    try t.expectEqual(@as(u64, 2_000_000_000), cache.life_ns);

    const before = ms.readsOf("graph/main/head");
    try expectSameAnswer(st, &cache, d1, "\x00one");
    try t.expectEqual(before + 1, ms.readsOf("graph/main/head"));

    // The head moves to trunk 2. Within the life the cache still answers trunk 1, as the digest of trunk 1 does, without reading the head.
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 2, .manifest = d2 });
    const after_advance = ms.readsOf("graph/main/head");
    clock.ns += hd.default_cache_life_ns - 1;
    try expectSameAnswer(st, &cache, d1, "\x00one");
    try t.expectEqual(after_advance, ms.readsOf("graph/main/head"));

    // At the end of the life it reads the head: trunk 2, as its digest and the live head answer.
    clock.ns += 1;
    try expectSameAnswer(st, &cache, d2, "\x00two");
    try t.expectEqual(after_advance + 1, ms.readsOf("graph/main/head"));
    const live = try valueAt(st, .head);
    defer t.allocator.free(live);
    try t.expectEqualSlices(u8, "\x00two", live);

    // A clock that went back reads the head again.
    clock.ns -= 10;
    _ = try cache.get(t.allocator, st, "main");
    try t.expectEqual(after_advance + 3, ms.readsOf("graph/main/head"));
}

test "same_answer_from_cached_head_and_at_digest: a cache answers only for the space it read" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    const st = ms.store();
    _ = try hd.advance(t.allocator, st, "main", .{ .trunk = 4, .manifest = @splat(0x44) });
    _ = try hd.advance(t.allocator, st, "other", .{ .trunk = 9, .manifest = @splat(0x99) });
    ms.gets = 0;
    var clock: FakeClock = .{};
    var cache: hd.HeadCache = .{ .clock = clock.clock() };
    try t.expectEqual(@as(u64, 4), (try cache.get(t.allocator, st, "main")).trunk);
    try t.expectEqual(@as(u64, 9), (try cache.get(t.allocator, st, "other")).trunk);
    try t.expectEqual(@as(u64, 4), (try cache.get(t.allocator, st, "main")).trunk);
    try t.expectEqual(@as(u64, 4), (try cache.get(t.allocator, st, "main")).trunk);
    try t.expectEqual(@as(usize, 3), ms.gets);
    // A life of zero never answers from the cache; a missing head is the store's NotFound.
    var none: hd.HeadCache = .{ .life_ns = 0, .clock = clock.clock() };
    _ = try none.get(t.allocator, st, "main");
    _ = try none.get(t.allocator, st, "main");
    try t.expectEqual(@as(usize, 5), ms.gets);
    try t.expectError(error.NotFound, none.get(t.allocator, st, "absent"));
    try t.expectError(error.NotFound, R.GraphReader.open(t.allocator, st, "absent", .{ .cached_head = &none }));
}

test "same_answer_from_cached_head_and_at_digest: the default clock is the system's" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    _ = try hd.advance(t.allocator, ms.store(), "main", .{ .trunk = 4, .manifest = @splat(0x44) });
    var cache: hd.HeadCache = .{};
    // Whether the second answer comes from the cache depends on the time between the calls, so only the answer is checked.
    try t.expectEqual(@as(u64, 4), (try cache.get(t.allocator, ms.store(), "main")).trunk);
    try t.expectEqual(@as(u64, 4), (try cache.get(t.allocator, ms.store(), "main")).trunk);
}
