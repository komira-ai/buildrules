// SPDX-License-Identifier: Apache-2.0
//! descriptor.zig: the set of set_test.zig decoded field by field, the custom option kept, every field the decoder reads refused with
//! a wrong wire type, a message of every kind cut short, the depth limit through nested messages, and every allocation failing.

const std = @import("std");
const wire = @import("wire.zig");
const descriptor = @import("descriptor.zig");
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

test "descriptor: the set decodes field by field, with every field it does not read kept raw" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try descriptor.decodeSet(a, try S.bytes(a));
    const raw99 = try S.unknown(a);
    try t.expectEqual(@as(usize, 2), set.files.len);
    try t.expectEqual(@as(usize, 1), set.unknown.len);
    try t.expectEqualSlices(u8, raw99, set.unknown[0].raw);

    const greet = set.files[0];
    try t.expectEqualStrings("acme/v1/greet.proto", greet.name);
    try t.expectEqualStrings("acme.v1", greet.package);
    try t.expectEqualStrings("proto3", greet.syntax);
    try t.expectEqual(@as(usize, 0), greet.dependencies.len);
    try t.expectEqualSlices(u8, raw99, greet.unknown[0].raw);
    try t.expectEqual(@as(usize, 2), greet.messages.len);
    try t.expectEqual(@as(usize, 1), greet.enums.len);
    try t.expectEqual(@as(usize, 1), greet.services.len);

    const request = greet.messages[0];
    try t.expectEqualStrings("HelloRequest", request.name);
    try t.expectEqualSlices(u8, raw99, request.unknown[0].raw);
    const tags = request.fields[2];
    try t.expectEqualStrings("tags", tags.name);
    try t.expectEqual(@as(i32, 3), tags.number);
    try t.expectEqual(@as(i32, S.repeated_label), tags.label);
    try t.expectEqual(@as(i32, S.string_type), tags.field_type);
    try t.expectEqualStrings("", tags.type_name);
    // json_name is not read: it is kept, byte for byte.
    try t.expectEqual(@as(usize, 1), tags.unknown.len);
    try t.expectEqualSlices(u8, try E.str(a, 10, "tags"), tags.unknown[0].raw);
    try t.expectEqualStrings(".acme.v1.Mood", request.fields[1].type_name);

    const reply = greet.messages[1];
    try t.expectEqual(@as(usize, 1), reply.nested.len);
    const page = reply.nested[0];
    try t.expectEqualStrings("Page", page.name);
    try t.expectEqual(@as(usize, 3), page.fields.len);
    try t.expectEqualStrings("Order", page.enums[0].name);
    try t.expectEqualStrings("ORDER_ASC", page.enums[0].values[1].name);
    try t.expectEqual(@as(i32, 1), page.enums[0].values[1].number);
    try t.expectEqualSlices(u8, raw99, page.enums[0].values[1].unknown[0].raw);
    try t.expectEqualSlices(u8, raw99, page.enums[0].unknown[0].raw);

    const greeter = greet.services[0];
    try t.expectEqualStrings("Greeter", greeter.name);
    try t.expectEqualSlices(u8, raw99, greeter.unknown[0].raw);
    const hello = greeter.methods[0];
    try t.expectEqualStrings(".acme.v1.HelloRequest", hello.input_type);
    try t.expectEqualStrings(".acme.v1.HelloReply", hello.output_type);
    try t.expect(!hello.client_streaming and !hello.server_streaming);
    try t.expect(!greeter.methods[1].client_streaming and greeter.methods[1].server_streaming);
    try t.expect(greeter.methods[2].client_streaming and !greeter.methods[2].server_streaming);
    try t.expectEqualSlices(u8, raw99, hello.unknown[0].raw);

    // The source code info: six locations in order, a path packed or not, the span, the comments, and the unknown fields of both.
    try t.expectEqual(@as(usize, 6), greet.locations.len);
    try t.expectEqualSlices(u8, raw99, greet.source_unknown[0].raw);
    const syntax = greet.locations[0];
    try t.expectEqualSlices(i32, &.{12}, syntax.path);
    try t.expectEqualSlices(i32, &.{ 3, 0, 20 }, syntax.span);
    try t.expectEqualStrings(" Conventions: names are snake_case.\n Times are UTC.\n", syntax.leading);
    try t.expectEqualStrings("", syntax.trailing);
    try t.expectEqual(@as(usize, 1), syntax.detached.len);
    try t.expectEqualStrings(" Licence header.\n", syntax.detached[0]);
    try t.expectEqualSlices(u8, raw99, syntax.unknown[0].raw);
    try t.expectEqualSlices(i32, &.{ 4, 0, 2, 0 }, greet.locations[2].path);
    try t.expectEqualStrings(" Not used: there is a leading comment.\n", greet.locations[4].trailing);

    const admin = set.files[1];
    try t.expectEqual(@as(usize, 1), admin.dependencies.len);
    try t.expectEqualStrings("acme/v1/greet.proto", admin.dependencies[0]);
    try t.expectEqual(@as(usize, 0), admin.unknown.len);
    try t.expectEqualStrings("Empty", admin.messages[0].name);
    try t.expectEqual(@as(usize, 0), admin.messages[0].fields.len);
}

