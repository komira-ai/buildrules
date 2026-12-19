//! Target nodes as `buck2 targets --json --output-all-attributes` prints them (app/buck2_cmd_targets_server/src/targets/fmt.rs and
//! json.rs, and `CoercedAttr::to_json` of app/buck2_node/src/attrs/coerced_attr.rs, at the commit attrs.zig names), so that a diff
//! against Buck2's output is textual.
//!
//! The output is a JSON array: `[`, each target as `  {` then one `"key":value` per line indented by four spaces (no space after the
//! colon, the value compact), joined by `,` and a newline, then `  }`; the targets joined by `,` and a newline; then `]` and a newline.
//! No target is `[`, an empty line and `]`. The keys of a target, in order:
//!
//! - `buck.type`: the rule's file and name, `cell//path.bzl:name`, with `@<cell of the build file>` after the file when the cells
//!   differ;
//! - `buck.deps`: the targets of its dependencies, as Buck2 collects them over every attribute in the rule's order, defaults included:
//!   `attrs.dep` and source labels, then transition dependencies, then execution dependencies, then toolchain dependencies, then plugin
//!   dependencies, each list without repeats; the target of a macro of an `attrs.arg` is in the list of its kind (attrs' macros.zig), and
//!   each target literal of a query (an `attrs.query`, or a query macro) is an `attrs.dep`;
//! - `buck.inputs`: the source files of its attributes (`cell//path`), those of a `$(source ...)` macro too, in the same walk, repeats
//!   kept;
//! - `buck.package`: `cell//path`;
//! - each attribute the target gave a value for, in the rule's order (`name`, `visibility` and `within_view` always).
//!
//! A value: `None` is `null`, a bool, an int, a string (also an enum variant and a query, as written, and an arg as Buck2 writes it, its
//! macros' labels in full); a list or a tuple an array;
//! a dict an object, its keys sorted byte for byte (Buck2's `serde_json` map) and each key a string (another key is refused:
//! `Cannot serialize dict attr with non-string key type`); a `one_of` the value it took; a dependency, a label, a source label and a
//! plugin dependency the label's text; a transition dependency its label, or `[label, transition]` when the value names its
//! transition; a source file `cell//package/path`; a `select()` `{"__type":"selector","entries":{...}}` (its default under
//! `DEFAULT`); a `concat` `{"__type":"concat","items":[...]}`; `select_fail` and `select_incompatible`
//! `{"__type":...,"message":...}`. A string is escaped as `serde_json` escapes it: `\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\f`, and `\u00XX`
//! for the other control characters; the rest as it is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const attrs = @import("attrs");
const NodeValue = attrs.NodeValue;
const package = @import("package.zig");
const Node = package.Node;

pub const Error = error{ OutOfMemory, WriteFailed, NonStringKey };

/// The message of `error.NonStringKey`, Buck2's.
pub const non_string_key = "Cannot serialize dict attr with non-string key type";

/// Writes `nodes`, in the order given, as Buck2's array of targets.
pub fn writeTargets(a: Allocator, w: *Writer, nodes: []const *const Node) Error!void {
    try w.writeAll("[\n");
    for (nodes, 0..) |n, i| {
        if (i != 0) try w.writeAll(",\n");
        try writeTarget(a, w, n);
    }
    try w.writeAll("\n]\n");
}

/// The nodes of `nodes` sorted by name, byte for byte: the order Buck2 prints a package's targets in.
pub fn sortedByName(a: Allocator, nodes: []const Node) Allocator.Error![]const *const Node {
    const out = try a.alloc(*const Node, nodes.len);
    for (out, nodes) |*o, *n| o.* = n;
    std.mem.sort(*const Node, out, {}, nameLess);
    return out;
}

fn nameLess(_: void, x: *const Node, y: *const Node) bool {
    return std.mem.lessThan(u8, x.label.name, y.label.name);
}

