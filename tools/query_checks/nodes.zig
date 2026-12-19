//! The output of a query with attributes, `buildrules uquery EXPR ... --json --output-attribute REGEX` (engine/query/output.zig): a JSON
//! object from each target's label to the object of the attributes the regex selected. What the checks of this package read from it: a
//! target by its label, an attribute of it, and the branch a `select` takes on a platform.
//!
//! A `select` is printed as `{"__type": "selector", "entries": {KEY: VALUE, ...}}`. A string attribute whose value is a `select` is printed
//! as a string holding that JSON (the `graph` of a Mojo unit), so a string that parses as a selector is read as one. The branch for the
//! configuration setting KEY is its entry, else the `DEFAULT` entry, as Buck2 picks it on a platform that matches KEY and no other key of
//! the select; the branch for no setting (a platform that asks for none) is the `DEFAULT` entry. A branch that is itself a select is
//! resolved the same way. A value that is no select is its value on every platform.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Value = std.json.Value;
pub const Object = std.json.ObjectMap;

/// The targets of one query output.
pub const Nodes = struct {
    targets: Object,

    /// The targets of `bytes`, or null when it is not a JSON object whose every member is an object.
    pub fn parse(a: Allocator, bytes: []const u8) Allocator.Error!?Nodes {
        const top = try parseJson(a, bytes) orelse return null;
        if (top != .object) return null;
        for (top.object.values()) |v| {
            if (v != .object) return null;
        }
        return .{ .targets = top.object };
    }

    /// The attributes of the target `label`, or null when the output has no such target.
    pub fn attrs(n: Nodes, label: []const u8) ?Object {
        const v = n.targets.get(label) orelse return null;
        return v.object;
    }
};

/// The JSON value of `bytes`, or null when it is not JSON.
pub fn parseJson(a: Allocator, bytes: []const u8) Allocator.Error!?Value {
    return std.json.parseFromSliceLeaky(Value, a, bytes, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// The entries of `v` when it is a selector, read from a string when it holds one; null when it is no selector.
fn selectorEntries(a: Allocator, v: Value) Allocator.Error!?Object {
    const x: Value = switch (v) {
        .string => |s| blk: {
            if (!std.mem.startsWith(u8, s, "{\"__type\":\"selector\"")) return null;
            break :blk try parseJson(a, s) orelse return null;
        },
        else => v,
    };
    if (x != .object) return null;
    const object = x.object;
    const kind = object.get("__type") orelse return null;
    if (kind != .string or !std.mem.eql(u8, kind.string, "selector")) return null;
    const entries = object.get("entries") orelse return null;
    if (entries != .object) return null;
    return entries.object;
}

/// The value of `v` on a platform that matches the setting `key` (null: none), or null when a select of it has neither that key nor
/// `DEFAULT`.
pub fn branch(a: Allocator, v: Value, key: ?[]const u8) Allocator.Error!?Value {
    var at = v;
    while (try selectorEntries(a, at)) |entries| {
        const picked = if (key) |k| entries.get(k) else null;
        at = picked orelse entries.get("DEFAULT") orelse return null;
    }
    return at;
}

/// The string of `v`, or null when it is no string.
pub fn string(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

/// The string of `v`, or "" when it is no string: a value compared with a string it must be.
pub fn text(v: ?Value) []const u8 {
    return string(v) orelse "";
}

/// The member `name` of `v` when it is an object.
pub fn field(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(name) else null;
}

/// The strings of the list `v`, or null when it is no list of strings.
pub fn strings(a: Allocator, v: ?Value) Allocator.Error!?[]const []const u8 {
    const x = v orelse return null;
    if (x != .array) return null;
    const out = try a.alloc([]const u8, x.array.items.len);
    for (x.array.items, out) |item, *s| s.* = string(item) orelse return null;
    return out;
}

/// The JSON text of `v`, keys in the order the output gave them.
pub fn show(a: Allocator, v: Value) Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, v, .{});
}

/// The problems a check finds, in the order found. Each `add` makes two allocations, the text and its entry, so a run that fails each
/// allocation in turn reaches the failure of every one.
pub const Problems = struct {
    a: Allocator,
    first: ?*Entry = null,
    last: ?*Entry = null,
    len: usize = 0,

    const Entry = struct { text: []const u8, next: ?*Entry = null };

    pub fn add(p: *Problems, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        const t = try std.fmt.allocPrint(p.a, fmt, args);
        const e = try p.a.create(Entry);
        e.* = .{ .text = t };
        p.link(e);
    }

    fn link(p: *Problems, e: *Entry) void {
        if (p.last) |l| l.next = e else p.first = e;
        p.last = e;
        p.len += 1;
    }

    /// The texts, in the order they were added.
    pub fn items(p: *const Problems) Allocator.Error![]const []const u8 {
        const out = try p.a.alloc([]const u8, p.len);
        var at = p.first;
        for (out) |*o| {
            o.* = at.?.text;
            at = at.?.next;
        }
        return out;
    }
};

/// The name of a target label: what follows its last `:`.
pub fn targetName(label: []const u8) []const u8 {
    const colon = std.mem.lastIndexOfScalar(u8, label, ':') orelse return label;
    return label[colon + 1 ..];
}
