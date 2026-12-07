// SPDX-License-Identifier: Apache-2.0
//! args.zig: each keyword the check knows, on arguments that fit and on arguments that do not, with the exact line each failure gives;
//! the path of a field, an item, a map value and a map key; `$ref` to the root, to a definition, to nothing and to itself without end;
//! the form of a oneof that is set twice; a long string cut in a message; and each keyword or value `unsupported` refuses in a catalog.

const std = @import("std");
const args = @import("args.zig");
const rpc = @import("rpc.zig");
const K = @import("kit_test.zig");
const Value = std.json.Value;
const t = std.testing;

fn checked(a: std.mem.Allocator, schema: []const u8, arguments: []const u8) !?[]const u8 {
    return args.check(a, try rpc.parseValue(a, schema), try rpc.parseValue(a, arguments));
}

/// The check of `arguments`, its answer dropped: what `fits` and `fails` run again under every allocation failure.
fn checkOnly(a: std.mem.Allocator, schema: []const u8, arguments: []const u8) !void {
    _ = try checked(a, schema, arguments);
}

/// `unsupported` of `schema`, its answer dropped, for the same.
fn unsupportedOnly(a: std.mem.Allocator, schema: []const u8) !void {
    _ = try args.unsupported(a, try rpc.parseValue(a, schema));
}

fn fits(schema: []const u8, arguments: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    if (try checked(arena.allocator(), schema, arguments)) |why| {
        std.debug.print("unexpected: {s}\n", .{why});
        return error.DidNotFit;
    }
    try K.everyAllocationFails(checkOnly, .{ schema, arguments });
}

fn fails(schema: []const u8, arguments: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try checked(arena.allocator(), schema, arguments)) orelse return error.Fitted;
    try t.expectEqualStrings(why, got);
    try K.everyAllocationFails(checkOnly, .{ schema, arguments });
}

fn refused(schema: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = (try args.unsupported(a, try rpc.parseValue(a, schema))) orelse return error.NotRefused;
    try t.expectEqualStrings(why, got);
    try K.everyAllocationFails(unsupportedOnly, .{schema});
}

fn accepted(schema: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    if (try args.unsupported(a, try rpc.parseValue(a, schema))) |why| {
        std.debug.print("unexpected: {s}\n", .{why});
        return error.Refused;
    }
    try K.everyAllocationFails(unsupportedOnly, .{schema});
}

const converge =
    \\{"$schema": "https://json-schema.org/draft/2020-12/schema", "type": "object",
    \\ "properties": {"service": {"type": "string"}, "hostGroup": {"type": "string"}}, "additionalProperties": false}
;

test "args: the request of releases_converge: a number for a string, a field it does not have, and arguments that fit" {
    try fails(converge, "{\"hostGroup\": 3}", "argument hostGroup: expected string, got number");
    try fails(converge, "{\"service\": \"a\", \"bogus\": 1}", "argument bogus: not a field of the request");
    try fits(converge, "{\"service\": \"a\", \"hostGroup\": \"b\"}");
    try fits(converge, "{}");
}

test "args: each type, against a value of another type; an integer is a number with no fraction" {
    const cases = [_][3][]const u8{
        .{ "{\"type\": \"object\"}", "[]", "arguments: expected object, got array" },
        .{ "{\"properties\": {\"v\": {\"type\": \"array\"}}}", "{\"v\": {}}", "argument v: expected array, got object" },
        .{ "{\"properties\": {\"v\": {\"type\": \"string\"}}}", "{\"v\": {}}", "argument v: expected string, got object" },
        .{ "{\"properties\": {\"v\": {\"type\": \"integer\"}}}", "{\"v\": 1.5}", "argument v: expected integer, got number" },
        .{ "{\"properties\": {\"v\": {\"type\": \"integer\"}}}", "{\"v\": 1e400}", "argument v: expected integer, got number" },
        .{ "{\"properties\": {\"v\": {\"type\": \"integer\"}}}", "{\"v\": \"1\"}", "argument v: expected integer, got string" },
        .{ "{\"properties\": {\"v\": {\"type\": \"number\"}}}", "{\"v\": \"1\"}", "argument v: expected number, got string" },
        .{ "{\"properties\": {\"v\": {\"type\": \"boolean\"}}}", "{\"v\": null}", "argument v: expected boolean, got null" },
        .{ "{\"properties\": {\"v\": {\"type\": \"null\"}}}", "{\"v\": true}", "argument v: expected null, got boolean" },
    };
    for (cases) |c| try fails(c[0], c[1], c[2]);
    try fits("{\"properties\": {\"v\": {\"type\": \"integer\"}}}", "{\"v\": 5.0}");
    try fits("{\"properties\": {\"v\": {\"type\": \"integer\"}}}", "{\"v\": -12}");
    try fits("{\"properties\": {\"v\": {\"type\": \"number\"}}}", "{\"v\": 2.5e3}");
    try fits("{\"properties\": {\"v\": {\"type\": \"boolean\"}}}", "{\"v\": false}");
    try fits("{\"properties\": {\"v\": {\"type\": \"null\"}}}", "{\"v\": null}");
    try fits("{\"properties\": {\"v\": {\"type\": \"array\"}}}", "{\"v\": []}");
}

