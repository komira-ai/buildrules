//! pb.zig: the protobuf wire format, as much of it as the stand-in remote-execution service needs. `Reader` walks the fields of one message (varint, 64-bit,
//! length-delimited and 32-bit fields; the group wire types and the unassigned ones are refused), and `Writer` builds one (varint, int64, bool, bytes and
//! sub-messages). Field values are not interpreted here: a caller reads the numbers it knows and skips the rest.

const std = @import("std");

pub const Error = error{
    /// The message ends inside a field.
    Truncated,
    /// A varint of more than ten bytes, or whose tenth byte holds more than the 64th bit.
    BadVarint,
    /// A wire type that is a group (3, 4) or unassigned (6, 7).
    BadWireType,
    /// Field number 0, or one above 2^29 - 1.
    BadFieldNumber,
    /// A field was asked for as a wire type it does not have.
    WrongType,
};

/// The largest field number the wire format can carry.
pub const max_field_number: u64 = (1 << 29) - 1;

pub const Value = union(enum) {
    varint: u64,
    fixed64: u64,
    bytes: []const u8,
    fixed32: u32,
};

pub const Field = struct {
    number: u32,
    value: Value,

    /// The field as a varint (an integer, a bool or an enum), or `WrongType`.
    pub fn uint(self: Field) Error!u64 {
        return switch (self.value) {
            .varint => |v| v,
            else => error.WrongType,
        };
    }

    /// The field as length-delimited bytes (a string, bytes or a sub-message), or `WrongType`.
    pub fn bytes(self: Field) Error![]const u8 {
        return switch (self.value) {
            .bytes => |b| b,
            else => error.WrongType,
        };
    }
};

/// The fields of one message in the order they were written. The slices it returns point into the message.
pub const Reader = struct {
    buf: []const u8,
    pos: usize = 0,

    pub fn init(buf: []const u8) Reader {
        return .{ .buf = buf };
    }

    /// The next field, or null at the end of the message.
    pub fn next(self: *Reader) Error!?Field {
        if (self.pos >= self.buf.len) return null;
        const key = try self.varint();
        const wire: u3 = @truncate(key);
        const number = key >> 3;
        if (number == 0 or number > max_field_number) return error.BadFieldNumber;
        const value: Value = switch (wire) {
            0 => .{ .varint = try self.varint() },
            1 => .{ .fixed64 = try self.fixed(u64) },
            2 => .{ .bytes = try self.lengthDelimited() },
            5 => .{ .fixed32 = try self.fixed(u32) },
            else => return error.BadWireType,
        };
        return .{ .number = @intCast(number), .value = value };
    }

    fn varint(self: *Reader) Error!u64 {
        var result: u64 = 0;
        var i: usize = 0;
        // The tenth octet (index 9) ends the number: it is refused above 1 (past 64 bits), and 1 or 0 has no continuation bit, so the loop never runs on.
        while (true) : (i += 1) {
            if (self.pos >= self.buf.len) return error.Truncated;
            const b = self.buf[self.pos];
            self.pos += 1;
            if (i == 9 and b > 1) return error.BadVarint;
            result |= @as(u64, b & 0x7f) << @intCast(i * 7);
            if (b & 0x80 == 0) return result;
        }
    }

    fn fixed(self: *Reader, comptime T: type) Error!T {
        const n = @sizeOf(T);
        if (self.buf.len - self.pos < n) return error.Truncated;
        const v = std.mem.readInt(T, self.buf[self.pos..][0..n], .little);
        self.pos += n;
        return v;
    }

    fn lengthDelimited(self: *Reader) Error![]const u8 {
        const n = try self.varint();
        if (n > self.buf.len - self.pos) return error.Truncated;
        const len: usize = @intCast(n);
        const s = self.buf[self.pos..][0..len];
        self.pos += len;
        return s;
    }
};

