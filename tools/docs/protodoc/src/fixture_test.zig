// SPDX-License-Identifier: Apache-2.0
//! The descriptor set of the JSON Schema tests (schema_test.zig), written in code with the encoder (encode_test.zig): one field for each
//! row of the mapping table (tools/docs/README.md, "JSON Schema of a message"), recursion, oneofs and secret fields. It stands for:
//!
//!     // google/protobuf/well_known.proto: the well-known messages, declared without fields (the mapping goes by full name).
//!     syntax = "proto3";
//!     package google.protobuf;
//!     message Timestamp {}  message Duration {}  message DoubleValue {}  message FloatValue {}  message Int64Value {}
//!     message UInt64Value {}  message Int32Value {}  message UInt32Value {}  message BoolValue {}  message StringValue {}
//!     message BytesValue {}  message FieldMask {}  message Struct {}  message Value {}  message ListValue {}  message Any {}
//!     message Empty {}
//!     enum NullValue { NULL_VALUE = 0; }
//!
//!     // fixture/v1/rows.proto
//!     syntax = "proto3";
//!     package fixture.v1;
//!     enum Color { COLOR_UNSPECIFIED = 0; COLOR_RED = 1; COLOR_GREEN = 2; }
//!     message Leaf { string note = 1; }
//!     message Rows {                       // one field for each row: `rows` below, in order, numbered from 1
//!       double f_double = 1; ... map<string, Leaf> f_map_string = 22; ... oneof pick { string f_one_a = 36; int64 f_one_b = 37; }
//!       ... string f_json_name = 55 [json_name = "customName"]; string snake_2_x = 56; string f_secret = 57 [(hostkeeper.secret) = true];
//!     }
//!     message Tree { string name = 1; repeated Tree children = 2; Branch branch = 3; }
//!     message Branch { Tree tree = 1; repeated Branch more = 2; }
//!     message Choice {
//!       oneof kind { string a = 1; int32 b = 2; Leaf c = 3; }
//!       oneof other { bool x = 4; bool y = 5; }
//!       optional string z = 6;
//!       string plain = 7;
//!     }
//!
//!     // fixture/v1/auth.proto
//!     syntax = "proto3";
//!     package fixture.v1;
//!     message LoginRequest { string user = 1; string password = 2 [(hostkeeper.secret) = true]; }
//!     message Wrapper { Leaf leaf = 1; map<string, LoginRequest> logins = 2; }
//!     message LoginReply { string user = 1; bytes token = 2 [(hostkeeper.secret) = true]; }
//!     message Shown { string user = 1; string pin = 2 [(hostkeeper.secret) = false]; }
//!     service Auth {
//!       rpc Login(LoginRequest) returns (Leaf);                       // excluded: secret_field, the input's own field
//!       rpc Nested(Wrapper) returns (Leaf);                           // excluded: secret_field, reached through a map value
//!       rpc Whoami(google.protobuf.Empty) returns (LoginReply);       // excluded: secret_field, in the output
//!       rpc Plain(Leaf) returns (Shown);                              // a tool: the option set to false is no secret
//!       rpc Clock(Leaf) returns (google.protobuf.Timestamp);          // excluded: not_an_object
//!       rpc Count(google.protobuf.Int32Value) returns (Leaf);         // excluded: not_an_object (a wrapper)
//!       rpc Bag(google.protobuf.Struct) returns (google.protobuf.Any); // a tool: both are JSON objects
//!     }
//!
//! No field has a json_name except f_json_name: every other JSON name is computed, as for a descriptor set written without them. The
//! test at the end checks the counts of the pool against a table written by hand.