test "args: an enum, of strings and of other scalars; numbers compare by value; a long string is cut at a character" {
    const e = "{\"properties\": {\"state\": {\"type\": \"string\", \"enum\": [\"CONVERGED\", \"BLOCKED\"]}}}";
    try fails(e, "{\"state\": \"GONE\"}", "argument state: expected one of \"CONVERGED\", \"BLOCKED\", got \"GONE\"");
    try fails(e, "{\"state\": 3}", "argument state: expected string, got number");
    try fits(e, "{\"state\": \"BLOCKED\"}");
    const mixed = "{\"properties\": {\"v\": {\"enum\": [\"A\", 1, true, null]}}}";
    inline for (.{ "\"A\"", "1.0", "true", "null" }) |v| try fits(mixed, "{\"v\": " ++ v ++ "}");
    try fails(mixed, "{\"v\": false}", "argument v: expected one of \"A\", 1, true, null, got boolean");
    try fails(mixed, "{\"v\": 2}", "argument v: expected one of \"A\", 1, true, null, got number");
    try fails(mixed, "{\"v\": \"B\"}", "argument v: expected one of \"A\", 1, true, null, got \"B\"");
    const long = "x" ** 70;
    try fails(e, "{\"state\": \"" ++ long ++ "\"}", "argument state: expected one of \"CONVERGED\", \"BLOCKED\", got \"" ++ "x" ** 64 ++ "...\"");
    // byte 64 is inside the two bytes of the e with an acute accent: the cut falls before it
    const accent = "x" ** 63 ++ "\u{e9}" ++ "y" ** 4;
    try fails(e, "{\"state\": \"" ++ accent ++ "\"}", "argument state: expected one of \"CONVERGED\", \"BLOCKED\", got \"" ++ "x" ** 63 ++ "...\"");
}

test "args: minimum and maximum, at the bounds and past them" {
    const int32 = "{\"properties\": {\"n\": {\"type\": \"integer\", \"minimum\": -2147483648, \"maximum\": 2147483647}}}";
    try fits(int32, "{\"n\": 2147483647}");
    try fits(int32, "{\"n\": -2147483648}");
    try fails(int32, "{\"n\": 2147483648}", "argument n: 2147483648 is above the maximum 2147483647");
    try fails(int32, "{\"n\": -2147483649}", "argument n: -2147483649 is below the minimum -2147483648");
    // a bound that is not a number is not one (the catalog refuses it; the check does not guess)
    try fits("{\"properties\": {\"n\": {\"minimum\": \"9\", \"maximum\": \"0\"}}}", "{\"n\": 5}");
}

