// SPDX-License-Identifier: Apache-2.0
//! Tests of schema.zig over the fixture set (fixture_test.zig): one field for each row of the mapping table, recursion, oneofs and
//! secret fields. They prove:
//!
//! - golden_*: the documents of Rows, Tree and Choice equal the golden files written by hand (testdata/schema), key order included;
//! - every_schema_validates_against_meta_schema: the document of every message of the fixture, for a request and a reply, and of every
//!   method that has them, is valid against the pinned meta-schema (validator_test.zig);
//! - oneof_accepts_one_refuses_two, input_closed_output_open, secret_field_excluded, recursive_message_ref: what each name says, by
//!   validating instances with the documents;
//! - the methods excluded for a secret field (in the input, through a map, in the output) and for a JSON value that is not an object,
//!   and the ones that stay tools;
//! - each refusal: a field type protobuf does not define, a map entry without its key or value or with a key a map cannot have, two
//!   fields with one JSON name, and the wrong wire type for json_name, oneof_index, map_entry and the secret option;
//! - the output is the same bytes from two pools built apart, and every allocation failing on every path returns error.OutOfMemory.

const std = @import("std");
const E = @import("encode_test.zig");
const X = @import("fixture_test.zig");
const V = @import("validator_test.zig");
const descriptor = @import("descriptor.zig");
const pool = @import("pool.zig");
const schema = @import("schema.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const t = std.testing;

const opts: schema.Options = .{ .secret_option = X.secret_option };

fn doc(a: Allocator, p: *const pool.Pool, name: []const u8, direction: schema.Direction) !Value {
    return schema.messageSchema(a, p, try X.messageIndex(p, name), direction, opts);
}

/// The golden `bytes`, parsed and written again the way schema.toJson writes: whitespace is free in the file, key order is not.
fn expectGolden(a: Allocator, golden: []const u8, got: Value) !void {
    const want = try V.parse(a, golden);
    try t.expectEqualStrings(try schema.toJson(a, want), try schema.toJson(a, got));
}

test "golden_rows_input" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    try expectGolden(a, @embedFile("testdata/schema/rows.input.json"), try doc(a, &p, "fixture.v1.Rows", .input));
}

test "golden_rows_output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    try expectGolden(a, @embedFile("testdata/schema/rows.output.json"), try doc(a, &p, "fixture.v1.Rows", .output));
}

test "golden_tree_input_and_output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    try expectGolden(a, @embedFile("testdata/schema/tree.input.json"), try doc(a, &p, "fixture.v1.Tree", .input));
    try expectGolden(a, @embedFile("testdata/schema/tree.output.json"), try doc(a, &p, "fixture.v1.Tree", .output));
}

test "golden_choice_input" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    try expectGolden(a, @embedFile("testdata/schema/choice.input.json"), try doc(a, &p, "fixture.v1.Choice", .input));
}

test "rows_has_one_property_for_each_row_but_the_secret" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    const d = try doc(a, &p, "fixture.v1.Rows", .input);
    const props = d.object.get("properties").?.object;
    try t.expectEqual(X.rows.len - 1, props.count());
    try t.expect(props.get("fDouble") != null);
    try t.expect(props.get("customName") != null);
    try t.expect(props.get("snake2X") != null);
    try t.expect(props.get("fSecret") == null);
    try t.expect(props.get("fJsonName") == null);
}

/// Whether `instance` (JSON text) is valid against document `d`.
fn accepts(a: Allocator, d: Value, instance: []const u8) !bool {
    var v = try V.metaValidator(a);
    try v.addDocument("urn:protodoc:test", d);
    return (try v.validate("urn:protodoc:test", try V.parse(a, instance))) == null;
}

