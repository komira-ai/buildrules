// SPDX-License-Identifier: Apache-2.0
//! dump.zig: the encoding it writes the set with (the examples of the protobuf documentation, byte for byte), the set it writes, read back
//! with a small reader of the wire format written here (the file, its four messages, the service Greeter, the option on Greet and none on
//! Reset, and the comment of each message, field, service and method in the source code info, exactly), and the program: `--out FILE`
//! writes the set and replaces a file, every other command line is a usage error that writes nothing, and a file that cannot be written
//! says why.

const std = @import("std");
const dump = @import("dump.zig");
const t = std.testing;

/// One field read from a message: its number, and its value, a varint or the bytes of a length-delimited field.
const Field = struct { number: u64, varint: u64 = 0, bytes: []const u8 = "" };

/// The fields of one message, in order.
const Reader = struct {
    rest: []const u8,

    fn varint(self: *Reader) !u64 {
        var v: u64 = 0;
        var shift: u6 = 0;
        while (true) : (shift += 7) {
            if (self.rest.len == 0) return error.Truncated;
            const b = self.rest[0];
            self.rest = self.rest[1..];
            v |= @as(u64, b & 0x7f) << shift;
            if (b < 0x80) return v;
        }
    }

    fn next(self: *Reader) !?Field {
        if (self.rest.len == 0) return null;
        const tag = try self.varint();
        switch (tag & 7) {
            0 => return .{ .number = tag >> 3, .varint = try self.varint() },
            2 => {
                const n = try self.varint();
                if (n > self.rest.len) return error.Truncated;
                const bytes = self.rest[0..n];
                self.rest = self.rest[n..];
                return .{ .number = tag >> 3, .bytes = bytes };
            },
            else => return error.UnexpectedWireType,
        }
    }
};

/// The `n`th field `number` of the message `bytes`, or null when it has fewer.
fn nth(bytes: []const u8, number: u64, n: usize) !?Field {
    var r: Reader = .{ .rest = bytes };
    var seen: usize = 0;
    while (try r.next()) |f| {
        if (f.number != number) continue;
        if (seen == n) return f;
        seen += 1;
    }
    return null;
}

/// How many fields `number` the message `bytes` has.
fn count(bytes: []const u8, number: u64) !usize {
    var r: Reader = .{ .rest = bytes };
    var n: usize = 0;
    while (try r.next()) |f| {
        if (f.number == number) n += 1;
    }
    return n;
}

/// The bytes of the one field `number` of `bytes`, a length-delimited field.
fn only(bytes: []const u8, number: u64) ![]const u8 {
    try t.expectEqual(@as(usize, 1), try count(bytes, number));
    return (try nth(bytes, number, 0)).?.bytes;
}

/// The string at `number` of `bytes`.
fn text(bytes: []const u8, number: u64) ![]const u8 {
    return only(bytes, number);
}

test "encoder: the varints, fields and packed values of the protobuf documentation, byte for byte" {
    try t.expectEqualSlices(u8, &.{0x01}, comptime dump.varint(1));
    try t.expectEqualSlices(u8, &.{ 0x96, 0x01 }, comptime dump.varint(150));
    try t.expectEqualSlices(u8, &.{ 0xac, 0x02 }, comptime dump.varint(300));
    try t.expectEqualSlices(u8, &.{ 0x08, 0x96, 0x01 }, comptime dump.int(1, 150));
    try t.expectEqualSlices(u8, "\x12\x07testing", comptime dump.str(2, "testing"));
    try t.expectEqualSlices(u8, &.{ 0x1a, 0x03, 0x08, 0x96, 0x01 }, comptime dump.msg(3, &.{dump.int(1, 150)}));
    try t.expectEqualSlices(u8, &.{ 0x22, 0x06, 0x03, 0x8e, 0x02, 0x9e, 0xa7, 0x05 }, comptime dump.packed32(4, &.{ 3, 270, 86942 }));
    try t.expectEqualSlices(u8, "", comptime dump.cat(&.{}));
    try t.expectEqualSlices(u8, "abcd", comptime dump.cat(&.{ "ab", "", "cd" }));
}

test "set: one file demo.proto of the package demo.v1 and proto3, whose messages are the four of the proto" {
    try t.expectEqual(@as(usize, 1), try count(dump.set, 1));
    const file = try only(dump.set, 1);
    try t.expectEqualStrings("demo.proto", try text(file, 1));
    try t.expectEqualStrings("demo.v1", try text(file, 2));
    try t.expectEqualStrings("proto3", try text(file, 12));
    try t.expectEqual(@as(usize, 4), try count(file, 4));
    const names = [_][]const u8{ "GreetRequest", "GreetReply", "ResetRequest", "ResetReply" };
    for (names, 0..) |name, i| try t.expectEqualStrings(name, try text((try nth(file, 4, i)).?.bytes, 1));
    // GreetRequest: one optional string field name = 1, json_name name; GreetReply: greeting = 1; the Reset messages hold no field.
    const request = (try nth(file, 4, 0)).?.bytes;
    try t.expectEqual(@as(usize, 1), try count(request, 2));
    const field = (try nth(request, 2, 0)).?.bytes;
    try t.expectEqualStrings("name", try text(field, 1));
    try t.expectEqual(@as(u64, 1), (try nth(field, 3, 0)).?.varint);
    try t.expectEqual(@as(u64, 1), (try nth(field, 4, 0)).?.varint);
    try t.expectEqual(@as(u64, 9), (try nth(field, 5, 0)).?.varint);
    try t.expectEqualStrings("name", try text(field, 10));
    const reply = (try nth(file, 4, 1)).?.bytes;
    const greeting = (try nth(reply, 2, 0)).?.bytes;
    try t.expectEqualStrings("greeting", try text(greeting, 1));
    try t.expectEqualStrings("greeting", try text(greeting, 10));
    try t.expectEqual(@as(usize, 0), try count((try nth(file, 4, 2)).?.bytes, 2));
    try t.expectEqual(@as(usize, 0), try count((try nth(file, 4, 3)).?.bytes, 2));
}