/// A message under construction. Every method appends one field; the bytes are `slice()` until `deinit`, or owned by the caller after `toOwnedSlice`.
pub const Writer = struct {
    gpa: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) Writer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Writer) void {
        self.list.deinit(self.gpa);
    }

    pub fn slice(self: *const Writer) []const u8 {
        return self.list.items;
    }

    pub fn toOwnedSlice(self: *Writer) std.mem.Allocator.Error![]u8 {
        return self.list.toOwnedSlice(self.gpa);
    }

    fn rawVarint(self: *Writer, v: u64) std.mem.Allocator.Error!void {
        var rest = v;
        while (rest >= 0x80) {
            try self.list.append(self.gpa, @as(u8, @truncate(rest)) | 0x80);
            rest >>= 7;
        }
        try self.list.append(self.gpa, @intCast(rest));
    }

    fn key(self: *Writer, number: u32, wire: u3) std.mem.Allocator.Error!void {
        try self.rawVarint((@as(u64, number) << 3) | wire);
    }

    /// An unsigned integer, an enum or a bool as a varint field.
    pub fn varint(self: *Writer, number: u32, v: u64) std.mem.Allocator.Error!void {
        try self.key(number, 0);
        try self.rawVarint(v);
    }

    /// A signed 64-bit integer: a negative one takes ten bytes.
    pub fn int64(self: *Writer, number: u32, v: i64) std.mem.Allocator.Error!void {
        try self.varint(number, @bitCast(v));
    }

    pub fn flag(self: *Writer, number: u32, v: bool) std.mem.Allocator.Error!void {
        try self.varint(number, @intFromBool(v));
    }

    /// A string, bytes, or an already built sub-message.
    pub fn bytes(self: *Writer, number: u32, data: []const u8) std.mem.Allocator.Error!void {
        try self.key(number, 2);
        try self.rawVarint(data.len);
        try self.list.appendSlice(self.gpa, data);
    }

    /// One field of a sub-message that `message` writes: `bytes` as a length-delimited field, or, when it is null, `varint` as a varint field.
    pub const Part = struct { number: u32, bytes: ?[]const u8 = null, varint: u64 = 0 };

    /// The sub-message of `parts`, in their order, as the length-delimited field `number`: the octets a Writer of the parts and then `bytes` would
    /// give, written in place after one reservation, so it fails (OutOfMemory) before it writes anything or not at all.
    pub fn message(self: *Writer, number: u32, parts: []const Part) std.mem.Allocator.Error!void {
        var inner: usize = 0;
        for (parts) |p| inner += partLen(p);
        const head = keyOf(number, 2);
        try self.list.ensureUnusedCapacity(self.gpa, varintLen(head) + varintLen(inner) + inner);
        self.put(head);
        self.put(inner);
        for (parts) |p| {
            if (p.bytes) |b| {
                self.put(keyOf(p.number, 2));
                self.put(b.len);
                self.list.appendSliceAssumeCapacity(b);
            } else {
                self.put(keyOf(p.number, 0));
                self.put(p.varint);
            }
        }
    }

    fn partLen(p: Part) usize {
        if (p.bytes) |b| return varintLen(keyOf(p.number, 2)) + varintLen(b.len) + b.len;
        return varintLen(keyOf(p.number, 0)) + varintLen(p.varint);
    }

    fn keyOf(number: u32, wire: u3) u64 {
        return (@as(u64, number) << 3) | wire;
    }

    fn varintLen(v: u64) usize {
        var n: usize = 1;
        var rest = v;
        while (rest >= 0x80) : (rest >>= 7) n += 1;
        return n;
    }

    /// A varint into room already reserved.
    fn put(self: *Writer, v: u64) void {
        var rest = v;
        while (rest >= 0x80) : (rest >>= 7) self.list.appendAssumeCapacity(@as(u8, @truncate(rest)) | 0x80);
        self.list.appendAssumeCapacity(@intCast(rest));
    }

    /// A repeated varint field in its packed form: one length-delimited field holding every value.
    pub fn packedVarints(self: *Writer, number: u32, values: []const u64) std.mem.Allocator.Error!void {
        var inner = Writer.init(self.gpa);
        defer inner.deinit();
        for (values) |v| try inner.rawVarint(v);
        try self.bytes(number, inner.slice());
    }
};
