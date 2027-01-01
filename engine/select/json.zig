//! A coerced value as Buck2 gives it in the JSON of a target node (`CoercedAttr::to_json`, in app/buck2_node/src/attrs/coerced_attr.rs
//! and attr_type/*.rs at the commit select.zig names; what `buck2 uquery --output-all-attributes` prints), written as serde_json's
//! `to_string_pretty` writes it: two spaces of indent, `"key": value`, an empty array `[]` and an empty object `{}`.
//!
//! - `None` is `null`, a bool and an int themselves, a string and an enum variant a JSON string; a list and a tuple an array; a `one_of`
//!   the value it holds.
//! - A dict is an object, each key the JSON string its key gives; a key that gives anything else is refused (`error.NonStringKey`, Buck2's
//!   `Cannot serialize dict attr with non-string key type`, `non_string_key`).
//! - A `select()` is `{"__type": "selector", "entries": {...}}`, its conditions and `DEFAULT` the keys of `entries`; a sum is
//!   `{"__type": "concat", "items": [...]}`; a `select_fail(msg)` is `{"__type": "select_fail", "message": msg}` and a
//!   `select_incompatible(msg)` `{"__type": "select_incompatible", "message": msg}`.
//! - A dependency, a label, a source label and a plugin dependency are the text of the label; a source file its package and path
//!   (`root//foo/a.c`); an arg and a query their text; a transition dependency the text of its label, or `[label, transition]` when the
//!   value named its transition; a configured dependency `[label, platform]`, which is not a dict's key.
//!
//! The keys of an object are sorted by their bytes, and a key given twice keeps its last value, as serde_json's `Map` (a `BTreeMap`)
//! keeps them. A string escapes `"`, `\`, and the control characters below 0x20 (`\b`, `\t`, `\n`, `\f`, `\r` by name, the others as
//! `\u00xx`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const attrs = @import("attrs");
const NodeValue = attrs.NodeValue;

pub const Error = error{NonStringKey} || Allocator.Error || Writer.Error;

/// Buck2's message for `error.NonStringKey`.
pub const non_string_key = "Cannot serialize dict attr with non-string key type";

/// Writes `v` as Buck2's JSON of it; `a` holds what the writing needs (the sorted keys of each object).
pub fn write(a: Allocator, w: *Writer, v: NodeValue) Error!void {
    var j: Json = .{ .w = w, .a = a };
    try j.value(v);
}

const Keyed = struct {
    key: []const u8,
    value: NodeValue,

    fn less(_: void, x: Keyed, y: Keyed) bool {
        return std.mem.lessThan(u8, x.key, y.key);
    }
};

