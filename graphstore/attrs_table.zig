//! The `attrs` table of the build graph (docs/build-graph-tables.md, "attrs"): what a query reads of a target beyond its kind and its edges,
//! and the targets of each package in their order. Two kinds of row, told apart by the first byte of the key:
//!
//! - a node row, under `0x01 ‖ h64(label)`: the label, the build file's name, the dependencies in their order, by kind when the producer
//!   tells kinds apart, the configuration dependencies, the tests, the input files, the oncall, the tree modifiers and every attribute of the
//!   rule with its value;
//! - a package row, under `0x02 ‖ h64(cell//dir)`: the cell, the directory and the names of its targets in order.
//!
//! Values follow graph_tables.zig: the version byte 0x00, then the fields in order, strings and lists as there. An attribute value is a
//! tagged tree (`Value`): one tag byte, then the shape's fields. A reader reads the fields it knows and ignores any bytes after them; a value
//! whose version byte is not 0x00 is `error.UnknownRowVersion`, one that ends inside a field, holds an unknown tag or nests deeper than
//! `max_depth` is `error.BadRow`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const table = @import("table.zig");
const gt = @import("graph_tables.zig");

/// The first byte of a node row's key.
pub const node_row: u8 = 1;
/// The first byte of a package row's key.
pub const package_row: u8 = 2;

pub const key_len = 9;

/// `kind ‖ h`: the key of a node row (`h` the h64 of the label) or of a package row (`h` the h64 of `cell//dir`).
pub fn key(kind: u8, h: gt.H64) [key_len]u8 {
    var k: [key_len]u8 = undefined;
    k[0] = kind;
    k[1..9].* = h;
    return k;
}

/// The deepest a value nests (a list in a list counts two); deeper bytes are refused (`BadRow`), so a reader's recursion is bounded.
pub const max_depth = 64;

/// The tag byte of each shape of `Value`.
pub const Tag = enum(u8) {
    none = 0,
    bool = 1,
    int = 2,
    string = 3,
    text = 4,
    list = 5,
    tuple = 6,
    dict = 7,
    select = 8,
    concat = 9,
    select_fail = 10,
    select_incompatible = 11,
};

/// An attribute's value, in the shapes of Buck2's `CoercedAttr` that a query reads (engine/query graph.zig `Value`), each written as its
/// `Tag` byte and its fields.
pub const Value = union(Tag) {
    none,
    bool: bool,
    int: i64,
    /// A string literal.
    string: []const u8,
    /// A label, a source path, a command argument or a query.
    text: []const u8,
    list: []const Value,
    tuple: []const Value,
    dict: []const Entry,
    select: Select,
    concat: []const Value,
    select_fail: []const u8,
    select_incompatible: []const u8,
};

pub const Entry = struct { key: Value, value: Value };
pub const Condition = struct { key: []const u8, value: Value };
pub const Select = struct { entries: []const Condition, default: ?*const Value = null };

/// An attribute of a target: its name and value.
pub const Attr = struct { name: []const u8, value: Value };

/// A target's dependencies by kind, as Buck2's `target_deps()`, `exec_deps()` and `toolchain_deps()` follow them.
pub const Kinds = struct {
    target: []const []const u8 = &.{},
    exec: []const []const u8 = &.{},
    toolchain: []const []const u8 = &.{},
};

/// A node row. Labels are `cell//package:name`; inputs `cell//path`.
pub const Node = struct {
    label: []const u8,
    /// The name of the package's build file (`BUCK`).
    buildfile: []const u8,
    /// Every dependency, `buck.deps`, in its order.
    deps: []const []const u8 = &.{},
    /// Null when the producer does not tell the kinds of the dependencies apart.
    kinds: ?Kinds = null,
    configuration_deps: []const []const u8 = &.{},
    tests: []const []const u8 = &.{},
    inputs: []const []const u8 = &.{},
    oncall: ?[]const u8 = null,
    tree_modifiers: ?Value = null,
    /// The rule's attributes, in their order.
    attrs: []const Attr = &.{},
};

/// A package row: the directory `path` of `cell` and the names of its targets, in their order.
pub const Package = struct {
    cell: []const u8,
    path: []const u8,
    names: []const []const u8 = &.{},
};