test "every_schema_validates_against_meta_schema" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    var v = try V.metaValidator(a);
    var checked: usize = 0;
    for (0..p.messages.len) |m| {
        for ([_]schema.Direction{ .input, .output }) |direction| {
            const d = try schema.messageSchema(a, &p, @intCast(m), direction, opts);
            if (try v.validate(V.meta_uri, d)) |f| {
                std.debug.print("{s} ({s}): {s} at {s}\n", .{ p.messages[m].full_name, @tagName(direction), f.keyword, f.instance_path });
                return error.TestUnexpectedResult;
            }
            checked += 1;
        }
    }
    for (0..p.methods.len) |m| switch (try schema.methodSchemas(a, &p, @intCast(m), opts)) {
        .tool => |s| {
            try t.expect((try v.validate(V.meta_uri, s.input)) == null);
            try t.expect((try v.validate(V.meta_uri, s.output)) == null);
            checked += 2;
        },
        .excluded => {},
    };
    // Every message both ways, and Plain and Bag.
    try t.expectEqual(2 * p.messages.len + 4, checked);
}

test "oneof_accepts_one_refuses_two" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    for ([_]schema.Direction{ .input, .output }) |direction| {
        const d = try doc(a, &p, "fixture.v1.Choice", direction);
        try t.expect(try accepts(a, d, "{}"));
        try t.expect(try accepts(a, d, "{\"a\": \"s\"}"));
        try t.expect(try accepts(a, d, "{\"c\": {\"note\": \"n\"}, \"x\": true, \"z\": \"q\", \"plain\": \"p\"}"));
        try t.expect(!try accepts(a, d, "{\"a\": \"s\", \"b\": 1}"));
        try t.expect(!try accepts(a, d, "{\"b\": 1, \"c\": {}}"));
        try t.expect(!try accepts(a, d, "{\"a\": \"s\", \"c\": {}}"));
        try t.expect(!try accepts(a, d, "{\"x\": true, \"y\": false}"));
        try t.expect(!try accepts(a, d, "{\"a\": \"s\", \"b\": 1, \"c\": {}}"));
    }
    const rows = try doc(a, &p, "fixture.v1.Rows", .input);
    try t.expect(try accepts(a, rows, "{\"fOneA\": \"s\", \"fOptional\": \"o\"}"));
    try t.expect(try accepts(a, rows, "{\"fOneB\": \"-12\", \"fOptional\": \"o\"}"));
    try t.expect(!try accepts(a, rows, "{\"fOneA\": \"s\", \"fOneB\": \"1\"}"));
}

test "input_closed_output_open" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    const in = try doc(a, &p, "fixture.v1.Rows", .input);
    const out = try doc(a, &p, "fixture.v1.Rows", .output);
    for ([_][]const u8{
        "{\"added\": 1}",
        "{\"fMessage\": {\"note\": \"n\", \"added\": 1}}",
        "{\"fSelf\": {\"added\": 1}}",
        "{\"fRepeatedMessage\": [{\"added\": 1}]}",
        "{\"fMapString\": {\"k\": {\"added\": 1}}}",
        "{\"fEmpty\": {\"added\": 1}}",
        "{\"fSecret\": \"s\"}",
        "{\"f_double\": 1}",
    }) |extra| {
        try t.expect(!try accepts(a, in, extra));
        try t.expect(try accepts(a, out, extra));
    }
    // What is never closed: a map's keys, Struct and Any.
    for ([_]schema.Direction{ .input, .output }) |direction| {
        const d = try doc(a, &p, "fixture.v1.Rows", direction);
        try t.expect(try accepts(a, d, "{\"fMapString\": {\"any key\": {\"note\": \"n\"}}, \"fStruct\": {\"k\": [1]}, \"fAny\": {\"@type\": \"t\", \"x\": 1}}"));
        try t.expect(!try accepts(a, d, "{\"fAny\": {\"x\": 1}}"));
    }
}