const std = @import("std");
const E = @import("encode_test.zig");
const descriptor = @import("descriptor.zig");
const pool = @import("pool.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The FieldOptions extension the fixture marks secret fields with: hostkeeper's `(hostkeeper.secret)`.
pub const secret_option: u32 = 50000;

// FieldDescriptorProto.Type and Label.
pub const Type = enum(i32) {
    double = 1,
    float = 2,
    int64 = 3,
    uint64 = 4,
    int32 = 5,
    fixed64 = 6,
    fixed32 = 7,
    bool = 8,
    string = 9,
    group = 10,
    message = 11,
    bytes = 12,
    uint32 = 13,
    @"enum" = 14,
    sfixed32 = 15,
    sfixed64 = 16,
    sint32 = 17,
    sint64 = 18,
};
pub const optional_label = 1;
pub const repeated_label = 3;

/// A field of a fixture message.
pub const F = struct {
    name: []const u8,
    ty: Type,
    type_name: []const u8 = "",
    repeated: bool = false,
    /// A map: the key type (the entry message is made from the field's name, and `ty`/`type_name` are the value's).
    map_key: ?Type = null,
    oneof: ?u32 = null,
    json_name: ?[]const u8 = null,
    /// The secret option: absent, true or false.
    secret: ?bool = null,
    proto3_optional: bool = false,
};

/// The FieldDescriptorProto body of `f`, numbered `number`; `type_name` overrides the field's own (a map's entry).
pub fn field(a: Allocator, f: F, number: i32, ty: Type, type_name: []const u8, label: i32) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, f.name));
    try parts.append(a, try E.int32(a, 3, number));
    try parts.append(a, try E.int32(a, 4, label));
    try parts.append(a, try E.int32(a, 5, @intFromEnum(ty)));
    if (type_name.len != 0) try parts.append(a, try E.str(a, 6, type_name));
    if (f.secret) |s| try parts.append(a, try E.msg(a, 8, &.{try E.int(a, secret_option, @intFromBool(s))}));
    if (f.oneof) |k| try parts.append(a, try E.int(a, 9, k));
    if (f.json_name) |j| try parts.append(a, try E.str(a, 10, j));
    if (f.proto3_optional) try parts.append(a, try E.int(a, 17, 1));
    return E.cat(a, parts.items);
}

/// protoc's name of a map field's entry message: the field name in CamelCase, then "Entry" (`f_map_string` -> `FMapStringEntry`).
pub fn entryName(a: Allocator, field_name: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var upper = true;
    for (field_name) |c| {
        if (c == '_') {
            upper = true;
            continue;
        }
        try out.append(a, if (upper) std.ascii.toUpper(c) else c);
        upper = false;
    }
    try out.appendSlice(a, "Entry");
    return out.items;
}

/// A DescriptorProto body named `name` (full name `full`) with `fields` numbered from 1, the map entries they need as nested messages,
/// and the oneof declarations `oneofs`.
pub fn message(a: Allocator, name: []const u8, full: []const u8, fields: []const F, oneofs: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (fields, 1..) |f, n| {
        const number: i32 = @intCast(n);
        if (f.map_key) |key| {
            const entry = try entryName(a, f.name);
            const entry_full = try std.mem.concat(a, u8, &.{ ".", full, ".", entry });
            try parts.append(a, try E.msg(a, 2, &.{try field(a, f, number, .message, entry_full, repeated_label)}));
            try parts.append(a, try E.msg(a, 3, &.{try mapEntry(a, entry, key, f.ty, f.type_name)}));
        } else {
            const label: i32 = if (f.repeated) repeated_label else optional_label;
            try parts.append(a, try E.msg(a, 2, &.{try field(a, f, number, f.ty, f.type_name, label)}));
        }
    }
    for (oneofs) |o| try parts.append(a, try E.msg(a, 8, &.{try E.str(a, 1, o)}));
    return E.cat(a, parts.items);
}

/// A map entry message: `key = 1`, `value = 2`, and MessageOptions.map_entry (7) set.
pub fn mapEntry(a: Allocator, name: []const u8, key: Type, value: Type, value_type_name: []const u8) ![]u8 {
    return E.cat(a, &.{
        try E.str(a, 1, name),
        try E.msg(a, 2, &.{try field(a, .{ .name = "key", .ty = key }, 1, key, "", optional_label)}),
        try E.msg(a, 2, &.{try field(a, .{ .name = "value", .ty = value }, 2, value, value_type_name, optional_label)}),
        try E.msg(a, 7, &.{try E.int(a, 7, 1)}),
    });
}

/// An EnumDescriptorProto body with the values `names`, numbered from 0.
pub fn enumOf(a: Allocator, name: []const u8, names: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (names, 0..) |v, i| try parts.append(a, try E.msg(a, 2, &.{ try E.str(a, 1, v), try E.int32(a, 2, @intCast(i)) }));
    return E.cat(a, parts.items);
}

/// A FileDescriptorProto field (number 1 of the set) of `name` and `package`, holding `body` (its messages, enums and services).
pub fn file(a: Allocator, name: []const u8, package: []const u8, body: []const []const u8) ![]u8 {
    return E.msg(a, 1, &.{
        try E.str(a, 1, name),
        try E.str(a, 2, package),
        try E.cat(a, body),
        try E.str(a, 12, "proto3"),
    });
}