test "args: paths: a field of a message by $ref, an item, a map value and a map key; required members at the top and inside" {
    const nested =
        \\{"type": "object", "properties": {"@type": {}, "filter": {"$ref": "#/$defs/F"}, "hosts": {"type": "array", "items": {"type": "string"}},
        \\ "labels": {"type": "object", "propertyNames": {"enum": ["true", "false"]}, "additionalProperties": {"type": "integer"}}},
        \\ "required": ["@type"], "additionalProperties": false,
        \\ "$defs": {"F": {"type": "object", "properties": {"kind": {}, "hostGroup": {"type": "string"}}, "required": ["kind"], "additionalProperties": false}}}
    ;
    try fails(nested, "{\"@type\": 1, \"filter\": {\"kind\": 1, \"hostGroup\": 1}}", "argument filter.hostGroup: expected string, got number");
    try fails(nested, "{\"@type\": 1, \"filter\": {\"kind\": 1, \"x\": 1}}", "argument filter.x: not a field of the request");
    try fails(nested, "{\"@type\": 1, \"filter\": {}}", "argument filter.kind: required");
    try fails(nested, "{\"filter\": {\"kind\": 1}}", "argument @type: required");
    try fails(nested, "{\"@type\": 1, \"hosts\": [\"a\", 2]}", "argument hosts[1]: expected string, got number");
    try fails(nested, "{\"@type\": 1, \"labels\": {\"maybe\": 1}}", "argument labels key \"maybe\": expected one of \"true\", \"false\", got \"maybe\"");
    try fails(nested, "{\"@type\": 1, \"labels\": {\"true\": \"x\"}}", "argument labels[\"true\"]: expected integer, got string");
    try fits(nested, "{\"@type\": 1, \"filter\": {\"kind\": 1, \"hostGroup\": \"g\"}, \"hosts\": [\"a\"], \"labels\": {\"false\": 2}}");
}

test "args: anyOf: a double's forms, named in the failure; a form that is neither a type nor an enum" {
    const double = "{\"properties\": {\"d\": {\"anyOf\": [{\"type\": \"number\"}, {\"enum\": [\"NaN\", \"Infinity\", \"-Infinity\"]}]}}}";
    try fits(double, "{\"d\": 1.5}");
    try fits(double, "{\"d\": \"NaN\"}");
    try fails(double, "{\"d\": \"x\"}", "argument d: expected number or one of \"NaN\", \"Infinity\", \"-Infinity\", got \"x\"");
    try fails(double, "{\"d\": true}", "argument d: expected number or one of \"NaN\", \"Infinity\", \"-Infinity\", got boolean");
    try fails("{\"anyOf\": [{\"required\": [\"a\"]}, false]}", "{}", "arguments: expected another form or another form, got object");
    // a type that is not a name and an enum that is not a list say nothing of the form
    try fails("{\"anyOf\": [{\"type\": 5, \"enum\": 5, \"not\": {}}]}", "1", "arguments: expected another form, got number");
}

test "args: not: two members of one oneof both set, named; any other form it may not take" {
    const oneof = "{\"type\": \"object\", \"properties\": {\"a\": {}, \"b\": {}, \"c\": {}, \"d\": {}}, \"not\": {\"anyOf\": [{\"required\": [\"a\", \"b\"]}, {\"required\": [\"c\", \"d\"]}]}}";
    try fails(oneof, "{\"a\": 1, \"b\": 2}", "arguments: a and b may not both be set");
    try fails(oneof, "{\"a\": 1, \"c\": 1, \"d\": 2}", "arguments: c and d may not both be set");
    try fits(oneof, "{\"a\": 1, \"c\": 2}");
    try fails("{\"properties\": {\"f\": " ++ oneof ++ "}}", "{\"f\": {\"c\": 1, \"d\": 1}}", "argument f: c and d may not both be set");
    try fails("{\"properties\": {\"s\": {\"not\": {\"type\": \"string\"}}}}", "{\"s\": \"x\"}", "argument s: takes a form it may not take");
    // a `not` that is not protodoc's oneof form, on an object: no pair to name
    const generic = [_][]const u8{
        "{\"not\": true}",
        "{\"not\": {\"type\": \"object\"}}",
        "{\"not\": {\"anyOf\": 7}}",
        "{\"not\": {\"anyOf\": [true]}}",
        "{\"not\": {\"anyOf\": [{\"type\": \"object\"}]}}",
        "{\"not\": {\"anyOf\": [{\"required\": [\"a\"]}]}}",
        "{\"not\": {\"anyOf\": [{\"required\": [\"a\", 1]}]}}",
        "{\"not\": {\"anyOf\": [{\"required\": 1}]}}",
    };
    for (generic) |s| try fails(s, "{\"a\": 1}", "arguments: takes a form it may not take");
    // a pair of which only one member is set is not named: the form that matched is another
    try fails("{\"not\": {\"anyOf\": [{\"required\": [\"a\", \"b\"]}, {\"required\": [\"c\"]}]}}", "{\"a\": 1, \"c\": 1}", "arguments: takes a form it may not take");
}