test "values_by_canonical_proto3_json" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    const d = try doc(a, &p, "fixture.v1.Rows", .input);
    const good = [_][]const u8{
        "{\"fDouble\": 1.5, \"fFloat\": \"NaN\", \"fDoubleValue\": \"-Infinity\", \"fFloatValue\": 0}",
        "{\"fInt32\": -2147483648, \"fSint32\": 2147483647, \"fSfixed32\": 0, \"fInt32Value\": 7}",
        "{\"fUint32\": 4294967295, \"fFixed32\": 0, \"fUint32Value\": 1}",
        "{\"fInt64\": \"-9223372036854775808\", \"fSint64\": \"1\", \"fSfixed64\": \"0\", \"fInt64Value\": \"12\"}",
        "{\"fUint64\": \"18446744073709551615\", \"fFixed64\": \"0\", \"fUint64Value\": \"3\"}",
        "{\"fBool\": true, \"fBoolValue\": false, \"fString\": \"\", \"fStringValue\": \"s\"}",
        "{\"fBytes\": \"aGk=\", \"fBytesValue\": \"-_8\"}",
        "{\"fEnum\": \"COLOR_RED\", \"fNull\": null, \"fMapEnum\": {\"k\": \"COLOR_GREEN\"}}",
        "{\"fRepeated\": [\"a\", \"b\"], \"fRepeatedMessage\": [{}, {\"note\": \"n\"}]}",
        "{\"fMapBool\": {\"true\": \"t\", \"false\": \"f\"}, \"fMapInt32\": {\"-1\": \"x\"}, \"fMapUint64\": {\"18446744073709551615\": \"x\"}}",
        "{\"fTimestamp\": \"2026-11-30T10:00:20.021Z\", \"fDuration\": \"-1.000340012s\", \"fFieldMask\": \"a.b,c\"}",
        "{\"fTimestamp\": \"2026-12-01T10:00:20+01:00\", \"fDuration\": \"3s\"}",
        "{\"fValue\": [1, \"x\", null], \"fListValue\": [1, {}], \"fStruct\": {}, \"fEmpty\": {}}",
        "{\"fSelf\": {\"fSelf\": {\"fString\": \"deep\"}}, \"customName\": \"c\", \"snake2X\": \"s\"}",
    };
    for (good) |g| {
        if (!try accepts(a, d, g)) {
            std.debug.print("refused: {s}\n", .{g});
            return error.TestUnexpectedResult;
        }
    }
    const bad = [_][]const u8{
        "{\"fDouble\": \"1.5\"}",
        "{\"fFloat\": \"nan\"}",
        "{\"fInt32\": 2147483648}",
        "{\"fInt32\": 1.5}",
        "{\"fUint32\": -1}",
        "{\"fInt64\": 1}",
        "{\"fInt64\": \"1e3\"}",
        "{\"fInt64\": \"12345678901234567890\"}",
        "{\"fUint64\": \"-1\"}",
        "{\"fBool\": \"true\"}",
        "{\"fBytes\": \"a b\"}",
        "{\"fEnum\": \"COLOR_UNSPECIFIED\"}",
        "{\"fEnum\": 1}",
        "{\"fNull\": \"NULL_VALUE\"}",
        "{\"fRepeated\": \"a\"}",
        "{\"fRepeated\": [1]}",
        "{\"fMapBool\": {\"yes\": \"t\"}}",
        "{\"fMapInt32\": {\"x\": \"t\"}}",
        "{\"fMapUint32\": {\"-1\": \"t\"}}",
        "{\"fMapString\": {\"k\": 1}}",
        "{\"fTimestamp\": \"2026-12-01\"}",
        "{\"fDuration\": \"3\"}",
        "{\"fListValue\": {}}",
        "{\"fStruct\": []}",
        "{\"fSelf\": {\"fInt32\": \"1\"}}",
    };
    for (bad) |b| {
        if (try accepts(a, d, b)) {
            std.debug.print("accepted: {s}\n", .{b});
            return error.TestUnexpectedResult;
        }
    }
}

