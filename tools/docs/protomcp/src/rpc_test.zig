// SPDX-License-Identifier: Apache-2.0
//! rpc.zig: what each kind of line is read as (a request, a notification, a response, or a line that is no message and its code and
//! message), which ids are kept, and the exact bytes of a result line and of an error line with and without an id and data.

const std = @import("std");
const rpc = @import("rpc.zig");
const K = @import("kit_test.zig");
const t = std.testing;

/// The parse of `line`, its answer dropped: what `invalid` runs again under every allocation failure.
fn parseOnly(a: std.mem.Allocator, line: []const u8) !void {
    _ = try rpc.parse(a, line);
}

fn invalid(line: []const u8, id: ?[]const u8, code: i32, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = (try rpc.parse(a, line)).invalid;
    try t.expectEqual(code, got.code);
    try t.expectEqualStrings(message, got.message);
    if (id) |want| {
        try t.expectEqualStrings(want, try std.json.Stringify.valueAlloc(a, got.id.?, .{}));
    } else try t.expect(got.id == null);
    try K.everyAllocationFails(parseOnly, .{line});
}

test "rpc: a line that is not JSON is -32700 with no id; JSON that is no message is -32600, with the id when it is one" {
    try invalid("{\"jsonrpc\":\"2.0\",", null, rpc.parse_error, "Parse error");
    try invalid("not json", null, rpc.parse_error, "Parse error");
    try invalid("{\"a\":1,\"a\":2}", null, rpc.parse_error, "Parse error");
    try invalid("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]", null, rpc.invalid_request, "Invalid Request: not a JSON object");
    try invalid("7", null, rpc.invalid_request, "Invalid Request: not a JSON object");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}", null, rpc.invalid_request, "Invalid Request: id is neither a string nor an integer");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":1.5,\"method\":\"ping\"}", null, rpc.invalid_request, "Invalid Request: id is neither a string nor an integer");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":-,\"method\":\"ping\"}", null, rpc.parse_error, "Parse error");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":{},\"method\":\"ping\"}", null, rpc.invalid_request, "Invalid Request: id is neither a string nor an integer");
    try invalid("{\"id\":7,\"method\":\"ping\"}", "7", rpc.invalid_request, "Invalid Request: jsonrpc is not \"2.0\"");
    try invalid("{\"jsonrpc\":2,\"id\":\"a\",\"method\":\"ping\"}", "\"a\"", rpc.invalid_request, "Invalid Request: jsonrpc is not \"2.0\"");
    try invalid("{\"jsonrpc\":\"1.0\",\"method\":\"ping\"}", null, rpc.invalid_request, "Invalid Request: jsonrpc is not \"2.0\"");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":-3}", "-3", rpc.invalid_request, "Invalid Request: no method");
    try invalid("{\"jsonrpc\":\"2.0\"}", null, rpc.invalid_request, "Invalid Request: no method");
    try invalid("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":3}", "1", rpc.invalid_request, "Invalid Request: method is not a string");
}

test "rpc: a request keeps its id as written, a notification has none, and a response is passed over" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const req = (try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":18446744073709551616,\"method\":\"tools/list\",\"params\":{\"x\":1}}")).request;
    try t.expectEqualStrings("18446744073709551616", req.id.number_string);
    try t.expectEqualStrings("tools/list", req.method);
    try t.expect(req.params.?.object.contains("x"));
    const named = (try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":\"abc\",\"method\":\"ping\"}")).request;
    try t.expectEqualStrings("abc", named.id.string);
    try t.expect(named.params == null);
    const note = (try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}")).notification;
    try t.expectEqualStrings("notifications/cancelled", note.method);
    try t.expect(note.params != null);
    try t.expect(try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}") == .response);
    try t.expect(try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":\"x\",\"error\":{\"code\":1,\"message\":\"m\"}}") == .response);
    // the client's answer to a line it could not read has a null id, and a response without an id is still no request to answer
    try t.expect(try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}") == .response);
    try t.expect(try rpc.parse(a, "{\"jsonrpc\":\"2.0\",\"result\":{}}") == .response);
}

test "rpc: result and error lines, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":\"123\",\"result\":{}}",
        try rpc.resultLine(a, .{ .string = "123" }, try rpc.object(a, &.{})),
    );
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32602,\"message\":\"Unknown tool: invalid_tool_name\"}}",
        try rpc.errorLine(a, .{ .number_string = "3" }, rpc.invalid_params, "Unknown tool: invalid_tool_name", null),
    );
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}",
        try rpc.errorLine(a, null, rpc.parse_error, "Parse error", null),
    );
    const data = try rpc.object(a, &.{ .{ "list", try rpc.array(a, &.{ .{ .string = "a" }, .{ .bool = true } }) }, .{ "n", .null } });
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32022,\"message\":\"m\\nn\",\"data\":{\"list\":[\"a\",true],\"n\":null}}}",
        try rpc.errorLine(a, .{ .number_string = "1" }, rpc.unsupported_protocol_version, "m\nn", data),
    );
    try K.everyAllocationFails(writeLines, .{});
}

/// Each kind of line written above, under the allocator given: run again under every allocation failure.
fn writeLines(a: std.mem.Allocator) !void {
    _ = try rpc.resultLine(a, .{ .string = "123" }, try rpc.object(a, &.{}));
    _ = try rpc.errorLine(a, null, rpc.parse_error, "Parse error", null);
    const data = try rpc.object(a, &.{ .{ "list", try rpc.array(a, &.{ .{ .string = "a" }, .{ .bool = true } }) }, .{ "n", .null } });
    _ = try rpc.errorLine(a, .{ .number_string = "1" }, rpc.unsupported_protocol_version, "m\nn", data);
}

test "rpc: the error codes are JSON-RPC's and MCP's" {
    try t.expectEqual(@as(i32, -32700), rpc.parse_error);
    try t.expectEqual(@as(i32, -32600), rpc.invalid_request);
    try t.expectEqual(@as(i32, -32601), rpc.method_not_found);
    try t.expectEqual(@as(i32, -32602), rpc.invalid_params);
    try t.expectEqual(@as(i32, -32022), rpc.unsupported_protocol_version);
}
