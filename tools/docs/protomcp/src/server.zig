// SPDX-License-Identifier: Apache-2.0
//! The MCP server side of protomcp: one line in, at most one line out, in either protocol era, chosen for each line.
//!
//! The modern era (the MCP revision 2026-07-28) has no handshake: every request carries its protocol version in
//! `params._meta["io.modelcontextprotocol/protocolVersion"]`, and a request that holds that key is served by it, whatever came before
//! on the connection. A version other than 2026-07-28 is answered with -32022, UnsupportedProtocolVersionError, whose `data` lists the
//! versions served and the one asked for (the 2026-07-28 versioning page, "Protocol Version Negotiation"). A modern request must also
//! carry `io.modelcontextprotocol/clientCapabilities`, an object (-32602 otherwise, the base protocol page, `_meta`). Its methods are
//! `server/discover`, `tools/list` and `tools/call`; each result starts with `"resultType": "complete"`.
//!
//! The legacy era (the MCP revisions 2025-11-25 and 2025-06-18) starts with `initialize`: the reply names the client's revision when it
//! is one of the two, else 2025-11-25, and the process then serves requests without `_meta` by that revision until it ends (a second
//! `initialize` negotiates again). Its methods are `ping`, `tools/list` and `tools/call`; `notifications/initialized` is taken and
//! changes nothing, and a request served before the `initialize` reply other than `ping` is -32602, as it names no protocol version.
//!
//! Both eras serve the same tools: the catalog's read tools, and its write tools only when the server was started with writes allowed
//! (`--allow-writes`). `tools/list` returns them all in the catalog's order, with no cursor; a request that sends a cursor is -32602,
//! since this server never hands one out. `tools/call` of a name the catalog does not hold (a hidden method is not in it) is -32602
//! `Unknown tool: <name>`, the tools pages' example; of a write tool without writes allowed, -32602 too. Arguments that do not fit the
//! tool's input schema (args.zig) are a tool result with `isError: true`; arguments that fit are a `Call` the stdio loop hands to the
//! runner (`Runner`, cli.zig and calls.zig), whose reply becomes the tool result (`callResult`). A `notifications/cancelled` whose
//! `requestId` is an id gives that id to the loop, which stops the call and writes nothing for it. Any other method is -32601.
//!
//! The catalog's `instructions`, when it has them, are the `instructions` of the legacy `initialize` result (after `serverInfo`). The
//! modern `server/discover` result is unchanged: the result tools/docs/README.md documents for it has no such member.
//!
//! The server never writes a request or a notification: no `ping` of its own, no sampling, elicitation, roots, logging or progress,
//! and it declares only the `tools` capability (no resources, prompts, tasks or list-changed notifications).

