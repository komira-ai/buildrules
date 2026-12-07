// SPDX-License-Identifier: Apache-2.0
//! JSON-RPC 2.0 as MCP's stdio transport carries it: one message per line, read here into a request, a notification, a response or a
//! line that is none of them, and one reply written back per request, as a line with no newline in it.
//!
//! A line that is not JSON is answered with -32700 (Parse error); a line that is JSON but no message (not an object, `jsonrpc` other
//! than "2.0", an `id` that is neither a string nor an integer, a `method` that is not a string, no `method` and no `result` or `error`)
//! with -32600 (Invalid Request). Such an answer carries the request's `id` when the line had a valid one and no `id` otherwise (MCP's
//! error response makes `id` optional for a request whose id could not be read; it is never `null`). A message with `id`, `method` and
//! no reply shape is a request; with `method` and no `id`, a notification, which is never answered; with `result` or `error` and no
//! `method`, whatever its `id` holds, a response, which protomcp never asked for (it sends no requests) and passes over. A batch (a JSON array) is not a message: MCP
//! has none.
//!
//! Numbers are kept as their text (std.json's `number_string`), so an `id` is written back exactly as it came.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const parse_error = -32700;
pub const invalid_request = -32600;
pub const method_not_found = -32601;
pub const invalid_params = -32602;
/// MCP's UnsupportedProtocolVersionError (the 2026-07-28 revision's base protocol and versioning pages; its schema's
/// UNSUPPORTED_PROTOCOL_VERSION).
pub const unsupported_protocol_version = -32022;

pub const Request = struct { id: Value, method: []const u8, params: ?Value };
pub const Notification = struct { method: []const u8, params: ?Value };
pub const Invalid = struct { id: ?Value, code: i32, message: []const u8 };

pub const Message = union(enum) {
    request: Request,
    notification: Notification,
    response,
    invalid: Invalid,
};

/// Whether `v` is an id JSON-RPC and MCP allow: a string, or a number written as an integer.
pub fn validId(v: Value) bool {
    return switch (v) {
        .string => true,
        // The parser gives only valid JSON numbers: an integer is one with no fraction or exponent.
        .number_string => |s| std.mem.indexOfAny(u8, s, ".eE") == null,
        else => false,
    };
}

/// Parses a JSON value with every number kept as its text.
pub fn parseValue(a: Allocator, text: []const u8) (Allocator.Error || error{NotJson})!Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{ .parse_numbers = false }) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.NotJson,
    };
}

/// The message one line holds (the line without its newline).
pub fn parse(a: Allocator, line: []const u8) Allocator.Error!Message {
    const v = parseValue(a, line) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson => return .{ .invalid = .{ .id = null, .code = parse_error, .message = "Parse error" } },
    };
    if (v != .object) return .{ .invalid = .{ .id = null, .code = invalid_request, .message = "Invalid Request: not a JSON object" } };
    const o = v.object;
    // A line with a result or an error and no method is the client's response, passed over whatever its id holds: a response to a
    // line the client could not read carries `"id": null`, and a response is never answered.
    if (!o.contains("method") and (o.contains("result") or o.contains("error"))) return .response;
    const raw_id = o.get("id");
    if (raw_id != null and !validId(raw_id.?)) {
        return .{ .invalid = .{ .id = null, .code = invalid_request, .message = "Invalid Request: id is neither a string nor an integer" } };
    }
    const version = o.get("jsonrpc");
    if (version == null or version.? != .string or !std.mem.eql(u8, version.?.string, "2.0")) {
        return .{ .invalid = .{ .id = raw_id, .code = invalid_request, .message = "Invalid Request: jsonrpc is not \"2.0\"" } };
    }
    const method = o.get("method") orelse
        return .{ .invalid = .{ .id = raw_id, .code = invalid_request, .message = "Invalid Request: no method" } };
    if (method != .string) return .{ .invalid = .{ .id = raw_id, .code = invalid_request, .message = "Invalid Request: method is not a string" } };
    const params = o.get("params");
    if (raw_id) |id| return .{ .request = .{ .id = id, .method = method.string, .params = params } };
    return .{ .notification = .{ .method = method.string, .params = params } };
}

/// A JSON object of `entries`, in their order.
pub fn object(a: Allocator, entries: []const Entry) Allocator.Error!Value {
    var o = std.json.ObjectMap.init(a);
    try o.ensureTotalCapacity(entries.len);
    for (entries) |e| o.putAssumeCapacity(e[0], e[1]);
    return .{ .object = o };
}

/// A member of an object: its name and its value.
pub const Entry = struct { []const u8, Value };

/// An empty JSON object, which allocates nothing.
pub fn emptyObject(a: Allocator) Value {
    return .{ .object = std.json.ObjectMap.init(a) };
}

/// A JSON array of `items`.
pub fn array(a: Allocator, items: []const Value) Allocator.Error!Value {
    var list = std.json.Array.init(a);
    try list.appendSlice(items);
    return .{ .array = list };
}

/// The line of a result: `{"jsonrpc":"2.0","id":<id>,"result":<result>}`.
pub fn resultLine(a: Allocator, id: Value, result: Value) Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, try object(a, &.{ .{ "jsonrpc", .{ .string = "2.0" } }, .{ "id", id }, .{ "result", result } }), .{});
}

/// The line of an error: `{"jsonrpc":"2.0","id":<id>,"error":{"code":<code>,"message":<message>[,"data":<data>]}}`, without `id`
/// when it is null.
pub fn errorLine(a: Allocator, id: ?Value, code: i32, message: []const u8, data: ?Value) Allocator.Error![]const u8 {
    const c: Entry = .{ "code", .{ .integer = code } };
    const m: Entry = .{ "message", .{ .string = message } };
    const err = if (data) |d| try object(a, &.{ c, m, .{ "data", d } }) else try object(a, &.{ c, m });
    const v: Entry = .{ "jsonrpc", .{ .string = "2.0" } };
    const line = if (id) |i| try object(a, &.{ v, .{ "id", i }, .{ "error", err } }) else try object(a, &.{ v, .{ "error", err } });
    return std.json.Stringify.valueAlloc(a, line, .{});
}