test "secret_field_excluded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    const Want = struct { method: []const u8, reason: ?schema.Reason, element: []const u8 = "" };
    for ([_]Want{
        .{ .method = "Login", .reason = .secret_field, .element = "fixture.v1.LoginRequest.password" },
        .{ .method = "Nested", .reason = .secret_field, .element = "fixture.v1.LoginRequest.password" },
        .{ .method = "Whoami", .reason = .secret_field, .element = "fixture.v1.LoginReply.token" },
        .{ .method = "Plain", .reason = null },
        .{ .method = "Clock", .reason = .not_an_object, .element = "google.protobuf.Timestamp" },
        .{ .method = "Count", .reason = .not_an_object, .element = "google.protobuf.Int32Value" },
        .{ .method = "Bag", .reason = null },
    }, X.methods) |w, name| {
        try t.expectEqualStrings(name, w.method);
        const full = try std.mem.concat(a, u8, &.{ "fixture.v1.Auth.", w.method });
        const got = try schema.methodSchemas(a, &p, try X.methodIndex(&p, full), opts);
        if (w.reason) |reason| {
            try t.expectEqual(reason, got.excluded.reason);
            try t.expectEqualStrings(w.element, got.excluded.element);
        } else {
            try t.expect(got == .tool);
        }
    }
    // The field is left out of the message's own document, and its type is not reached.
    const login = try doc(a, &p, "fixture.v1.LoginRequest", .input);
    try t.expectEqualStrings(
        \\{
        \\  "$schema": "https://json-schema.org/draft/2020-12/schema",
        \\  "type": "object",
        \\  "properties": {
        \\    "user": {
        \\      "type": "string"
        \\    }
        \\  },
        \\  "additionalProperties": false
        \\}
    , try schema.toJson(a, login));
    try t.expect(!try accepts(a, login, "{\"user\": \"u\", \"password\": \"p\"}"));
    // An option set to false marks nothing.
    const shown = try doc(a, &p, "fixture.v1.Shown", .output);
    try t.expect(shown.object.get("properties").?.object.get("pin") != null);
    // Without a secret option nothing is secret: the field is a property, and Login is a tool.
    const plain = try schema.messageSchema(a, &p, try X.messageIndex(&p, "fixture.v1.LoginRequest"), .input, .{});
    try t.expect(plain.object.get("properties").?.object.get("password") != null);
    const login_method = try schema.methodSchemas(a, &p, try X.methodIndex(&p, "fixture.v1.Auth.Login"), .{});
    try t.expect(login_method == .tool);
    try t.expectEqual(@as(?u32, null), try schema.secretField(a, &p, try X.messageIndex(&p, "fixture.v1.LoginRequest"), .{}));
    // The secret field of Rows is found among its own fields, past enums, the root itself and a message reached twice.
    const rows_secret = (try schema.secretField(a, &p, try X.messageIndex(&p, "fixture.v1.Rows"), opts)).?;
    try t.expectEqualStrings("fixture.v1.Rows.f_secret", p.fields[rows_secret].full_name);
    try t.expectEqual(@as(?u32, null), try schema.secretField(a, &p, try X.messageIndex(&p, "fixture.v1.Tree"), opts));
}

test "recursive_message_ref" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    for ([_][]const u8{ "fixture.v1.Tree", "fixture.v1.Branch" }) |name| {
        const d = try doc(a, &p, name, .input);
        // The root is "#"; the other message of the cycle is the one entry of $defs.
        const defs = d.object.get("$defs").?.object;
        try t.expectEqual(@as(usize, 1), defs.count());
        try t.expect(defs.get(name) == null);
        try t.expect(try accepts(a, d, "{}"));
    }
    const tree = try doc(a, &p, "fixture.v1.Tree", .input);
    try t.expect(try accepts(a, tree, "{\"name\": \"r\", \"children\": [{\"name\": \"c\", \"children\": []}], \"branch\": {\"tree\": {\"branch\": {\"more\": [{}]}}}}"));
    try t.expect(!try accepts(a, tree, "{\"children\": [{\"branch\": {\"tree\": {\"name\": 1}}}]}"));
    try t.expect(!try accepts(a, tree, "{\"branch\": {\"more\": [{\"tree\": {\"x\": 1}}]}}"));
}

