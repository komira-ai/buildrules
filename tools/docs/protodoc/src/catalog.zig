// SPDX-License-Identifier: Apache-2.0
//! The MCP tool catalog of the services of a descriptor set: one tool for each method an agent may call, with the JSON Schema of its
//! request and reply (schema.zig), the command line that makes the call, and the hints MCP gives a client about what the call changes.
//! `protodoc catalog` (cli.zig) writes it; the MCP server serves it. The format is in tools/docs/README.md ("protodoc catalog").
//!
//! A method's class is the method option `(buildrules.mcp.access)`, extension 50300 of MethodOptions (proto/buildrules/mcp/options.proto):
//! ACCESS_READ and ACCESS_WRITE make a tool, ACCESS_HIDDEN keeps the method out. Each method of the services listed is a tool, hidden, or
//! excluded by name (`Options.excluded`, docs.toml's `[api.excluded]`); anything else is refused, never guessed at:
//! - a method with no class, or ACCESS_UNSPECIFIED, or a value the option does not define;
//! - a stream, and a method whose request or reply reaches a secret field or is not a JSON object (schema.methodSchemas): such a method is
//!   ACCESS_HIDDEN or excluded;
//! - a method with no comment, a comment over 4,096 characters or not UTF-8, and a comment that names a secret field, holds a private key
//!   or an address (a URL, an IPv4 address, `localhost`): the comment is the tool's description, read by a model;
//! - a class the comment disagrees with: ACCESS_READ whose comment does not say "Changes nothing", ACCESS_WRITE whose comment does. The
//!   check reports; a person decides whether the class or the comment is wrong;
//! - a tool name (`<service>_<method>` in snake case) over 100 characters, or holding a character other than A-Z, a-z, 0-9, `_` and `-`,
//!   and two methods with one tool name;
//! - an excluded name that is no method of the services listed (the list only shrinks);
//! - an `idempotency_level` that protobuf does not define.
//!
//! The hints: a read tool is `readOnlyHint: true`. A write tool is `readOnlyHint: false` and `destructiveHint: true`, and
//! `idempotentHint` is true only when protobuf's `idempotency_level` says IDEMPOTENT or NO_SIDE_EFFECTS: idempotent says a second call
//! does nothing more, not that the first destroys nothing, so it never makes `destructiveHint` false. A method marked by neither option is
//! refused as unclassified; one marked ACCESS_WRITE alone gets MCP's defaults for a tool that may destroy.
//!
//! The catalog may carry the text the server hands a client when a session opens, `Options.instructions`: the key `instructions`, after
//! `server` and before `tools`, and absent when there is none.
//!
//! Tools are sorted by name. Nothing in the output depends on the machine or the run: no clock, no path, no hash-map order. Everything is
//! allocated from `alloc` and never freed one by one: give it an arena.

