// SPDX-License-Identifier: Apache-2.0
//! The JSON Schema of a message, by protobuf's canonical proto3 JSON mapping: what a request must hold and what a reply may hold when they
//! are written as JSON. One document per message and direction, in the dialect of https://json-schema.org/draft/2020-12/schema; the
//! mapping table is in tools/docs/README.md ("JSON Schema of a message"), one row per proto type, and this file follows it row by row.
//!
//! - A document is `$schema`, then the keys of the message's own schema, then `$defs`: every other message a `$ref` reaches, sorted by
//!   full name, each written once, so a recursive message is a `$ref` to its entry (or `#` for the root) and the walk ends.
//! - `input` (a request) closes every message object with `"additionalProperties": false`; `output` (a reply) never writes that key, so a
//!   newer server's added field still matches an older schema. A map, `Struct` and `Any` are objects whose names are data: never closed.
//! - A oneof is its members as optional properties and one `not` over every pair of them both `required`. A proto3 `optional` field is a
//!   oneof of one member and adds no pair.
//! - A field marked with the secret option (`Options.secret_option`, a bool extension of FieldOptions) is left out: not a property, not
//!   in a pair, its type not reached. `methodSchemas` excludes a method whose input or output reaches one, with the reason `secret_field`
//!   and the field's full name, and a method whose input or output is not a JSON object (a well-known type such as Timestamp) with
//!   `not_an_object`.
//!
//! Refused, never guessed at: a field type number protobuf does not define (`error.UnknownFieldType`); a map entry without its key or
//! value field, or with a key type a map cannot have (`error.BadMapEntry`); two fields of one message with the same JSON name
//! (`error.DuplicateJsonName`); a json_name, oneof_index, map_entry or secret option given with the wrong wire type
//! (`error.WrongWireType`).
//!
//! The output depends only on the pool: properties in declaration order, `$defs` sorted, no clock, path or hash-map order. Everything
//! is allocated from `alloc` and never freed one by one: give it an arena.