test "a_well_known_root_is_its_row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try X.build(a);
    try t.expectEqualStrings(
        \\{
        \\  "$schema": "https://json-schema.org/draft/2020-12/schema",
        \\  "type": "string",
        \\  "pattern": "^-?[0-9]{1,12}(\\.[0-9]{1,9})?s$"
        \\}
    , try schema.toJson(a, try doc(a, &p, "google.protobuf.Duration", .input)));
    try t.expectEqualStrings(
        \\{
        \\  "$schema": "https://json-schema.org/draft/2020-12/schema"
        \\}
    , try schema.toJson(a, try doc(a, &p, "google.protobuf.Value", .output)));
    try t.expectEqualStrings(
        \\{
        \\  "$schema": "https://json-schema.org/draft/2020-12/schema",
        \\  "type": "object",
        \\  "additionalProperties": false
        \\}
    , try schema.toJson(a, try doc(a, &p, "google.protobuf.Empty", .input)));
}

test "same_bytes_from_two_pools" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p1 = try X.build(a);
    const p2 = try X.build(a);
    for ([_][]const u8{ "fixture.v1.Rows", "fixture.v1.Tree", "fixture.v1.Choice", "fixture.v1.Wrapper" }) |name| {
        for ([_]schema.Direction{ .input, .output }) |direction| {
            try t.expectEqualStrings(try schema.toJson(a, try doc(a, &p1, name, direction)), try schema.toJson(a, try doc(a, &p2, name, direction)));
        }
    }
}

// ---- refusals ------------------------------------------------------------------------------------------------------------------

/// The pool of one file `fixture/v1/bad.proto` (package fixture.v1) holding message bodies `messages`.
fn badPool(a: Allocator, messages: []const []const u8) !pool.Pool {
    var body: std.ArrayList([]const u8) = .empty;
    for (messages) |m| try body.append(a, try E.msg(a, 4, &.{m}));
    const set = try descriptor.decodeSet(a, try X.file(a, "fixture/v1/bad.proto", "fixture.v1", body.items));
    var diag: pool.Diagnostic = .{};
    return pool.build(a, set, &diag);
}

/// A message body `name` with the FieldDescriptorProto bodies `fields`.
fn rawMessage(a: Allocator, name: []const u8, fields: []const []const u8, extra: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (fields) |f| try parts.append(a, try E.msg(a, 2, &.{f}));
    try parts.appendSlice(a, extra);
    return E.cat(a, parts.items);
}

fn plainField(a: Allocator, name: []const u8, number: i32, ty: X.Type, extra: []const []const u8) ![]u8 {
    return E.cat(a, &.{ try X.field(a, .{ .name = name, .ty = ty }, number, ty, "", X.optional_label), try E.cat(a, extra) });
}

fn expectRefused(a: Allocator, err: anyerror, messages: []const []const u8) !void {
    const p = try badPool(a, messages);
    try t.expectError(err, schema.messageSchema(a, &p, 0, .input, opts));
}

test "refused_unknown_field_type" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Type 19 is not in FieldDescriptorProto.Type; a group (10) needs a type name and is resolved as a message by the pool.
    const f = try E.cat(a, &.{ try E.str(a, 1, "x"), try E.int32(a, 3, 1), try E.int32(a, 4, X.optional_label), try E.int32(a, 5, 19) });
    try expectRefused(a, error.UnknownFieldType, &.{try rawMessage(a, "M", &.{f}, &.{})});
}