const Json = struct {
    w: *Writer,
    a: Allocator,
    depth: usize = 0,

    fn value(j: *Json, v: NodeValue) Error!void {
        switch (v) {
            .none => try j.w.writeAll("null"),
            .bool => |b| try j.w.writeAll(if (b) "true" else "false"),
            .int => |n| try j.w.print("{d}", .{n}),
            .string, .enum_variant => |s| try j.string(s),
            .query => |q| try j.string(q.text),
            .arg => |x| try j.string(x.text),
            .list, .tuple => |xs| try j.array(xs),
            .one_of => |o| try j.value(o.value.*),
            .dict => |es| {
                const keyed = try j.a.alloc(Keyed, es.len);
                for (keyed, es) |*k, e| k.* = .{ .key = try textOf(j.a, e.key) orelse return error.NonStringKey, .value = e.value };
                try j.object(keyed);
            },
            .select => |s| {
                const keyed = try j.a.alloc(Keyed, s.branches.len + @intFromBool(s.default != null));
                for (keyed[0..s.branches.len], s.branches) |*k, b| k.* = .{ .key = b.condition, .value = b.value };
                if (s.default) |d| keyed[s.branches.len] = .{ .key = "DEFAULT", .value = d.* };
                try j.typed("selector", "entries");
                try j.object(keyed);
                try j.close('}');
            },
            .concat => |xs| {
                try j.typed("concat", "items");
                try j.array(xs);
                try j.close('}');
            },
            .select_fail, .select_incompatible => |m| {
                try j.typed(@tagName(v), "message");
                try j.string(m);
                try j.close('}');
            },
            .dep => |d| try j.string(d.target.text),
            .label, .source_label, .plugin_dep => |l| try j.string(l.text),
            .source_file => |s| try j.string(try sourceText(j.a, s)),
            .transition_dep => |d| if (d.transition) |tr| {
                try j.open('[');
                try j.item(true);
                try j.string(d.target.text);
                try j.item(false);
                try j.string(tr.text);
                try j.close(']');
            } else try j.string(d.target.text),
            .configured_dep => |d| {
                try j.open('[');
                try j.item(true);
                try j.string(d.target.text);
                try j.item(false);
                try j.string(d.platform.text);
                try j.close(']');
            },
        }
    }

    /// `{"__type": <name>, "<field>": ` (the caller writes the field's value and closes the object).
    fn typed(j: *Json, name: []const u8, field: []const u8) Error!void {
        try j.open('{');
        try j.key("__type", true);
        try j.string(name);
        try j.key(field, false);
    }

    fn array(j: *Json, xs: []const NodeValue) Error!void {
        if (xs.len == 0) return j.w.writeAll("[]");
        try j.open('[');
        for (xs, 0..) |x, i| {
            try j.item(i == 0);
            try j.value(x);
        }
        try j.close(']');
    }

    /// An object of `entries`: sorted by key (a stable sort), a key given twice keeping its last value.
    fn object(j: *Json, entries: []Keyed) Error!void {
        if (entries.len == 0) return j.w.writeAll("{}");
        std.mem.sort(Keyed, entries, {}, Keyed.less);
        try j.open('{');
        var first = true;
        for (entries, 0..) |e, i| {
            if (i + 1 < entries.len and std.mem.eql(u8, entries[i + 1].key, e.key)) continue;
            try j.key(e.key, first);
            first = false;
            try j.value(e.value);
        }
        try j.close('}');
    }

    fn open(j: *Json, c: u8) Error!void {
        try j.w.writeByte(c);
        j.depth += 1;
    }

    fn close(j: *Json, c: u8) Error!void {
        j.depth -= 1;
        try j.newline();
        try j.w.writeByte(c);
    }

    fn newline(j: *Json) Error!void {
        try j.w.writeByte('\n');
        try j.w.splatByteAll(' ', 2 * j.depth);
    }

    /// The separator before an item of an array or an object: a comma unless it is the first, then a new line.
    fn item(j: *Json, first: bool) Error!void {
        if (!first) try j.w.writeByte(',');
        try j.newline();
    }

    fn key(j: *Json, k: []const u8, first: bool) Error!void {
        try j.item(first);
        try j.string(k);
        try j.w.writeAll(": ");
    }

    fn string(j: *Json, s: []const u8) Error!void {
        try j.w.writeByte('"');
        for (s) |c| switch (c) {
            '"' => try j.w.writeAll("\\\""),
            '\\' => try j.w.writeAll("\\\\"),
            '\n' => try j.w.writeAll("\\n"),
            '\r' => try j.w.writeAll("\\r"),
            '\t' => try j.w.writeAll("\\t"),
            0x08 => try j.w.writeAll("\\b"),
            0x0C => try j.w.writeAll("\\f"),
            0...0x07, 0x0B, 0x0E...0x1F => try j.w.print("\\u{x:0>4}", .{c}),
            else => try j.w.writeByte(c),
        };
        try j.w.writeByte('"');
    }
};

/// The JSON string a dict's key gives, if it gives a string: a string, an enum variant, a label of any kind, a source file, an arg, a
/// query, a transition dependency that names no transition, or a `one_of` holding one of them.
fn textOf(a: Allocator, k: NodeValue) Allocator.Error!?[]const u8 {
    return switch (k) {
        .string, .enum_variant => |s| s,
        .query => |q| q.text,
        .arg => |x| x.text,
        .dep => |d| d.target.text,
        .label, .source_label, .plugin_dep => |l| l.text,
        .source_file => |s| try sourceText(a, s),
        .transition_dep => |d| if (d.transition == null) d.target.text else null,
        .one_of => |o| try textOf(a, o.value.*),
        .none, .bool, .int, .list, .tuple, .dict, .select, .concat, .select_fail, .select_incompatible, .configured_dep => null,
    };
}

/// A source file's package and path, as Buck2 displays it: `root//foo/a.c` (and `root///a.c` in the root package).
fn sourceText(a: Allocator, s: *const attrs.node_value.SourceFile) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}//{s}/{s}", .{ s.package.cell, s.package.path, s.path });
}