const std = @import("std");
const catalog = @import("catalog.zig");
const args = @import("args.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The modern MCP revision: no initialize, a protocol version in each request's _meta.
pub const modern_revision = "2026-07-28";
/// The legacy MCP revisions, served after initialize, newest first.
pub const legacy_revisions = [_][]const u8{ "2025-11-25", "2025-06-18" };
/// Every revision served, newest first: `supportedVersions` of server/discover and `supported` of -32022.
pub const supported_revisions = [_][]const u8{modern_revision} ++ legacy_revisions;

pub const meta_protocol_version = "io.modelcontextprotocol/protocolVersion";
pub const meta_client_capabilities = "io.modelcontextprotocol/clientCapabilities";
pub const meta_server_info = "io.modelcontextprotocol/serverInfo";

/// What a call returned: the text of its one content item, its structured content when it has one, whether it failed, and whether
/// the command said the call may have taken effect without confirming it (`"unconfirmed": true` in the result).
pub const Reply = struct { text: []const u8, structured: ?Value = null, is_error: bool = false, unconfirmed: bool = false };

/// Set once to ask a running call to stop: the runner then ends what it started, and its reply is never written.
pub const Stop = std.atomic.Value(bool);

/// What runs a call whose arguments fit: `call` gets the tool, the arguments (a JSON object) and the call's stop flag, and returns the
/// call's reply. It is called from the threads of calls.zig, several at once, so it keeps no state of its own between calls.
pub const Runner = struct {
    ptr: *anyopaque,
    callFn: *const fn (ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value, stop: *const Stop) Allocator.Error!Reply,

    pub fn call(self: Runner, a: Allocator, tool: *const catalog.Tool, arguments: Value, stop: *const Stop) Allocator.Error!Reply {
        return self.callFn(self.ptr, a, tool, arguments, stop);
    }
};

/// A `tools/call` whose arguments fit, for the runner: the request's id, the tool, the arguments, and the era its result is written in.
pub const Call = struct { id: Value, tool: *const catalog.Tool, arguments: Value, modern: bool };

pub const Config = struct {
    /// Whether write tools are listed and called (`--allow-writes`).
    allow_writes: bool = false,
    /// The `version` of the server's `serverInfo` (its name is the catalog's `server`).
    version: []const u8,
};

/// What one line gives: the reply line to write to stdout (no newline), a line to log to stderr, a call to run (its reply is written
/// when it ends), and the id of a call to stop (`notifications/cancelled`); each may be null.
pub const Answer = struct { reply: ?[]const u8 = null, log: ?[]const u8 = null, call: ?Call = null, cancel: ?Value = null };

pub const Server = struct {
    cat: catalog.Catalog,
    config: Config,
    runner: Runner,
    /// The legacy revision `initialize` agreed on, or null before one.
    legacy: ?[]const u8 = null,

    /// Whether `tool` is listed and called.
    pub fn serves(self: *const Server, tool: *const catalog.Tool) bool {
        return tool.access == .read or self.config.allow_writes;
    }

    /// The answer to one line (without its newline; a final `\r` is taken off).
    pub fn handle(self: *Server, a: Allocator, raw: []const u8) Allocator.Error!Answer {
        const line = if (std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
        if (line.len == 0) return .{ .log = "protomcp: an empty line, passed over" };
        switch (try rpc.parse(a, line)) {
            .invalid => |e| return .{ .reply = try rpc.errorLine(a, e.id, e.code, e.message, null) },
            .response => return .{ .log = "protomcp: a response, passed over: protomcp sends no requests" },
            .notification => |n| {
                if (std.mem.eql(u8, n.method, "notifications/initialized")) return .{};
                if (std.mem.eql(u8, n.method, "notifications/cancelled")) return cancelled(n.params);
                return .{ .log = try std.fmt.allocPrint(a, "protomcp: the notification {s}, passed over", .{n.method}) };
            },
            .request => |r| return self.request(a, r),
        }
    }

    fn request(self: *Server, a: Allocator, r: rpc.Request) Allocator.Error!Answer {
        const params: ?std.json.ObjectMap = if (r.params) |p| switch (p) {
            .object => |o| o,
            else => return .{ .reply = try rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: params is not an object", null) },
        } else null;
        if (std.mem.eql(u8, r.method, "tools/call")) {
            const meta = modernMeta(params);
            const refused = if (meta) |m|
                try self.modernError(a, r, m)
            else if (self.legacy == null)
                try rpc.errorLine(a, r.id, rpc.invalid_params, no_era, null)
            else
                null;
            if (refused) |line| return .{ .reply = line };
            return self.call(a, r.id, params, meta != null);
        }
        return .{ .reply = try self.other(a, r, params) };
    }

    /// The answer to every request but `tools/call`.
    fn other(self: *Server, a: Allocator, r: rpc.Request, params: ?std.json.ObjectMap) Allocator.Error![]const u8 {
        if (modernMeta(params)) |meta| return self.modern(a, r, params.?, meta);
        if (std.mem.eql(u8, r.method, "initialize")) return self.initialize(a, r, params);
        if (self.legacy == null and !std.mem.eql(u8, r.method, "ping")) return rpc.errorLine(a, r.id, rpc.invalid_params, no_era, null);
        if (std.mem.eql(u8, r.method, "ping")) return rpc.resultLine(a, r.id, rpc.emptyObject(a));
        if (std.mem.eql(u8, r.method, "tools/list")) return self.list(a, r.id, params, false);
        return methodNotFound(a, r);
    }

    /// The error line of a modern request whose `_meta` this server does not serve: a version that is not a string or not `modern_revision`,
    /// or client capabilities missing or not an object; null when it serves it.
    fn modernError(_: *Server, a: Allocator, r: rpc.Request, meta: Meta) Allocator.Error!?[]const u8 {
        const version = meta.version;
        if (version != .string) return try rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_protocol_version ++ " is not a string", null);
        if (!std.mem.eql(u8, version.string, modern_revision)) {
            const data = try rpc.object(a, &.{ .{ "supported", try revisions(a) }, .{ "requested", version } });
            return try rpc.errorLine(a, r.id, rpc.unsupported_protocol_version, "Unsupported protocol version", data);
        }
        const caps = meta.object.get(meta_client_capabilities) orelse
            return try rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_client_capabilities ++ " is required", null);
        if (caps != .object) return try rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_client_capabilities ++ " is not an object", null);
        return null;
    }

    fn modern(self: *Server, a: Allocator, r: rpc.Request, params: std.json.ObjectMap, meta: Meta) Allocator.Error![]const u8 {
        if (try self.modernError(a, r, meta)) |line| return line;
        if (std.mem.eql(u8, r.method, "server/discover")) {
            return rpc.resultLine(a, r.id, try rpc.object(a, &.{
                .{ "resultType", .{ .string = "complete" } },
                .{ "supportedVersions", try revisions(a) },
                .{ "capabilities", try self.capabilities(a) },
                .{ "_meta", try rpc.object(a, &.{.{ meta_server_info, try self.serverInfo(a) }}) },
            }));
        }
        if (std.mem.eql(u8, r.method, "tools/list")) return self.list(a, r.id, params, true);
        return methodNotFound(a, r);
    }

    fn initialize(self: *Server, a: Allocator, r: rpc.Request, params: ?std.json.ObjectMap) Allocator.Error![]const u8 {
        const asked = if (params) |p| p.get("protocolVersion") else null;
        if (asked == null or asked.? != .string) return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: protocolVersion is not a string", null);
        var chosen: []const u8 = legacy_revisions[0];
        for (legacy_revisions) |rev| {
            if (std.mem.eql(u8, rev, asked.?.string)) chosen = rev;
        }
        self.legacy = chosen;
        var entries: [4]rpc.Entry = .{
            .{ "protocolVersion", .{ .string = chosen } },
            .{ "capabilities", try self.capabilities(a) },
            .{ "serverInfo", try self.serverInfo(a) },
            undefined,
        };
        // the catalog's instructions (an MCP InitializeResult member) come after serverInfo; a catalog without them gives the three members alone
        var n: usize = 3;
        if (self.cat.instructions) |text| {
            entries[n] = .{ "instructions", .{ .string = text } };
            n += 1;
        }
        const result = try rpc.object(a, entries[0..n]);
        return rpc.resultLine(a, r.id, result);
    }

    fn capabilities(_: *Server, a: Allocator) Allocator.Error!Value {
        return rpc.object(a, &.{.{ "tools", rpc.emptyObject(a) }});
    }

    fn serverInfo(self: *Server, a: Allocator) Allocator.Error!Value {
        return rpc.object(a, &.{ .{ "name", .{ .string = self.cat.server } }, .{ "version", .{ .string = self.config.version } } });
    }

    fn list(self: *Server, a: Allocator, id: Value, params: ?std.json.ObjectMap, is_modern: bool) Allocator.Error![]const u8 {
        if (params) |p| if (p.contains("cursor")) return rpc.errorLine(a, id, rpc.invalid_params, "Invalid params: unknown cursor", null);
        var tools = std.json.Array.init(a);
        for (self.cat.tools) |*tool| {
            if (!self.serves(tool)) continue;
            var entries: [5]rpc.Entry = undefined;
            var n: usize = 0;
            for ([_]?rpc.Entry{
                .{ "name", .{ .string = tool.name } },
                .{ "description", .{ .string = tool.description } },
                .{ "inputSchema", tool.input_schema },
                if (tool.output_schema) |s| .{ "outputSchema", s } else null,
                if (tool.annotations) |s| .{ "annotations", s } else null,
            }) |entry| if (entry) |e| {
                entries[n] = e;
                n += 1;
            };
            try tools.append(try rpc.object(a, entries[0..n]));
        }
        const listed: rpc.Entry = .{ "tools", .{ .array = tools } };
        const result = if (is_modern) try rpc.object(a, &.{ complete, listed }) else try rpc.object(a, &.{listed});
        return rpc.resultLine(a, id, result);
    }

    fn call(self: *Server, a: Allocator, id: Value, params: ?std.json.ObjectMap, is_modern: bool) Allocator.Error!Answer {
        const name = if (params) |p| p.get("name") else null;
        if (name == null or name.? != .string) return .{ .reply = try rpc.errorLine(a, id, rpc.invalid_params, "Invalid params: name is not a string", null) };
        const tool = self.cat.find(name.?.string) orelse
            return .{ .reply = try rpc.errorLine(a, id, rpc.invalid_params, try std.fmt.allocPrint(a, "Unknown tool: {s}", .{name.?.string}), null) };
        if (!self.serves(tool)) {
            return .{ .reply = try rpc.errorLine(a, id, rpc.invalid_params, try std.fmt.allocPrint(a, "Tool {s} changes state, and this server was started without --allow-writes", .{tool.name}), null) };
        }
        const arguments = params.?.get("arguments") orelse rpc.emptyObject(a);
        if (arguments != .object) return .{ .reply = try rpc.errorLine(a, id, rpc.invalid_params, "Invalid params: arguments is not an object", null) };
        if (try args.check(a, tool.input_schema, arguments)) |why| return .{ .reply = try callResult(a, id, is_modern, .{ .text = why, .is_error = true }) };
        return .{ .call = .{ .id = id, .tool = tool, .arguments = arguments, .modern = is_modern } };
    }
};