const std = @import("std");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const schema = @import("schema.zig");
const render_md = @import("render_md.zig");
const wire = @import("wire.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

/// The number of the catalog format: the `schema` key of every catalog.
pub const format_version: i64 = 1;
/// The number of `(buildrules.mcp.access)`, an extension of MethodOptions.
pub const access_option: u32 = render_md.access_option;
/// MethodOptions.idempotency_level in descriptor.proto.
pub const idempotency_field: u32 = 34;
/// The longest tool name.
pub const max_name_len: usize = 100;
/// The most characters (Unicode code points) of a description.
pub const max_description: usize = 4096;
/// The most bytes of `Options.instructions`.
pub const max_instructions: usize = 4096;
/// What the comment of an ACCESS_READ method says, and that of an ACCESS_WRITE method does not (white space compared as one space).
pub const read_phrase = "Changes nothing";

/// The values of `(buildrules.mcp.access)`.
pub const Access = enum { unspecified, read, write, hidden };

/// The values of MethodOptions.IdempotencyLevel.
pub const Idempotency = enum { unknown, no_side_effects, idempotent };

/// How a tool's `argv` names the call: `hk <service> <method>` in kebab case (the words after the program), or `call
/// <package>.<Service>/<Method>`.
pub const ArgvStyle = enum { hk, call };

pub const Options = struct {
    /// The `server` of the catalog: the MCP server's name.
    server: []const u8,
    argv_style: ArgvStyle = .hk,
    /// The FieldOptions extension that marks a secret field (schema.Options.secret_option), or null.
    secret_option: ?u32 = null,
    /// Methods kept out of the catalog, each `<Service>/<Method>` (the service's own name, without its package).
    excluded: []const []const u8 = &.{},
    /// What the server tells a client when a session opens (MCP's `InitializeResult.instructions`), or null for none. It is the catalog's
    /// `instructions` key, right after `server`. The caller has checked it: 1 to `max_instructions` bytes of UTF-8.
    instructions: ?[]const u8 = null,
};

pub const Catalog = struct {
    /// The catalog as JSON, two spaces to a level, and a newline.
    json: []const u8,
    tools: usize,
};

pub const Result = union(enum) {
    catalog: Catalog,
    /// One line for each refusal, `protodoc: <element>: <why>`, sorted.
    refused: []const u8,
};

pub const Error = schema.Error;

/// The class `(buildrules.mcp.access)` gives method `m`: `.unspecified` when it has none; null when the option holds anything but a
/// value the enum defines.
pub fn accessOf(m: *const descriptor.Method) ?Access {
    const v = varintOf(m.options.get(access_option) orelse return .unspecified) orelse return null;
    return switch (v) {
        0 => .unspecified,
        1 => .read,
        2 => .write,
        3 => .hidden,
        else => null,
    };
}

/// The `idempotency_level` of method `m`: `.unknown` when it has none; null when it holds anything but a value protobuf defines.
pub fn idempotencyOf(m: *const descriptor.Method) ?Idempotency {
    const v = varintOf(m.options.get(idempotency_field) orelse return .unknown) orelse return null;
    return switch (v) {
        0 => .unknown,
        1 => .no_side_effects,
        2 => .idempotent,
        else => null,
    };
}

fn varintOf(f: wire.Field) ?u64 {
    return switch (f.value) {
        .varint => |v| v,
        else => null,
    };
}

/// The tool name of method `method` of service `service` (their own names): `<service>_<method>` in snake case.
pub fn toolName(alloc: Allocator, service: []const u8, method: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(alloc, u8, &.{ try render_md.snake(alloc, service), "_", try render_md.snake(alloc, method) });
}

/// The catalog of the services `selected` marks (one flag for each of `p.services`), or what it refuses.
pub fn build(alloc: Allocator, p: *const pool.Pool, selected: []const bool, opts: Options) Error!Result {
    var b: Builder = .{ .alloc = alloc, .p = p, .opts = opts };
    b.secrets = try secretFields(alloc, p, opts.secret_option);
    const used = try alloc.alloc(bool, opts.excluded.len);
    @memset(used, false);
    for (p.methods, 0..) |*m, i| {
        if (!selected[m.service]) continue;
        const key = try std.mem.concat(alloc, u8, &.{ p.services[m.service].desc.name, "/", m.desc.name });
        var excluded = false;
        for (opts.excluded, used) |name, *u| {
            if (!std.mem.eql(u8, name, key)) continue;
            u.* = true;
            excluded = true;
        }
        if (excluded) continue;
        const access = accessOf(m.desc) orelse {
            try b.refuse(m.full_name, "(buildrules.mcp.access) holds a value that is not ACCESS_READ, ACCESS_WRITE or ACCESS_HIDDEN", .{});
            continue;
        };
        switch (access) {
            .hidden => continue,
            .unspecified => try b.refuse(m.full_name, "no access class: set (buildrules.mcp.access) to ACCESS_READ, ACCESS_WRITE or " ++
                "ACCESS_HIDDEN, or list {s} in [api.excluded]", .{key}),
            .read, .write => try b.tool(@intCast(i), access == .read, key),
        }
    }
    for (opts.excluded, used) |name, u| {
        if (!u) try b.add(name, "excluded, but it is no method of the services listed");
    }
    std.mem.sort(Tool, b.tools.items, {}, byName);
    for (b.tools.items[0..b.tools.items.len -| 1], b.tools.items[@min(1, b.tools.items.len)..]) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) continue;
        try b.refuse(y.method, "the tool name {s} is also that of {s}", .{ y.name, x.method });
    }
    if (b.refusals.items.len != 0) {
        std.mem.sort([]const u8, b.refusals.items, {}, lessString);
        return .{ .refused = try std.mem.concat(alloc, u8, b.refusals.items) };
    }
    var tools = std.json.Array.init(alloc);
    try tools.ensureTotalCapacity(b.tools.items.len);
    for (b.tools.items) |x| tools.appendAssumeCapacity(x.value);
    const schema_entry: Entry = .{ "schema", .{ .integer = format_version } };
    const server_entry: Entry = .{ "server", .{ .string = opts.server } };
    const tools_entry: Entry = .{ "tools", .{ .array = tools } };
    const doc = if (opts.instructions) |text|
        try obj(alloc, &.{ schema_entry, server_entry, .{ "instructions", .{ .string = text } }, tools_entry })
    else
        try obj(alloc, &.{ schema_entry, server_entry, tools_entry });
    const json = try std.json.Stringify.valueAlloc(alloc, doc, .{ .whitespace = .indent_2 });
    return .{ .catalog = .{ .json = try std.mem.concat(alloc, u8, &.{ json, "\n" }), .tools = b.tools.items.len } };
}

