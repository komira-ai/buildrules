//! fixture_roundtrip: each golden fixture under testdata/ reads to its entry list, and the writer, given that list, writes it again byte for byte
//! (docs/table-format.md, "Golden fixtures"). Red if the writer's bytes move (block layout, restarts, trailer, index, footer) or the reader
//! misreads a table the format describes.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const Fixture = struct { bytes: []const u8, n: usize, opts: T.Options };

const fixtures = [_]Fixture{
    .{ .bytes = @embedFile("testdata/tbl_1.tbl"), .n = 1, .opts = .{} },
    .{ .bytes = @embedFile("testdata/tbl_16.tbl"), .n = 16, .opts = .{} },
    .{ .bytes = @embedFile("testdata/tbl_17.tbl"), .n = 17, .opts = .{} },
    .{ .bytes = @embedFile("testdata/tbl_multi_block.tbl"), .n = 300, .opts = .{ .block_size = 1024 } },
};

test "fixture_roundtrip: each fixture reads to its entries and is rewritten byte for byte" {
    for (fixtures) |f| {
        try K.expectTable(f.bytes, f.n);
        const bytes = try K.build(f.n, f.opts);
        defer t.allocator.free(bytes);
        try t.expectEqualSlices(u8, f.bytes, bytes);
    }
}

test "fixture_roundtrip: tbl_multi_block.tbl has four data blocks, tbl_17.tbl two restarts" {
    const src = T.MemorySource{ .bytes = fixtures[3].bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try t.expectEqual(@as(usize, 4), tbl.index_count);
    // tbl_17: one data block at 0; its restart count is the 4 bytes before its trailer.
    const b17 = fixtures[2].bytes;
    var p: usize = 0;
    const ih = T.decodeHandle(b17[b17.len - T.footer_len ..], &p).?;
    const data_size: usize = @intCast(ih.offset - T.trailer_len);
    try t.expectEqual(@as(u32, 2), std.mem.readInt(u32, b17[data_size - 4 ..][0..4], .little));
}