test "option_50300_survives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try descriptor.decodeSet(a, try S.bytes(a));
    const options = set.files[0].services[0].methods[0].options;
    // Both fields of the MethodOptions are kept, in order: deprecated (33) and the custom option.
    try t.expectEqual(@as(usize, 2), options.fields.len);
    const http = options.get(S.http_option).?;
    try t.expectEqual(S.http_option, http.number);
    try t.expectEqualStrings(S.http_value, http.value.len);
    try t.expectEqualSlices(u8, try E.str(a, S.http_option, S.http_value), http.raw);
    try t.expectEqual(@as(u64, 1), options.get(33).?.value.varint);
    // A method without options has none, and a number not given is null.
    try t.expect(set.files[0].services[0].methods[1].options.get(S.http_option) == null);
    try t.expect(options.get(50301) == null);
}

/// The options every element of `everyKind` holds: a custom option given twice, with a field between.
fn optionFields(a: Allocator) ![3][]const u8 {
    return .{ try E.str(a, S.http_option, "first"), try E.int(a, 1, 1), try E.str(a, S.http_option, "last") };
}

/// A set of one file with options on every kind of element that has them, and an extension declared in the file and in a message.
fn everyKind(a: Allocator) ![]u8 {
    const opts = try optionFields(a);
    const three = try E.msg(a, 3, &opts); // EnumValueOptions, EnumOptions and ServiceOptions are field 3.
    const ext = try E.cat(a, &.{ try E.str(a, 1, "x"), try E.str(a, 2, ".M"), try E.msg(a, 8, &opts) });
    return E.msg(a, 1, &.{
        try E.str(a, 1, "every.proto"),
        try E.msg(a, 8, &opts),
        try E.msg(a, 4, &.{
            try E.str(a, 1, "M"),
            try E.msg(a, 7, &opts),
            try E.msg(a, 2, &.{ try E.str(a, 1, "f"), try E.msg(a, 8, &opts) }),
            try E.msg(a, 6, &.{ext}),
            try E.msg(a, 4, &.{ try E.str(a, 1, "Inner"), three }),
        }),
        try E.msg(a, 5, &.{ try E.str(a, 1, "E"), three, try E.msg(a, 2, &.{ try E.str(a, 1, "V"), three }) }),
        try E.msg(a, 6, &.{ try E.str(a, 1, "S"), three, try E.msg(a, 2, &.{ try E.str(a, 1, "m"), try E.msg(a, 4, &opts) }) }),
        try E.msg(a, 7, &.{ext}),
    });
}