/// A field marked secret: its full name and the two names a comment could call it by.
const Secret = struct { full_name: []const u8, name: []const u8, json: []const u8 };

/// Every field of the set marked secret, in the pool's order.
fn secretFields(alloc: Allocator, p: *const pool.Pool, option: ?u32) Error![]const Secret {
    const number = option orelse return &.{};
    var out: std.ArrayList(Secret) = .empty;
    for (p.fields) |f| {
        const set = f.desc.options.get(number) orelse continue;
        const v = varintOf(set) orelse return error.WrongWireType;
        if (v == 0) continue;
        try out.append(alloc, .{ .full_name = f.full_name, .name = f.desc.name, .json = try render_md.jsonName(alloc, f.desc.name) });
    }
    return out.items;
}

const Tool = struct { name: []const u8, method: []const u8, value: Value };

fn byName(_: void, a: Tool, b: Tool) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A key and its value, as an object is built from them.
const Entry = struct { []const u8, Value };

/// The object of `entries`, in their order.
fn obj(alloc: Allocator, entries: []const Entry) Allocator.Error!Value {
    var o = ObjectMap.init(alloc);
    try o.ensureTotalCapacity(entries.len);
    for (entries) |e| o.putAssumeCapacity(e[0], e[1]);
    return .{ .object = o };
}

fn strings(alloc: Allocator, items: []const []const u8) Allocator.Error!Value {
    var a = std.json.Array.init(alloc);
    try a.ensureTotalCapacity(items.len);
    for (items) |s| a.appendAssumeCapacity(.{ .string = s });
    return .{ .array = a };
}

const Builder = struct {
    alloc: Allocator,
    p: *const pool.Pool,
    opts: Options,
    secrets: []const Secret = &.{},
    tools: std.ArrayList(Tool) = .empty,
    refusals: std.ArrayList([]const u8) = .empty,

    fn refuse(self: *Builder, element: []const u8, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        return self.add(element, try std.fmt.allocPrint(self.alloc, fmt, args));
    }

    /// Adds the refusal of `element` for the reason `why`. Not generic, unlike `refuse`: the list grows in one place.
    fn add(self: *Builder, element: []const u8, why: []const u8) Allocator.Error!void {
        try self.refusals.append(self.alloc, try std.mem.concat(self.alloc, u8, &.{ "protodoc: ", element, ": ", why, "\n" }));
    }

    /// The tool of method `i`, a read tool when `read`, or the refusals that keep it out. `key` is its `<Service>/<Method>`.
    fn tool(self: *Builder, i: u32, read: bool, key: []const u8) Error!void {
        const a = self.alloc;
        const m = self.p.methods[i];
        const svc = self.p.services[m.service];
        const before = self.refusals.items.len;
        const class = if (read) "ACCESS_READ" else "ACCESS_WRITE";
        if (m.desc.client_streaming or m.desc.server_streaming) {
            try self.refuse(m.full_name, "{s}, but a stream is no tool (a tool is one call): make it ACCESS_HIDDEN or list {s} in " ++
                "[api.excluded]", .{ class, key });
        }
        const schemas = try schema.methodSchemas(a, self.p, i, .{ .secret_option = self.opts.secret_option });
        const io = switch (schemas) {
            .tool => |pair| pair,
            .excluded => |x| blk: {
                const what = switch (x.reason) {
                    .secret_field => "reaches the secret field",
                    .not_an_object => "takes or gives a message whose JSON is not an object,",
                };
                try self.refuse(m.full_name, "{s}, but it {s} {s}: make it ACCESS_HIDDEN or list {s} in [api.excluded] ({s})", .{
                    class, what, x.element, key, @tagName(x.reason),
                });
                break :blk null;
            },
        };
        const idempotency = idempotencyOf(m.desc) orelse blk: {
            try self.refuse(m.full_name, "idempotency_level holds a value protobuf does not define", .{});
            break :blk .unknown;
        };
        const description = try self.describe(m, read);
        const name = try toolName(a, svc.desc.name, m.desc.name);
        if (name.len > max_name_len) {
            try self.refuse(m.full_name, "the tool name {s} is {d} characters, over the {d} of a tool name", .{ name, name.len, max_name_len });
        }
        for (name) |c| {
            if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') continue;
            try self.refuse(m.full_name, "the tool name {s} holds a character other than A-Z, a-z, 0-9, _ and -", .{name});
            break;
        }
        if (self.refusals.items.len != before) return;
        const argv = switch (self.opts.argv_style) {
            .hk => try strings(a, &.{ try render_md.kebab(a, svc.desc.name), try render_md.kebab(a, m.desc.name) }),
            .call => try strings(a, &.{ "call", try std.mem.concat(a, u8, &.{ svc.full_name, "/", m.desc.name }) }),
        };
        const hints = if (read) try obj(a, &.{.{ "readOnlyHint", .{ .bool = true } }}) else try obj(a, &.{
            .{ "readOnlyHint", .{ .bool = false } },
            .{ "destructiveHint", .{ .bool = true } },
            .{ "idempotentHint", .{ .bool = idempotency != .unknown } },
        });
        const method = try std.mem.concat(a, u8, &.{ svc.full_name, "/", m.desc.name });
        try self.tools.append(a, .{ .name = name, .method = m.full_name, .value = try obj(a, &.{
            .{ "name", .{ .string = name } },
            .{ "method", .{ .string = method } },
            .{ "access", .{ .string = if (read) "read" else "write" } },
            .{ "argv", argv },
            .{ "description", .{ .string = description.? } },
            .{ "inputSchema", io.?.input },
            .{ "outputSchema", io.?.output },
            .{ "annotations", hints },
        }) });
    }

    /// The description of method `m` (its comment), or null with the refusals that keep the comment from being one.
    fn describe(self: *Builder, m: pool.Method, read: bool) Allocator.Error!?[]const u8 {
        const text = try self.p.doc(self.alloc, m.at) orelse {
            try self.refuse(m.full_name, "no comment: a tool's description is its method's comment", .{});
            return null;
        };
        const before = self.refusals.items.len;
        if (std.unicode.utf8CountCodepoints(text)) |n| {
            if (n > max_description) try self.refuse(m.full_name, "the comment is {d} characters, over the {d} of a tool description", .{ n, max_description });
        } else |_| try self.refuse(m.full_name, "the comment is not UTF-8", .{});
        for (self.secrets) |s| {
            if (!hasWord(text, s.name) and !hasWord(text, s.json)) continue;
            try self.refuse(m.full_name, "the comment names the secret field {s}: a tool description names no secret", .{s.full_name});
        }
        if (std.mem.indexOf(u8, text, "PRIVATE KEY") != null) try self.refuse(m.full_name, "the comment holds a private key", .{});
        if (address(text)) |what| try self.refuse(m.full_name, "the comment holds {s}: a tool description holds no address", .{what});
        const says = try saysPhrase(self.alloc, text, read_phrase);
        if (read and !says) {
            try self.refuse(m.full_name, "ACCESS_READ, but the comment does not say \"{s}\": correct the class or the comment (a person " ++
                "decides which)", .{read_phrase});
        }
        if (!read and says) {
            try self.refuse(m.full_name, "ACCESS_WRITE, but the comment says \"{s}\": correct the class or the comment (a person " ++
                "decides which)", .{read_phrase});
        }
        if (self.refusals.items.len != before) return null;
        return text;
    }
};

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Whether `text` holds `word` as a whole word, case ignored.
fn hasWord(text: []const u8, word: []const u8) bool {
    var from: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(text, from, word)) |at| {
        const end = at + word.len;
        if ((at == 0 or !isWordChar(text[at - 1])) and (end == text.len or !isWordChar(text[end]))) return true;
        from = at + 1;
    }
    return false;
}

