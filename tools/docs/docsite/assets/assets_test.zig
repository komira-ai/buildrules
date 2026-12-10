//! assets.zig: the files are the hand-written style sheets in the order of their names, and their hash follows every byte of them.

const std = @import("std");
const assets = @import("assets.zig");
const t = std.testing;

test "the files are theme.css and site.css as written, in the order of their names" {
    try t.expectEqual(@as(usize, 2), assets.files.len);
    try t.expectEqualStrings("site.css", assets.files[0].name);
    try t.expectEqualStrings(@embedFile("site.css"), assets.files[0].bytes);
    try t.expectEqualStrings("theme.css", assets.files[1].name);
    try t.expectEqualStrings(@embedFile("theme.css"), assets.files[1].bytes);
    for (assets.files[0 .. assets.files.len - 1], assets.files[1..]) |a, b| try t.expect(std.mem.lessThan(u8, a.name, b.name));
}

test "asset_hash_follows_asset_bytes" {
    // One changed byte of any file changes the hash; the same bytes give the same hash, wherever they are in memory.
    const now = assets.hashOf(&assets.files);
    for (now) |c| try t.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
    var copies: [assets.files.len][]u8 = undefined;
    for (assets.files, &copies) |f, *c| c.* = try t.allocator.dupe(u8, f.bytes);
    defer for (copies) |c| t.allocator.free(c);
    var same: [assets.files.len]assets.File = undefined;
    for (assets.files, copies, &same) |f, c, *s| s.* = .{ .name = f.name, .bytes = c };
    try t.expectEqualStrings(&now, &assets.hashOf(&same));
    for (copies) |c| {
        for ([_]usize{ 0, c.len / 2, c.len - 1 }) |at| {
            c[at] ^= 1;
            try t.expect(!std.mem.eql(u8, &now, &assets.hashOf(&same)));
            c[at] ^= 1;
            try t.expectEqualStrings(&now, &assets.hashOf(&same));
        }
    }
}

test "a byte moved from one file to the next, a file renamed, or a file left out is a new hash" {
    const ab = [_]assets.File{ .{ .name = "a", .bytes = "xy" }, .{ .name = "b", .bytes = "z" } };
    const moved = [_]assets.File{ .{ .name = "a", .bytes = "x" }, .{ .name = "b", .bytes = "yz" } };
    const renamed = [_]assets.File{ .{ .name = "a", .bytes = "xy" }, .{ .name = "c", .bytes = "z" } };
    const hash = assets.hashOf(&ab);
    try t.expect(!std.mem.eql(u8, &hash, &assets.hashOf(&moved)));
    try t.expect(!std.mem.eql(u8, &hash, &assets.hashOf(&renamed)));
    try t.expect(!std.mem.eql(u8, &hash, &assets.hashOf(ab[0..1])));
    // The hash of no file is sha256 of nothing: e3b0c442 98fc1c14 ...
    try t.expectEqualStrings("e3b0c44298fc1c14", &assets.hashOf(&.{}));
}
