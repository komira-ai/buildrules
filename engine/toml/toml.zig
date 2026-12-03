//! The `toml` module of the build engine (engine/README.md): a TOML 1.0 parser and a writer of canonical TOML, over one tree.
//!
//! - this file: the tree (`Value`, `Table`, `Array`, `Datetime`). Nothing in it frees: a tree lives in the allocator it was built with
//!   (the one `parse`, `put` and `append` were handed), which is meant to be an arena that is freed as a whole.
//! - parse.zig: `parse`, TOML text to a tree, with its limits (`Options`) and the line, column and class of a failure (`Report`). The tree
//!   it builds holds the line of every key, of every table and of every element of an array (`Table.lines`, `Table.line`, `Array.lines`),
//!   for a reader that names the line of a fault.
//! - emit.zig: `emit`, a tree to canonical TOML (sorted keys, one style), which parses back to an equal tree.
//!
//! The tests run the toml-test corpus (toml-lang/toml-test, pinned in PINS.tsv) over both: corpus_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A date-time value, kept as its text. The text is the source's with the separator between date and time written `T` and the offset `Z`
/// written upper-case; everything else (the fraction of a second, a numeric offset) is as written.
pub const Datetime = struct {
    pub const Kind = enum { offset_datetime, local_datetime, local_date, local_time };
    kind: Kind,
    text: []const u8,
};

pub const Value = union(enum) {
    string: []const u8,
    integer: i64,
    float: f64,
    boolean: bool,
    datetime: Datetime,
    array: *Array,
    table: *Table,

    /// Two values are equal when they hold the same type and the same value. Floats compare by their bits, except that any NaN equals any
    /// NaN; tables compare by their keys and values, whatever the order and the lines they were defined in.
    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .string => |s| std.mem.eql(u8, s, b.string),
            .integer => |i| i == b.integer,
            .float => |f| (std.math.isNan(f) and std.math.isNan(b.float)) or @as(u64, @bitCast(f)) == @as(u64, @bitCast(b.float)),
            .boolean => |x| x == b.boolean,
            .datetime => |d| d.kind == b.datetime.kind and std.mem.eql(u8, d.text, b.datetime.text),
            .array => |x| x.eql(b.array),
            .table => |t| t.eql(b.table),
        };
    }
};

/// How a table came to exist. The parser uses it to refuse a table defined twice or extended in a way TOML 1.0 forbids; an emitted tree
/// ignores it.
pub const Origin = enum {
    /// Created as a parent of a `[header]` or `[[header]]` path and not defined yet: a later `[header]` of its own may define it once.
    implicit,
    /// Defined by a `[header]`, or an element of an array of tables (`[[header]]`), or the root, or built by hand.
    header,
    /// Created by a dotted key (`a.b = 1` creates `a`): only more dotted keys of the same table may add to it.
    dotted,
    /// An inline table (`{ ... }`): complete once written.
    inline_table,
};

pub const Array = struct {
    items: std.ArrayList(Value) = .empty,
    /// The line of the source each element starts on, from 1, in the order of `items`: an element of an array of tables at its
    /// `[[header]]`; 0 for an element `append` added by hand.
    lines: std.ArrayList(u32) = .empty,
    /// Created by `[[header]]`: a later `[[header]]` of the same path appends to it.
    of_tables: bool = false,

    /// Appends `v`; its line is 0 (`appendAt` gives it one).
    pub fn append(self: *Array, gpa: Allocator, v: Value) Allocator.Error!void {
        return self.appendAt(gpa, v, 0);
    }

    /// `append`, with the line of the source the element starts on.
    pub fn appendAt(self: *Array, gpa: Allocator, v: Value, line: u32) Allocator.Error!void {
        try self.items.ensureUnusedCapacity(gpa, 1);
        try self.lines.ensureUnusedCapacity(gpa, 1);
        self.items.appendAssumeCapacity(v);
        self.lines.appendAssumeCapacity(line);
    }

    pub fn eql(a: *const Array, b: *const Array) bool {
        if (a.items.items.len != b.items.items.len) return false;
        for (a.items.items, b.items.items) |x, y| {
            if (!x.eql(y)) return false;
        }
        return true;
    }
};

pub const Table = struct {
    keys: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList(Value) = .empty,
    /// The line of the source each key was defined on, from 1, in the order of `keys`; 0 for a key `put` added by hand. A key a dotted key
    /// or a header created on its way to another (`a` of `a.b = 1`) holds the line it was first named on.
    lines: std.ArrayList(u32) = .empty,
    index: std.StringHashMapUnmanaged(u32) = .empty,
    origin: Origin = .header,
    /// The line the table was opened on, from 1: its header (`[a]`, `[[a]]`), its `{`, or the dotted key that created it; 0 for the root and
    /// for a table built by hand.
    line: u32 = 0,

    pub fn count(self: *const Table) usize {
        return self.keys.items.len;
    }

    pub fn get(self: *const Table, key: []const u8) ?Value {
        const at = self.index.get(key) orelse return null;
        return self.values.items[at];
    }

    /// The line `key` was defined on (`lines`), or null when the table does not hold `key`.
    pub fn lineOf(self: *const Table, key: []const u8) ?u32 {
        const at = self.index.get(key) orelse return null;
        return self.lines.items[at];
    }

    /// Adds `key` with `value` and returns true; a key the table already holds is not replaced: the table is left as it was and the answer
    /// is false. The key's line is 0 (`putAt` gives it one).
    pub fn put(self: *Table, gpa: Allocator, key: []const u8, value: Value) Allocator.Error!bool {
        return self.putAt(gpa, key, value, 0);
    }

    /// `put`, with the line of the source the key was defined on.
    pub fn putAt(self: *Table, gpa: Allocator, key: []const u8, value: Value, line: u32) Allocator.Error!bool {
        const slot = try self.index.getOrPut(gpa, key);
        if (slot.found_existing) return false;
        errdefer _ = self.index.remove(key);
        try self.keys.ensureUnusedCapacity(gpa, 1);
        try self.values.ensureUnusedCapacity(gpa, 1);
        try self.lines.ensureUnusedCapacity(gpa, 1);
        slot.value_ptr.* = @intCast(self.keys.items.len);
        self.keys.appendAssumeCapacity(key);
        self.values.appendAssumeCapacity(value);
        self.lines.appendAssumeCapacity(line);
        return true;
    }

    pub fn eql(a: *const Table, b: *const Table) bool {
        if (a.count() != b.count()) return false;
        for (a.keys.items, a.values.items) |k, v| {
            const other = b.get(k) orelse return false;
            if (!v.eql(other)) return false;
        }
        return true;
    }
};

const parser = @import("parse.zig");
const emitter = @import("emit.zig");

pub const Options = parser.Options;
pub const Class = parser.Class;
pub const Failure = parser.Failure;
pub const Report = parser.Report;
pub const Error = parser.Error;
pub const parse = parser.parse;

pub const EmitError = emitter.Error;
pub const emit = emitter.emit;
