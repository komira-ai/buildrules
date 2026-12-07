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
//! tool's input schema (args.zig) are a tool result with `isError: true`; arguments that fit go to the runner (`Runner`), whose reply is
//! the tool result. Any other method is -32601.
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

/// What a call returned: the text of its one content item, its structured content when it has one, and whether it failed.
pub const Reply = struct { text: []const u8, structured: ?Value = null, is_error: bool = false };

/// What runs a call whose arguments fit: `call` gets the tool and the arguments (a JSON object) and returns the call's reply.
pub const Runner = struct {
    ptr: *anyopaque,
    callFn: *const fn (ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value) Allocator.Error!Reply,

    pub fn call(self: Runner, a: Allocator, tool: *const catalog.Tool, arguments: Value) Allocator.Error!Reply {
        return self.callFn(self.ptr, a, tool, arguments);
    }
};

pub const Config = struct {
    /// Whether write tools are listed and called (`--allow-writes`).
    allow_writes: bool = false,
    /// The `version` of the server's `serverInfo` (its name is the catalog's `server`).
    version: []const u8,
};

/// What one line gives: the reply line to write to stdout (no newline), and a line to log to stderr; either may be null.
pub const Answer = struct { reply: ?[]const u8 = null, log: ?[]const u8 = null };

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
                if (std.mem.eql(u8, n.method, "notifications/initialized") or std.mem.eql(u8, n.method, "notifications/cancelled")) return .{};
                return .{ .log = try std.fmt.allocPrint(a, "protomcp: the notification {s}, passed over", .{n.method}) };
            },
            .request => |r| return .{ .reply = try self.request(a, r) },
        }
    }

    fn request(self: *Server, a: Allocator, r: rpc.Request) Allocator.Error![]const u8 {
        const params: ?std.json.ObjectMap = if (r.params) |p| switch (p) {
            .object => |o| o,
            else => return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: params is not an object", null),
        } else null;
        const meta = if (params) |p| p.get("_meta") else null;
        if (meta) |m| if (m == .object) if (m.object.get(meta_protocol_version)) |version| {
            return self.modern(a, r, params.?, m.object, version);
        };
        if (std.mem.eql(u8, r.method, "initialize")) return self.initialize(a, r, params);
        if (self.legacy == null and !std.mem.eql(u8, r.method, "ping")) {
            return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: no _meta " ++ meta_protocol_version ++ ", and no initialize before this request", null);
        }
        if (std.mem.eql(u8, r.method, "ping")) return rpc.resultLine(a, r.id, rpc.emptyObject(a));
        if (std.mem.eql(u8, r.method, "tools/list")) return self.list(a, r.id, params, false);
        if (std.mem.eql(u8, r.method, "tools/call")) return self.call(a, r.id, params, false);
        return methodNotFound(a, r);
    }

    fn modern(self: *Server, a: Allocator, r: rpc.Request, params: std.json.ObjectMap, meta: std.json.ObjectMap, version: Value) Allocator.Error![]const u8 {
        if (version != .string) return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_protocol_version ++ " is not a string", null);
        if (!std.mem.eql(u8, version.string, modern_revision)) {
            const data = try rpc.object(a, &.{ .{ "supported", try revisions(a) }, .{ "requested", version } });
            return rpc.errorLine(a, r.id, rpc.unsupported_protocol_version, "Unsupported protocol version", data);
        }
        const caps = meta.get(meta_client_capabilities) orelse
            return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_client_capabilities ++ " is required", null);
        if (caps != .object) return rpc.errorLine(a, r.id, rpc.invalid_params, "Invalid params: _meta " ++ meta_client_capabilities ++ " is not an object", null);
        if (std.mem.eql(u8, r.method, "server/discover")) {
            return rpc.resultLine(a, r.id, try rpc.object(a, &.{
                .{ "resultType", .{ .string = "complete" } },
                .{ "supportedVersions", try revisions(a) },
                .{ "capabilities", try self.capabilities(a) },
                .{ "_meta", try rpc.object(a, &.{.{ meta_server_info, try self.serverInfo(a) }}) },
            }));
        }
        if (std.mem.eql(u8, r.method, "tools/list")) return self.list(a, r.id, params, true);
        if (std.mem.eql(u8, r.method, "tools/call")) return self.call(a, r.id, params, true);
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
        return rpc.resultLine(a, r.id, try rpc.object(a, &.{
            .{ "protocolVersion", .{ .string = chosen } },
            .{ "capabilities", try self.capabilities(a) },
            .{ "serverInfo", try self.serverInfo(a) },
        }));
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

    fn call(self: *Server, a: Allocator, id: Value, params: ?std.json.ObjectMap, is_modern: bool) Allocator.Error![]const u8 {
        const name = if (params) |p| p.get("name") else null;
        if (name == null or name.? != .string) return rpc.errorLine(a, id, rpc.invalid_params, "Invalid params: name is not a string", null);
        const tool = self.cat.find(name.?.string) orelse
            return rpc.errorLine(a, id, rpc.invalid_params, try std.fmt.allocPrint(a, "Unknown tool: {s}", .{name.?.string}), null);
        if (!self.serves(tool)) {
            return rpc.errorLine(a, id, rpc.invalid_params, try std.fmt.allocPrint(a, "Tool {s} changes state, and this server was started without --allow-writes", .{tool.name}), null);
        }
        const arguments = params.?.get("arguments") orelse rpc.emptyObject(a);
        if (arguments != .object) return rpc.errorLine(a, id, rpc.invalid_params, "Invalid params: arguments is not an object", null);
        const reply = if (try args.check(a, tool.input_schema, arguments)) |why|
            Reply{ .text = why, .is_error = true }
        else
            try self.runner.call(a, tool, arguments);
        const text = try rpc.object(a, &.{ .{ "type", .{ .string = "text" } }, .{ "text", .{ .string = reply.text } } });
        var entries: [4]rpc.Entry = undefined;
        var n: usize = 0;
        for ([_]?rpc.Entry{
            if (is_modern) complete else null,
            .{ "content", try rpc.array(a, &.{text}) },
            if (reply.structured) |s| .{ "structuredContent", s } else null,
            .{ "isError", .{ .bool = reply.is_error } },
        }) |entry| if (entry) |e| {
            entries[n] = e;
            n += 1;
        };
        return rpc.resultLine(a, id, try rpc.object(a, entries[0..n]));
    }
};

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
