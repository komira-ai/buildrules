//! T22_block_crc: corruption never reads as data. Every byte of a four-block table is flipped in turn: a byte of a data block or of the index
//! block (contents or trailer) makes the open or the first read of that block fail with `error.BlockCrc`; a byte of the magic makes the open fail
//! with `error.BadMagic`; a byte of the index handle makes the open or a read fail; a byte of the footer's zero padding is ignored (docs/table-format.md,
//! "What a reader ignores"). A block whose CRC matches but whose compression byte is not 0 is refused as `error.UnknownCompression`.
const std = @import("std");
const T = @import("table.zig");
const K = @import("testkit.zig");
const t = std.testing;

const multi = @embedFile("testdata/tbl_multi_block.tbl");
const multi_entries = 300;

/// The footer's index handle and how many bytes it takes.
fn indexHandle(bytes: []const u8) struct { h: T.Handle, len: usize } {
    var p: usize = 0;
    const footer = bytes[bytes.len - T.footer_len ..];
    const h = T.decodeHandle(footer, &p).?;
    return .{ .h = h, .len = p };
}

test "T22_block_crc: a flipped byte in any block fails with BlockCrc, in the magic with BadMagic; footer padding is ignored" {
    const ih = indexHandle(multi);
    const blocks_end: usize = @intCast(ih.h.offset + ih.h.size + T.trailer_len);
    const footer_at = multi.len - T.footer_len;
    try t.expectEqual(footer_at, blocks_end);
    try t.expectEqual(@as(usize, multi_entries), try K.readAll(multi));

    const copy = try t.allocator.dupe(u8, multi);
    defer t.allocator.free(copy);
    var i: usize = 0;
    while (i < multi.len) : (i += 1) {
        copy[i] ^= 0xFF;
        defer copy[i] ^= 0xFF;
        const got = K.readAll(copy);
        if (i < blocks_end) {
            try t.expectError(error.BlockCrc, got);
        } else if (i >= multi.len - T.magic.len) {
            try t.expectError(error.BadMagic, got);
        } else if (i < footer_at + ih.len) {
            if (got) |_| return error.TestExpectedError else |_| {}
        } else {
            try t.expectEqual(@as(usize, multi_entries), try got);
        }
    }
}

test "T22_block_crc: a flipped byte in a data block fails the get that reads it, after an open that succeeded" {
    const copy = try t.allocator.dupe(u8, multi);
    defer t.allocator.free(copy);
    copy[10] ^= 0x01; // inside the first data block
    const src = T.MemorySource{ .bytes = copy };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    try t.expectError(error.BlockCrc, tbl.get("key00000"));
    // A block the flip did not touch still reads.
    var vb: [7]u8 = undefined;
    try t.expectEqualSlices(u8, K.value(&vb, multi_entries - 1), (try tbl.get("key00299")).?);
}

test "T22_block_crc: a block whose CRC matches but whose compression byte is not 0 is refused by name" {
    var cb: std.ArrayList(u8) = .empty;
    defer cb.deinit(t.allocator);
    var eb: std.ArrayList(u8) = .empty;
    defer eb.deinit(t.allocator);
    try K.entry(&eb, 0, "a", "\x00x");
    // In a data block: the open succeeds, the read of the block fails.
    {
        var r = K.Raw{};
        defer r.deinit();
        const d = try r.block(try K.contents(&cb, eb.items, &.{0}), 1);
        var ib: std.ArrayList(u8) = .empty;
        defer ib.deinit(t.allocator);
        var hb: [2 * T.max_varint]u8 = undefined;
        try K.entry(&ib, 0, "a", K.handleValue(&hb, d));
        const ix = try r.block(try K.contents(&cb, ib.items, &.{0}), 0);
        try r.footer(ix);
        try t.expectError(error.UnknownCompression, K.readAll(r.bytes.items));
    }
    // In the index block: the open fails.
    {
        var r = K.Raw{};
        defer r.deinit();
        const ix = try r.block(try K.contents(&cb, "", &.{0}), 2);
        try r.footer(ix);
        try t.expectError(error.UnknownCompression, K.readAll(r.bytes.items));
    }
}
