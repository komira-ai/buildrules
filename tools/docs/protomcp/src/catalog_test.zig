// SPDX-License-Identifier: Apache-2.0
//! catalog.zig: a catalog of the two hand-written fixtures is read whole, field by field; a catalog of another schema number is refused
//! by that number before anything else is read; each other refusal, each with its exact line; a key the reader does not know is passed
//! over; the optional `instructions` (1 to 4096 bytes, counted in bytes) and its refusals; and the name check MCP's tool names are held to.

const std = @import("std");
const catalog = @import("catalog.zig");
const K = @import("kit_test.zig");
const t = std.testing;

/// The load of `bytes`, its answer dropped: what `loaded` and `expectRefused` run again under every allocation failure.
fn loadOnly(a: std.mem.Allocator, bytes: []const u8) !void {
    _ = try catalog.load(a, bytes);
}

fn loaded(a: std.mem.Allocator, bytes: []const u8) !catalog.Catalog {
    try K.everyAllocationFails(loadOnly, .{bytes});
    return switch (try catalog.load(a, bytes)) {
        .catalog => |c| c,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.Refused;
        },
    };
}

fn expectRefused(bytes: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try catalog.load(arena.allocator(), bytes)) {
        .catalog => return error.NotRefused,
        .refused => |got| try t.expectEqualStrings(why, got),
    }
    try K.everyAllocationFails(loadOnly, .{bytes});
}

test "catalog: the hostkeeper fixture is read whole: server, tools in order, access, argv, schemas and annotations" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try loaded(arena.allocator(), @embedFile("testdata/hostkeeper.catalog.json"));
    try t.expectEqualStrings("hostkeeper", c.server);
    try t.expectEqual(@as(usize, 2), c.tools.len);
    const converge = c.tools[0];
    try t.expectEqualStrings("releases_converge", converge.name);
    try t.expectEqualStrings("hostkeeper.operator.v1.Releases/Converge", converge.method);
    try t.expectEqual(catalog.Access.read, converge.access);
    try t.expectEqual(@as(usize, 2), converge.argv.len);
    try t.expectEqualStrings("releases", converge.argv[0]);
    try t.expectEqualStrings("converge", converge.argv[1]);
    try t.expectEqualStrings("How far a service's hosts are from its desired version. Changes nothing.", converge.description);
    try t.expect(converge.input_schema.object.contains("properties"));
    try t.expect(converge.output_schema != null);
    try t.expect(converge.annotations.?.object.get("readOnlyHint").?.bool);
    const set = c.tools[1];
    try t.expectEqual(catalog.Access.write, set.access);
    try t.expect(set.output_schema == null);
    try t.expect(c.find("releases_set_desired").? == &c.tools[1]);
    try t.expect(c.find("releases_force") == null);
}

test "catalog: a tool with neither outputSchema nor annotations is read, and keys the reader does not name are passed over" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const c = try loaded(arena.allocator(),
        \\{"schema": 1, "server": "s", "later": [1], "tools": [{"name": "a.b-c_D9", "method": "p.S/M", "access": "read", "argv": ["x"],
        \\ "description": "", "inputSchema": {"type": "object"}, "title": "later too"}]}
    );
    try t.expectEqualStrings("a.b-c_D9", c.tools[0].name);
    try t.expect(c.tools[0].annotations == null);
    const empty = try loaded(arena.allocator(), "{\"schema\": 1, \"server\": \"s\", \"tools\": []}");
    try t.expectEqual(@as(usize, 0), empty.tools.len);
}

test "catalog_other_schema_refused" {
    // Another schema number is refused by that number alone, before the server or the tools are read.
    try expectRefused("{\"schema\": 2, \"server\": \"hostkeeper\", \"tools\": []}", "schema 2: this protomcp reads schema 1 only");
    try expectRefused("{\"schema\": 0}", "schema 0: this protomcp reads schema 1 only");
    try expectRefused("{\"schema\": 1.0, \"tools\": \"anything\"}", "schema 1.0: this protomcp reads schema 1 only");
    try expectRefused("{\"tools\": []}", "no schema number");
    try expectRefused("{\"schema\": \"1\"}", "the schema is not a number");
}

