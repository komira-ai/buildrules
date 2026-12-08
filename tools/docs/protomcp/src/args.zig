// SPDX-License-Identifier: Apache-2.0
//! The check of a `tools/call`'s `arguments` against the tool's `inputSchema`, before anything runs: a call whose arguments do not fit
//! is answered with a tool result of `isError: true` and one line saying where and why, such as
//! `argument hostGroup: expected string, got number`, which a model can read and correct.
//!
//! The keywords are the ones `protodoc catalog` writes for a request (tools/docs/README.md, "JSON Schema of a message"): `type`,
//! `properties`, `additionalProperties`, `required`, `enum`, `minimum`, `maximum`, `items`, `propertyNames`, `anyOf`, `not`, `$ref` and
//! `$defs`, each checked as the dialect https://json-schema.org/draft/2020-12/schema says. `$schema`, `description`, `title`, `format`, `contentEncoding` and `pattern` are
//! passed over: the first four are annotations, and the value a `pattern` or a `contentEncoding` describes (a 64-bit integer as a string,
//! base64, a timestamp) is parsed by the command line the call runs, which refuses what it cannot read. Any other keyword makes the
//! catalog refused at start (`unsupported`, called by catalog.zig), so no constraint is ever passed over without being named here.
//!
//! The first failure found is the one reported, in a fixed order: the `$ref`, then `type`, `enum`, `minimum`, `maximum`, the members of
//! an object in the order the call gives them, its `required` members, the items of an array, `anyOf`, `not`. A path names the member:
//! `filter.hostGroup` for a field of a message, `hosts[2]` for an item, `labels["a"]` for a value of a map, `labels key "a"` for the key.
//! A check walks at most `max_steps` schemas, so a schema whose `anyOf` forms refer back to it ends with a line saying so.
//! A number is read as a double (every bound protodoc writes is exact in one); an integer is a number with no fraction (`5.0` is one).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The most `$ref` a check follows without moving into the arguments, so a schema that refers to itself alone ends.
pub const max_hops = 32;

/// The most schemas one check walks: an `anyOf` whose forms each `$ref` back to it doubles the walk at every hop, and this bounds it.
pub const max_steps = 100_000;

/// The longest string a message quotes; a longer one is cut there (at a character boundary) and ends in `...`.
pub const max_quoted = 64;

const Keyword = enum {
    type,
    properties,
    additionalProperties,
    required,
    @"enum",
    minimum,
    maximum,
    items,
    propertyNames,
    anyOf,
    not,
    @"$ref",
    @"$defs",
    @"$schema",
    description,
    title,
    format,
    contentEncoding,
    pattern,
};

const types = [_][]const u8{ "object", "array", "string", "integer", "number", "boolean", "null" };

/// The schema `ref` names within `root`: `#` is the root, `#/$defs/<name>` one of its definitions; anything else is null.
pub fn resolve(root: Value, ref: []const u8) ?Value {
    if (std.mem.eql(u8, ref, "#")) return root;
    const prefix = "#/$defs/";
    if (!std.mem.startsWith(u8, ref, prefix) or root != .object) return null;
    const defs = root.object.get("$defs") orelse return null;
    if (defs != .object) return null;
    return defs.object.get(ref[prefix.len..]);
}

/// Where in `schema` (an input schema whose root is an object) a keyword is that this file does not check, or a keyword's value is not
/// what it must be: `/properties/n/if: a keyword protomcp does not check`; null when every keyword is one it checks.
pub fn unsupported(a: Allocator, schema: Value) Allocator.Error!?[]const u8 {
    var path: std.ArrayList(u8) = .empty;
    return walkSchema(a, schema, schema, &path);
}

fn at(a: Allocator, path: *std.ArrayList(u8), why: []const u8) Allocator.Error!?[]const u8 {
    return try std.fmt.allocPrint(a, "{s}: {s}", .{ path.items, why });
}