/// The result line of a `tools/call` whose reply is `reply`: `content` of one text item, `structuredContent` when the reply has one,
/// `isError`, and `"unconfirmed": true` when the reply is unconfirmed; a modern result starts with `"resultType": "complete"`.
pub fn callResult(a: Allocator, id: Value, is_modern: bool, reply: Reply) Allocator.Error![]const u8 {
    const text = try rpc.object(a, &.{ .{ "type", .{ .string = "text" } }, .{ "text", .{ .string = reply.text } } });
    var entries: [5]rpc.Entry = undefined;
    var n: usize = 0;
    for ([_]?rpc.Entry{
        if (is_modern) complete else null,
        .{ "content", try rpc.array(a, &.{text}) },
        if (reply.structured) |s| .{ "structuredContent", s } else null,
        .{ "isError", .{ .bool = reply.is_error } },
        if (reply.unconfirmed) .{ "unconfirmed", .{ .bool = true } } else null,
    }) |entry| if (entry) |e| {
        entries[n] = e;
        n += 1;
    };
    return rpc.resultLine(a, id, try rpc.object(a, entries[0..n]));
}

/// The answer to `notifications/cancelled`: its `requestId` to stop when it is an id (a string or an integer), else nothing.
fn cancelled(params: ?Value) Answer {
    const p = params orelse return .{};
    if (p != .object) return .{};
    const id = p.object.get("requestId") orelse return .{};
    return if (rpc.validId(id)) .{ .cancel = id } else .{};
}

