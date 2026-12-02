//! h64_vectors: h64 is the first 8 bytes of SHA-256, big-endian, checked against three published SHA-256 digests; the big-endian encoders order
//! bytewise as the integers order; the encodings the format is made of (varint, handle, block CRC-32C) match fixed vectors, and a varint that
//! ends early or runs past 10 bytes does not decode.
const std = @import("std");
const T = @import("table.zig");
const t = std.testing;

fn hex(comptime s: []const u8) [s.len / 2]u8 {
    var out: [s.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, s) catch unreachable;
    return out;
}

test "h64_vectors: the first 8 bytes of SHA-256 of three fixed inputs" {
    // SHA-256("") = e3b0c44298fc1c14 9afbf4c8996fb924..., SHA-256("abc") = ba7816bf8f01cfea 414140de5dae2223..., SHA-256("hello") = 2cf24dba5fb0a30e 26e83b2ac5b9e29e...
    try t.expectEqual(hex("e3b0c44298fc1c14"), T.keys.h64(""));
    try t.expectEqual(hex("ba7816bf8f01cfea"), T.keys.h64("abc"));
    try t.expectEqual(hex("2cf24dba5fb0a30e"), T.keys.h64("hello"));
    // As an integer, big-endian.
    try t.expectEqual(@as(u64, 0xe3b0c44298fc1c14), std.mem.readInt(u64, &T.keys.h64(""), .big));
}

test "h64_vectors: big-endian encoders order bytewise as the integers do" {
    try t.expectEqual(hex("0102"), T.keys.be16(0x0102));
    try t.expectEqual(hex("01020304"), T.keys.be32(0x01020304));
    try t.expectEqual(hex("0102030405060708"), T.keys.be64(0x0102030405060708));
    const pairs = [_][2]u64{ .{ 0, 1 }, .{ 255, 256 }, .{ 0xffff, 0x10000 }, .{ 0xffff_ffff, 0x1_0000_0000 } };
    for (pairs) |p| try t.expect(std.mem.lessThan(u8, &T.keys.be64(p[0]), &T.keys.be64(p[1])));
}

test "h64_vectors: varint, handle and block CRC-32C vectors" {
    var buf: [T.max_varint]u8 = undefined;
    const cases = [_]struct { v: u64, enc: []const u8 }{
        .{ .v = 0, .enc = &.{0x00} },
        .{ .v = 127, .enc = &.{0x7f} },
        .{ .v = 128, .enc = &.{ 0x80, 0x01 } },
        .{ .v = 300, .enc = &.{ 0xac, 0x02 } },
        .{ .v = std.math.maxInt(u64), .enc = &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 } },
    };
    for (cases) |c| {
        try t.expectEqualSlices(u8, c.enc, buf[0..T.encodeVarint(&buf, c.v)]);
        var p: usize = 0;
        try t.expectEqual(@as(?u64, c.v), T.decodeVarint(c.enc, &p));
        try t.expectEqual(c.enc.len, p);
    }
    var p: usize = 0;
    try t.expectEqual(@as(?u64, null), T.decodeVarint(&.{ 0x80, 0x80 }, &p));
    p = 0;
    try t.expectEqual(@as(?u64, null), T.decodeVarint(&([_]u8{0xff} ** 11), &p));

    var hb: [2 * T.max_varint]u8 = undefined;
    const h = T.Handle{ .offset = 3597, .size = 79 };
    try t.expectEqualSlices(u8, &.{ 0x8d, 0x1c, 0x4f }, hb[0..T.encodeHandle(&hb, h)]);
    p = 0;
    try t.expectEqual(@as(?T.Handle, h), T.decodeHandle(&.{ 0x8d, 0x1c, 0x4f }, &p));
    p = 0;
    try t.expectEqual(@as(?T.Handle, null), T.decodeHandle(&.{0x8d}, &p));
    p = 0;
    try t.expectEqual(@as(?T.Handle, null), T.decodeHandle(&.{ 0x01, 0x80 }, &p));

    // CRC-32C("123456789") = 0xe3069283, the standard check value: the block CRC covers contents and compression byte as one run of bytes.
    try t.expectEqual(@as(u32, 0xe3069283), T.blockCrc("12345678", '9'));
}