/// What address `text` holds, as a sentence names it, or null: a URL (`://`), an IPv4 address, `localhost`.
fn address(text: []const u8) ?[]const u8 {
    if (std.mem.indexOf(u8, text, "://") != null) return "a URL";
    if (hasIpv4(text)) return "an IPv4 address";
    if (hasWord(text, "localhost")) return "localhost";
    return null;
}

/// Whether `text` holds four groups of one to three digits joined by `.`, with no digit or `.` right before or after them.
fn hasIpv4(text: []const u8) bool {
    for (0..text.len) |start| {
        if (start > 0 and (std.ascii.isDigit(text[start - 1]) or text[start - 1] == '.')) continue;
        var pos = start;
        var groups: usize = 0;
        while (groups < 4) : (groups += 1) {
            if (groups > 0) {
                if (pos == text.len or text[pos] != '.') break;
                pos += 1;
            }
            const digits = pos;
            while (pos < text.len and pos - digits < 3 and std.ascii.isDigit(text[pos])) pos += 1;
            if (pos == digits) break;
        }
        if (groups == 4 and (pos == text.len or (!std.ascii.isDigit(text[pos]) and text[pos] != '.'))) return true;
    }
    return false;
}

/// Whether `text` says `phrase`, each run of white space in `text` read as one space.
fn saysPhrase(alloc: Allocator, text: []const u8, phrase: []const u8) Allocator.Error!bool {
    const flat = try alloc.alloc(u8, text.len);
    var n: usize = 0;
    var space = false;
    for (text) |c| {
        if (std.ascii.isWhitespace(c)) {
            space = true;
            continue;
        }
        if (space and n != 0) {
            flat[n] = ' ';
            n += 1;
        }
        space = false;
        flat[n] = c;
        n += 1;
    }
    return std.mem.indexOf(u8, flat[0..n], phrase) != null;
}