test "refused_bad_map_entry" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const map_field = try X.field(a, .{ .name = "m", .ty = .message }, 1, .message, ".fixture.v1.M.MEntry", X.repeated_label);
    const map_option = try E.msg(a, 7, &.{try E.int(a, 7, 1)});
    const key = try plainField(a, "key", 1, .string, &.{});
    const value = try plainField(a, "value", 2, .string, &.{});
    const entries = [_][]const u8{
        // no key
        try rawMessage(a, "MEntry", &.{value}, &.{map_option}),
        // no value
        try rawMessage(a, "MEntry", &.{key}, &.{map_option}),
        // a key type a map cannot have
        try rawMessage(a, "MEntry", &.{ try plainField(a, "key", 1, .double, &.{}), value }, &.{map_option}),
    };
    for (entries) |entry| {
        try expectRefused(a, error.BadMapEntry, &.{try rawMessage(a, "M", &.{map_field}, &.{try E.msg(a, 3, &.{entry})})});
    }
}

test "refused_duplicate_json_name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, error.DuplicateJsonName, &.{try rawMessage(a, "M", &.{
        try plainField(a, "a_b", 1, .string, &.{}),
        try plainField(a, "aB", 2, .string, &.{}),
    }, &.{})});
}

test "refused_wrong_wire_type" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // json_name as a varint
    try expectRefused(a, error.WrongWireType, &.{try rawMessage(a, "M", &.{try plainField(a, "x", 1, .string, &.{try E.int(a, 10, 1)})}, &.{})});
    // oneof_index as bytes
    try expectRefused(a, error.WrongWireType, &.{try rawMessage(a, "M", &.{try plainField(a, "x", 1, .string, &.{try E.str(a, 9, "0")})}, &.{})});
    // the secret option as bytes
    try expectRefused(a, error.WrongWireType, &.{try rawMessage(a, "M", &.{try plainField(a, "x", 1, .string, &.{try E.msg(a, 8, &.{try E.str(a, X.secret_option, "y")})})}, &.{})});
    const p = try badPool(a, &.{try rawMessage(a, "M", &.{try plainField(a, "x", 1, .string, &.{try E.msg(a, 8, &.{try E.str(a, X.secret_option, "y")})})}, &.{})});
    try t.expectError(error.WrongWireType, schema.secretField(a, &p, 0, opts));
    // map_entry as bytes
    const map_field = try X.field(a, .{ .name = "m", .ty = .message }, 1, .message, ".fixture.v1.M.MEntry", X.repeated_label);
    const entry = try rawMessage(a, "MEntry", &.{ try plainField(a, "key", 1, .string, &.{}), try plainField(a, "value", 2, .string, &.{}) }, &.{try E.msg(a, 7, &.{try E.str(a, 7, "y")})});
    try expectRefused(a, error.WrongWireType, &.{try rawMessage(a, "M", &.{map_field}, &.{try E.msg(a, 3, &.{entry})})});
}

// ---- allocation ----------------------------------------------------------------------------------------------------------------

fn allSchemas(a: Allocator, p: *const pool.Pool) !void {
    for ([_]schema.Direction{ .input, .output }) |direction| {
        _ = try schema.toJson(a, try schema.messageSchema(a, p, try X.messageIndex(p, "fixture.v1.Rows"), direction, opts));
        _ = try schema.messageSchema(a, p, try X.messageIndex(p, "fixture.v1.Choice"), direction, opts);
        _ = try schema.messageSchema(a, p, try X.messageIndex(p, "google.protobuf.Timestamp"), direction, opts);
        _ = try schema.messageSchema(a, p, try X.messageIndex(p, "google.protobuf.Any"), direction, opts);
    }
    for (0..p.methods.len) |m| _ = try schema.methodSchemas(a, p, @intCast(m), opts);
}

test "every_allocation_fails_cleanly" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const p = try X.build(arena.allocator());
    try E.everyAllocationFails(allSchemas, .{&p});
}
