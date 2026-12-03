// SPDX-License-Identifier: Apache-2.0
//! The protobuf wire format, read with every bound checked: what the rest of protodoc decodes a FileDescriptorSet with.
//!
//! A message is a run of fields; a field is a tag (a varint: field number << 3 | wire type) and a value. `Reader.next` returns the
//! next field of a message, with its value and the raw bytes it was read from (tag and value), so a field the caller does not decode
//! can be kept as it is: the custom options of a descriptor live in fields no decoder of descriptor.proto knows.
//!
//! What is refused, and by which error:
//! - a varint that ends before its last byte (`error.TruncatedVarint`);
//! - a varint longer than 10 bytes, the most a 64-bit value takes (`error.VarintTooLong`), or a 10th byte that carries bits past
//!   the 64th (`error.VarintOverflow`);
//! - a length, or a fixed 32- or 64-bit value, that runs past the end of its message (`error.LengthPastEnd`);
//! - a field number of 0 or above 2^29 - 1 (`error.BadFieldNumber`);
//! - the group wire types 3 and 4, and the unused 6 and 7 (`error.BadWireType`): descriptor.proto has no group, and a group cannot
//!   be kept as one span without decoding it;
//! - a message nested more than `max_depth` deep (`error.TooDeep`): the outermost message is depth 1, and `Reader.sub` refuses depth 33.
//!
//! Nothing is copied: every slice a `Field` holds points into the bytes the `Reader` was given.

const std = @import("std");

/// The deepest a message may be nested: the outermost message is depth 1.
pub const max_depth: u8 = 32;

pub const Error = error{
    TruncatedVarint,
    VarintTooLong,
    VarintOverflow,
    LengthPastEnd,
    BadFieldNumber,
    BadWireType,
    TooDeep,
};

/// The largest field number protobuf allows.
pub const max_field_number: u32 = (1 << 29) - 1;

/// A field's value, by its wire type: 0 varint, 1 fixed 64-bit, 2 length-delimited, 5 fixed 32-bit.
pub const Value = union(enum) {
    varint: u64,
    fixed64: u64,
    len: []const u8,
    fixed32: u32,
};

/// One field of a message.
pub const Field = struct {
    number: u32,
    value: Value,
    /// The bytes of the whole field, tag included, as they were in the message.
    raw: []const u8,
};

/// The varint at `bytes[pos.*..]`, with `pos.*` moved past it.
pub fn varint(bytes: []const u8, pos: *usize) Error!u64 {
    var value: u64 = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        if (i == 10) return error.VarintTooLong;
        if (pos.* + i >= bytes.len) return error.TruncatedVarint;
        const b = bytes[pos.* + i];
        if (i == 9 and b & 0x7f > 1) return error.VarintOverflow;
        value |= @as(u64, b & 0x7f) << @intCast(7 * i);
        if (b & 0x80 == 0) break;
    }
    pos.* += i + 1;
    return value;
}

/// The fields of one message, in the order they are in it.
pub const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,
    /// How deep this message is nested: 1 for the outermost.
    depth: u8 = 1,

    /// A reader of the outermost message, `bytes`.
    pub fn init(bytes: []const u8) Reader {
        return .{ .bytes = bytes };
    }

    /// A reader of `bytes`, a message nested in this one.
    pub fn sub(self: Reader, bytes: []const u8) Error!Reader {
        if (self.depth >= max_depth) return error.TooDeep;
        return .{ .bytes = bytes, .depth = self.depth + 1 };
    }

    /// The next field, or null at the end of the message.
    pub fn next(self: *Reader) Error!?Field {
        if (self.pos == self.bytes.len) return null;
        const start = self.pos;
        const tag = try varint(self.bytes, &self.pos);
        const number = tag >> 3;
        if (number == 0 or number > max_field_number) return error.BadFieldNumber;
        const value: Value = switch (@as(u3, @truncate(tag))) {
            0 => .{ .varint = try varint(self.bytes, &self.pos) },
            1 => .{ .fixed64 = std.mem.readInt(u64, try self.take(8), .little) },
            2 => blk: {
                const n = try varint(self.bytes, &self.pos);
                if (n > self.bytes.len - self.pos) return error.LengthPastEnd;
                const len: usize = @intCast(n);
                defer self.pos += len;
                break :blk .{ .len = self.bytes[self.pos..][0..len] };
            },
            5 => .{ .fixed32 = std.mem.readInt(u32, try self.take(4), .little) },
            else => return error.BadWireType,
        };
        return .{ .number = @intCast(number), .value = value, .raw = self.bytes[start..self.pos] };
    }

    fn take(self: *Reader, comptime n: usize) Error!*const [n]u8 {
        if (n > self.bytes.len - self.pos) return error.LengthPastEnd;
        defer self.pos += n;
        return self.bytes[self.pos..][0..n];
    }
};
