//! pb.zig: each wire type read and written byte for byte, the integers at the edges of their encodings, and every way a message can be malformed.

const std = @import("std");
const pb = @import("pb.zig");
const t = std.testing;

fn expectFields(bytes: []const u8, want: []const pb.Field) !void {
    var r = pb.Reader.init(bytes);
    for (want) |w| {
        const got = (try r.next()) orelse return error.TestMissingField;
        try t.expectEqual(w.number, got.number);
        switch (w.value) {
            .varint => |v| try t.expectEqual(v, got.value.varint),
            .fixed64 => |v| try t.expectEqual(v, got.value.fixed64),
            .fixed32 => |v| try t.expectEqual(v, got.value.fixed32),
            .bytes => |v| try t.expectEqualStrings(v, got.value.bytes),
        }
    }
    try t.expectEqual(@as(?pb.Field, null), try r.next());
}

test "an empty message has no field" {
    var r = pb.Reader.init("");
    try t.expectEqual(@as(?pb.Field, null), try r.next());
}

test "the four wire types are read, in order" {
    const msg = "\x08\x96\x01" ++ // field 1, varint 150
        "\x11\x01\x02\x03\x04\x05\x06\x07\x08" ++ // field 2, fixed64
        "\x1a\x03abc" ++ // field 3, three bytes
        "\x25\x78\x56\x34\x12"; // field 4, fixed32
    try expectFields(msg, &.{
        .{ .number = 1, .value = .{ .varint = 150 } },
        .{ .number = 2, .value = .{ .fixed64 = 0x0807060504030201 } },
        .{ .number = 3, .value = .{ .bytes = "abc" } },
        .{ .number = 4, .value = .{ .fixed32 = 0x12345678 } },
    });
}

test "a length-delimited field may be empty, and a field number may take several bytes" {
    // Field 16 is the first whose key takes two bytes.
    try expectFields("\x82\x01\x00", &.{.{ .number = 16, .value = .{ .bytes = "" } }});
}

test "the largest varint and the largest field number are read" {
    try expectFields("\x08\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01", &.{.{ .number = 1, .value = .{ .varint = std.math.maxInt(u64) } }});
    var w = pb.Writer.init(t.allocator);
    defer w.deinit();
    try w.varint(@intCast(pb.max_field_number), 7);
    try expectFields(w.slice(), &.{.{ .number = @intCast(pb.max_field_number), .value = .{ .varint = 7 } }});
}

test "field accessors give the value as its own wire type and refuse the others" {
    const v: pb.Field = .{ .number = 1, .value = .{ .varint = 9 } };
    const b: pb.Field = .{ .number = 2, .value = .{ .bytes = "x" } };
    try t.expectEqual(@as(u64, 9), try v.uint());
    try t.expectEqualStrings("x", try b.bytes());
    try t.expectError(error.WrongType, v.bytes());
    try t.expectError(error.WrongType, b.uint());
}

test "a message cut inside a field is truncated, at every field kind" {
    // The key of a field, then nothing.
    var r = pb.Reader.init("\x08");
    try t.expectError(error.Truncated, r.next());
    // A varint whose last byte says more follows.
    r = pb.Reader.init("\x08\x80");
    try t.expectError(error.Truncated, r.next());
    // A fixed64 and a fixed32 one byte short.
    r = pb.Reader.init("\x09\x01\x02\x03\x04\x05\x06\x07");
    try t.expectError(error.Truncated, r.next());
    r = pb.Reader.init("\x0d\x01\x02\x03");
    try t.expectError(error.Truncated, r.next());
    // A length that runs past the end, and a length with no bytes after it.
    r = pb.Reader.init("\x0a\x05abcd");
    try t.expectError(error.Truncated, r.next());
    r = pb.Reader.init("\x0a");
    try t.expectError(error.Truncated, r.next());
    // A length too large for the address space is also past the end.
    r = pb.Reader.init("\x0a\xff\xff\xff\xff\xff\xff\xff\xff\x7f");
    try t.expectError(error.Truncated, r.next());
}

test "a varint of more than ten bytes, or past 64 bits, is refused" {
    var r = pb.Reader.init("\x08\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x01");
    try t.expectError(error.BadVarint, r.next());
    r = pb.Reader.init("\x08\xff\xff\xff\xff\xff\xff\xff\xff\xff\x02");
    try t.expectError(error.BadVarint, r.next());
}

test "groups and unassigned wire types are refused" {
    inline for (.{ 3, 4, 6, 7 }) |wire| {
        const key = [_]u8{(1 << 3) | wire};
        var r = pb.Reader.init(&key);
        try t.expectError(error.BadWireType, r.next());
    }
}

test "field number 0 and numbers above 2^29 - 1 are refused" {
    var r = pb.Reader.init("\x00\x01");
    try t.expectError(error.BadFieldNumber, r.next());
    // Key 2^32 | 0: field number 2^29.
    r = pb.Reader.init("\x80\x80\x80\x80\x10\x01");
    try t.expectError(error.BadFieldNumber, r.next());
}