test "args: $ref to the root walks a recursive message; to nothing, or to itself alone, is said so" {
    const tree = "{\"type\": \"object\", \"properties\": {\"child\": {\"$ref\": \"#\"}, \"n\": {\"type\": \"string\"}}, \"additionalProperties\": false}";
    try fails(tree, "{\"child\": {\"child\": {\"n\": 1}}}", "argument child.child.n: expected string, got number");
    try fits(tree, "{\"child\": {\"child\": {\"n\": \"leaf\"}}}");
    try fails("{\"$ref\": \"#\"}", "{}", "arguments: the schema refers to itself without end");
    try fails("{\"$ref\": \"#/$defs/Missing\"}", "{}", "arguments: the schema's $ref resolves to nothing");
    try fails("{\"$ref\": 1}", "{}", "arguments: the schema's $ref resolves to nothing");
}

test "args: an anyOf whose forms each refer back to it ends at the step limit, under anyOf and under not" {
    const defs = "\"$defs\": {\"a\": {\"anyOf\": [{\"$ref\": \"#/$defs/a\"}, {\"$ref\": \"#/$defs/a\"}]}}";
    // checked once, not again under each allocation failure: the walk makes an allocation at each of its many failures
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spent = "arguments: the schema takes more than 100000 steps to check";
    try t.expectEqualStrings(spent, (try checked(a, "{" ++ defs ++ ", \"$ref\": \"#/$defs/a\"}", "{}")).?);
    try t.expectEqualStrings(spent, (try checked(a, "{" ++ defs ++ ", \"not\": {\"$ref\": \"#/$defs/a\"}}", "{}")).?);
    try fits("{\"anyOf\": [{\"type\": \"object\"}, false]}", "{}");
}

test "args: a key refused by propertyNames at the root is named without a member before it" {
    try fails("{\"propertyNames\": {\"enum\": [\"a\"]}}", "{\"b\": 1}", "argument key \"b\": expected one of \"a\", got \"b\"");
}

test "args: boolean schemas, an open object, and a schema that is neither" {
    try fails("{\"properties\": {\"x\": false}}", "{\"x\": 1}", "argument x: not allowed");
    try fits("{\"additionalProperties\": true}", "{\"z\": 1}");
    try fits("{\"type\": \"object\"}", "{\"z\": 1}");
    try fits("{\"properties\": 3}", "{\"z\": 1}");
    try fails("{\"properties\": {\"x\": 3}}", "{\"x\": 1}", "argument x: the schema here is not an object or a boolean");
}

test "args: a keyword whose value the catalog would refuse is passed over, never guessed at" {
    try fits("{\"type\": 1, \"enum\": 2, \"items\": false, \"required\": \"a\", \"anyOf\": 4}", "{}");
    try fits("{\"required\": [1]}", "{}");
    try fits("{\"items\": false}", "{\"a\": 1}");
}

test "args: kind names every JSON type, numbers of either parse as number; a number that is not one fits no number keyword" {
    try t.expectEqualStrings("number", args.kind(.{ .integer = 1 }));
    try t.expectEqualStrings("number", args.kind(.{ .float = 1.5 }));
    try t.expectEqualStrings("number", args.kind(.{ .number_string = "1" }));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bogus: Value = .{ .number_string = "x" };
    const want_int = try rpc.parseValue(a, "{\"type\": \"integer\"}");
    try t.expectEqualStrings("arguments: expected integer, got number", (try args.check(a, want_int, bogus)).?);
    const want_one = try rpc.parseValue(a, "{\"enum\": [1]}");
    try t.expectEqualStrings("arguments: expected one of 1, got number", (try args.check(a, want_one, bogus)).?);
    const enum_bogus = try rpc.parseValue(a, "{\"enum\": [1]}");
    enum_bogus.object.getPtr("enum").?.array.items[0] = bogus;
    try t.expectEqualStrings("arguments: expected one of x, got number", (try args.check(a, enum_bogus, .{ .number_string = "1" })).?);
}

