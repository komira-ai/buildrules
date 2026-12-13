// SPDX-License-Identifier: Apache-2.0
//! server.zig: write tools without and with --allow-writes, unknown and hidden tools, arguments that do not fit, the era chosen for
//! each line, no request or notification ever written, and each other answer of the two eras (initialize's negotiation, the
//! catalog's instructions in its reply and not in server/discover's, ping, the
//! modern era's -32022 and -32602, unknown methods, cursors, params of the wrong shape), each by its exact line; a call whose
//! arguments fit handed to the loop rather than answered, the request id a `notifications/cancelled` gives, and the result line of each
//! kind of reply.

const std = @import("std");
const server = @import("server.zig");
const rpc = @import("rpc.zig");
const K = @import("kit_test.zig");
const t = std.testing;

const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";

const converge_tool =
    \\{"name":"releases_converge","description":"How far a service's hosts are from its desired version. Changes nothing.",
++
    \\"inputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"service":{"type":"string"},"hostGroup":{"type":"string"}},"additionalProperties":false},
++
    \\"outputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"desired":{"type":"string"}}},
++
    \\"annotations":{"readOnlyHint":true}}
;

const set_desired_tool =
    \\{"name":"releases_set_desired","description":"Sets the version a service's hosts are to run.",
++
    \\"inputSchema":{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"object","properties":{"service":{"type":"string"},"version":{"type":"string"}},"additionalProperties":false},
++
    \\"annotations":{"readOnlyHint":false,"destructiveHint":true,"idempotentHint":false}}
;

const no_meta = "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32602,\"message\":\"Invalid params: no _meta io.modelcontextprotocol/protocolVersion, and no initialize before this request\"}}";

const Case = struct { []const u8, []const u8 };

fn replies(srv: *server.Server, cases: []const Case) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (cases) |c| {
        const before = srv.*;
        try t.expectEqualStrings(c[1], try K.reply(arena.allocator(), srv, c[0]));
        try K.everyAllocationFails(K.handleCopy, .{ before, c[0] });
    }
}

test "write_tool_minus_32602_without_flag_listed_with_it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var off = try K.serverOf(a, K.hostkeeper, false, &fake);
    try t.expect(off.serves(&off.cat.tools[0]) and !off.serves(&off.cat.tools[1]));
    try replies(&off, &.{
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}",
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"tools\":[" ++ converge_tool ++ "]}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_set_desired\",\"arguments\":{\"service\":\"a\",\"version\":\"1\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32602,\"message\":\"Tool releases_set_desired changes state, and this server was started without --allow-writes\"}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}",
        },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"tools\":[" ++ converge_tool ++ "]}}" },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_set_desired\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32602,\"message\":\"Tool releases_set_desired changes state, and this server was started without --allow-writes\"}}",
        },
    });
    try t.expectEqual(@as(usize, 0), fake.calls);
    var on = try K.serverOf(a, K.hostkeeper, true, &fake);
    try t.expect(on.serves(&on.cat.tools[1]));
    try replies(&on, &.{
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}",
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"tools\":[" ++ converge_tool ++ "," ++ set_desired_tool ++ "]}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_set_desired\",\"arguments\":{\"service\":\"a\",\"version\":\"1\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"{\\\"desired\\\":\\\"1.2\\\"}\"}],\"structuredContent\":{\"desired\":\"1.2\"},\"isError\":false}}",
        },
    });
    try t.expectEqual(@as(usize, 1), fake.calls);
}

test "unknown_tool_minus_32602" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, true, &fake);
    try replies(&srv, &.{
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"invalid_tool_name\",\"arguments\":{}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32602,\"message\":\"Unknown tool: invalid_tool_name\"}}",
        },
        // A hidden method (releases_force is ACCESS_HIDDEN in hostkeeper's protos) is not in the catalog protodoc writes: it is unknown here.
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_force\",\"arguments\":{}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32602,\"message\":\"Unknown tool: releases_force\"}}",
        },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}", "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}" },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"method\":\"tools/call\",\"params\":{\"name\":\"RELEASES_CONVERGE\"}}",
            "{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"error\":{\"code\":-32602,\"message\":\"Unknown tool: RELEASES_CONVERGE\"}}",
        },
    });
    try t.expectEqual(@as(usize, 0), fake.calls);
}

