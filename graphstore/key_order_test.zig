//! key_order_refused: the writer takes keys only in strictly ascending bytewise order. An equal key and a smaller key are refused with
//! `error.KeyOrder`, and the refused entry is not written: the writer goes on and the table holds only the accepted entries. Also the edges of
//! the order: the empty key (the smallest), keys that extend the key before them, the empty table, and a block size of 1 (every entry its own block).
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

fn readKeys(bytes: []const u8, out: *std.ArrayList(u8)) !void {
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    while (try it.next()) |e| {
        try out.appendSlice(t.allocator, e.key);
        try out.append(t.allocator, '|');
    }
}

test "key_order_refused: an equal key and a descending key are refused; the table holds the accepted keys" {
    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    var w = T.TableWriter.init(t.allocator, &aw.writer, .{});
    defer w.deinit();
    try w.add("b", "\x001");
    try t.expectError(error.KeyOrder, w.add("b", "\x002"));
    try t.expectError(error.KeyOrder, w.add("a", "\x003"));
    try t.expectError(error.KeyOrder, w.add("", "\x004"));
    try w.add("c", "\x005");
    try t.expectError(error.KeyOrder, w.add("bz", "\x006"));
    try w.finish();
    var keys: std.ArrayList(u8) = .empty;
    defer keys.deinit(t.allocator);
    try readKeys(aw.written(), &keys);
    try t.expectEqualStrings("b|c|", keys.items);
}

test "key_order_refused: the empty key comes first, once; a key that extends the one before it is greater" {
    const entries = [_]T.Entry{
        .{ .key = "", .value = "\x00e" },
        .{ .key = "a", .value = "\x00a" },
        .{ .key = "ab", .value = "\x00ab" },
        .{ .key = "abc", .value = "\x00abc" },
        .{ .key = "b", .value = "\x00b" },
    };
    const bytes = try K.buildFrom(&entries, .{});
    defer t.allocator.free(bytes);
    var keys: std.ArrayList(u8) = .empty;
    defer keys.deinit(t.allocator);
    try readKeys(bytes, &keys);
    try t.expectEqualStrings("|a|ab|abc|b|", keys.items);

    var aw: std.Io.Writer.Allocating = .init(t.allocator);
    defer aw.deinit();
    var w = T.TableWriter.init(t.allocator, &aw.writer, .{});
    defer w.deinit();
    try w.add("", "\x00");
    try t.expectError(error.KeyOrder, w.add("", "\x00"));
}

test "key_order_refused: an empty table opens, scans to nothing and finds nothing" {
    const bytes = try K.build(0, .{});
    defer t.allocator.free(bytes);
    try t.expectEqual(@as(usize, T.trailer_len + 8 + T.footer_len), bytes.len);
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try t.expectEqual(@as(usize, 0), tbl.index_count);
    try t.expectEqual(@as(?[]const u8, null), try tbl.get(""));
    var it = tbl.iterator();
    defer it.deinit();
    try t.expectEqual(@as(?T.Entry, null), try it.next());
    try it.seek("");
    try t.expectEqual(@as(?T.Entry, null), try it.next());
}

test "key_order_refused: a block size of 1 (and 0, clamped to 1) gives one entry per block" {
    for ([_]usize{ 0, 1 }) |size| {
        const bytes = try K.build(40, .{ .block_size = size });
        defer t.allocator.free(bytes);
        const src = T.MemorySource{ .bytes = bytes };
        var tbl = try T.Table.open(t.allocator, src.reader());
        defer tbl.deinit();
        try t.expectEqual(@as(usize, 40), tbl.index_count);
        try K.expectTable(bytes, 40);
    }
}
