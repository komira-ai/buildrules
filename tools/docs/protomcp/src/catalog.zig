// SPDX-License-Identifier: Apache-2.0
//! The catalog protomcp serves: the JSON file `protodoc catalog` writes (tools/docs/README.md, "The access option and protodoc catalog"),
//! read and checked whole before the first line is served, so a catalog protomcp cannot serve is refused at start and never half served.
//!
//! The catalog's `schema` is read first: a number other than 1 is refused by that number alone, whatever else the file holds, since a
//! later schema may change what the other keys mean. Then each tool must have `name` (1 to 128 of A-Z, a-z, 0-9, `_`, `-` and `.`, the
//! characters MCP allows, and no name twice), `method`, `access` (`read` or `write`; protodoc leaves a hidden method out of the catalog,
//! so a hidden method is no tool here either), `argv` (one or more non-empty strings), `description`, and `inputSchema`, a JSON Schema
//! object whose `type` is `object` and whose every keyword is one the argument check (args.zig) knows. `outputSchema` and `annotations`
//! are optional objects (protodoc writes both). The top-level `instructions` is optional too: a string of 1 to 4096 bytes (the text of
//! the docs.toml `[api.mcp]` instructions page), which server.zig serves as the `instructions` of an `initialize` result; a catalog
//! without it is served as before. A key this file does not name, at the top or in a tool, is passed over: a later protodoc may add one
//! without breaking this reader.
//!
//! Numbers are kept as the text the file holds (std.json's `number_string`), so a schema is served byte for byte as it was written.

const std = @import("std");
const args = @import("args.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The one catalog schema this protomcp reads.
pub const schema_number = "1";

/// The longest tool name MCP allows.
pub const max_name_len = 128;

/// The longest `instructions` text a catalog may hold, in bytes (the limit of the docs.toml `[api.mcp]` instructions page).
pub const max_instructions_bytes = 4096;

pub const Access = enum { read, write };

pub const Tool = struct {
    name: []const u8,
    method: []const u8,
    access: Access,
    argv: []const []const u8,
    description: []const u8,
    /// A JSON object: what `tools/list` shows and what args.zig checks `arguments` against.
    input_schema: Value,
    output_schema: ?Value,
    annotations: ?Value,
};

pub const Catalog = struct {
    server: []const u8,
    /// The text the server gives a client with its `initialize` reply (1 to `max_instructions_bytes` bytes), or null when the catalog has none.
    instructions: ?[]const u8,
    /// In the catalog's order (protodoc sorts them by name).
    tools: []const Tool,

    /// The tool named `name`, or null.
    pub fn find(self: Catalog, name: []const u8) ?*const Tool {
        for (self.tools) |*tool| {
            if (std.mem.eql(u8, tool.name, name)) return tool;
        }
        return null;
    }
};

/// A catalog, or why it is refused (one line, without the file's name).
pub const Loaded = union(enum) { catalog: Catalog, refused: []const u8 };

fn refuse(a: Allocator, comptime fmt: []const u8, fmt_args: anytype) Allocator.Error!Loaded {
    return .{ .refused = try std.fmt.allocPrint(a, fmt, fmt_args) };
}

/// Whether `name` is a tool name MCP allows.
pub fn toolName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name_len) return false;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.')) return false;
    }
    return true;
}