test "the writer's fields are the bytes of the format" {
    var w = pb.Writer.init(t.allocator);
    defer w.deinit();
    try w.varint(1, 150);
    try w.int64(2, -1);
    try w.flag(3, true);
    try w.flag(4, false);
    try w.bytes(5, "hi");
    try t.expectEqualSlices(u8, "\x08\x96\x01" ++
        "\x10\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01" ++
        "\x18\x01" ++
        "\x20\x00" ++
        "\x2a\x02hi", w.slice());
}

test "a value of 128 or more takes a second byte, in a length as in a varint" {
    var w = pb.Writer.init(t.allocator);
    defer w.deinit();
    try w.varint(1, 127);
    try w.varint(1, 128);
    const data = "x" ** 200;
    try w.bytes(2, data);
    try t.expectEqualSlices(u8, "\x08\x7f\x08\x80\x01\x12\xc8\x01" ++ data, w.slice());
}

test "a repeated varint field is written packed" {
    var w = pb.Writer.init(t.allocator);
    defer w.deinit();
    try w.packedVarints(1, &.{ 1, 300 });
    try t.expectEqualSlices(u8, "\x0a\x03\x01\xac\x02", w.slice());
}

test "what the writer builds the reader reads back, a sub-message inside a message" {
    var inner = pb.Writer.init(t.allocator);
    defer inner.deinit();
    try inner.bytes(1, "hash");
    try inner.int64(2, 42);
    var outer = pb.Writer.init(t.allocator);
    defer outer.deinit();
    try outer.bytes(2, inner.slice());
    try outer.flag(3, true);

    var r = pb.Reader.init(outer.slice());
    const sub = (try r.next()).?;
    try t.expectEqual(@as(u32, 2), sub.number);
    var ir = pb.Reader.init(try sub.bytes());
    try t.expectEqualStrings("hash", try (try ir.next()).?.bytes());
    try t.expectEqual(@as(u64, 42), try (try ir.next()).?.uint());
    try t.expectEqual(@as(?pb.Field, null), try ir.next());
    try t.expectEqual(@as(u64, 1), try (try r.next()).?.uint());
    try t.expectEqual(@as(?pb.Field, null), try r.next());
}

test "an owned slice outlives the writer" {
    var w = pb.Writer.init(t.allocator);
    try w.bytes(1, "owned");
    const owned = try w.toOwnedSlice();
    defer t.allocator.free(owned);
    try t.expectEqualSlices(u8, "\x0a\x05owned", owned);
}

/// The writer's list starts with room for 128 octets; `before` octets already in it move the point at which each field has to grow it.
fn writeEveryField(a: std.mem.Allocator, before: usize) !void {
    var w = pb.Writer.init(a);
    defer w.deinit();
    try w.list.appendNTimes(a, 0, before);
    try w.varint(1, 300);
    try w.int64(2, -1);
    try w.flag(3, true);
    try w.bytes(4, "hello");
    // Long enough that the packed values, built apart, have to grow too.
    var values: [70]u64 = undefined;
    for (&values) |*v| v.* = 300;
    try w.packedVarints(5, &values);
    const owned = try w.toOwnedSlice();
    a.free(owned);
}

test "a writer that runs out of memory at any field fails with OutOfMemory and frees everything" {
    for (0..140) |before| try t.checkAllAllocationFailures(t.allocator, writeEveryField, .{before});
}

test "message writes the octets a writer of its parts and then bytes would write, with keys, lengths and varints of more than one octet" {
    const long = "x" ** 200;
    const cases = [_]struct { number: u32, parts: []const pb.Writer.Part }{
        .{ .number = 2, .parts = &.{ .{ .number = 1, .bytes = "hash" }, .{ .number = 2, .varint = 12 } } },
        .{ .number = 20, .parts = &.{ .{ .number = 17, .bytes = long }, .{ .number = 2, .varint = 300 }, .{ .number = 3, .bytes = "" } } },
        .{ .number = 1, .parts = &.{} },
    };
    for (cases) |c| {
        var inner = pb.Writer.init(t.allocator);
        defer inner.deinit();
        for (c.parts) |p| {
            if (p.bytes) |b| try inner.bytes(p.number, b) else try inner.varint(p.number, p.varint);
        }
        var want = pb.Writer.init(t.allocator);
        defer want.deinit();
        try want.varint(9, 1);
        try want.bytes(c.number, inner.slice());
        var got = pb.Writer.init(t.allocator);
        defer got.deinit();
        try got.varint(9, 1);
        try got.message(c.number, c.parts);
        try t.expectEqualSlices(u8, want.slice(), got.slice());
    }
}

test "a message that cannot have its room fails with OutOfMemory and writes nothing" {
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var w = pb.Writer.init(failing.allocator());
    defer w.deinit();
    try t.expectError(error.OutOfMemory, w.message(2, &.{.{ .number = 1, .bytes = "x" ** 100 }}));
    try t.expectEqual(@as(usize, 0), w.slice().len);
}