test "catalog: a file that is not a JSON object, and each missing or ill-typed top-level key, is refused" {
    try expectRefused("{\"schema\": 1,", "not JSON (UnexpectedEndOfInput)");
    try expectRefused("{\"schema\": 1, \"schema\": 1}", "not JSON (DuplicateField)");
    try expectRefused("[1]", "not a JSON object");
    try expectRefused("{\"schema\": 1}", "no server");
    try expectRefused("{\"schema\": 1, \"server\": \"\"}", "server is not a non-empty string");
    try expectRefused("{\"schema\": 1, \"server\": 7}", "server is not a non-empty string");
    try expectRefused("{\"schema\": 1, \"server\": \"s\"}", "no tools");
    try expectRefused("{\"schema\": 1, \"server\": \"s\", \"tools\": {}}", "tools is not an array");
}

fn tool(comptime body: []const u8) []const u8 {
    return "{\"schema\": 1, \"server\": \"s\", \"tools\": [" ++ body ++ "]}";
}

const ok_tail = "\"method\": \"p.S/M\", \"access\": \"read\", \"argv\": [\"x\"], \"description\": \"d\", \"inputSchema\": {\"type\": \"object\"}";

test "catalog: each refusal of a tool names the tool's index, and its name once it has one" {
    try expectRefused(tool("7"), "tools[0]: not an object");
    try expectRefused(tool("{}"), "tools[0]: no name");
    try expectRefused(tool("{\"name\": \"a b\"}"), "tools[0]: name is not 1 to 128 of A-Z, a-z, 0-9, _, - and .");
    try expectRefused(tool("{\"name\": 3}"), "tools[0]: name is not 1 to 128 of A-Z, a-z, 0-9, _, - and .");
    try expectRefused(tool("{\"name\": \"n\"}"), "tools[0]: tool n: no method");
    try expectRefused(tool("{\"name\": \"n\", \"method\": \"\"}"), "tools[0]: tool n: method is not a non-empty string");
    try expectRefused(tool("{\"name\": \"n\", \"method\": 1}"), "tools[0]: tool n: method is not a non-empty string");
    const m = "{\"name\": \"n\", \"method\": \"p.S/M\"";
    try expectRefused(tool(m ++ "}"), "tools[0]: tool n: no access");
    try expectRefused(tool(m ++ ", \"access\": \"hidden\"}"), "tools[0]: tool n: access is neither read nor write");
    try expectRefused(tool(m ++ ", \"access\": 1}"), "tools[0]: tool n: access is neither read nor write");
    const ma = m ++ ", \"access\": \"write\"";
    try expectRefused(tool(ma ++ "}"), "tools[0]: tool n: no argv");
    try expectRefused(tool(ma ++ ", \"argv\": []}"), "tools[0]: tool n: argv is not a list of one or more words");
    try expectRefused(tool(ma ++ ", \"argv\": \"x\"}"), "tools[0]: tool n: argv is not a list of one or more words");
    try expectRefused(tool(ma ++ ", \"argv\": [\"x\", \"\"]}"), "tools[0]: tool n: argv holds a word that is not a non-empty string");
    try expectRefused(tool(ma ++ ", \"argv\": [2]}"), "tools[0]: tool n: argv holds a word that is not a non-empty string");
    const mav = ma ++ ", \"argv\": [\"x\"]";
    try expectRefused(tool(mav ++ "}"), "tools[0]: tool n: no description");
    try expectRefused(tool(mav ++ ", \"description\": null}"), "tools[0]: tool n: description is not a string");
    const mavd = mav ++ ", \"description\": \"d\"";
    try expectRefused(tool(mavd ++ "}"), "tools[0]: tool n: no inputSchema");
    try expectRefused(tool(mavd ++ ", \"inputSchema\": true}"), "tools[0]: tool n: inputSchema is not an object");
    try expectRefused(tool(mavd ++ ", \"inputSchema\": {}}"), "tools[0]: tool n: inputSchema is not of type object");
    try expectRefused(tool(mavd ++ ", \"inputSchema\": {\"type\": 1}}"), "tools[0]: tool n: inputSchema is not of type object");
    try expectRefused(tool(mavd ++ ", \"inputSchema\": {\"type\": \"array\"}}"), "tools[0]: tool n: inputSchema is not of type object");
    try expectRefused(
        tool(mavd ++ ", \"inputSchema\": {\"type\": \"object\", \"properties\": {\"q\": {\"if\": true}}}}"),
        "tools[0]: tool n: inputSchema/properties/q/if: a keyword protomcp does not check",
    );
    const full = mavd ++ ", \"inputSchema\": {\"type\": \"object\"}";
    try expectRefused(tool(full ++ ", \"outputSchema\": []}"), "tools[0]: tool n: outputSchema is not an object");
    try expectRefused(tool(full ++ ", \"annotations\": 1}"), "tools[0]: tool n: annotations is not an object");
}