/// The well-known messages, in the order of google/protobuf/well_known.proto above.
pub const well_known = [_][]const u8{
    "Timestamp",   "Duration",  "DoubleValue", "FloatValue", "Int64Value", "UInt64Value", "Int32Value", "UInt32Value", "BoolValue",
    "StringValue", "BytesValue", "FieldMask",  "Struct",     "Value",      "ListValue",   "Any",        "Empty",
};

fn wellKnownFile(a: Allocator) ![]u8 {
    var body: std.ArrayList([]const u8) = .empty;
    for (well_known) |m| try body.append(a, try E.msg(a, 4, &.{try E.str(a, 1, m)}));
    try body.append(a, try E.msg(a, 5, &.{try enumOf(a, "NullValue", &.{"NULL_VALUE"})}));
    return file(a, "google/protobuf/well_known.proto", "google.protobuf", body.items);
}

const leaf = ".fixture.v1.Leaf";
const wkt = ".google.protobuf.";

/// The fields of Rows, numbered from 1 in this order: one for each row of the mapping table.
pub const rows = [_]F{
    .{ .name = "f_double", .ty = .double },
    .{ .name = "f_float", .ty = .float },
    .{ .name = "f_int32", .ty = .int32 },
    .{ .name = "f_sint32", .ty = .sint32 },
    .{ .name = "f_sfixed32", .ty = .sfixed32 },
    .{ .name = "f_uint32", .ty = .uint32 },
    .{ .name = "f_fixed32", .ty = .fixed32 },
    .{ .name = "f_int64", .ty = .int64 },
    .{ .name = "f_sint64", .ty = .sint64 },
    .{ .name = "f_sfixed64", .ty = .sfixed64 },
    .{ .name = "f_uint64", .ty = .uint64 },
    .{ .name = "f_fixed64", .ty = .fixed64 },
    .{ .name = "f_bool", .ty = .bool },
    .{ .name = "f_string", .ty = .string },
    .{ .name = "f_bytes", .ty = .bytes },
    .{ .name = "f_enum", .ty = .@"enum", .type_name = ".fixture.v1.Color" },
    .{ .name = "f_null", .ty = .@"enum", .type_name = wkt ++ "NullValue" },
    .{ .name = "f_message", .ty = .message, .type_name = leaf },
    .{ .name = "f_self", .ty = .message, .type_name = ".fixture.v1.Rows" },
    .{ .name = "f_repeated", .ty = .string, .repeated = true },
    .{ .name = "f_repeated_message", .ty = .message, .type_name = leaf, .repeated = true },
    .{ .name = "f_map_string", .ty = .message, .type_name = leaf, .map_key = .string },
    .{ .name = "f_map_bool", .ty = .string, .map_key = .bool },
    .{ .name = "f_map_int32", .ty = .string, .map_key = .int32 },
    .{ .name = "f_map_sint32", .ty = .string, .map_key = .sint32 },
    .{ .name = "f_map_sfixed32", .ty = .string, .map_key = .sfixed32 },
    .{ .name = "f_map_uint32", .ty = .string, .map_key = .uint32 },
    .{ .name = "f_map_fixed32", .ty = .string, .map_key = .fixed32 },
    .{ .name = "f_map_int64", .ty = .string, .map_key = .int64 },
    .{ .name = "f_map_sint64", .ty = .string, .map_key = .sint64 },
    .{ .name = "f_map_sfixed64", .ty = .string, .map_key = .sfixed64 },
    .{ .name = "f_map_uint64", .ty = .string, .map_key = .uint64 },
    .{ .name = "f_map_fixed64", .ty = .string, .map_key = .fixed64 },
    .{ .name = "f_map_enum", .ty = .@"enum", .type_name = ".fixture.v1.Color", .map_key = .string },
    .{ .name = "f_optional", .ty = .string, .oneof = 1, .proto3_optional = true },
    .{ .name = "f_one_a", .ty = .string, .oneof = 0 },
    .{ .name = "f_one_b", .ty = .int64, .oneof = 0 },
    .{ .name = "f_timestamp", .ty = .message, .type_name = wkt ++ "Timestamp" },
    .{ .name = "f_duration", .ty = .message, .type_name = wkt ++ "Duration" },
    .{ .name = "f_double_value", .ty = .message, .type_name = wkt ++ "DoubleValue" },
    .{ .name = "f_float_value", .ty = .message, .type_name = wkt ++ "FloatValue" },
    .{ .name = "f_int64_value", .ty = .message, .type_name = wkt ++ "Int64Value" },
    .{ .name = "f_uint64_value", .ty = .message, .type_name = wkt ++ "UInt64Value" },
    .{ .name = "f_int32_value", .ty = .message, .type_name = wkt ++ "Int32Value" },
    .{ .name = "f_uint32_value", .ty = .message, .type_name = wkt ++ "UInt32Value" },
    .{ .name = "f_bool_value", .ty = .message, .type_name = wkt ++ "BoolValue" },
    .{ .name = "f_string_value", .ty = .message, .type_name = wkt ++ "StringValue" },
    .{ .name = "f_bytes_value", .ty = .message, .type_name = wkt ++ "BytesValue" },
    .{ .name = "f_field_mask", .ty = .message, .type_name = wkt ++ "FieldMask" },
    .{ .name = "f_struct", .ty = .message, .type_name = wkt ++ "Struct" },
    .{ .name = "f_value", .ty = .message, .type_name = wkt ++ "Value" },
    .{ .name = "f_list_value", .ty = .message, .type_name = wkt ++ "ListValue" },
    .{ .name = "f_any", .ty = .message, .type_name = wkt ++ "Any" },
    .{ .name = "f_empty", .ty = .message, .type_name = wkt ++ "Empty" },
    .{ .name = "f_json_name", .ty = .string, .json_name = "customName" },
    .{ .name = "snake_2_x", .ty = .string },
    .{ .name = "f_secret", .ty = .string, .secret = true },
};