test "bad_argument_is_error_result" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    try replies(&srv, &.{
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":{\"hostGroup\":3}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"argument hostGroup: expected string, got number\"}],\"isError\":true}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":{\"host\":\"h1\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"argument host: not a field of the request\"}],\"isError\":true}}",
        },
        // arguments that are not an object fail the CallToolRequest schema itself: a protocol error, not a tool result
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":[3]}}",
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32602,\"message\":\"Invalid params: arguments is not an object\"}}",
        },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}", "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}" },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\",\"arguments\":{\"service\":true}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"argument service: expected string, got boolean\"}],\"isError\":true}}",
        },
    });
    try t.expectEqual(@as(usize, 0), fake.calls);
    // arguments left out are an empty object, which fits: the call runs
    try replies(&srv, &.{.{
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\"}}",
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"desired\\\":\\\"1.2\\\"}\"}],\"structuredContent\":{\"desired\":\"1.2\"},\"isError\":false}}",
    }});
    try t.expectEqual(@as(usize, 1), fake.calls);
}

test "era_chosen_per_line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const modern_list = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}";
    const modern_reply = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"tools\":[" ++ converge_tool ++ "]}}";
    const legacy_list = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\"}";
    const legacy_reply = "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"tools\":[" ++ converge_tool ++ "]}}";
    try replies(&srv, &.{
        // a modern line needs no initialize; a line without _meta, before initialize, names no protocol version
        .{ modern_list, modern_reply },
        .{ legacy_list, no_meta },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"c\",\"version\":\"1\"}}}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}" },
        // after it, each line is still served by its own era: legacy without _meta, modern with it, in any order
        .{ legacy_list, legacy_reply },
        .{ modern_list, modern_reply },
        .{ legacy_list, legacy_reply },
        // a _meta without a protocol version (a legacy client's progress token) is a legacy line
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"progressToken\":1}}}", legacy_reply },
        .{ modern_list, modern_reply },
    });
}

test "no_server_request_sent" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, true, &fake);
    // Every kind of line a client may send, in both eras, with the number of replies each must get (1 for a request or a line that is no
    // message, 0 for a notification, a response, or an empty line).
    const lines = [_]struct { []const u8, usize }{
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{" ++ meta ++ "}}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_set_desired\",\"arguments\":{}}}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"sampling\":{},\"elicitation\":{},\"roots\":{\"listChanged\":true}}}}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", 0 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/list\"}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\",\"arguments\":{}}}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":5}}", 0 },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/roots/list_changed\"}", 0 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":\"s1\",\"result\":{\"model\":\"m\"}}", 0 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"resources/list\"}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"prompts/list\",\"params\":{" ++ meta ++ "}}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tasks/list\"}", 1 },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"logging/setLevel\",\"params\":{\"level\":\"debug\"}}", 1 },
        .{ "", 0 },
        .{ "not json", 1 },
    };
    var input: std.ArrayList(u8) = .empty;
    var want: usize = 0;
    for (lines) |l| {
        try input.appendSlice(a, l[0]);
        try input.append(a, '\n');
        want += l[1];
    }
    const ran = try K.run(a, &srv, input.items);
    try K.everyAllocationFails(K.handleEach, .{ K.hostkeeper, input.items });
    var got: usize = 0;
    var it = std.mem.splitScalar(u8, ran.stdout, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        got += 1;
        const o = (try rpc.parseValue(a, line)).object;
        // every line written is a response: never a method, so never a request or a notification of the server's own
        try t.expect(!o.contains("method"));
        try t.expectEqualStrings("2.0", o.get("jsonrpc").?.string);
        try t.expect(o.contains("result") != o.contains("error"));
    }
    try t.expectEqual(want, got);
    try t.expect(std.mem.endsWith(u8, ran.stdout, "\n"));
}

test "server: initialize answers the client's legacy revision, else the newest; a second initialize negotiates again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const result = "\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}";
    try replies(&srv, &.{
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2026-07-28\"}}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\"," ++ result },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1.0.0\"}}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"protocolVersion\":\"2025-11-25\"," ++ result },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}", "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"protocolVersion\":\"2025-06-18\"," ++ result },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\"}", "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32602,\"message\":\"Invalid params: protocolVersion is not a string\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"initialize\",\"params\":{\"protocolVersion\":20}}", "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32602,\"message\":\"Invalid params: protocolVersion is not a string\"}}" },
    });
    try t.expectEqualStrings(server.legacy_revisions[1], srv.legacy.?);
}

