//! The digest cache: what is encoded parses back, an entry is trusted only for its own stamp and only for a file modified at least the
//! margin before its digest was taken, the entries of other roots are kept, and bytes that are not a cache are an empty one.
const std = @import("std");
const t = std.testing;
const dc = @import("digest_cache.zig");
const kit = @import("kit_test.zig");

const stamp: dc.Stamp = .{ .size = 3, .mtime = kit.long_ago, .inode = 42 };

/// A clock time well after `kit.long_ago`.
const now: i128 = 2_000_000_000 * std.time.ns_per_s;

/// `c` encoded, in `a`.
fn encoded(a: std.mem.Allocator, c: *const dc.DigestCache) ![]const u8 {
    const bytes = try c.encode(t.allocator);
    defer t.allocator.free(bytes);
    return a.dupe(u8, bytes);
}

test "digest cache: what is encoded parses back, trusted only for the same stamp and a time at least the margin before the digest was taken" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var c = try dc.DigestCache.parse(a, "", "/root/", now);
    try t.expectEqual(@as(?dc.Digest, null), c.lookup("/root/a", stamp));
    try c.remember(a, "/root/a", stamp, kit.sha("abc"));
    try c.remember(a, "/root/new", .{ .size = 1, .mtime = now, .inode = 7 }, kit.sha("n"));

    const back = try dc.DigestCache.parse(a, try encoded(a, &c), "/root/", now);
    try t.expectEqual(@as(?dc.Digest, kit.sha("abc")), back.lookup("/root/a", stamp));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 4, .mtime = stamp.mtime, .inode = stamp.inode }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 3, .mtime = stamp.mtime + 1, .inode = stamp.inode }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 3, .mtime = stamp.mtime, .inode = 43 }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/b", stamp));
    // Modified when the digest was taken, less than the margin before it: not trusted.
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/new", .{ .size = 1, .mtime = now, .inode = 7 }));
}

test "digest cache: an entry is trusted for a file modified the margin before its digest was taken, and not a nanosecond later" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const started = 1_000 * std.time.ns_per_s;
    var c = try dc.DigestCache.parse(a, "", "/r/", started);
    const edge: dc.Stamp = .{ .size = 1, .mtime = started - dc.margin, .inode = 1 };
    const late: dc.Stamp = .{ .size = 1, .mtime = started - dc.margin + 1, .inode = 2 };
    try c.remember(a, "/r/edge", edge, kit.sha("e"));
    try c.remember(a, "/r/late", late, kit.sha("l"));
    const back = try dc.DigestCache.parse(a, try encoded(a, &c), "/r/", started);
    try t.expectEqual(@as(?dc.Digest, kit.sha("e")), back.lookup("/r/edge", edge));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/r/late", late));
}

test "digest cache: an encoding keeps the entries of other roots and replaces those of its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var one = try dc.DigestCache.parse(a, "", "/one/", now);
    try one.remember(a, "/one/f", stamp, kit.sha("1"));
    try one.remember(a, "/one/gone", stamp, kit.sha("gone"));
    var two = try dc.DigestCache.parse(a, try encoded(a, &one), "/two/", now);
    try two.remember(a, "/two/f", stamp, kit.sha("2"));
    var again = try dc.DigestCache.parse(a, try encoded(a, &two), "/one/", now);
    try again.remember(a, "/one/f", stamp, kit.sha("1 again"));

    const all = try dc.DigestCache.parse(a, try encoded(a, &again), "/x/", now);
    try t.expectEqual(@as(?dc.Digest, kit.sha("1 again")), all.lookup("/one/f", stamp));
    try t.expectEqual(@as(?dc.Digest, null), all.lookup("/one/gone", stamp));
    try t.expectEqual(@as(?dc.Digest, kit.sha("2")), all.lookup("/two/f", stamp));
}

test "digest cache: no bytes, another magic, a cut length and a cut entry are an empty cache" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c = try dc.DigestCache.parse(a, "", "/r/", now);
    try c.remember(a, "/r/f", stamp, kit.sha("f"));
    const bytes = try encoded(a, &c);
    try t.expectEqual(@as(usize, 5 + 4 + "/r/f".len + 80), bytes.len);

    const cases = [_][]const u8{ "", try std.mem.concat(a, u8, &.{ "BRDC\x01", bytes[5..] }), bytes[0..7], bytes[0 .. bytes.len - 1] };
    for (cases) |b| {
        const parsed = try dc.DigestCache.parse(a, b, "/r/", now);
        try t.expectEqual(@as(u32, 0), parsed.old.count());
        try t.expectEqual(@as(?dc.Digest, null), parsed.lookup("/r/f", stamp));
    }
}

test "digest cache: a parse or an encoding whose allocation fails says OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c = try dc.DigestCache.parse(a, "", "/r/", now);
    try c.remember(a, "/r/f", stamp, kit.sha("f"));
    const bytes = try encoded(a, &c);
    var inner = std.heap.ArenaAllocator.init(t.allocator);
    defer inner.deinit();
    var failing_parse = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, dc.DigestCache.parse(failing_parse.allocator(), bytes, "/r/", now));
    var failing_encode = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, c.encode(failing_encode.allocator()));
}