const std = @import("std");
const pool = @import("pool.zig");
const wire = @import("wire.zig");
const descriptor = @import("descriptor.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

/// The dialect every document names in `$schema`.
pub const dialect = "https://json-schema.org/draft/2020-12/schema";

pub const Error = Allocator.Error || error{ WrongWireType, UnknownFieldType, BadMapEntry, DuplicateJsonName };

/// Which side of a call the document describes.
pub const Direction = enum {
    /// A request: every message object is closed.
    input,
    /// A reply: no message object is closed.
    output,
};

pub const Options = struct {
    /// The number of the FieldOptions extension that marks a secret field (hostkeeper's `(hostkeeper.secret)` is 50000), or null when
    /// no field is secret.
    secret_option: ?u32 = null,
};

/// Why a method has no tool schemas.
pub const Reason = enum {
    /// Its input or output reaches a field marked secret.
    secret_field,
    /// Its input or output is a well-known type whose JSON is not an object.
    not_an_object,
};

pub const Exclusion = struct {
    reason: Reason,
    /// The full name of the secret field, or of the message that is not an object.
    element: []const u8,
};

pub const MethodSchemas = union(enum) {
    tool: struct { input: Value, output: Value },
    excluded: Exclusion,
};

// Field type numbers of FieldDescriptorProto.Type.
const t_double = 1;
const t_float = 2;
const t_int64 = 3;
const t_uint64 = 4;
const t_int32 = 5;
const t_fixed64 = 6;
const t_fixed32 = 7;
const t_bool = 8;
const t_string = 9;
const t_bytes = 12;
const t_uint32 = 13;
const t_sfixed32 = 15;
const t_sfixed64 = 16;
const t_sint32 = 17;
const t_sint64 = 18;

const repeated_label = 3;

// Field numbers in descriptor.proto that descriptor.zig keeps raw.
const json_name_field = 10;
const oneof_index_field = 9;
const map_entry_option = 7;

const signed64_pattern = "^-?[0-9]{1,19}$";
const unsigned64_pattern = "^[0-9]{1,20}$";
const signed32_key_pattern = "^-?[0-9]{1,10}$";
const unsigned32_key_pattern = "^[0-9]{1,10}$";
const bytes_pattern = "^[A-Za-z0-9+/_-]*={0,2}$";
const timestamp_pattern = "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$";
const duration_pattern = "^-?[0-9]{1,12}(\\.[0-9]{1,9})?s$";

/// The well-known types whose JSON is not that of an ordinary message.
const Special = enum { timestamp, duration, field_mask, @"struct", value, list_value, any };

const WellKnown = union(enum) {
    special: Special,
    /// A wrapper: the field type number of the scalar it wraps.
    wrapper: i32,
};

const well_known = [_]struct { name: []const u8, kind: WellKnown }{
    .{ .name = "google.protobuf.Timestamp", .kind = .{ .special = .timestamp } },
    .{ .name = "google.protobuf.Duration", .kind = .{ .special = .duration } },
    .{ .name = "google.protobuf.FieldMask", .kind = .{ .special = .field_mask } },
    .{ .name = "google.protobuf.Struct", .kind = .{ .special = .@"struct" } },
    .{ .name = "google.protobuf.Value", .kind = .{ .special = .value } },
    .{ .name = "google.protobuf.ListValue", .kind = .{ .special = .list_value } },
    .{ .name = "google.protobuf.Any", .kind = .{ .special = .any } },
    .{ .name = "google.protobuf.DoubleValue", .kind = .{ .wrapper = t_double } },
    .{ .name = "google.protobuf.FloatValue", .kind = .{ .wrapper = t_float } },
    .{ .name = "google.protobuf.Int64Value", .kind = .{ .wrapper = t_int64 } },
    .{ .name = "google.protobuf.UInt64Value", .kind = .{ .wrapper = t_uint64 } },
    .{ .name = "google.protobuf.Int32Value", .kind = .{ .wrapper = t_int32 } },
    .{ .name = "google.protobuf.UInt32Value", .kind = .{ .wrapper = t_uint32 } },
    .{ .name = "google.protobuf.BoolValue", .kind = .{ .wrapper = t_bool } },
    .{ .name = "google.protobuf.StringValue", .kind = .{ .wrapper = t_string } },
    .{ .name = "google.protobuf.BytesValue", .kind = .{ .wrapper = t_bytes } },
};

const null_value = "google.protobuf.NullValue";

fn wellKnown(full_name: []const u8) ?WellKnown {
    for (well_known) |w| if (std.mem.eql(u8, w.name, full_name)) return w.kind;
    return null;
}

/// Whether the JSON of message `m` is an object: an ordinary message, Struct or Any.
fn isObject(p: *const pool.Pool, m: u32) bool {
    const kind = wellKnown(p.messages[m].full_name) orelse return true;
    return switch (kind) {
        .special => |s| s == .@"struct" or s == .any,
        .wrapper => false,
    };
}

/// The schema document of message `message` (its index in `p.messages`) for `direction`.
pub fn messageSchema(alloc: Allocator, p: *const pool.Pool, message: u32, direction: Direction, options: Options) Error!Value {
    var g: Gen = .{ .alloc = alloc, .p = p, .options = options, .direction = direction, .root = message };
    g.reached = try alloc.alloc(bool, p.messages.len);
    @memset(g.reached, false);
    g.reached[message] = true;

    var entries: std.ArrayList(Entry) = .empty;
    try entries.append(alloc, .{ "$schema", Gen.str(dialect) });
    try g.fill(message, &entries);
    // Each entry may reach more messages: the queue grows while it is walked.
    var defs: std.ArrayList(Entry) = .empty;
    var i: usize = 0;
    while (i < g.queue.items.len) : (i += 1) {
        const m = g.queue.items[i];
        var body: std.ArrayList(Entry) = .empty;
        try g.fill(m, &body);
        try defs.append(alloc, .{ p.messages[m].full_name, try g.obj(body.items) });
    }
    if (defs.items.len != 0) {
        std.mem.sort(Entry, defs.items, {}, byKey);
        try entries.append(alloc, .{ "$defs", try g.obj(defs.items) });
    }
    return g.obj(entries.items);
}

fn byKey(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, a[0], b[0]);
}

/// The input and output documents of method `method` (its index in `p.methods`), or why it has none.
pub fn methodSchemas(alloc: Allocator, p: *const pool.Pool, method: u32, options: Options) Error!MethodSchemas {
    const m = p.methods[method];
    for ([_]u32{ m.input, m.output }) |root| {
        if (try secretField(alloc, p, root, options)) |f| return .{ .excluded = .{ .reason = .secret_field, .element = p.fields[f].full_name } };
        if (!isObject(p, root)) return .{ .excluded = .{ .reason = .not_an_object, .element = p.messages[root].full_name } };
    }
    return .{ .tool = .{
        .input = try messageSchema(alloc, p, m.input, .input, options),
        .output = try messageSchema(alloc, p, m.output, .output, options),
    } };
}