fn rowsFile(a: Allocator) ![]u8 {
    return file(a, "fixture/v1/rows.proto", "fixture.v1", &.{
        try E.msg(a, 5, &.{try enumOf(a, "Color", &.{ "COLOR_UNSPECIFIED", "COLOR_RED", "COLOR_GREEN" })}),
        try E.msg(a, 4, &.{try message(a, "Leaf", "fixture.v1.Leaf", &.{.{ .name = "note", .ty = .string }}, &.{})}),
        try E.msg(a, 4, &.{try message(a, "Rows", "fixture.v1.Rows", &rows, &.{ "pick", "_f_optional" })}),
        try E.msg(a, 4, &.{try message(a, "Tree", "fixture.v1.Tree", &.{
            .{ .name = "name", .ty = .string },
            .{ .name = "children", .ty = .message, .type_name = ".fixture.v1.Tree", .repeated = true },
            .{ .name = "branch", .ty = .message, .type_name = ".fixture.v1.Branch" },
        }, &.{})}),
        try E.msg(a, 4, &.{try message(a, "Branch", "fixture.v1.Branch", &.{
            .{ .name = "tree", .ty = .message, .type_name = ".fixture.v1.Tree" },
            .{ .name = "more", .ty = .message, .type_name = ".fixture.v1.Branch", .repeated = true },
        }, &.{})}),
        try E.msg(a, 4, &.{try message(a, "Choice", "fixture.v1.Choice", &.{
            .{ .name = "a", .ty = .string, .oneof = 0 },
            .{ .name = "b", .ty = .int32, .oneof = 0 },
            .{ .name = "c", .ty = .message, .type_name = leaf, .oneof = 0 },
            .{ .name = "x", .ty = .bool, .oneof = 1 },
            .{ .name = "y", .ty = .bool, .oneof = 1 },
            .{ .name = "z", .ty = .string, .oneof = 2, .proto3_optional = true },
            .{ .name = "plain", .ty = .string },
        }, &.{ "kind", "other", "_z" })}),
    });
}

/// A MethodDescriptorProto field (number 2 of a service).
fn method(a: Allocator, name: []const u8, input: []const u8, output: []const u8) ![]u8 {
    return E.msg(a, 2, &.{ try E.str(a, 1, name), try E.str(a, 2, input), try E.str(a, 3, output) });
}

/// The methods of Auth, in order.
pub const methods = [_][]const u8{ "Login", "Nested", "Whoami", "Plain", "Clock", "Count", "Bag" };

