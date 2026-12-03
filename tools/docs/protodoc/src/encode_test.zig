// SPDX-License-Identifier: Apache-2.0
//! The hand-written protobuf encoder the tests build their descriptor sets with: no binary fixture and no compiler output is checked in.
//! Each function returns the bytes of one field (tag and value); `msg` wraps the concatenation of fields into a length-delimited field,
//! so a test writes a set as nested calls, the way the .proto it stands for nests. The test blocks at the end check its bytes against
//! the encoding the protobuf documentation gives.

const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// Wire types (wire.zig).
pub const varint_type: u3 = 0;
pub const fixed64_type: u3 = 1;
pub const len_type: u3 = 2;
pub const fixed32_type: u3 = 5;

/// The varint of `v`.
pub fn varint(a: Allocator, v: u64) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var x = v;
    while (x >= 0x80) : (x >>= 7) try out.append(a, @as(u8, @truncate(x)) | 0x80);
    try out.append(a, @truncate(x));
    return out.items;
}

/// The tag of field `number` with wire type `wire_type`.
pub fn tag(a: Allocator, number: u64, wire_type: u3) ![]u8 {
    return varint(a, number << 3 | wire_type);
}

/// A varint field.
pub fn int(a: Allocator, number: u64, v: u64) ![]u8 {
    return std.mem.concat(a, u8, &.{ try tag(a, number, varint_type), try varint(a, v) });
}

/// A varint field holding the int32 `v` (a negative value takes ten bytes, as protobuf writes it).
pub fn int32(a: Allocator, number: u64, v: i32) ![]u8 {
    return int(a, number, @bitCast(@as(i64, v)));
}

/// A length-delimited field holding `bytes`.
pub fn str(a: Allocator, number: u64, bytes: []const u8) ![]u8 {
    return std.mem.concat(a, u8, &.{ try tag(a, number, len_type), try varint(a, bytes.len), bytes });
}

/// A length-delimited field holding the concatenation of `fields`: a nested message.
pub fn msg(a: Allocator, number: u64, fields: []const []const u8) ![]u8 {
    return str(a, number, try std.mem.concat(a, u8, fields));
}

/// A fixed 32-bit field.
pub fn fixed32(a: Allocator, number: u64, v: u32) ![]u8 {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    return std.mem.concat(a, u8, &.{ try tag(a, number, fixed32_type), &b });
}

/// A fixed 64-bit field.
pub fn fixed64(a: Allocator, number: u64, v: u64) ![]u8 {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, v, .little);
    return std.mem.concat(a, u8, &.{ try tag(a, number, fixed64_type), &b });
}

/// The int32 values `vs` packed into one length-delimited field.
pub fn packed32(a: Allocator, number: u64, vs: []const i32) ![]u8 {
    var body: std.ArrayList(u8) = .empty;
    for (vs) |v| try body.appendSlice(a, try varint(a, @bitCast(@as(i64, v))));
    return str(a, number, body.items);
}

/// The concatenation of `fields`: a message's body, or the bytes of a whole set.
pub fn cat(a: Allocator, fields: []const []const u8) ![]u8 {
    return std.mem.concat(a, u8, fields);
}

/// Runs `workload(alloc, extra...)` once whole, then again once for each allocation it made, with that allocation failing: each of
/// those runs must return error.OutOfMemory. Every allocation is made through the failing allocator itself, whose backing is an arena
/// freed after each run (the library frees nothing one by one), so no allocation is hidden inside a larger chunk.
pub fn everyAllocationFails(comptime workload: anytype, extra: anytype) !void {
    var needed: usize = 0;
    {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{});
        try @call(.auto, workload, .{failing.allocator()} ++ extra);
        needed = failing.alloc_index;
    }
    try t.expect(needed != 0);
    for (0..needed) |n| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (@call(.auto, workload, .{failing.allocator()} ++ extra)) |_| {
            std.debug.print("allocation {d} of {d} failed and the workload still succeeded\n", .{ n, needed });
            return error.TestUnexpectedResult;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "encoder: the varints, tags and fields of the protobuf encoding guide" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualSlices(u8, &.{0x00}, try varint(a, 0));
    try t.expectEqualSlices(u8, &.{0x7f}, try varint(a, 127));
    try t.expectEqualSlices(u8, &.{ 0x96, 0x01 }, try varint(a, 150));
    try t.expectEqualSlices(u8, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 }, try varint(a, std.math.maxInt(u64)));
    // The guide's message: field 1 = 150.
    try t.expectEqualSlices(u8, &.{ 0x08, 0x96, 0x01 }, try int(a, 1, 150));
    // Field 2 = "testing".
    try t.expectEqualSlices(u8, "\x12\x07testing", try str(a, 2, "testing"));
    // Field 3 holding the message of field 1 = 150.
    try t.expectEqualSlices(u8, &.{ 0x1a, 0x03, 0x08, 0x96, 0x01 }, try msg(a, 3, &.{try int(a, 1, 150)}));
    try t.expectEqualSlices(u8, &.{ 0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01 }, try int32(a, 1, -1));
    try t.expectEqualSlices(u8, &.{ 0x0d, 0x01, 0x02, 0x03, 0x04 }, try fixed32(a, 1, 0x04030201));
    try t.expectEqualSlices(u8, &.{ 0x09, 1, 0, 0, 0, 0, 0, 0, 0 }, try fixed64(a, 1, 1));
    try t.expectEqualSlices(u8, &.{ 0x0a, 0x04, 0x04, 0x00, 0x96, 0x01 }, try packed32(a, 1, &.{ 4, 0, 150 }));
    // A field number past one byte of tag: 50300 << 3 | 2.
    try t.expectEqualSlices(u8, &.{ 0xe2, 0xc7, 0x18 }, try tag(a, 50300, len_type));
    try t.expectEqualSlices(u8, "ab", try cat(a, &.{ "a", "b" }));
}