test "server: initialize carries the catalog's instructions after serverInfo, in each legacy revision, and server/discover does not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.guided, false, &fake);
    const tail = "\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"guided\",\"version\":\"1.0.0\"},\"instructions\":\"Start with get_weather and pass a city name.\\nset_units changes every later reply.\"}}";
    try replies(&srv, &.{
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\"," ++ tail },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"protocolVersion\":\"2025-06-18\"," ++ tail },
        // the modern result has no instructions member: server/discover is as it is for a catalog without them
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"server/discover\",\"params\":{" ++ meta ++ "}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"2025-11-25\",\"2025-06-18\"],\"capabilities\":{\"tools\":{}},\"_meta\":{\"io.modelcontextprotocol/serverInfo\":{\"name\":\"guided\",\"version\":\"1.0.0\"}}}}",
        },
    });
    // a catalog without instructions answers with the three members alone
    var plain = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const got = try K.reply(arena.allocator(), &plain, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}");
    try t.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}", got);
}

test "server: ping is answered before initialize; any other legacy request is not; unknown methods are -32601 in either era" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    try replies(&srv, &.{
        .{ "{\"jsonrpc\":\"2.0\",\"id\":\"123\",\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"id\":\"123\",\"result\":{}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\"}}", no_meta },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/list\",\"params\":{\"_meta\":1}}", no_meta },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\",\"params\":{" ++ meta ++ "}}", "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32601,\"message\":\"Method not found: ping\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"initialize\",\"params\":{" ++ meta ++ ",\"protocolVersion\":\"2025-11-25\"}}", "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"Method not found: initialize\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}", "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"prompts/list\"}", "{\"jsonrpc\":\"2.0\",\"id\":9,\"error\":{\"code\":-32601,\"message\":\"Method not found: prompts/list\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"server/discover\"}", "{\"jsonrpc\":\"2.0\",\"id\":10,\"error\":{\"code\":-32601,\"message\":\"Method not found: server/discover\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"id\":11,\"result\":{}}" },
    });
}

test "server: the modern era's refusals: a version not served (-32022), a version not a string (also of a call), and client capabilities missing or not an object" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const pv = "\"io.modelcontextprotocol/protocolVersion\"";
    try replies(&srv, &.{
        // a legacy revision named in _meta is not served there: it needs initialize, and the reply lists it among the versions served
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{\"_meta\":{" ++ pv ++ ":\"2025-11-25\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32022,\"message\":\"Unsupported protocol version\",\"data\":{\"supported\":[\"2026-07-28\",\"2025-11-25\",\"2025-06-18\"],\"requested\":\"2025-11-25\"}}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{\"_meta\":{" ++ pv ++ ":7}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32602,\"message\":\"Invalid params: _meta io.modelcontextprotocol/protocolVersion is not a string\"}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"server/discover\",\"params\":{\"_meta\":{" ++ pv ++ ":\"" ++ server.modern_revision ++ "\"}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32602,\"message\":\"Invalid params: _meta io.modelcontextprotocol/clientCapabilities is required\"}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/list\",\"params\":{\"_meta\":{" ++ pv ++ ":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":[]}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32602,\"message\":\"Invalid params: _meta io.modelcontextprotocol/clientCapabilities is not an object\"}}",
        },
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"resources/list\",\"params\":{" ++ meta ++ "}}",
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"error\":{\"code\":-32601,\"message\":\"Method not found: resources/list\"}}",
        },
        // a call is refused the same way, before its arguments are read
        .{
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\",\"_meta\":{" ++ pv ++ ":7}}}",
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32602,\"message\":\"Invalid params: _meta io.modelcontextprotocol/protocolVersion is not a string\"}}",
        },
    });
}

test "server: params that are not an object, a cursor, and a call without a name are -32602 in either era" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const cursor = "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32602,\"message\":\"Invalid params: unknown cursor\"}}";
    const unnamed = "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32602,\"message\":\"Invalid params: name is not a string\"}}";
    try replies(&srv, &.{
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":[1]}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32602,\"message\":\"Invalid params: params is not an object\"}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ ",\"cursor\":\"next-page-cursor\"}}", cursor },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{" ++ meta ++ "}}", unnamed },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":7}}", unnamed },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\"}}", "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"1.0.0\"}}}" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{\"cursor\":null}}", cursor },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\"}", unnamed },
    });
}