fn authFile(a: Allocator) ![]u8 {
    return file(a, "fixture/v1/auth.proto", "fixture.v1", &.{
        try E.msg(a, 4, &.{try message(a, "LoginRequest", "fixture.v1.LoginRequest", &.{
            .{ .name = "user", .ty = .string },
            .{ .name = "password", .ty = .string, .secret = true },
        }, &.{})}),
        try E.msg(a, 4, &.{try message(a, "Wrapper", "fixture.v1.Wrapper", &.{
            .{ .name = "leaf", .ty = .message, .type_name = leaf },
            .{ .name = "logins", .ty = .message, .type_name = ".fixture.v1.LoginRequest", .map_key = .string },
        }, &.{})}),
        try E.msg(a, 4, &.{try message(a, "LoginReply", "fixture.v1.LoginReply", &.{
            .{ .name = "user", .ty = .string },
            .{ .name = "token", .ty = .bytes, .secret = true },
        }, &.{})}),
        try E.msg(a, 4, &.{try message(a, "Shown", "fixture.v1.Shown", &.{
            .{ .name = "user", .ty = .string },
            .{ .name = "pin", .ty = .string, .secret = false },
        }, &.{})}),
        try E.msg(a, 6, &.{
            try E.str(a, 1, "Auth"),
            try method(a, "Login", ".fixture.v1.LoginRequest", leaf),
            try method(a, "Nested", ".fixture.v1.Wrapper", leaf),
            try method(a, "Whoami", wkt ++ "Empty", ".fixture.v1.LoginReply"),
            try method(a, "Plain", leaf, ".fixture.v1.Shown"),
            try method(a, "Clock", leaf, wkt ++ "Timestamp"),
            try method(a, "Count", wkt ++ "Int32Value", leaf),
            try method(a, "Bag", wkt ++ "Struct", wkt ++ "Any"),
        }),
    });
}

/// The bytes of the set: the well-known types, rows.proto and auth.proto.
pub fn bytes(a: Allocator) ![]u8 {
    return E.cat(a, &.{ try wellKnownFile(a), try rowsFile(a), try authFile(a) });
}

/// The pool of the set, allocated from `a`.
pub fn build(a: Allocator) !pool.Pool {
    const set = try descriptor.decodeSet(a, try bytes(a));
    var diag: pool.Diagnostic = .{};
    return pool.build(a, set, &diag);
}

/// The index of message `full_name` in `p.messages`.
pub fn messageIndex(p: *const pool.Pool, full_name: []const u8) !u32 {
    const sym = p.lookup(full_name) orelse return error.NoSuchMessage;
    if (sym.kind != .message) return error.NoSuchMessage;
    return sym.index;
}

/// The index of method `full_name` in `p.methods`.
pub fn methodIndex(p: *const pool.Pool, full_name: []const u8) !u32 {
    const sym = p.lookup(full_name) orelse return error.NoSuchMethod;
    if (sym.kind != .method) return error.NoSuchMethod;
    return sym.index;
}

test "fixture_counts_equal_hand_written_table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try build(a);
    // Messages: 17 well-known; Leaf, Rows, its 13 map entries, Tree, Branch, Choice; LoginRequest, Wrapper, its 1 map entry,
    // LoginReply, Shown. Fields: Leaf 1, Rows 57, 13 entries of 2, Tree 3, Branch 2, Choice 7, LoginRequest 2, Wrapper 2, its entry 2,
    // LoginReply 2, Shown 2. Enums: NullValue (1 value), Color (3).
    try t.expectEqual(pool.Counts{
        .files = 3,
        .messages = 17 + 1 + 1 + 13 + 3 + 2 + 1 + 2,
        .fields = 1 + 57 + 13 * 2 + 3 + 2 + 7 + 2 + 2 + 2 + 2 + 2,
        .extensions = 0,
        .enums = 2,
        .enum_values = 4,
        .services = 1,
        .methods = 7,
    }, p.counts());
    try t.expectEqual(@as(usize, 57), rows.len);
    // The well-known file comes first: Leaf is the 18th message.
    try t.expectEqual(@as(u32, 17), try messageIndex(&p, "fixture.v1.Leaf"));
    try t.expectError(error.NoSuchMessage, messageIndex(&p, "fixture.v1.Missing"));
    try t.expectError(error.NoSuchMessage, messageIndex(&p, "fixture.v1.Color"));
    try t.expectEqual(@as(u32, 6), try methodIndex(&p, "fixture.v1.Auth.Bag"));
    try t.expectError(error.NoSuchMethod, methodIndex(&p, "fixture.v1.Auth.Missing"));
    try t.expectError(error.NoSuchMethod, methodIndex(&p, "fixture.v1.Leaf"));
    try t.expectEqualStrings("FMapStringEntry", try entryName(a, "f_map_string"));
}