/// Writes one target: `  {`, its keys, `  }`.
pub fn writeTarget(a: Allocator, w: *Writer, n: *const Node) Error!void {
    try w.writeAll("  {\n");
    try key(w, "buck.type", true);
    const r = n.rule;
    if (std.mem.eql(u8, r.cell(), n.label.cell)) {
        try writeString(w, try std.fmt.allocPrint(a, "{s}:{s}", .{ r.path, r.name.? }));
    } else {
        try writeString(w, try std.fmt.allocPrint(a, "{s}@{s}:{s}", .{ r.path, n.label.cell, r.name.? }));
    }
    var walk: Walk = .{ .a = a };
    for (r.spec, 0..) |_, i| try walk.value(n.value(i));
    try key(w, "buck.deps", false);
    var deps: std.ArrayList([]const u8) = .empty;
    for (walk.deps) |bucket| try deps.appendSlice(a, bucket.keys());
    try writeStrings(w, deps.items);
    try key(w, "buck.inputs", false);
    try writeStrings(w, walk.inputs.items);
    try key(w, "buck.package", false);
    try writeString(w, try n.label.packagePath().text(a));
    for (r.spec, n.given) |e, g| {
        const v = g orelse continue;
        try key(w, e.name, false);
        try writeValue(a, w, v);
    }
    try w.writeAll("\n  }");
}

/// `    "name":`, after `,` and a newline unless it is the first.
fn key(w: *Writer, name: []const u8, first: bool) Error!void {
    if (!first) try w.writeAll(",\n");
    try w.writeAll("    ");
    try writeString(w, name);
    try w.writeByte(':');
}

fn writeStrings(w: *Writer, xs: []const []const u8) Error!void {
    try w.writeByte('[');
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeByte(',');
        try writeString(w, x);
    }
    try w.writeByte(']');
}

/// The dependencies and inputs of a target, as Buck2's traversal of its attributes collects them.
const Walk = struct {
    a: Allocator,
    /// deps (with source labels), transition_deps, exec_deps, toolchain_deps, plugin_deps: each a set in the order first met.
    deps: [5]std.StringArrayHashMapUnmanaged(void) = .{ .empty, .empty, .empty, .empty, .empty },
    inputs: std.ArrayList([]const u8) = .empty,

    fn dep(walk: *Walk, bucket: usize, l: attrs.node_value.LabelValue) Allocator.Error!void {
        // The target, without its sub-targets.
        const target = try (@import("labels").Label{ .cell = l.label.cell, .package = l.label.package, .name = l.label.name }).text(walk.a);
        try walk.deps[bucket].put(walk.a, target, {});
    }

    /// Each file of the source file or directory `s`, an input.
    fn sourceFile(walk: *Walk, s: *const attrs.node_value.SourceFile) Allocator.Error!void {
        const files = s.files orelse &.{s.path};
        for (files) |f| {
            const path = try package.join(walk.a, s.package.path, f);
            try walk.inputs.append(walk.a, try std.fmt.allocPrint(walk.a, "{s}//{s}", .{ s.package.cell, path }));
        }
    }

    fn value(walk: *Walk, v: NodeValue) Allocator.Error!void {
        switch (v) {
            .list, .tuple, .concat => |xs| for (xs) |x| try walk.value(x),
            .dict => |es| for (es) |e| {
                try walk.value(e.key);
                try walk.value(e.value);
            },
            .one_of => |o| try walk.value(o.value.*),
            .select => |s| {
                for (s.branches) |b| try walk.value(b.value);
                if (s.default) |d| try walk.value(d.*);
            },
            .dep => |d| try walk.dep(switch (d.kind) {
                .dep => 0,
                .exec_dep => 2,
                .toolchain_dep => 3,
            }, d.target),
            .source_label => |l| try walk.dep(0, l.*),
            .transition_dep => |d| try walk.dep(1, d.target),
            .plugin_dep => |l| try walk.dep(4, l.*),
            .source_file => |s| try walk.sourceFile(s),
            .arg => |arg| for (arg.parts) |p| switch (p) {
                .literal => {},
                .macro => |m| switch (m.what) {
                    .source => |s| try walk.sourceFile(s),
                    .query => |q| for (q.literals) |l| try walk.dep(0, l.target),
                    else => if (m.what.dependency()) |d| try walk.dep(switch (d.kind) {
                        .dep => 0,
                        .exec_dep => 2,
                        .toolchain_dep => 3,
                    }, d.target),
                },
            },
            .query => |q| for (q.literals) |l| try walk.dep(0, l.target),
            .none, .bool, .int, .string, .enum_variant, .select_fail, .select_incompatible, .label => {},
        }
    }
};