/// The value bytes of a row: counted first (`buf` null), then written into a slice of exactly that size, so encoding allocates once.
const Out = struct {
    buf: ?[]u8 = null,
    n: usize = 0,

    fn bytes(o: *Out, s: []const u8) void {
        if (o.buf) |b| @memcpy(b[o.n..][0..s.len], s);
        o.n += s.len;
    }

    fn byte(o: *Out, x: u8) void {
        o.bytes(&.{x});
    }

    fn varint(o: *Out, v: u64) void {
        var buf: [table.max_varint]u8 = undefined;
        o.bytes(buf[0..table.encodeVarint(&buf, v)]);
    }

    fn str(o: *Out, s: []const u8) void {
        o.varint(s.len);
        o.bytes(s);
    }

    fn strs(o: *Out, items: []const []const u8) void {
        o.varint(items.len);
        for (items) |s| o.str(s);
    }

    fn values(o: *Out, items: []const Value) void {
        o.varint(items.len);
        for (items) |v| o.value(v);
    }

    fn value(o: *Out, v: Value) void {
        o.byte(@intFromEnum(v));
        switch (v) {
            .none => {},
            .bool => |b| o.byte(@intFromBool(b)),
            .int => |n| o.varint(zigzag(n)),
            .string, .text, .select_fail, .select_incompatible => |s| o.str(s),
            .list, .tuple, .concat => |items| o.values(items),
            .dict => |entries| {
                o.varint(entries.len);
                for (entries) |e| {
                    o.value(e.key);
                    o.value(e.value);
                }
            },
            .select => |s| {
                o.varint(s.entries.len);
                for (s.entries) |c| {
                    o.str(c.key);
                    o.value(c.value);
                }
                o.optValue(if (s.default) |d| d.* else null);
            },
        }
    }

    /// A byte 0 for none, or 1 and the value.
    fn optValue(o: *Out, v: ?Value) void {
        o.byte(@intFromBool(v != null));
        if (v) |x| o.value(x);
    }
};

fn zigzag(n: i64) u64 {
    const u: u64 = @bitCast(n);
    const sign: u64 = @bitCast(n >> 63);
    return (u << 1) ^ sign;
}

fn unzigzag(u: u64) i64 {
    const half: i64 = @bitCast(u >> 1);
    return half ^ -@as(i64, @intCast(u & 1));
}

fn encode(gpa: Allocator, x: anytype, comptime fill: fn (*Out, @TypeOf(x)) void) Allocator.Error![]u8 {
    var size = Out{};
    fill(&size, x);
    const buf = try gpa.alloc(u8, size.n);
    var o = Out{ .buf = buf };
    fill(&o, x);
    return buf;
}

fn fillNode(o: *Out, n: Node) void {
    o.byte(table.live_version);
    o.str(n.label);
    o.str(n.buildfile);
    o.strs(n.deps);
    o.byte(@intFromBool(n.kinds != null));
    if (n.kinds) |k| {
        o.strs(k.target);
        o.strs(k.exec);
        o.strs(k.toolchain);
    }
    o.strs(n.configuration_deps);
    o.strs(n.tests);
    o.strs(n.inputs);
    o.byte(@intFromBool(n.oncall != null));
    if (n.oncall) |s| o.str(s);
    o.optValue(n.tree_modifiers);
    o.varint(n.attrs.len);
    for (n.attrs) |at| {
        o.str(at.name);
        o.value(at.value);
    }
}

pub fn encodeNode(gpa: Allocator, n: Node) Allocator.Error![]u8 {
    return encode(gpa, n, fillNode);
}

fn fillPackage(o: *Out, p: Package) void {
    o.byte(table.live_version);
    o.str(p.cell);
    o.str(p.path);
    o.strs(p.names);
}

pub fn encodePackage(gpa: Allocator, p: Package) Allocator.Error![]u8 {
    return encode(gpa, p, fillPackage);
}

pub const Error = Allocator.Error || gt.RowError;