/// The first field marked secret that message `message` reaches (its index in `p.fields`), or null: the fields of the message in
/// declaration order, then those of each message they reach, breadth first.
pub fn secretField(alloc: Allocator, p: *const pool.Pool, message: u32, options: Options) Error!?u32 {
    const number = options.secret_option orelse return null;
    const seen = try alloc.alloc(bool, p.messages.len);
    @memset(seen, false);
    seen[message] = true;
    var queue: std.ArrayList(u32) = .empty;
    try queue.append(alloc, message);
    var i: usize = 0;
    while (i < queue.items.len) : (i += 1) {
        const m = queue.items[i];
        for (p.fields, 0..) |f, k| {
            if (!std.meta.eql(f.parent, @as(?u32, m))) continue;
            if (try flag(f.desc.options.get(number))) return @intCast(k);
            const ref = f.type_ref orelse continue;
            if (ref.kind != .message) continue;
            const was = &seen[ref.index];
            if (was.*) continue;
            was.* = true;
            try queue.append(alloc, ref.index);
        }
    }
    return null;
}

/// Writes `v` as JSON, two spaces to a level: the bytes a golden file is compared with.
pub fn toJson(alloc: Allocator, v: Value) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(alloc, v, .{ .whitespace = .indent_2 });
}

/// The last field `number` of `fields` (fields descriptor.zig keeps raw), or null.
fn raw(fields: []const wire.Field, number: u32) ?wire.Value {
    var i = fields.len;
    while (i > 0) {
        i -= 1;
        if (fields[i].number == number) return fields[i].value;
    }
    return null;
}

/// A bool option: false when absent.
fn flag(f: ?wire.Field) Error!bool {
    const field = f orelse return false;
    return switch (field.value) {
        .varint => |v| v != 0,
        else => error.WrongWireType,
    };
}

/// The JSON name of field `d`: its json_name, else protobuf's lowerCamelCase of its name.
fn jsonName(alloc: Allocator, d: *const descriptor.Field) Error![]const u8 {
    if (raw(d.unknown, json_name_field)) |v| return switch (v) {
        .len => |b| b,
        else => error.WrongWireType,
    };
    var out: std.ArrayList(u8) = .empty;
    var upper = false;
    for (d.name) |c| {
        if (c == '_') {
            upper = true;
        } else {
            try out.append(alloc, if (upper) std.ascii.toUpper(c) else c);
            upper = false;
        }
    }
    return out.items;
}

/// The oneof field `d` is a member of, or null.
fn oneofIndex(d: *const descriptor.Field) Error!?u64 {
    const v = raw(d.unknown, oneof_index_field) orelse return null;
    return switch (v) {
        .varint => |n| n,
        else => error.WrongWireType,
    };
}

const Member = struct { oneof: u64, name: []const u8 };

/// A key and its value, as an object is built from them.
const Entry = struct { []const u8, Value };