test "set: the service Greeter has Greet, classed ACCESS_READ by the option 50300, and Reset, classed by none" {
    const file = try only(dump.set, 1);
    const service = try only(file, 6);
    try t.expectEqualStrings("Greeter", try text(service, 1));
    try t.expectEqual(@as(usize, 2), try count(service, 2));
    const greet = (try nth(service, 2, 0)).?.bytes;
    try t.expectEqualStrings("Greet", try text(greet, 1));
    try t.expectEqualStrings(".demo.v1.GreetRequest", try text(greet, 2));
    try t.expectEqualStrings(".demo.v1.GreetReply", try text(greet, 3));
    const options = try only(greet, 4);
    try t.expectEqual(@as(usize, 1), try count(options, 50300));
    try t.expectEqual(@as(u64, 1), (try nth(options, 50300, 0)).?.varint);
    const reset = (try nth(service, 2, 1)).?.bytes;
    try t.expectEqualStrings("Reset", try text(reset, 1));
    try t.expectEqualStrings(".demo.v1.ResetRequest", try text(reset, 2));
    try t.expectEqualStrings(".demo.v1.ResetReply", try text(reset, 3));
    try t.expectEqual(@as(usize, 0), try count(reset, 4));
}

test "set: the source code info holds the leading comment of each message, field, service and method, and no other location" {
    const file = try only(dump.set, 1);
    const info = try only(file, 9);
    // Path, span and text of each location, in the order of demo.proto, as a compiler writes them.
    const Want = struct { path: []const u8, span: []const u8, text: []const u8 };
    const want = [_]Want{
        .{ .path = &.{ 4, 0 }, .span = &.{ 10, 0, 13, 1 }, .text = " What to greet.\n" },
        .{ .path = &.{ 4, 0, 2, 0 }, .span = &.{ 12, 2, 18 }, .text = " The name to greet.\n" },
        .{ .path = &.{ 4, 1 }, .span = &.{ 16, 0, 19, 1 }, .text = " The greeting.\n" },
        .{ .path = &.{ 4, 1, 2, 0 }, .span = &.{ 18, 2, 22 }, .text = " The words of the greeting.\n" },
        .{ .path = &.{ 4, 2 }, .span = &.{ 22, 0, 23 }, .text = " Asks to forget the names greeted so far. It holds nothing.\n" },
        .{ .path = &.{ 4, 3 }, .span = &.{ 25, 0, 21 }, .text = " The answer to a reset. It holds nothing.\n" },
        .{ .path = &.{ 6, 0 }, .span = &.{ 28, 0, 34, 1 }, .text = " Greets by name, and forgets the names it greeted.\n" },
        .{ .path = &.{ 6, 0, 2, 0 }, .span = &.{ 30, 2, 47 }, .text = " Greets the name it is given. Changes nothing.\n" },
        .{ .path = &.{ 6, 0, 2, 1 }, .span = &.{ 33, 2, 47 }, .text = " Forgets every name greeted so far.\n" },
    };
    try t.expectEqual(want.len, try count(info, 1));
    for (want, 0..) |w, i| {
        const loc = (try nth(info, 1, i)).?.bytes;
        try t.expectEqualSlices(u8, w.path, try only(loc, 1));
        try t.expectEqualSlices(u8, w.span, try only(loc, 2));
        try t.expectEqualStrings(w.text, try text(loc, 3));
    }
}

/// `got` is the outcome `tag`.
fn expectTag(got: dump.Outcome, comptime tag: std.meta.Tag(dump.Outcome)) !void {
    try t.expectEqual(tag, std.meta.activeTag(got));
}

/// The names of the entries of `dir`, joined by newlines.
fn listing(a: std.mem.Allocator, dir: std.fs.Dir) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var iterable = try dir.openDir(".", .{ .iterate = true });
    defer iterable.close();
    var it = iterable.iterate();
    while (try it.next()) |e| {
        try out.appendSlice(a, e.name);
        try out.append(a, '\n');
    }
    return out.items;
}

test "run: --out FILE writes the set to FILE and replaces a file that is there, and writes nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "descriptors.binpb", .data = "older bytes" });
    try expectTag(dump.run(&.{ "--out", "descriptors.binpb" }, tmp.dir), .written);
    try t.expectEqualSlices(u8, dump.set, try tmp.dir.readFileAlloc(a, "descriptors.binpb", 1 << 16));
    try t.expectEqualStrings("descriptors.binpb\n", try listing(a, tmp.dir));
}

test "run: every command line but --out FILE is a usage error, and writes nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const bad = [_][]const []const u8{
        &.{},
        &.{"--out"},
        &.{ "--out", "a", "b" },
        &.{ "--in", "a" },
        &.{ "a", "--out" },
    };
    for (bad) |args| try expectTag(dump.run(args, tmp.dir), .usage);
    try t.expectEqualStrings("", try listing(a, tmp.dir));
}

test "run: a file that cannot be written is cannot_write with the error" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    switch (dump.run(&.{ "--out", "no/such/dir/descriptors.binpb" }, tmp.dir)) {
        .cannot_write => |e| try t.expect(e == error.FileNotFound),
        else => return error.TestUnexpectedResult,
    }
}