/// The catalog `bytes` holds, or why it is refused. Everything returned is allocated in `a`.
pub fn load(a: Allocator, bytes: []const u8) Allocator.Error!Loaded {
    const root = std.json.parseFromSliceLeaky(Value, a, bytes, .{ .parse_numbers = false }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(a, "not JSON ({s})", .{@errorName(e)}),
    };
    if (root != .object) return refuse(a, "not a JSON object", .{});
    const top = root.object;
    const schema = top.get("schema") orelse return refuse(a, "no schema number", .{});
    if (schema != .number_string) return refuse(a, "the schema is not a number", .{});
    if (!std.mem.eql(u8, schema.number_string, schema_number)) {
        return refuse(a, "schema {s}: this protomcp reads schema {s} only", .{ schema.number_string, schema_number });
    }
    const server = top.get("server") orelse return refuse(a, "no server", .{});
    if (server != .string or server.string.len == 0) return refuse(a, "server is not a non-empty string", .{});
    var instructions: ?[]const u8 = null;
    if (top.get("instructions")) |text| {
        if (text != .string or text.string.len == 0 or text.string.len > max_instructions_bytes) {
            return refuse(a, "instructions: not a string of 1 to {d} bytes", .{max_instructions_bytes});
        }
        instructions = text.string;
    }
    const tools_value = top.get("tools") orelse return refuse(a, "no tools", .{});
    if (tools_value != .array) return refuse(a, "tools is not an array", .{});
    const tools = try a.alloc(Tool, tools_value.array.items.len);
    for (tools_value.array.items, tools, 0..) |item, *tool, i| {
        switch (try readTool(a, item)) {
            .tool => |got| tool.* = got,
            .refused => |why| return refuse(a, "tools[{d}]: {s}", .{ i, why }),
        }
        for (tools[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.name, tool.name)) return refuse(a, "tool {s}: named twice", .{tool.name});
        }
    }
    return .{ .catalog = .{ .server = server.string, .instructions = instructions, .tools = tools } };
}

const ReadTool = union(enum) { tool: Tool, refused: []const u8 };

fn bad(a: Allocator, comptime fmt: []const u8, fmt_args: anytype) Allocator.Error!ReadTool {
    return .{ .refused = try std.fmt.allocPrint(a, fmt, fmt_args) };
}

fn readTool(a: Allocator, item: Value) Allocator.Error!ReadTool {
    if (item != .object) return bad(a, "not an object", .{});
    const o = item.object;
    const name = o.get("name") orelse return bad(a, "no name", .{});
    if (name != .string or !toolName(name.string)) {
        return bad(a, "name is not 1 to {d} of A-Z, a-z, 0-9, _, - and .", .{max_name_len});
    }
    const n = name.string;
    const method = o.get("method") orelse return bad(a, "tool {s}: no method", .{n});
    if (method != .string or method.string.len == 0) return bad(a, "tool {s}: method is not a non-empty string", .{n});
    const access_value = o.get("access") orelse return bad(a, "tool {s}: no access", .{n});
    const access = (if (access_value == .string) std.meta.stringToEnum(Access, access_value.string) else null) orelse
        return bad(a, "tool {s}: access is neither read nor write", .{n});
    const argv_value = o.get("argv") orelse return bad(a, "tool {s}: no argv", .{n});
    if (argv_value != .array or argv_value.array.items.len == 0) return bad(a, "tool {s}: argv is not a list of one or more words", .{n});
    const argv = try a.alloc([]const u8, argv_value.array.items.len);
    for (argv_value.array.items, argv) |word, *w| {
        if (word != .string or word.string.len == 0) return bad(a, "tool {s}: argv holds a word that is not a non-empty string", .{n});
        w.* = word.string;
    }
    const description = o.get("description") orelse return bad(a, "tool {s}: no description", .{n});
    if (description != .string) return bad(a, "tool {s}: description is not a string", .{n});
    const input = o.get("inputSchema") orelse return bad(a, "tool {s}: no inputSchema", .{n});
    if (input != .object) return bad(a, "tool {s}: inputSchema is not an object", .{n});
    const input_type = input.object.get("type");
    if (input_type == null or input_type.? != .string or !std.mem.eql(u8, input_type.?.string, "object")) {
        return bad(a, "tool {s}: inputSchema is not of type object", .{n});
    }
    if (try args.unsupported(a, input)) |why| return bad(a, "tool {s}: inputSchema{s}", .{ n, why });
    const output = o.get("outputSchema");
    if (output != null and output.? != .object) return bad(a, "tool {s}: outputSchema is not an object", .{n});
    const annotations = o.get("annotations");
    if (annotations != null and annotations.? != .object) return bad(a, "tool {s}: annotations is not an object", .{n});
    return .{ .tool = .{
        .name = n,
        .method = method.string,
        .access = access,
        .argv = argv,
        .description = description.string,
        .input_schema = input,
        .output_schema = output,
        .annotations = annotations,
    } };
}