test "server: what is not a request: an empty line, a lone carriage return, a response, notifications, and a line that is no message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    const Want = struct { []const u8, ?[]const u8, ?[]const u8 };
    const cases = [_]Want{
        .{ "", null, "protomcp: an empty line, passed over" },
        .{ "\r", null, "protomcp: an empty line, passed over" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}", null, "protomcp: a response, passed over: protomcp sends no requests" },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", null, null },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}", null, null },
        .{ "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}", null, "protomcp: the notification notifications/progress, passed over" },
        .{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\r", "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}", null },
        .{ "{", "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}", null },
    };
    for (cases) |c| {
        try K.everyAllocationFails(K.handleCopy, .{ srv, c[0] });
        const got = try srv.handle(a, c[0]);
        if (c[1]) |r| try t.expectEqualStrings(r, got.reply.?) else try t.expect(got.reply == null);
        if (c[2]) |l| try t.expectEqualStrings(l, got.log.?) else try t.expect(got.log == null);
    }
}

test "server: a line too long to read is answered with -32600 and no id, and logged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try server.tooLong(arena.allocator(), 64);
    try t.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"Invalid Request: a line over 64 bytes\"}}", got.reply.?);
    try t.expectEqualStrings("protomcp: a line too long to read, passed over to its end", got.log.?);
    try K.everyAllocationFails(tooLongOnly, .{});
}

fn tooLongOnly(a: std.mem.Allocator) !void {
    _ = try server.tooLong(a, 64);
}

test "server: the revisions served, newest first" {
    try t.expectEqual(@as(usize, 3), server.supported_revisions.len);
    try t.expectEqualStrings(server.modern_revision, server.supported_revisions[0]);
    try t.expectEqualStrings("2025-11-25", server.supported_revisions[1]);
    try t.expectEqualStrings("2025-06-18", server.supported_revisions[2]);
}

test "server: a call whose arguments fit is handed to the loop in its era, unanswered; a refused one is answered at once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    const modern = try srv.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":\"m\",\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":{\"service\":\"w\"}}}");
    try t.expect(modern.reply == null and modern.log == null and modern.cancel == null);
    try t.expectEqualStrings("m", modern.call.?.id.string);
    try t.expectEqualStrings("releases_converge", modern.call.?.tool.name);
    try t.expectEqualStrings("w", modern.call.?.arguments.object.get("service").?.string);
    try t.expect(modern.call.?.modern);
    // a modern _meta the server does not serve refuses the call before its tool is looked at
    const bad = try srv.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2025-11-25\"},\"name\":\"nope\"}}");
    try t.expect(bad.call == null and std.mem.indexOf(u8, bad.reply.?, "-32022") != null);
    _ = try srv.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}");
    const legacy = try srv.handle(a, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\"}}");
    try t.expect(legacy.reply == null and !legacy.call.?.modern);
    try t.expectEqual(@as(usize, 0), legacy.call.?.arguments.object.count());
    try t.expectEqual(@as(usize, 0), fake.calls);
}

test "server: notifications/cancelled gives its requestId to stop when it is a string or an integer, and nothing otherwise" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    const head = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\"";
    const number = try srv.handle(a, head ++ ",\"params\":{\"requestId\":12,\"reason\":\"r\"}}");
    try t.expectEqualStrings("12", number.cancel.?.number_string);
    try t.expect(number.reply == null and number.log == null and number.call == null);
    try t.expectEqualStrings("x", (try srv.handle(a, head ++ ",\"params\":{\"requestId\":\"x\"}}")).cancel.?.string);
    for ([_][]const u8{ "}", ",\"params\":[1]}", ",\"params\":{}}", ",\"params\":{\"requestId\":1.5}}", ",\"params\":{\"requestId\":null}}" }) |rest| {
        const got = try srv.handle(a, try std.mem.concat(a, u8, &.{ head, rest }));
        try t.expect(got.cancel == null and got.reply == null and got.log == null);
    }
}

test "server: the result line of a reply: structured content when it has one, isError, and unconfirmed only when set" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"{}\"}],\"structuredContent\":{},\"isError\":false}}",
        try server.callResult(a, .{ .integer = 1 }, true, .{ .text = "{}", .structured = rpc.emptyObject(a) }),
    );
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":\"u\",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"maybe\"}],\"isError\":true,\"unconfirmed\":true}}",
        try server.callResult(a, .{ .string = "u" }, false, .{ .text = "maybe", .is_error = true, .unconfirmed = true }),
    );
}
