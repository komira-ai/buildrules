// SPDX-License-Identifier: Apache-2.0
//! greeter: the program of the docs_site fixture with an API (rules/docs/tests/fixture/BUCK), standing in for a repository's own command
//! line and its descriptor dump binary at once. It has two uses, and nothing else:
//!
//!   greeter --help       prints its help (below) to stdout and exits 0: the text cli_reference makes the command reference of.
//!   greeter --out FILE   writes FILE, in its working directory, holding the FileDescriptorSet of its API, and exits 0: what the
//!                        proto_descriptors rule runs (`--out descriptors.binpb`).
//!
//! The set is written here in code, as a compiler would describe `fixture/proto/greeter.proto` (written by hand to match it): the file
//! `greeter.proto` of package `fixture.v1`, the messages HelloRequest and HelloReply with one string field each, and the service Greeter
//! with the methods Hello and Wave, each taking a HelloRequest and giving a HelloReply. Its source code info holds the comment of every
//! element but Wave (the conventions of the package are the comment above `syntax`): Wave is the method with no comment that the fixture's
//! allow file lists, and that a site without that file refuses (`undocumented-new`). Any other use is exit 2 with a line on stderr. The
//! program reads no file, clock or variable, and writes the same bytes every time.

const std = @import("std");
const Allocator = std.mem.Allocator;

const help =
    \\Greets by name: the program of the docs_site fixture.
    \\
    \\Usage: greeter [OPTIONS]
    \\
    \\Options:
    \\      --out <FILE>  Write the descriptor set of the API to FILE
    \\  -h, --help        Print help
    \\
;

/// A protobuf wire writer: each function gives the bytes of one field.
const W = struct {
    a: Allocator,

    fn varint(w: W, list: *std.ArrayList(u8), value: u64) Allocator.Error!void {
        var v = value;
        while (v >= 0x80) : (v >>= 7) try list.append(w.a, @as(u8, @truncate(v)) | 0x80);
        try list.append(w.a, @as(u8, @truncate(v)));
    }

    /// Field `field` of wire type 2 (length-delimited) holding `body`.
    fn bytes(w: W, field: u32, body: []const u8) Allocator.Error![]u8 {
        var list = std.ArrayList(u8).empty;
        try w.varint(&list, @as(u64, field) << 3 | 2);
        try w.varint(&list, body.len);
        try list.appendSlice(w.a, body);
        return list.items;
    }

    /// Field `field` of wire type 0 (varint) holding `value`.
    fn int(w: W, field: u32, value: u64) Allocator.Error![]u8 {
        var list = std.ArrayList(u8).empty;
        try w.varint(&list, @as(u64, field) << 3);
        try w.varint(&list, value);
        return list.items;
    }

    /// Field `field` holding the message whose fields are `parts`.
    fn msg(w: W, field: u32, parts: []const []const u8) Allocator.Error![]u8 {
        return w.bytes(field, try std.mem.concat(w.a, u8, parts));
    }

    /// Field `field` holding `values`, packed.
    fn packed32(w: W, field: u32, values: []const u32) Allocator.Error![]u8 {
        var list = std.ArrayList(u8).empty;
        for (values) |v| try w.varint(&list, v);
        return w.bytes(field, list.items);
    }

    /// A string field of a message (FieldDescriptorProto, field 2 of DescriptorProto): optional, type string, its JSON name.
    fn stringField(w: W, name: []const u8, json_name: []const u8) Allocator.Error![]u8 {
        return w.msg(2, &.{ try w.bytes(1, name), try w.int(3, 1), try w.int(4, 1), try w.int(5, 9), try w.bytes(10, json_name) });
    }

    /// A method of a service (MethodDescriptorProto, field 2 of ServiceDescriptorProto).
    fn method(w: W, name: []const u8) Allocator.Error![]u8 {
        return w.msg(2, &.{ try w.bytes(1, name), try w.bytes(2, ".fixture.v1.HelloRequest"), try w.bytes(3, ".fixture.v1.HelloReply") });
    }

    /// The comment `text` of the element at `path` (SourceCodeInfo.Location, field 1 of SourceCodeInfo), as protoc keeps a leading one.
    fn comment(w: W, path: []const u32, text: []const u8) Allocator.Error![]u8 {
        return w.msg(1, &.{ try w.packed32(1, path), try w.bytes(3, text) });
    }
};

/// The FileDescriptorSet of the API (see the file comment).
pub fn set(a: Allocator) Allocator.Error![]u8 {
    const w = W{ .a = a };
    const file = try w.msg(1, &.{
        try w.bytes(1, "greeter.proto"),
        try w.bytes(2, "fixture.v1"),
        try w.msg(4, &.{ try w.bytes(1, "HelloRequest"), try w.stringField("name", "name") }),
        try w.msg(4, &.{ try w.bytes(1, "HelloReply"), try w.stringField("message", "message") }),
        try w.msg(6, &.{ try w.bytes(1, "Greeter"), try w.method("Hello"), try w.method("Wave") }),
        try w.msg(9, &.{
            try w.comment(&.{12}, " The API of the docs_site fixture: one service that greets.\n"),
            try w.comment(&.{ 4, 0 }, " What to greet.\n"),
            try w.comment(&.{ 4, 0, 2, 0 }, " The name to greet.\n"),
            try w.comment(&.{ 4, 1 }, " The greeting.\n"),
            try w.comment(&.{ 4, 1, 2, 0 }, " The words of the greeting.\n"),
            try w.comment(&.{ 6, 0 }, " Greets by name.\n"),
            try w.comment(&.{ 6, 0, 2, 0 }, " Says hello to a name. Changes nothing.\n"),
        }),
        try w.bytes(12, "proto3"),
    });
    return file;
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return 2;
    if (args.len == 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))) {
        std.fs.File.stdout().writeAll(help) catch return 2;
        return 0;
    }
    if (args.len == 3 and std.mem.eql(u8, args[1], "--out")) {
        const bytes = set(a) catch return 2;
        std.fs.cwd().writeFile(.{ .sub_path = args[2], .data = bytes }) catch |e| {
            std.debug.print("greeter: cannot write {s}: {s}\n", .{ args[2], @errorName(e) });
            return 2;
        };
        return 0;
    }
    std.debug.print("greeter: usage: greeter --help | greeter --out FILE\n", .{});
    return 2;
}