test "catalog: two tools of one name are refused, the second named" {
    try expectRefused(tool("{\"name\": \"a\", " ++ ok_tail ++ "}, {\"name\": \"b\", " ++ ok_tail ++ "}, {\"name\": \"a\", " ++ ok_tail ++ "}"), "tool a: named twice");
}

/// A catalog of no tools whose `instructions` is the JSON text `value`.
fn withInstructions(comptime value: []const u8) []const u8 {
    return "{\"schema\": 1, \"server\": \"s\", \"instructions\": " ++ value ++ ", \"tools\": []}";
}

fn quoted(comptime text: []const u8) []const u8 {
    return "\"" ++ text ++ "\"";
}

test "catalog: instructions are read as written, and null when the catalog has none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const guided = try loaded(a, K.guided);
    try t.expectEqualStrings("Start with get_weather and pass a city name.\nset_units changes every later reply.", guided.instructions.?);
    try t.expectEqual(@as(usize, 1), guided.tools.len);
    try t.expect((try loaded(a, K.hostkeeper)).instructions == null);
    try t.expect((try loaded(a, K.weather)).instructions == null);
}

test "catalog: instructions of 1 and of 4096 bytes are taken; of 0 and of 4097 bytes, or not a string, are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try loaded(a, withInstructions(quoted("x")));
    try t.expectEqualStrings("x", one.instructions.?);
    const longest = try loaded(a, withInstructions(quoted("x" ** 4096)));
    try t.expectEqual(@as(usize, 4096), longest.instructions.?.len);
    // the bound is bytes, not characters: 2048 two-byte characters fit, 2049 do not
    const wide = try loaded(a, withInstructions(quoted("é" ** 2048)));
    try t.expectEqual(@as(usize, 4096), wide.instructions.?.len);
    const why = "instructions: not a string of 1 to 4096 bytes";
    try expectRefused(withInstructions(quoted("")), why);
    try expectRefused(withInstructions(quoted("x" ** 4097)), why);
    try expectRefused(withInstructions(quoted("é" ** 2049)), why);
    try expectRefused(withInstructions("7"), why);
    try expectRefused(withInstructions("null"), why);
    try expectRefused(withInstructions("[\"x\"]"), why);
    try expectRefused(withInstructions("{}"), why);
}

test "catalog: toolName takes 1 to 128 of the characters MCP allows" {
    try t.expect(catalog.toolName("x"));
    try t.expect(catalog.toolName("admin.tools.list"));
    try t.expect(catalog.toolName("DATA_EXPORT_v2-b"));
    try t.expect(catalog.toolName("a" ** 128));
    try t.expect(!catalog.toolName("a" ** 129));
    try t.expect(!catalog.toolName(""));
    try t.expect(!catalog.toolName("a,b"));
    try t.expect(!catalog.toolName("a/b"));
}
