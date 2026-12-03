// SPDX-License-Identifier: Apache-2.0
//! The part of google/protobuf/descriptor.proto protodoc reads, decoded from the bytes of a FileDescriptorSet (wire.zig).
//!
//! Decoded: the files, their package, dependencies and syntax; messages (fields, nested messages and enums, extensions); enums and
//! their values; services and methods; the source code info (each location's path, span and comments). Every other field of these
//! messages (reserved ranges, oneof declarations, json names, ...) is kept as it was, a raw span in `unknown`. Every options message
//! is kept whole as its raw fields (`Options`): a custom option is an extension field of it, unknown to any decoder of descriptor.proto,
//! and `Options.get` finds one by number.
//!
//! A field the decoder reads with a wire type its declaration does not have is refused (`error.WrongWireType`), never guessed at. An
//! int32 is read as protobuf reads it: the low 32 bits of the varint. A field given twice keeps the last value, a repeated field every
//! value in order, as protobuf does. A path or span of a location is read packed or not.
//!
//! Nothing is copied: names and comments point into the bytes given to `decodeSet`, which must outlive the result. The lists are
//! allocated from `alloc` and never freed one by one: give it an arena.

const std = @import("std");
const wire = @import("wire.zig");
const Allocator = std.mem.Allocator;

pub const Error = wire.Error || Allocator.Error || error{WrongWireType};

/// An options message (FileOptions, MessageOptions, FieldOptions, ...): all of its fields, raw.
pub const Options = struct {
    fields: []const wire.Field = &.{},

    /// The field `number` of the options (an extension number for a custom option), the last when it is given more than once.
    pub fn get(self: Options, number: u32) ?wire.Field {
        var i = self.fields.len;
        while (i > 0) {
            i -= 1;
            if (self.fields[i].number == number) return self.fields[i];
        }
        return null;
    }
};