const Gen = struct {
    alloc: Allocator,
    p: *const pool.Pool,
    options: Options,
    direction: Direction,
    root: u32,
    /// The messages given a `$defs` entry, and the root.
    reached: []bool = &.{},
    /// The messages to write into `$defs`, in the order first reached.
    queue: std.ArrayList(u32) = .empty,

    fn str(s: []const u8) Value {
        return .{ .string = s };
    }

    /// The object of `entries`, in their order. The map is sized once, so only that one allocation can fail.
    fn obj(self: *Gen, entries: []const Entry) Error!Value {
        var o = ObjectMap.init(self.alloc);
        try o.ensureTotalCapacity(entries.len);
        for (entries) |e| o.putAssumeCapacity(e[0], e[1]);
        return .{ .object = o };
    }

    /// `{"type": t}`.
    fn typed(self: *Gen, t: []const u8) Error!Value {
        return self.obj(&.{.{ "type", str(t) }});
    }

    fn strings(self: *Gen, items: []const []const u8) Error!Value {
        var a = std.json.Array.init(self.alloc);
        try a.ensureTotalCapacity(items.len);
        for (items) |s| a.appendAssumeCapacity(str(s));
        return .{ .array = a };
    }

    fn integer(self: *Gen, min: i64, max: i64) Error!Value {
        return self.obj(&.{ .{ "type", str("integer") }, .{ "minimum", .{ .integer = min } }, .{ "maximum", .{ .integer = max } } });
    }

    /// `{"pattern": pat}`, after `"type": t` when `t` is given.
    fn pattern(self: *Gen, t: ?[]const u8, pat: []const u8) Error!Value {
        if (t) |ty| return self.obj(&.{ .{ "type", str(ty) }, .{ "pattern", str(pat) } });
        return self.obj(&.{.{ "pattern", str(pat) }});
    }

    /// The entries of message `m`'s schema, added to `out`: an ordinary message's object, or a well-known type's row.
    fn fill(self: *Gen, m: u32, out: *std.ArrayList(Entry)) Error!void {
        if (wellKnown(self.p.messages[m].full_name)) |kind| {
            const v = try self.wellKnownSchema(kind);
            var it = v.object.iterator();
            while (it.next()) |e| try out.append(self.alloc, .{ e.key_ptr.*, e.value_ptr.* });
            return;
        }
        try out.append(self.alloc, .{ "type", str("object") });
        var props = ObjectMap.init(self.alloc);
        var members: std.ArrayList(Member) = .empty;
        for (self.p.fields) |*f| {
            if (!std.meta.eql(f.parent, @as(?u32, m))) continue;
            if (self.options.secret_option) |n| if (try flag(f.desc.options.get(n))) continue;
            const name = try jsonName(self.alloc, f.desc);
            const slot = try props.getOrPut(name);
            if (slot.found_existing) return error.DuplicateJsonName;
            slot.value_ptr.* = try self.field(f);
            if (try oneofIndex(f.desc)) |k| try members.append(self.alloc, .{ .oneof = k, .name = name });
        }
        if (props.count() != 0) try out.append(self.alloc, .{ "properties", .{ .object = props } });
        var pairs = std.json.Array.init(self.alloc);
        for (members.items, 0..) |a, i| for (members.items[i + 1 ..]) |b| {
            if (a.oneof != b.oneof) continue;
            try pairs.append(try self.obj(&.{.{ "required", try self.strings(&.{ a.name, b.name }) }}));
        };
        if (pairs.items.len != 0) try out.append(self.alloc, .{ "not", try self.obj(&.{.{ "anyOf", .{ .array = pairs } }}) });
        if (self.direction == .input) try out.append(self.alloc, .{ "additionalProperties", .{ .bool = false } });
    }

    /// The schema of a well-known type, as an object.
    fn wellKnownSchema(self: *Gen, kind: WellKnown) Error!Value {
        const special = switch (kind) {
            .wrapper => |t| return self.scalar(t),
            .special => |sp| sp,
        };
        return switch (special) {
            .timestamp => self.obj(&.{ .{ "type", str("string") }, .{ "format", str("date-time") }, .{ "pattern", str(timestamp_pattern) } }),
            .duration => self.pattern("string", duration_pattern),
            .field_mask => self.typed("string"),
            .@"struct" => self.typed("object"),
            .value => self.obj(&.{}),
            .list_value => self.typed("array"),
            .any => self.obj(&.{
                .{ "type", str("object") },
                .{ "properties", try self.obj(&.{.{ "@type", try self.typed("string") }}) },
                .{ "required", try self.strings(&.{"@type"}) },
            }),
        };
    }

    /// The schema of a scalar of field type `t`.
    fn scalar(self: *Gen, t: i32) Error!Value {
        return switch (t) {
            t_double, t_float => blk: {
                var any = std.json.Array.init(self.alloc);
                try any.ensureTotalCapacity(2);
                any.appendAssumeCapacity(try self.typed("number"));
                any.appendAssumeCapacity(try self.obj(&.{.{ "enum", try self.strings(&.{ "NaN", "Infinity", "-Infinity" }) }}));
                break :blk self.obj(&.{.{ "anyOf", .{ .array = any } }});
            },
            t_int32, t_sint32, t_sfixed32 => self.integer(std.math.minInt(i32), std.math.maxInt(i32)),
            t_uint32, t_fixed32 => self.integer(0, std.math.maxInt(u32)),
            t_int64, t_sint64, t_sfixed64 => self.pattern("string", signed64_pattern),
            t_uint64, t_fixed64 => self.pattern("string", unsigned64_pattern),
            t_bool => self.typed("boolean"),
            t_string => self.typed("string"),
            t_bytes => self.obj(&.{ .{ "type", str("string") }, .{ "contentEncoding", str("base64") }, .{ "pattern", str(bytes_pattern) } }),
            else => error.UnknownFieldType,
        };
    }

    /// The schema of a map key of field type `t`, or null for a string key.
    fn mapKey(self: *Gen, t: i32) Error!?Value {
        return switch (t) {
            t_string => null,
            t_bool => try self.obj(&.{.{ "enum", try self.strings(&.{ "true", "false" }) }}),
            t_int32, t_sint32, t_sfixed32 => try self.pattern(null, signed32_key_pattern),
            t_uint32, t_fixed32 => try self.pattern(null, unsigned32_key_pattern),
            t_int64, t_sint64, t_sfixed64 => try self.pattern(null, signed64_pattern),
            t_uint64, t_fixed64 => try self.pattern(null, unsigned64_pattern),
            else => error.BadMapEntry,
        };
    }

    /// The schema of field `f` as a property: its value, an array of them, or a map.
    fn field(self: *Gen, f: *const pool.Field) Error!Value {
        if (f.desc.label != repeated_label) return self.single(f);
        if (try self.mapEntry(f)) |entry| return self.map(entry);
        return self.obj(&.{ .{ "type", str("array") }, .{ "items", try self.single(f) } });
    }

    /// The entry message of `f` when it is a map field (a repeated message field whose message has map_entry set), else null.
    fn mapEntry(self: *Gen, f: *const pool.Field) Error!?u32 {
        const ref = f.type_ref orelse return null;
        if (ref.kind != .message) return null;
        const entry = self.p.messages[ref.index].desc;
        if (!try flag(entry.options.get(map_entry_option))) return null;
        return ref.index;
    }

    /// The schema of one value of field `f`.
    fn single(self: *Gen, f: *const pool.Field) Error!Value {
        const ref = f.type_ref orelse return self.scalar(f.desc.field_type);
        if (ref.kind == .@"enum") return self.enumSchema(ref.index);
        return self.messageRef(ref.index);
    }

    /// A map whose entry message is `entry`.
    fn map(self: *Gen, entry: u32) Error!Value {
        var key: ?*const pool.Field = null;
        var value: ?*const pool.Field = null;
        for (self.p.fields) |*f| {
            if (!std.meta.eql(f.parent, @as(?u32, entry))) continue;
            if (f.desc.number == 1) key = f;
            if (f.desc.number == 2) value = f;
        }
        const k = key orelse return error.BadMapEntry;
        const v = value orelse return error.BadMapEntry;
        const names = try self.mapKey(k.desc.field_type);
        const values = try self.single(v);
        if (names) |n| return self.obj(&.{ .{ "type", str("object") }, .{ "propertyNames", n }, .{ "additionalProperties", values } });
        return self.obj(&.{ .{ "type", str("object") }, .{ "additionalProperties", values } });
    }

    fn enumSchema(self: *Gen, e: u32) Error!Value {
        const en = self.p.enums[e];
        if (std.mem.eql(u8, en.full_name, null_value)) return self.typed("null");
        var names: std.ArrayList([]const u8) = .empty;
        for (en.desc.values) |v| {
            if (!std.mem.endsWith(u8, v.name, "_UNSPECIFIED")) try names.append(self.alloc, v.name);
        }
        return self.obj(&.{ .{ "type", str("string") }, .{ "enum", try self.strings(names.items) } });
    }

    /// A reference to message `m`: a well-known type in place, `#` for the root, else its `$defs` entry (queued when first reached).
    fn messageRef(self: *Gen, m: u32) Error!Value {
        if (wellKnown(self.p.messages[m].full_name)) |kind| return self.wellKnownSchema(kind);
        if (m == self.root) return self.obj(&.{.{ "$ref", str("#") }});
        if (!self.reached[m]) {
            self.reached[m] = true;
            try self.queue.append(self.alloc, m);
        }
        return self.obj(&.{.{ "$ref", str(try std.mem.concat(self.alloc, u8, &.{ "#/$defs/", self.p.messages[m].full_name })) }});
    }
};