test "descriptor: options keep every field, a custom option given twice reads as its last, on each kind of element" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const opts = try optionFields(a);
    const set = try descriptor.decodeSet(a, try everyKind(a));
    const file = set.files[0];
    const m = file.messages[0];
    const all = [_]descriptor.Options{
        file.options,
        m.options,
        m.fields[0].options,
        m.extensions[0].options,
        m.enums[0].options,
        file.enums[0].options,
        file.enums[0].values[0].options,
        file.services[0].options,
        file.services[0].methods[0].options,
        file.extensions[0].options,
    };
    for (all) |o| {
        try t.expectEqual(@as(usize, 3), o.fields.len);
        try t.expectEqualStrings("last", o.get(S.http_option).?.value.len);
        try t.expectEqualSlices(u8, opts[0], o.fields[0].raw);
    }
    try t.expectEqualStrings("x", file.extensions[0].name);
    try t.expectEqualStrings(".M", file.extensions[0].extendee);
    try t.expectEqualStrings(".M", m.extensions[0].extendee);
}

/// The set in which the message reached by the field numbers `path` from the set (a file is `{1}`, a message of it `{1, 4}`, a field of
/// that `{1, 4, 2}`) has the body `body`; every message on the way holds only the next one.
fn at(a: Allocator, path: []const u32, body: []const u8) ![]u8 {
    var bytes: []const u8 = body;
    var i = path.len;
    while (i > 0) {
        i -= 1;
        bytes = try E.msg(a, path[i], &.{bytes});
    }
    return E.cat(a, &.{bytes});
}

/// The path of every message the decoder reads, by every field that holds one: each place a decode of a nested message is called from.
const every_message = [_][]const u32{
    &.{},
    &.{1},
    &.{ 1, 4 },
    &.{ 1, 5 },
    &.{ 1, 6 },
    &.{ 1, 7 },
    &.{ 1, 8 },
    &.{ 1, 9 },
    &.{ 1, 4, 2 },
    &.{ 1, 4, 3 },
    &.{ 1, 4, 4 },
    &.{ 1, 4, 6 },
    &.{ 1, 4, 7 },
    &.{ 1, 4, 2, 8 },
    &.{ 1, 5, 2 },
    &.{ 1, 5, 3 },
    &.{ 1, 5, 2, 3 },
    &.{ 1, 6, 2 },
    &.{ 1, 6, 3 },
    &.{ 1, 6, 2, 4 },
    &.{ 1, 9, 1 },
};

test "descriptor: every field the decoder reads, given with a wire type its declaration does not have, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The path of a message of each kind, and the numbers of the fields of it the decoder reads.
    const Case = struct { path: []const u32, numbers: []const u32 };
    const cases = [_]Case{
        .{ .path = &.{}, .numbers = &.{1} }, // FileDescriptorSet
        .{ .path = &.{1}, .numbers = &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 12 } }, // FileDescriptorProto
        .{ .path = &.{ 1, 4 }, .numbers = &.{ 1, 2, 3, 4, 6, 7 } }, // DescriptorProto
        .{ .path = &.{ 1, 4, 2 }, .numbers = &.{ 1, 2, 3, 4, 5, 6, 8 } }, // FieldDescriptorProto
        .{ .path = &.{ 1, 5 }, .numbers = &.{ 1, 2, 3 } }, // EnumDescriptorProto
        .{ .path = &.{ 1, 5, 2 }, .numbers = &.{ 1, 2, 3 } }, // EnumValueDescriptorProto
        .{ .path = &.{ 1, 6 }, .numbers = &.{ 1, 2, 3 } }, // ServiceDescriptorProto
        .{ .path = &.{ 1, 6, 2 }, .numbers = &.{ 1, 2, 3, 4, 5, 6 } }, // MethodDescriptorProto
        .{ .path = &.{ 1, 9 }, .numbers = &.{1} }, // SourceCodeInfo
        .{ .path = &.{ 1, 9, 1 }, .numbers = &.{ 1, 2, 3, 4, 6 } }, // SourceCodeInfo.Location
    };
    for (cases) |c| {
        for (c.numbers) |n| {
            // A fixed 32-bit value: no field of descriptor.proto the decoder reads has that wire type.
            const set = try at(a, c.path, try E.fixed32(a, n, 1));
            _ = descriptor.decodeSet(a, set) catch |err| {
                try t.expectEqual(error.WrongWireType, err);
                continue;
            };
            std.debug.print("field {d} at {any} was not refused\n", .{ n, c.path });
            return error.TestUnexpectedResult;
        }
    }
    // A string where a varint belongs, and a varint where a string or a message belongs.
    try t.expectError(error.WrongWireType, descriptor.decodeSet(a, try at(a, &.{ 1, 4, 2 }, try E.str(a, 3, "1"))));
    try t.expectError(error.WrongWireType, descriptor.decodeSet(a, try at(a, &.{1}, try E.int(a, 1, 1))));
    try t.expectError(error.WrongWireType, descriptor.decodeSet(a, try at(a, &.{1}, try E.int(a, 4, 1))));
}

