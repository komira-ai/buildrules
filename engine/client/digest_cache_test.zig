//! The digest cache: what is saved loads back, an entry is trusted only for its own stamp and only for a file modified at least the margin
//! before its digest was taken, the entries of other roots are kept, a file that is not a cache is an empty one, and a save that fails
//! leaves no temporary file.
const std = @import("std");
const t = std.testing;
const dc = @import("digest_cache.zig");
const kit = @import("kit_test.zig");

const stamp: dc.Stamp = .{ .size = 3, .mtime = kit.long_ago, .inode = 42 };

/// The names in `dir`, sorted.
fn listing(a: std.mem.Allocator, dir: std.fs.Dir) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| try out.append(a, try a.dupe(u8, e.name));
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return out.items;
}

test "digest cache: what is saved loads back, trusted only for the same stamp and a time at least the margin before the digest was taken" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var c = try dc.DigestCache.load(a, tmp.dir, "/root/");
    try t.expectEqual(@as(?dc.Digest, null), c.lookup("/root/a", stamp));
    try c.remember(a, "/root/a", stamp, kit.sha("abc"));
    try c.remember(a, "/root/new", .{ .size = 1, .mtime = std.math.maxInt(i64), .inode = 7 }, kit.sha("n"));
    try c.save(t.allocator, tmp.dir);
    try t.expectEqualDeep(@as([]const []const u8, &.{dc.file_name}), try listing(a, tmp.dir));

    const back = try dc.DigestCache.load(a, tmp.dir, "/root/");
    try t.expectEqual(@as(?dc.Digest, kit.sha("abc")), back.lookup("/root/a", stamp));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 4, .mtime = stamp.mtime, .inode = stamp.inode }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 3, .mtime = stamp.mtime + 1, .inode = stamp.inode }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/a", .{ .size = 3, .mtime = stamp.mtime, .inode = 43 }));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/b", stamp));
    // Modified after the digest was taken, or less than the margin before it: not trusted.
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/root/new", .{ .size = 1, .mtime = std.math.maxInt(i64), .inode = 7 }));
}

test "digest cache: an entry is trusted for a file modified the margin before its digest was taken, and not a nanosecond later" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var c = try dc.DigestCache.load(a, tmp.dir, "/r/");
    // The digests taken at a time the test sets, so the boundary does not depend on the clock.
    c.started = 1_000 * std.time.ns_per_s;
    const edge: dc.Stamp = .{ .size = 1, .mtime = c.started - dc.margin, .inode = 1 };
    const late: dc.Stamp = .{ .size = 1, .mtime = c.started - dc.margin + 1, .inode = 2 };
    try c.remember(a, "/r/edge", edge, kit.sha("e"));
    try c.remember(a, "/r/late", late, kit.sha("l"));
    try c.save(t.allocator, tmp.dir);
    const back = try dc.DigestCache.load(a, tmp.dir, "/r/");
    try t.expectEqual(@as(?dc.Digest, kit.sha("e")), back.lookup("/r/edge", edge));
    try t.expectEqual(@as(?dc.Digest, null), back.lookup("/r/late", late));
}

test "digest cache: a save keeps the entries of other roots and replaces those of its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    var one = try dc.DigestCache.load(a, tmp.dir, "/one/");
    try one.remember(a, "/one/f", stamp, kit.sha("1"));
    try one.remember(a, "/one/gone", stamp, kit.sha("gone"));
    try one.save(t.allocator, tmp.dir);
    var two = try dc.DigestCache.load(a, tmp.dir, "/two/");
    try two.remember(a, "/two/f", stamp, kit.sha("2"));
    try two.save(t.allocator, tmp.dir);
    var again = try dc.DigestCache.load(a, tmp.dir, "/one/");
    try again.remember(a, "/one/f", stamp, kit.sha("1 again"));
    try again.save(t.allocator, tmp.dir);

    const all = try dc.DigestCache.load(a, tmp.dir, "/x/");
    try t.expectEqual(@as(?dc.Digest, kit.sha("1 again")), all.lookup("/one/f", stamp));
    try t.expectEqual(@as(?dc.Digest, null), all.lookup("/one/gone", stamp));
    try t.expectEqual(@as(?dc.Digest, kit.sha("2")), all.lookup("/two/f", stamp));
}

test "digest cache: a missing file, a directory, another file and a cut entry are an empty cache" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var good = t.tmpDir(.{});
    defer good.cleanup();
    var c = try dc.DigestCache.load(a, good.dir, "/r/");
    try c.remember(a, "/r/f", stamp, kit.sha("f"));
    try c.save(t.allocator, good.dir);
    const bytes = try good.dir.readFileAlloc(a, dc.file_name, 1 << 20);
    try t.expectEqual(@as(usize, 5 + 4 + "/r/f".len + 80), bytes.len);

    const Case = struct { what: []const u8, bytes: ?[]const u8 };
    const cases = [_]Case{
        .{ .what = "no file", .bytes = null },
        .{ .what = "a directory", .bytes = null },
        .{ .what = "another magic", .bytes = try std.mem.concat(a, u8, &.{ "BRDC\x01", bytes[5..] }) },
        .{ .what = "a cut length", .bytes = bytes[0..7] },
        .{ .what = "a cut entry", .bytes = bytes[0 .. bytes.len - 1] },
    };
    for (cases) |cs| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        if (cs.bytes) |b| try tmp.dir.writeFile(.{ .sub_path = dc.file_name, .data = b });
        if (std.mem.eql(u8, cs.what, "a directory")) try tmp.dir.makeDir(dc.file_name);
        const loaded = try dc.DigestCache.load(a, tmp.dir, "/r/");
        if (loaded.old.count() != 0) std.debug.print("{s}: {d} entries\n", .{ cs.what, loaded.old.count() });
        try t.expectEqual(@as(u32, 0), loaded.old.count());
        try t.expectEqual(@as(?dc.Digest, null), loaded.lookup("/r/f", stamp));
    }
}

test "digest cache: a load whose allocation fails says OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var c = try dc.DigestCache.load(arena.allocator(), tmp.dir, "/r/");
    try c.remember(arena.allocator(), "/r/f", stamp, kit.sha("f"));
    try c.save(t.allocator, tmp.dir);
    for (0..2) |index| {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = index });
        try t.expectError(error.OutOfMemory, dc.DigestCache.load(failing.allocator(), tmp.dir, "/r/"));
    }
}

test "digest cache: a save that cannot write or cannot rename returns why and leaves no temporary file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var c = try dc.DigestCache.load(a, tmp.dir, "/r/");
    try c.remember(a, "/r/f", stamp, kit.sha("f"));

    // The cache's name is a directory that is not empty: the rename fails, and the temporary file is removed.
    try tmp.dir.makePath(dc.file_name ++ "/in");
    try t.expectError(error.IsDir, c.save(t.allocator, tmp.dir));
    try t.expectEqualDeep(@as([]const []const u8, &.{dc.file_name}), try listing(a, tmp.dir));

    // The directory is gone: nothing can be written in it.
    try tmp.dir.makeDir("gone");
    var gone = try tmp.dir.openDir("gone", .{});
    defer gone.close();
    try tmp.dir.deleteDir("gone");
    try t.expectError(error.FileNotFound, c.save(t.allocator, gone));

    // Out of memory while the bytes are put together.
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, c.save(failing.allocator(), tmp.dir));
}
