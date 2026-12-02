// SPDX-License-Identifier: Apache-2.0
//! wire.zig: each bound the reader checks, at the boundary and one past it, and the raw bytes it keeps of every field.

const std = @import("std");
const wire = @import("wire.zig");
const E = @import("encode_test.zig");
const t = std.testing;

fn only(bytes: []const u8) wire.Error!?wire.Field {
    var r = wire.Reader.init(bytes);
    return r.next();
}

test "wire_truncated_varint" {
    var pos: usize = 0;
    // Nothing at all, a continuation byte with nothing after it, and nine continuation bytes.
    try t.expectError(error.TruncatedVarint, wire.varint("", &pos));
    try t.expectError(error.TruncatedVarint, wire.varint("\x80", &pos));
    try t.expectError(error.TruncatedVarint, wire.varint("\x80" ** 9, &pos));
    try t.expectEqual(@as(usize, 0), pos);
    // A tag cut in its middle, a tag with no value, and a value cut in its middle.
    try t.expectError(error.TruncatedVarint, only("\x80"));
    try t.expectError(error.TruncatedVarint, only("\x08"));
    try t.expectError(error.TruncatedVarint, only("\x08\x96"));
    // A length cut in its middle.
    try t.expectError(error.TruncatedVarint, only("\x12\x80"));
    // The same bytes whole: 150 in two bytes, the reader moved past them.
    pos = 0;
    try t.expectEqual(@as(u64, 150), try wire.varint("\x96\x01\xff", &pos));
    try t.expectEqual(@as(usize, 2), pos);
}

test "wire_11_byte_varint" {
    var pos: usize = 0;
    // Ten bytes is the most: the largest u64 reads, and so does a 10-byte zero.
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), try wire.varint("\xff" ** 9 ++ "\x01", &pos));
    try t.expectEqual(@as(usize, 10), pos);
    pos = 0;
    try t.expectEqual(@as(u64, 0), try wire.varint("\x80" ** 9 ++ "\x00", &pos));
    // An 11th byte is refused even when every bit is zero, and so is a tag of 11 bytes.
    pos = 0;
    try t.expectError(error.VarintTooLong, wire.varint("\x80" ** 10 ++ "\x00", &pos));
    try t.expectError(error.VarintTooLong, only("\x80" ** 10 ++ "\x00"));
    try t.expectError(error.VarintTooLong, only("\x08" ++ "\x80" ** 10 ++ "\x00"));
    // A 10th byte that carries a bit past the 64th.
    try t.expectError(error.VarintOverflow, wire.varint("\xff" ** 9 ++ "\x02", &pos));
    try t.expectError(error.VarintOverflow, wire.varint("\x80" ** 9 ++ "\x7f", &pos));
}

test "wire_length_past_end" {
    // A length of 5 with 4 bytes after it; with 5 it reads.
    try t.expectError(error.LengthPastEnd, only("\x12\x05abcd"));
    const ok = (try only("\x12\x05abcde")).?;
    try t.expectEqualStrings("abcde", ok.value.len);
    // A length too large for any buffer is refused, not wrapped around.
    try t.expectError(error.LengthPastEnd, only("\x12" ++ "\xff" ** 9 ++ "\x01"));
    // Fixed values one byte short, and whole.
    try t.expectError(error.LengthPastEnd, only("\x0d\x01\x02\x03"));
    try t.expectEqual(@as(u32, 0x04030201), (try only("\x0d\x01\x02\x03\x04")).?.value.fixed32);
    try t.expectError(error.LengthPastEnd, only("\x09" ++ "\x00" ** 7));
    try t.expectEqual(@as(u64, 1), (try only("\x09\x01" ++ "\x00" ** 7)).?.value.fixed64);
    // A nested length checked against its own message, not the outer one: the inner field claims 2 bytes, its message holds 1.
    var outer = wire.Reader.init("\x0a\x02\x12\x02xy");
    const f = (try outer.next()).?;
    var inner = try outer.sub(f.value.len);
    try t.expectError(error.LengthPastEnd, inner.next());
}

test "wire_depth_33" {
    var r = wire.Reader.init("");
    try t.expectEqual(@as(u8, 1), r.depth);
    // The outermost message is depth 1; 31 nested messages reach 32, the limit.
    for (2..33) |d| {
        r = try r.sub("");
        try t.expectEqual(@as(u8, @intCast(d)), r.depth);
    }
    try t.expectEqual(wire.max_depth, r.depth);
    try t.expectError(error.TooDeep, r.sub(""));
}

test "wire_unknown_field_kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fields = [_][]const u8{
        try E.int(a, 7, 300),
        try E.fixed64(a, 8, 0x0102030405060708),
        try E.str(a, 50300, "GET /v1/hello"),
        try E.fixed32(a, 9, 0xdeadbeef),
    };
    const bytes = try E.cat(a, &fields);
    var r = wire.Reader.init(bytes);
    // Every field comes back with its number, its value and, byte for byte, what it was read from, in order.
    const f1 = (try r.next()).?;
    try t.expectEqual(@as(u32, 7), f1.number);
    try t.expectEqual(@as(u64, 300), f1.value.varint);
    try t.expectEqualSlices(u8, fields[0], f1.raw);
    const f2 = (try r.next()).?;
    try t.expectEqual(@as(u32, 8), f2.number);
    try t.expectEqual(@as(u64, 0x0102030405060708), f2.value.fixed64);
    try t.expectEqualSlices(u8, fields[1], f2.raw);
    const f3 = (try r.next()).?;
    try t.expectEqual(@as(u32, 50300), f3.number);
    try t.expectEqualStrings("GET /v1/hello", f3.value.len);
    try t.expectEqualSlices(u8, fields[2], f3.raw);
    const f4 = (try r.next()).?;
    try t.expectEqual(@as(u32, 9), f4.number);
    try t.expectEqual(@as(u32, 0xdeadbeef), f4.value.fixed32);
    try t.expectEqualSlices(u8, fields[3], f4.raw);
    try t.expect((try r.next()) == null);
    try t.expect((try r.next()) == null);
}

test "wire: field numbers 0 and past 2^29 - 1 are refused, 1 and 2^29 - 1 read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectError(error.BadFieldNumber, only("\x00\x00"));
    try t.expectEqual(@as(u32, 1), (try only("\x08\x00")).?.number);
    try t.expectEqual(wire.max_field_number, (try only(try E.int(a, wire.max_field_number, 0))).?.number);
    try t.expectError(error.BadFieldNumber, only(try E.int(a, wire.max_field_number + 1, 0)));
    // A tag whose number does not fit 32 bits.
    try t.expectError(error.BadFieldNumber, only(try E.cat(a, &.{ try E.varint(a, 1 << 40), "\x00" })));
}

test "wire: the group wire types 3 and 4, and the unused 6 and 7, are refused" {
    for ([_]u8{ 3, 4, 6, 7 }) |wt| {
        const bytes = [_]u8{ 0x08 | wt, 0x00 };
        try t.expectError(error.BadWireType, only(&bytes));
    }
}