test "descriptor: a message cut short is refused with the wire error, in every place a message is read from" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (every_message) |path| {
        // A tag with no value after it.
        _ = descriptor.decodeSet(a, try at(a, path, "\x08")) catch |err| {
            try t.expectEqual(error.TruncatedVarint, err);
            continue;
        };
        std.debug.print("a message at {any} cut short was not refused\n", .{path});
        return error.TestUnexpectedResult;
    }
    // A packed path whose last varint is cut short.
    try t.expectError(error.TruncatedVarint, descriptor.decodeSet(a, try at(a, &.{ 1, 9, 1 }, try E.str(a, 1, "\x04\x80"))));
    // A length past the end of a file.
    try t.expectError(error.LengthPastEnd, descriptor.decodeSet(a, "\x0a\x05\x0a\x01"));
}

test "descriptor: an int32 is the low 32 bits of its varint, a negative one included" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try descriptor.decodeSet(a, try at(a, &.{ 1, 4, 2 }, try E.cat(a, &.{
        try E.int32(a, 3, -2),
        try E.int(a, 4, 0x1_0000_0003),
    })));
    const f = set.files[0].messages[0].fields[0];
    try t.expectEqual(@as(i32, -2), f.number);
    try t.expectEqual(@as(i32, 3), f.label);
}

test "descriptor: two SourceCodeInfo fields are merged, a field given twice keeps its last value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try descriptor.decodeSet(a, try E.msg(a, 1, &.{
        try E.str(a, 1, "first.proto"),
        try E.msg(a, 9, &.{try E.msg(a, 1, &.{try E.packed32(a, 1, &.{2})})}),
        try E.msg(a, 9, &.{try E.msg(a, 1, &.{try E.packed32(a, 1, &.{12})})}),
        try E.str(a, 1, "last.proto"),
    }));
    const file = set.files[0];
    try t.expectEqualStrings("last.proto", file.name);
    try t.expectEqual(@as(usize, 2), file.locations.len);
    try t.expectEqualSlices(i32, &.{2}, file.locations[0].path);
    try t.expectEqualSlices(i32, &.{12}, file.locations[1].path);
    // An empty set is a set of no file.
    try t.expectEqual(@as(usize, 0), (try descriptor.decodeSet(a, "")).files.len);
}

/// A FileDescriptorSet { file { message_type { nested_type { ... } } } } with `messages` messages, one inside the other.
fn nested(a: Allocator, messages: usize) ![]u8 {
    var body: []const u8 = try E.str(a, 1, "M");
    for (1..messages) |_| body = try E.cat(a, &.{ try E.str(a, 1, "M"), try E.msg(a, 3, &.{body}) });
    return E.msg(a, 1, &.{try E.msg(a, 4, &.{body})});
}

test "descriptor: messages nested to depth 32 decode, to depth 33 are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The set is depth 1 and the file 2, so 30 messages reach depth 32.
    const set = try descriptor.decodeSet(a, try nested(a, 30));
    var m = set.files[0].messages[0];
    var depth: usize = 3;
    while (m.nested.len != 0) : (depth += 1) m = m.nested[0];
    try t.expectEqual(@as(usize, wire.max_depth), depth);
    try t.expectError(error.TooDeep, descriptor.decodeSet(a, try nested(a, 31)));
}

fn decodeAll(alloc: Allocator, bytes: []const u8) !void {
    _ = try descriptor.decodeSet(alloc, bytes);
}

test "descriptor: each allocation failing returns error.OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try E.everyAllocationFails(decodeAll, .{try S.bytes(a)});
    try E.everyAllocationFails(decodeAll, .{try everyKind(a)});
}