/// Writes `v` as Buck2's `to_json` does (the module comment).
pub fn writeValue(a: Allocator, w: *Writer, v: NodeValue) Error!void {
    switch (v) {
        .none => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .int => |i| try w.print("{d}", .{i}),
        .string, .enum_variant => |s| try writeString(w, s),
        .query => |q| try writeString(w, q.text),
        .arg => |x| try writeString(w, x.text),
        .list, .tuple => |xs| try writeArray(a, w, xs),
        .dict => |es| {
            const entries = try a.alloc(Keyed, es.len);
            for (entries, es) |*k, e| k.* = .{ .key = stringKey(e.key) orelse return error.NonStringKey, .value = e.value };
            try writeObject(a, w, entries);
        },
        .one_of => |o| try writeValue(a, w, o.value.*),
        .select => |s| {
            const entries = try a.alloc(Keyed, s.branches.len + @intFromBool(s.default != null));
            for (s.branches, 0..) |b, i| entries[i] = .{ .key = b.condition, .value = b.value };
            if (s.default) |d| entries[s.branches.len] = .{ .key = "DEFAULT", .value = d.* };
            try w.writeAll("{\"__type\":\"selector\",\"entries\":");
            try writeObject(a, w, entries);
            try w.writeByte('}');
        },
        .concat => |xs| {
            try w.writeAll("{\"__type\":\"concat\",\"items\":");
            try writeArray(a, w, xs);
            try w.writeByte('}');
        },
        .select_fail => |s| try writeTyped(w, "select_fail", s),
        .select_incompatible => |s| try writeTyped(w, "select_incompatible", s),
        .dep => |d| try writeString(w, d.target.text),
        .transition_dep => |d| if (d.transition) |tr| {
            try w.writeByte('[');
            try writeString(w, d.target.text);
            try w.writeByte(',');
            try writeString(w, tr.text);
            try w.writeByte(']');
        } else try writeString(w, d.target.text),
        .label, .source_label, .plugin_dep => |l| try writeString(w, l.text),
        .source_file => |s| try writeString(w, try std.fmt.allocPrint(a, "{s}//{s}/{s}", .{ s.package.cell, s.package.path, s.path })),
    }
}

const Keyed = struct { key: []const u8, value: NodeValue };

fn keyLess(_: void, x: Keyed, y: Keyed) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// The string a dict key is written as, or null when it is not a string.
fn stringKey(v: NodeValue) ?[]const u8 {
    return switch (v) {
        .string, .enum_variant => |s| s,
        .query => |q| q.text,
        .arg => |x| x.text,
        .one_of => |o| stringKey(o.value.*),
        .dep => |d| d.target.text,
        .label, .source_label, .plugin_dep => |l| l.text,
        else => null,
    };
}

/// An object of `entries`, sorted by key; of two entries with one key, the later is kept (a `serde_json` map).
fn writeObject(a: Allocator, w: *Writer, entries: []Keyed) Error!void {
    std.mem.sort(Keyed, entries, {}, keyLess);
    try w.writeByte('{');
    var first = true;
    for (entries, 0..) |e, i| {
        if (i + 1 < entries.len and std.mem.eql(u8, entries[i + 1].key, e.key)) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try writeString(w, e.key);
        try w.writeByte(':');
        try writeValue(a, w, e.value);
    }
    try w.writeByte('}');
}

fn writeArray(a: Allocator, w: *Writer, xs: []const NodeValue) Error!void {
    try w.writeByte('[');
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeByte(',');
        try writeValue(a, w, x);
    }
    try w.writeByte(']');
}

fn writeTyped(w: *Writer, ty: []const u8, message: []const u8) Error!void {
    try w.writeAll("{\"__type\":");
    try writeString(w, ty);
    try w.writeAll(",\"message\":");
    try writeString(w, message);
    try w.writeByte('}');
}

/// `s` as a JSON string, escaped as `serde_json` escapes it.
pub fn writeString(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        0...0x07, 0x0b, 0x0e...0x1f => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}