/// Reads the fields of one value in order, allocating its lists with `a`. Strings are slices of the value.
const Cursor = struct {
    a: Allocator,
    data: []const u8,
    pos: usize = 1,

    fn start(a: Allocator, v: []const u8) gt.RowError!Cursor {
        if (v.len == 0) return error.BadRow;
        if (v[0] != table.live_version) return error.UnknownRowVersion;
        return .{ .a = a, .data = v };
    }

    fn varint(c: *Cursor) gt.RowError!u64 {
        return table.decodeVarint(c.data, &c.pos) orelse error.BadRow;
    }

    fn byte(c: *Cursor) gt.RowError!u8 {
        if (c.pos == c.data.len) return error.BadRow;
        c.pos += 1;
        return c.data[c.pos - 1];
    }

    /// A byte that is 0 or 1.
    fn flag(c: *Cursor) gt.RowError!bool {
        return switch (try c.byte()) {
            0 => false,
            1 => true,
            else => error.BadRow,
        };
    }

    fn str(c: *Cursor) gt.RowError![]const u8 {
        const n = try c.varint();
        if (n > c.data.len - c.pos) return error.BadRow;
        const s = c.data[c.pos..][0..@intCast(n)];
        c.pos += s.len;
        return s;
    }

    /// A count of items each at least one byte long: one above the bytes left is refused before anything is allocated.
    fn count(c: *Cursor) gt.RowError!usize {
        const n = try c.varint();
        if (n > c.data.len - c.pos) return error.BadRow;
        return @intCast(n);
    }

    fn strs(c: *Cursor) Error![]const []const u8 {
        const out = try c.a.alloc([]const u8, try c.count());
        for (out) |*s| s.* = try c.str();
        return out;
    }

    fn values(c: *Cursor, depth: usize) Error![]const Value {
        const out = try c.a.alloc(Value, try c.count());
        for (out) |*v| v.* = try c.value(depth);
        return out;
    }

    fn value(c: *Cursor, depth: usize) Error!Value {
        if (depth == max_depth) return error.BadRow;
        const tag = std.meta.intToEnum(Tag, try c.byte()) catch return error.BadRow;
        return switch (tag) {
            .none => .none,
            .bool => .{ .bool = try c.flag() },
            .int => .{ .int = unzigzag(try c.varint()) },
            .string => .{ .string = try c.str() },
            .text => .{ .text = try c.str() },
            .select_fail => .{ .select_fail = try c.str() },
            .select_incompatible => .{ .select_incompatible = try c.str() },
            .list => .{ .list = try c.values(depth + 1) },
            .tuple => .{ .tuple = try c.values(depth + 1) },
            .concat => .{ .concat = try c.values(depth + 1) },
            .dict => blk: {
                // Each entry is at least two bytes, a key's tag and a value's: the count is checked against the bytes as items of one.
                const out = try c.a.alloc(Entry, try c.count());
                for (out) |*e| e.* = .{ .key = try c.value(depth + 1), .value = try c.value(depth + 1) };
                break :blk .{ .dict = out };
            },
            .select => blk: {
                const out = try c.a.alloc(Condition, try c.count());
                for (out) |*e| e.* = .{ .key = try c.str(), .value = try c.value(depth + 1) };
                const default = try c.optValue(depth + 1);
                const d: ?*const Value = if (default) |v| try boxed(c.a, v) else null;
                break :blk .{ .select = .{ .entries = out, .default = d } };
            },
        };
    }

    fn optValue(c: *Cursor, depth: usize) Error!?Value {
        return if (try c.flag()) try c.value(depth) else null;
    }
};

fn boxed(a: Allocator, v: Value) Allocator.Error!*const Value {
    const p = try a.create(Value);
    p.* = v;
    return p;
}

/// A node row. Every list, and the value tree, is allocated with `a`, which is meant to be an arena (nothing is freed on a refusal); the
/// strings are slices of `v`.
pub fn decodeNode(a: Allocator, v: []const u8) Error!Node {
    var c = try Cursor.start(a, v);
    var n: Node = .{ .label = try c.str(), .buildfile = try c.str() };
    n.deps = try c.strs();
    if (try c.flag()) n.kinds = .{ .target = try c.strs(), .exec = try c.strs(), .toolchain = try c.strs() };
    n.configuration_deps = try c.strs();
    n.tests = try c.strs();
    n.inputs = try c.strs();
    if (try c.flag()) n.oncall = try c.str();
    n.tree_modifiers = try c.optValue(0);
    const attrs = try a.alloc(Attr, try c.count());
    for (attrs) |*at| at.* = .{ .name = try c.str(), .value = try c.value(0) };
    n.attrs = attrs;
    return n;
}

/// A package row, its list allocated with `a` (an arena, as for `decodeNode`); the strings are slices of `v`.
pub fn decodePackage(a: Allocator, v: []const u8) Error!Package {
    var c = try Cursor.start(a, v);
    return .{ .cell = try c.str(), .path = try c.str(), .names = try c.strs() };
}