/// FieldDescriptorProto: a field of a message, or an extension.
pub const Field = struct {
    name: []const u8 = "",
    number: i32 = 0,
    /// 1 optional, 2 required, 3 repeated.
    label: i32 = 0,
    /// FieldDescriptorProto.type, the Type number: 11 message, 14 enum, 10 group, others scalar; 0 when not given.
    field_type: i32 = 0,
    /// The full name of the message or enum type, with a leading dot; "" for a scalar.
    type_name: []const u8 = "",
    /// For an extension, the full name of the message it extends.
    extendee: []const u8 = "",
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// EnumValueDescriptorProto.
pub const EnumValue = struct {
    name: []const u8 = "",
    number: i32 = 0,
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// EnumDescriptorProto.
pub const Enum = struct {
    name: []const u8 = "",
    values: []const EnumValue = &.{},
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// DescriptorProto.
pub const Message = struct {
    name: []const u8 = "",
    fields: []const Field = &.{},
    nested: []const Message = &.{},
    enums: []const Enum = &.{},
    extensions: []const Field = &.{},
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// MethodDescriptorProto.
pub const Method = struct {
    name: []const u8 = "",
    input_type: []const u8 = "",
    output_type: []const u8 = "",
    client_streaming: bool = false,
    server_streaming: bool = false,
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// ServiceDescriptorProto.
pub const Service = struct {
    name: []const u8 = "",
    methods: []const Method = &.{},
    options: Options = .{},
    unknown: []const wire.Field = &.{},
};

/// SourceCodeInfo.Location: the comments of the element `path` names (comments.zig).
pub const Location = struct {
    path: []const i32 = &.{},
    span: []const i32 = &.{},
    leading: []const u8 = "",
    trailing: []const u8 = "",
    detached: []const []const u8 = &.{},
    unknown: []const wire.Field = &.{},
};

/// FileDescriptorProto.
pub const File = struct {
    name: []const u8 = "",
    package: []const u8 = "",
    dependencies: []const []const u8 = &.{},
    messages: []const Message = &.{},
    enums: []const Enum = &.{},
    services: []const Service = &.{},
    extensions: []const Field = &.{},
    options: Options = .{},
    /// SourceCodeInfo.location, in order.
    locations: []const Location = &.{},
    /// The fields of SourceCodeInfo other than its locations.
    source_unknown: []const wire.Field = &.{},
    syntax: []const u8 = "",
    unknown: []const wire.Field = &.{},
};

/// FileDescriptorSet.
pub const Set = struct {
    files: []const File = &.{},
    unknown: []const wire.Field = &.{},
};

/// The set whose bytes are `bytes`.
pub fn decodeSet(alloc: Allocator, bytes: []const u8) Error!Set {
    var r = wire.Reader.init(bytes);
    var files: std.ArrayList(File) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => try files.append(alloc, try decodeFile(alloc, try sub(r, f))),
        else => try unknown.append(alloc, f),
    };
    return .{ .files = files.items, .unknown = unknown.items };
}

/// The reader of the message `f` holds, nested in `r`'s.
fn sub(r: wire.Reader, f: wire.Field) Error!wire.Reader {
    return r.sub(try lenOf(f));
}

fn lenOf(f: wire.Field) Error![]const u8 {
    return switch (f.value) {
        .len => |b| b,
        else => error.WrongWireType,
    };
}

fn int(f: wire.Field) Error!u64 {
    return switch (f.value) {
        .varint => |v| v,
        else => error.WrongWireType,
    };
}

fn int32(f: wire.Field) Error!i32 {
    return @bitCast(@as(u32, @truncate(try int(f))));
}

/// The int32 values of a repeated field, packed (one length-delimited field) or not (one varint field each).
fn int32s(alloc: Allocator, list: *std.ArrayList(i32), f: wire.Field) Error!void {
    switch (f.value) {
        .varint => |v| try list.append(alloc, @bitCast(@as(u32, @truncate(v)))),
        .len => |b| {
            var pos: usize = 0;
            while (pos < b.len) try list.append(alloc, @bitCast(@as(u32, @truncate(try wire.varint(b, &pos)))));
        },
        else => return error.WrongWireType,
    }
}

fn decodeOptions(r: wire.Reader, f: wire.Field, alloc: Allocator) Error!Options {
    var o = try sub(r, f);
    var fields: std.ArrayList(wire.Field) = .empty;
    while (try o.next()) |g| try fields.append(alloc, g);
    return .{ .fields = fields.items };
}

fn decodeFile(alloc: Allocator, r0: wire.Reader) Error!File {
    var r = r0;
    var file: File = .{};
    var dependencies: std.ArrayList([]const u8) = .empty;
    var messages: std.ArrayList(Message) = .empty;
    var enums: std.ArrayList(Enum) = .empty;
    var services: std.ArrayList(Service) = .empty;
    var extensions: std.ArrayList(Field) = .empty;
    var locations: std.ArrayList(Location) = .empty;
    var source_unknown: std.ArrayList(wire.Field) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => file.name = try lenOf(f),
        2 => file.package = try lenOf(f),
        3 => try dependencies.append(alloc, try lenOf(f)),
        4 => try messages.append(alloc, try decodeMessage(alloc, try sub(r, f))),
        5 => try enums.append(alloc, try decodeEnum(alloc, try sub(r, f))),
        6 => try services.append(alloc, try decodeService(alloc, try sub(r, f))),
        7 => try extensions.append(alloc, try decodeField(alloc, try sub(r, f))),
        8 => file.options = try decodeOptions(r, f, alloc),
        9 => try decodeSourceInfo(alloc, try sub(r, f), &locations, &source_unknown),
        12 => file.syntax = try lenOf(f),
        else => try unknown.append(alloc, f),
    };
    file.dependencies = dependencies.items;
    file.messages = messages.items;
    file.enums = enums.items;
    file.services = services.items;
    file.extensions = extensions.items;
    file.locations = locations.items;
    file.source_unknown = source_unknown.items;
    file.unknown = unknown.items;
    return file;
}

fn decodeMessage(alloc: Allocator, r0: wire.Reader) Error!Message {
    var r = r0;
    var m: Message = .{};
    var fields: std.ArrayList(Field) = .empty;
    var nested: std.ArrayList(Message) = .empty;
    var enums: std.ArrayList(Enum) = .empty;
    var extensions: std.ArrayList(Field) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => m.name = try lenOf(f),
        2 => try fields.append(alloc, try decodeField(alloc, try sub(r, f))),
        3 => try nested.append(alloc, try decodeMessage(alloc, try sub(r, f))),
        4 => try enums.append(alloc, try decodeEnum(alloc, try sub(r, f))),
        6 => try extensions.append(alloc, try decodeField(alloc, try sub(r, f))),
        7 => m.options = try decodeOptions(r, f, alloc),
        else => try unknown.append(alloc, f),
    };
    m.fields = fields.items;
    m.nested = nested.items;
    m.enums = enums.items;
    m.extensions = extensions.items;
    m.unknown = unknown.items;
    return m;
}

fn decodeField(alloc: Allocator, r0: wire.Reader) Error!Field {
    var r = r0;
    var d: Field = .{};
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => d.name = try lenOf(f),
        2 => d.extendee = try lenOf(f),
        3 => d.number = try int32(f),
        4 => d.label = try int32(f),
        5 => d.field_type = try int32(f),
        6 => d.type_name = try lenOf(f),
        8 => d.options = try decodeOptions(r, f, alloc),
        else => try unknown.append(alloc, f),
    };
    d.unknown = unknown.items;
    return d;
}

fn decodeEnum(alloc: Allocator, r0: wire.Reader) Error!Enum {
    var r = r0;
    var e: Enum = .{};
    var values: std.ArrayList(EnumValue) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => e.name = try lenOf(f),
        2 => try values.append(alloc, try decodeEnumValue(alloc, try sub(r, f))),
        3 => e.options = try decodeOptions(r, f, alloc),
        else => try unknown.append(alloc, f),
    };
    e.values = values.items;
    e.unknown = unknown.items;
    return e;
}