test "args: resolve: the root, a definition, and every ref that names nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try rpc.parseValue(a, "{\"$defs\": {\"A\": {\"type\": \"string\"}}}");
    try t.expect(args.resolve(root, "#") != null);
    try t.expectEqualStrings("string", args.resolve(root, "#/$defs/A").?.object.get("type").?.string);
    try t.expect(args.resolve(root, "#/$defs/B") == null);
    try t.expect(args.resolve(root, "#/definitions/A") == null);
    try t.expect(args.resolve(.{ .bool = true }, "#/$defs/A") == null);
    try t.expect(args.resolve(try rpc.parseValue(a, "{}"), "#/$defs/A") == null);
    try t.expect(args.resolve(try rpc.parseValue(a, "{\"$defs\": []}"), "#/$defs/A") == null);
}

test "args: unsupported takes every keyword protodoc writes, and the annotations it passes over" {
    try accepted(converge);
    try accepted(
        \\{"$schema": "https://json-schema.org/draft/2020-12/schema", "type": "object", "description": "d", "title": "t",
        \\ "properties": {"i": {"type": "integer", "minimum": 0, "maximum": 4294967295}, "s": {"type": "string", "pattern": "^[0-9]{1,20}$"},
        \\ "b": {"type": "string", "contentEncoding": "base64", "format": "byte"}, "r": {"$ref": "#/$defs/R"}, "e": {"enum": ["A", 1, true, null]},
        \\ "l": {"type": "array", "items": {"type": "boolean"}}, "m": {"type": "object", "propertyNames": {"pattern": "^x$"}, "additionalProperties": true},
        \\ "d": {"anyOf": [{"type": "number"}, {"enum": ["NaN"]}]}, "z": false},
        \\ "required": ["i"], "not": {"anyOf": [{"required": ["i", "s"]}]}, "additionalProperties": false,
        \\ "$defs": {"R": {"$ref": "#"}}}
    );
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expect(try args.unsupported(arena.allocator(), .{ .bool = true }) == null);
}

test "args: unsupported names the place and the reason of each keyword or value it refuses" {
    const cases = [_][2][]const u8{
        .{ "{\"if\": {}}", "/if: a keyword protomcp does not check" },
        .{ "{\"type\": 1}", "/type: not one of object, array, string, integer, number, boolean, null" },
        .{ "{\"type\": \"int\"}", "/type: not one of object, array, string, integer, number, boolean, null" },
        .{ "{\"properties\": 3}", "/properties: not an object" },
        .{ "{\"$defs\": []}", "/$defs: not an object" },
        .{ "{\"$defs\": {\"A\": {\"oneOf\": []}}}", "/$defs/A/oneOf: a keyword protomcp does not check" },
        .{ "{\"properties\": {\"x\": 3}}", "/properties/x: not a schema (an object or a boolean)" },
        .{ "{\"additionalProperties\": 3}", "/additionalProperties: not a schema (an object or a boolean)" },
        .{ "{\"items\": {\"const\": 1}}", "/items/const: a keyword protomcp does not check" },
        .{ "{\"required\": \"a\"}", "/required: not a list of names" },
        .{ "{\"required\": [\"a\", 1]}", "/required: not a list of names" },
        .{ "{\"enum\": 1}", "/enum: not a list" },
        .{ "{\"enum\": [{}]}", "/enum: holds an object or a list, which protomcp does not compare" },
        .{ "{\"enum\": [[1]]}", "/enum: holds an object or a list, which protomcp does not compare" },
        .{ "{\"minimum\": \"1\"}", "/minimum: not a number" },
        .{ "{\"maximum\": null}", "/maximum: not a number" },
        .{ "{\"anyOf\": []}", "/anyOf: not a list of one or more schemas" },
        .{ "{\"anyOf\": 3}", "/anyOf: not a list of one or more schemas" },
        .{ "{\"anyOf\": [true, 3]}", "/anyOf/1: not a schema (an object or a boolean)" },
        .{ "{\"$ref\": \"#/x\"}", "/$ref: resolves to nothing" },
        .{ "{\"$ref\": 1}", "/$ref: resolves to nothing" },
        .{ "{\"not\": {\"$ref\": \"#/$defs/Gone\"}}", "/not/$ref: resolves to nothing" },
    };
    for (cases) |c| try refused(c[0], c[1]);
}