fn walkSchema(a: Allocator, root: Value, s: Value, path: *std.ArrayList(u8)) Allocator.Error!?[]const u8 {
    switch (s) {
        .bool => return null,
        .object => {},
        else => return at(a, path, "not a schema (an object or a boolean)"),
    }
    var it = s.object.iterator();
    while (it.next()) |e| {
        const v = e.value_ptr.*;
        const mark = path.items.len;
        defer path.shrinkRetainingCapacity(mark);
        try path.print(a, "/{s}", .{e.key_ptr.*});
        const kw = std.meta.stringToEnum(Keyword, e.key_ptr.*) orelse return at(a, path, "a keyword protomcp does not check");
        switch (kw) {
            .type => if (v != .string or !isTypeName(v.string)) return at(a, path, "not one of object, array, string, integer, number, boolean, null"),
            .properties, .@"$defs" => {
                if (v != .object) return at(a, path, "not an object");
                var members = v.object.iterator();
                while (members.next()) |m| {
                    const inner = path.items.len;
                    defer path.shrinkRetainingCapacity(inner);
                    try path.print(a, "/{s}", .{m.key_ptr.*});
                    if (try walkSchema(a, root, m.value_ptr.*, path)) |why| return why;
                }
            },
            .additionalProperties, .items, .propertyNames, .not => if (try walkSchema(a, root, v, path)) |why| return why,
            .required => {
                if (v != .array) return at(a, path, "not a list of names");
                for (v.array.items) |name| if (name != .string) return at(a, path, "not a list of names");
            },
            .@"enum" => {
                if (v != .array) return at(a, path, "not a list");
                for (v.array.items) |item| switch (item) {
                    .string, .number_string, .bool, .null => {},
                    else => return at(a, path, "holds an object or a list, which protomcp does not compare"),
                };
            },
            .minimum, .maximum => if (numberIn(v) == null) return at(a, path, "not a number"),
            .anyOf => {
                if (v != .array or v.array.items.len == 0) return at(a, path, "not a list of one or more schemas");
                for (v.array.items, 0..) |item, i| {
                    const inner = path.items.len;
                    defer path.shrinkRetainingCapacity(inner);
                    try path.print(a, "/{d}", .{i});
                    if (try walkSchema(a, root, item, path)) |why| return why;
                }
            },
            .@"$ref" => if (v != .string or resolve(root, v.string) == null) return at(a, path, "resolves to nothing"),
            .@"$schema", .description, .title, .format, .contentEncoding, .pattern => {},
        }
    }
    return null;
}

fn isTypeName(name: []const u8) bool {
    for (types) |ty| if (std.mem.eql(u8, ty, name)) return true;
    return false;
}

/// The double a JSON number's text reads as, or null for text that is not one.
fn number(text: []const u8) ?f64 {
    return std.fmt.parseFloat(f64, text) catch null;
}

/// The double a JSON number reads as, or null for any other value.
fn numberIn(v: Value) ?f64 {
    return if (v == .number_string) number(v.number_string) else null;
}

/// The JSON type of `x`, as JSON Schema names it (any number is `number`).
pub fn kind(x: Value) []const u8 {
    return switch (x) {
        .object => "object",
        .array => "array",
        .string => "string",
        .bool => "boolean",
        .null => "null",
        .number_string, .integer, .float => "number",
    };
}

fn isInteger(x: Value) bool {
    const v = numberIn(x) orelse return false;
    return std.math.isFinite(v) and @floor(v) == v;
}

fn hasType(name: []const u8, x: Value) bool {
    if (std.mem.eql(u8, name, "integer")) return isInteger(x);
    if (std.mem.eql(u8, name, "number")) return x == .number_string;
    if (std.mem.eql(u8, name, "boolean")) return x == .bool;
    return std.mem.eql(u8, name, kind(x));
}

fn scalarEql(p: Value, q: Value) bool {
    return switch (p) {
        .string => |s| q == .string and std.mem.eql(u8, s, q.string),
        .number_string => numberIn(p) != null and numberIn(q) != null and numberIn(p).? == numberIn(q).?,
        .bool => |b| q == .bool and q.bool == b,
        .null => q == .null,
        else => false,
    };
}

/// `x` as a message shows it: a string quoted (cut at `max_quoted` bytes), anything else by its type.
fn shown(a: Allocator, x: Value) Allocator.Error![]const u8 {
    if (x != .string) return kind(x);
    var s = x.string;
    var cut = false;
    if (s.len > max_quoted) {
        var end: usize = max_quoted;
        // the parser holds a string to UTF-8, so a byte that starts a character comes before `end` is 0
        while ((s[end] & 0xC0) == 0x80) end -= 1;
        s = s[0..end];
        cut = true;
    }
    const quoted = try std.json.Stringify.valueAlloc(a, s, .{});
    if (!cut) return quoted;
    return std.mem.concat(a, u8, &.{ quoted[0 .. quoted.len - 1], "...\"" });
}