/// The `_meta` of a modern request and the value of its protocol version key.
const Meta = struct { object: std.json.ObjectMap, version: Value };

/// The `_meta` of `params` when it holds the modern era's protocol version key (whatever its value), which makes the request modern.
fn modernMeta(params: ?std.json.ObjectMap) ?Meta {
    const meta = (if (params) |p| p.get("_meta") else null) orelse return null;
    if (meta != .object) return null;
    const version = meta.object.get(meta_protocol_version) orelse return null;
    return .{ .object = meta.object, .version = version };
}

const no_era = "Invalid params: no _meta " ++ meta_protocol_version ++ ", and no initialize before this request";

/// The answer to a line longer than the `limit` bytes the reader holds: -32600 with no id (the id was not read), and a log line.
pub fn tooLong(a: Allocator, limit: usize) Allocator.Error!Answer {
    const message = try std.fmt.allocPrint(a, "Invalid Request: a line over {d} bytes", .{limit});
    return .{ .reply = try rpc.errorLine(a, null, rpc.invalid_request, message, null), .log = "protomcp: a line too long to read, passed over to its end" };
}

/// The member every modern result starts with.
const complete: rpc.Entry = .{ "resultType", .{ .string = "complete" } };

fn revisions(a: Allocator) Allocator.Error!Value {
    var items: [supported_revisions.len]Value = undefined;
    for (supported_revisions, &items) |rev, *item| item.* = .{ .string = rev };
    return rpc.array(a, &items);
}

fn methodNotFound(a: Allocator, r: rpc.Request) Allocator.Error![]const u8 {
    return rpc.errorLine(a, r.id, rpc.method_not_found, try std.fmt.allocPrint(a, "Method not found: {s}", .{r.method}), null);
}