fn decodeEnumValue(alloc: Allocator, r0: wire.Reader) Error!EnumValue {
    var r = r0;
    var v: EnumValue = .{};
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => v.name = try lenOf(f),
        2 => v.number = try int32(f),
        3 => v.options = try decodeOptions(r, f, alloc),
        else => try unknown.append(alloc, f),
    };
    v.unknown = unknown.items;
    return v;
}

fn decodeService(alloc: Allocator, r0: wire.Reader) Error!Service {
    var r = r0;
    var s: Service = .{};
    var methods: std.ArrayList(Method) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => s.name = try lenOf(f),
        2 => try methods.append(alloc, try decodeMethod(alloc, try sub(r, f))),
        3 => s.options = try decodeOptions(r, f, alloc),
        else => try unknown.append(alloc, f),
    };
    s.methods = methods.items;
    s.unknown = unknown.items;
    return s;
}

fn decodeMethod(alloc: Allocator, r0: wire.Reader) Error!Method {
    var r = r0;
    var m: Method = .{};
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => m.name = try lenOf(f),
        2 => m.input_type = try lenOf(f),
        3 => m.output_type = try lenOf(f),
        4 => m.options = try decodeOptions(r, f, alloc),
        5 => m.client_streaming = try int(f) != 0,
        6 => m.server_streaming = try int(f) != 0,
        else => try unknown.append(alloc, f),
    };
    m.unknown = unknown.items;
    return m;
}

/// SourceCodeInfo: its locations are added to `locations` and its other fields to `unknown` (a file may give the field more than once;
/// protobuf merges them).
fn decodeSourceInfo(alloc: Allocator, r0: wire.Reader, locations: *std.ArrayList(Location), unknown: *std.ArrayList(wire.Field)) Error!void {
    var r = r0;
    while (try r.next()) |f| switch (f.number) {
        1 => try locations.append(alloc, try decodeLocation(alloc, try sub(r, f))),
        else => try unknown.append(alloc, f),
    };
}

fn decodeLocation(alloc: Allocator, r0: wire.Reader) Error!Location {
    var r = r0;
    var l: Location = .{};
    var path: std.ArrayList(i32) = .empty;
    var span: std.ArrayList(i32) = .empty;
    var detached: std.ArrayList([]const u8) = .empty;
    var unknown: std.ArrayList(wire.Field) = .empty;
    while (try r.next()) |f| switch (f.number) {
        1 => try int32s(alloc, &path, f),
        2 => try int32s(alloc, &span, f),
        3 => l.leading = try lenOf(f),
        4 => l.trailing = try lenOf(f),
        6 => try detached.append(alloc, try lenOf(f)),
        else => try unknown.append(alloc, f),
    };
    l.path = path.items;
    l.span = span.items;
    l.detached = detached.items;
    l.unknown = unknown.items;
    return l;
}