/// The values of an `enum`, as JSON, joined with ", ".
fn listText(a: Allocator, items: []const Value) Allocator.Error![]const u8 {
    const texts = try a.alloc([]const u8, items.len);
    for (items, texts) |item, *text| text.* = try std.json.Stringify.valueAlloc(a, item, .{});
    return std.mem.join(a, ", ", texts);
}

/// What one form of an `anyOf` asks for, in a message: its type, its enum, or "another form".
fn formText(a: Allocator, s: Value) Allocator.Error![]const u8 {
    if (s == .object) {
        if (s.object.get("type")) |ty| if (ty == .string) return ty.string;
        if (s.object.get("enum")) |e| if (e == .array) return std.mem.concat(a, u8, &.{ "one of ", try listText(a, e.array.items) });
    }
    return "another form";
}

/// Why `arguments` do not fit `schema` (the tool's input schema, whose `$ref`s resolve within it), as one line; null when they fit.
pub fn check(a: Allocator, schema: Value, arguments: Value) Allocator.Error!?[]const u8 {
    var c: Checker = .{ .a = a, .root = schema, .path = .empty };
    return c.walk(schema, arguments, 0);
}

const Checker = struct {
    a: Allocator,
    root: Value,
    path: std.ArrayList(u8),
    /// The schemas walked so far, held under `max_steps`.
    steps: usize = 0,

    /// Whether the walk ran out of steps: a failure then ends the check, rather than being one form of an `anyOf` that did not fit.
    fn spent(self: *const Checker) bool {
        return self.steps > max_steps;
    }

    /// The line of a failure here: `why` after the path, or after "arguments" at the root.
    fn failWith(self: *Checker, why: []const u8) Allocator.Error!?[]const u8 {
        const lead: []const u8 = if (self.path.items.len == 0) "arguments" else "argument ";
        return try std.mem.concat(self.a, u8, &.{ lead, self.path.items, ": ", why });
    }

    fn fail(self: *Checker, comptime fmt: []const u8, fmt_args: anytype) Allocator.Error!?[]const u8 {
        return self.failWith(try std.fmt.allocPrint(self.a, fmt, fmt_args));
    }

    /// Walks into member `name` of an object: `name`, or `.name` after a path.
    fn member(self: *Checker, s: Value, name: []const u8, x: Value) Allocator.Error!?[]const u8 {
        const mark = self.path.items.len;
        defer self.path.shrinkRetainingCapacity(mark);
        try self.path.print(self.a, "{s}{s}", .{ if (mark == 0) "" else ".", name });
        return self.walk(s, x, 0);
    }

    /// Walks into `x` under the path suffix `before` + `key` quoted + `after`.
    fn keyed(self: *Checker, s: Value, before: []const u8, key: []const u8, after: []const u8, x: Value) Allocator.Error!?[]const u8 {
        const mark = self.path.items.len;
        defer self.path.shrinkRetainingCapacity(mark);
        // at the root there is no member before " key ", so the path starts at "key"
        const lead = if (mark == 0) std.mem.trimLeft(u8, before, " ") else before;
        try self.path.print(self.a, "{s}{f}{s}", .{ lead, std.json.fmt(key, .{}), after });
        return self.walk(s, x, 0);
    }

    fn walk(self: *Checker, s: Value, x: Value, hops: usize) Allocator.Error!?[]const u8 {
        self.steps += 1;
        if (self.steps > max_steps) return self.failWith(std.fmt.comptimePrint("the schema takes more than {d} steps to check", .{max_steps}));
        const o = switch (s) {
            .bool => |ok| return if (ok) null else self.failWith("not allowed"),
            .object => |o| o,
            else => return self.failWith("the schema here is not an object or a boolean"),
        };
        if (o.get("$ref")) |r| {
            if (hops == max_hops) return self.failWith("the schema refers to itself without end");
            const target = (if (r == .string) resolve(self.root, r.string) else null) orelse
                return self.failWith("the schema's $ref resolves to nothing");
            if (try self.walk(target, x, hops + 1)) |why| return why;
        }
        if (o.get("type")) |ty| {
            if (ty == .string and !hasType(ty.string, x)) return self.fail("expected {s}, got {s}", .{ ty.string, kind(x) });
        }
        if (o.get("enum")) |e| if (e == .array) {
            var found = false;
            for (e.array.items) |item| found = found or scalarEql(item, x);
            if (!found) return self.fail("expected one of {s}, got {s}", .{ try listText(self.a, e.array.items), try shown(self.a, x) });
        };
        if (numberIn(x)) |v| {
            if (o.get("minimum")) |m| if (numberIn(m)) |min| if (v < min) return self.fail("{s} is below the minimum {s}", .{ x.number_string, m.number_string });
            if (o.get("maximum")) |m| if (numberIn(m)) |max| if (v > max) return self.fail("{s} is above the maximum {s}", .{ x.number_string, m.number_string });
        }
        if (x == .object) if (try self.object(o, x.object)) |why| return why;
        if (x == .array) if (o.get("items")) |items| {
            for (x.array.items, 0..) |item, i| {
                const mark = self.path.items.len;
                defer self.path.shrinkRetainingCapacity(mark);
                try self.path.print(self.a, "[{d}]", .{i});
                if (try self.walk(items, item, 0)) |why| return why;
            }
        };
        if (o.get("anyOf")) |forms| if (forms == .array) {
            var fits = false;
            for (forms.array.items) |form| {
                const why = try self.walk(form, x, hops);
                if (why == null) {
                    fits = true;
                    break;
                }
                if (self.spent()) return why;
            }
            if (!fits) {
                const texts = try self.a.alloc([]const u8, forms.array.items.len);
                for (forms.array.items, texts) |form, *text| text.* = try formText(self.a, form);
                return self.fail("expected {s}, got {s}", .{ try std.mem.join(self.a, " or ", texts), try shown(self.a, x) });
            }
        };
        if (o.get("not")) |inner| {
            const why = try self.walk(inner, x, hops);
            if (self.spent()) return why;
            if (why == null) {
                if (x == .object) if (bothSet(inner, x.object)) |pair| {
                    return self.fail("{s} and {s} may not both be set", .{ pair[0], pair[1] });
                };
                return self.failWith("takes a form it may not take");
            }
        }
        return null;
    }

    fn object(self: *Checker, o: std.json.ObjectMap, x: std.json.ObjectMap) Allocator.Error!?[]const u8 {
        const props = o.get("properties");
        const extra = o.get("additionalProperties");
        const names = o.get("propertyNames");
        var it = x.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            const v = e.value_ptr.*;
            if (names) |n| if (try self.keyed(n, " key ", key, "", .{ .string = key })) |why| return why;
            const declared = if (props != null and props.? == .object) props.?.object.get(key) else null;
            if (declared) |d| {
                if (try self.member(d, key, v)) |why| return why;
            } else if (extra) |more| {
                if (more == .bool and !more.bool) {
                    const mark = self.path.items.len;
                    defer self.path.shrinkRetainingCapacity(mark);
                    try self.path.print(self.a, "{s}{s}", .{ if (mark == 0) "" else ".", key });
                    return self.failWith("not a field of the request");
                }
                if (try self.keyed(more, "[", key, "]", v)) |why| return why;
            }
        }
        if (o.get("required")) |req| if (req == .array) for (req.array.items) |name| {
            if (name == .string and !x.contains(name.string)) {
                const mark = self.path.items.len;
                defer self.path.shrinkRetainingCapacity(mark);
                try self.path.print(self.a, "{s}{s}", .{ if (mark == 0) "" else ".", name.string });
                return self.failWith("required");
            }
        };
        return null;
    }
};

/// The two members of `x` that a `not` of protodoc's oneof form (`{"anyOf": [{"required": [a, b]}, ...]}`) finds both set, or null.
fn bothSet(inner: Value, x: std.json.ObjectMap) ?[2][]const u8 {
    if (inner != .object) return null;
    const forms = inner.object.get("anyOf") orelse return null;
    if (forms != .array) return null;
    for (forms.array.items) |form| {
        if (form != .object) continue;
        const req = form.object.get("required") orelse continue;
        if (req != .array or req.array.items.len != 2) continue;
        const p = req.array.items[0];
        const q = req.array.items[1];
        if (p == .string and q == .string and x.contains(p.string) and x.contains(q.string)) return .{ p.string, q.string };
    }
    return null;
}
