//! The output of a query result as `buck2 uquery` prints it (app/buck2_cmd_query_server/src/query/printer.rs and dot.rs at the commit
//! query.zig names):
//!
//! - `lines` (the default): one label per line (a configured node's label has its configuration after it); for files, one path per line, relative to the root of the project.
//! - `json` (`--json`): a pretty-printed JSON array of the labels or paths; with attributes, an object from each label to the object of
//!   its attributes the attribute regexes select, in the order Buck2 lists them (the special attributes, then the rule's).
//! - `dot`, `dot_compact`: a Graphviz digraph of the targets and their dependency edges among them; `dot_compact` numbers the targets.
//!
//! Attributes (`--output-attribute R`, `--output-all-attributes`, `--output-basic-attributes`) are regexes an attribute's name must
//! match somewhere in it; with any, `lines` becomes `json`. A set of files has no attributes and no dot output: both are refused with
//! Buck2's message. JSON is serde_json's pretty form (two spaces), and an attribute value is the JSON Buck2 gives it, the keys of a dict
//! or select sorted.

const std = @import("std");
const labels = @import("labels");
const graph = @import("graph.zig");
const regex = @import("regex");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Node = graph.Node;
const Value = graph.Value;
const Failure = graph.Failure;

pub const Format = enum { lines, json, dot, dot_compact };

/// The regex of `--output-all-attributes`: every name.
pub const all_attributes = "";
/// The regex of `--output-basic-attributes`.
pub const basic_attributes = "^(buck\\.package|buck\\.type|[^\\.]*)$";

/// A query's result: targets, or files.
pub const Result = union(enum) {
    targets: []const *const Node,
    files: []const labels.CellPath,
};

pub const Options = struct {
    format: Format = .lines,
    /// The attribute regexes; none prints no attributes.
    attributes: []const []const u8 = &.{},
};

pub const Error = graph.Error || Writer.Error;

/// Writes `result` to `w` in `options`. `resolver` turns a file into its path in the project. A refusal fills `failure` (class
/// `output`, or `regex` for an attribute regex) and answers `error.QueryFailed`.
pub fn write(a: Allocator, w: *Writer, result: Result, options: Options, resolver: *const labels.Resolver, failure: *Failure) Error!void {
    const format: Format = if (options.format == .lines and options.attributes.len > 0) .json else options.format;
    var res: std.ArrayList(regex.Regex) = .empty;
    for (options.attributes) |pattern| {
        var why: []const u8 = "";
        try res.append(a, regex.compile(a, pattern, &why) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidRegex => return graph.fail(a, failure, .regex, &.{ "regex parse error in `", pattern, "`: ", why }),
        });
    }
    switch (result) {
        .files => |files| {
            if (res.items.len > 0) return graph.fail(a, failure, .output, &.{"query result was a set of files and one or more --output-attribute was requested, but files have not attributes"});
            switch (format) {
                .lines => for (files) |f| try w.print("{s}\n", .{try path(a, resolver, f, failure)}),
                .json => {
                    var j: Json = .{ .w = w };
                    try j.open('[');
                    for (files) |f| {
                        try j.item();
                        try j.string(try path(a, resolver, f, failure));
                    }
                    try j.close(']');
                    try w.writeAll("\n");
                },
                .dot, .dot_compact => return graph.fail(a, failure, .output, &.{ @tagName(format), " output for files not implemented yet" }),
            }
        },
        .targets => |nodes| {
            const p: Printer = .{ .a = a, .w = w, .res = res.items, .failure = failure };
            switch (format) {
                .lines => for (nodes) |n| try w.print("{s}\n", .{try n.id().text(a)}),
                .json => try p.json(nodes),
                .dot, .dot_compact => try p.dot(nodes, format == .dot_compact),
            }
        },
    }
}

fn path(a: Allocator, resolver: *const labels.Resolver, f: labels.CellPath, failure: *Failure) graph.Error![]const u8 {
    var lf: labels.Failure = .{};
    return resolver.projectPath(a, f, &lf) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLabel => graph.fail(a, failure, .output, &.{lf.message}),
    };
}

const Printer = struct {
    a: Allocator,
    w: *Writer,
    res: []const regex.Regex,
    failure: *Failure,

    /// The attributes of `n` the regexes select, in Buck2's order, each with its value.
    fn attrs(p: Printer, n: *const Node) Error![]const graph.Attr {
        var out: std.ArrayList(graph.Attr) = .empty;
        for (graph.specialNames(n)) |name| {
            if (try p.selected(name)) try out.append(p.a, .{ .name = name, .value = (try graph.specialAttr(p.a, n, name)).? });
        }
        for (n.attrs) |attr| {
            if (try p.selected(attr.name)) try out.append(p.a, attr);
        }
        return out.items;
    }

    fn selected(p: Printer, name: []const u8) Error!bool {
        for (p.res) |re| {
            if (re.isMatch(p.a, name) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.UnicodeText => return graph.fail(p.a, p.failure, .regex, &.{ "the attribute name `", name, "` is not ASCII" }),
            }) return true;
        }
        return false;
    }

    fn json(p: Printer, nodes: []const *const Node) Error!void {
        var j: Json = .{ .w = p.w };
        if (p.res.len == 0) {
            try j.open('[');
            for (nodes) |n| {
                try j.item();
                try j.string(try n.id().text(p.a));
            }
            try j.close(']');
        } else {
            try j.open('{');
            for (nodes) |n| {
                try j.key(try n.id().text(p.a));
                try j.open('{');
                for (try p.attrs(n)) |attr| {
                    try j.key(attr.name);
                    try j.value(p.a, attr.value, p.failure);
                }
                try j.close('}');
            }
            try j.close('}');
        }
        try p.w.writeAll("\n");
    }

    fn dot(p: Printer, nodes: []const *const Node, compact: bool) Error!void {
        var in: std.StringHashMapUnmanaged(void) = .empty;
        for (nodes) |n| try in.put(p.a, try n.id().text(p.a), {});
        var ids: std.StringArrayHashMapUnmanaged(void) = .empty;
        try p.w.writeAll("digraph result_graph {\n");
        for (nodes) |n| {
            const label = try escape(p.a, try n.id().text(p.a));
            var line: std.ArrayList(u8) = .empty;
            try line.appendSlice(p.a, "style=filled,color=\"#DFECDF\"");
            if (p.res.len > 0) {
                for (try p.attrs(n)) |attr| {
                    var text: Writer.Allocating = .init(p.a);
                    display(&text.writer, attr.value, true) catch return error.OutOfMemory;
                    const name = try std.mem.concat(p.a, u8, &.{ "buck_", attr.name });
                    try line.print(p.a, ",{s}={s}", .{ try escape(p.a, name), try escape(p.a, text.written()) });
                }
            }
            if (compact) {
                try p.w.print("  {d} [{s},label={s}];\n", .{ try number(p.a, &ids, label), line.items, label });
            } else {
                try p.w.print("  {s} [{s}];\n", .{ label, line.items });
            }
            for (n.deps) |d| {
                const to = try d.text(p.a);
                if (!in.contains(to)) continue;
                const escaped = try escape(p.a, to);
                if (compact) {
                    try p.w.print("  {d} -> {d};\n", .{ try number(p.a, &ids, label), try number(p.a, &ids, escaped) });
                } else {
                    try p.w.print("  {s} -> {s};\n", .{ label, escaped });
                }
            }
        }
        try p.w.writeAll("}\n");
    }
};

/// The number `dot_compact` gives `id`: 1 for the first met, then 2, ...
fn number(a: Allocator, ids: *std.StringArrayHashMapUnmanaged(void), id: []const u8) Allocator.Error!usize {
    const slot = try ids.getOrPut(a, id);
    return slot.index + 1;
}

/// Buck2's `escape_id`: the text bare when it is an identifier or matches Buck2's number regex, else in quotes with each `\` escaped as `\\` and then each `"` as `\"`.
pub fn escape(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var bare = s.len > 0 and (std.ascii.isAlphabetic(s[0]) or s[0] == '_');
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') bare = false;
    }
    if (bare or try numberLike(a, s)) return s;
    const slashed = try std.mem.replaceOwned(u8, a, s, "\\", "\\\\");
    return std.mem.concat(a, u8, &.{ "\"", try std.mem.replaceOwned(u8, a, slashed, "\"", "\\\""), "\"" });
}

/// Whether `s` matches Buck2's number regex for dot, `^-?(\.[0-9]+|[0-9]+(\.[0-9]*)?)$`.
fn numberLike(a: Allocator, s: []const u8) Allocator.Error!bool {
    var why: []const u8 = "";
    const re = regex.compile(a, "^-?(\\.[0-9]+|[0-9]+(\\.[0-9]*)?)$", &why) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRegex => unreachable,
    };
    return re.isMatch(a, s) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnicodeText => unreachable,
    };
}

/// An attribute value as Buck2 displays it (`AttrDisplayWithContext`): a string in quotes, or bare with `bare`; every other text in
/// quotes; `[a, b]`, `(a, b)`, `{k: v}`, `select({"k": v, "DEFAULT": v})`, values joined by `+`, `True`, `False`, `None`.
pub fn display(w: *Writer, v: Value, bare: bool) Writer.Error!void {
    switch (v) {
        .none => try w.writeAll("None"),
        .bool => |b| try w.writeAll(if (b) "True" else "False"),
        .int => |n| try w.print("{d}", .{n}),
        .string => |s| if (bare) try w.writeAll(s) else try w.print("\"{s}\"", .{s}),
        .text => |s| try w.print("\"{s}\"", .{s}),
        .list => |items| try list(w, items, "[", "]", ", ", bare),
        .tuple => |items| try list(w, items, "(", ")", ", ", bare),
        .concat => |items| try list(w, items, "", "", "+", bare),
        .dict => |entries| {
            try w.writeAll("{");
            for (entries, 0..) |entry, i| {
                if (i > 0) try w.writeAll(", ");
                try display(w, entry.key, bare);
                try w.writeAll(": ");
                try display(w, entry.value, bare);
            }
            try w.writeAll("}");
        },
        .select => |s| {
            try w.writeAll("select({");
            for (s.entries, 0..) |entry, i| {
                if (i > 0) try w.writeAll(", ");
                try w.print("\"{s}\": ", .{entry.key});
                try display(w, entry.value, bare);
            }
            if (s.default) |d| {
                if (s.entries.len > 0) try w.writeAll(", ");
                try w.writeAll("\"DEFAULT\": ");
                try display(w, d.*, bare);
            }
            try w.writeAll("})");
        },
        .select_fail => |m| try w.print("select_fail(\"{s}\")", .{m}),
        .select_incompatible => |m| try w.print("select_incompatible(\"{s}\")", .{m}),
    }
}

fn list(w: *Writer, items: []const Value, open: []const u8, close: []const u8, sep: []const u8, bare: bool) Writer.Error!void {
    try w.writeAll(open);
    for (items, 0..) |item, i| {
        if (i > 0) try w.writeAll(sep);
        try display(w, item, bare);
    }
    try w.writeAll(close);
}

/// serde_json's pretty printer: two spaces a level, `"key": value`, an empty array or object as `[]` or `{}`.
pub const Json = struct {
    w: *Writer,
    depth: usize = 0,
    /// Whether the open array or object has a member yet.
    first: bool = true,

    pub fn open(j: *Json, c: u8) Writer.Error!void {
        try j.w.writeByte(c);
        j.depth += 1;
        j.first = true;
    }

    pub fn close(j: *Json, c: u8) Writer.Error!void {
        j.depth -= 1;
        if (!j.first) try j.newline();
        try j.w.writeByte(c);
        j.first = false;
    }

    fn newline(j: *Json) Writer.Error!void {
        try j.w.writeByte('\n');
        try j.w.splatByteAll(' ', 2 * j.depth);
    }

    pub fn item(j: *Json) Writer.Error!void {
        if (!j.first) try j.w.writeByte(',');
        try j.newline();
        j.first = false;
    }

    pub fn key(j: *Json, k: []const u8) Writer.Error!void {
        try j.item();
        try j.string(k);
        try j.w.writeAll(": ");
    }

    pub fn string(j: *Json, s: []const u8) Writer.Error!void {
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

    /// The JSON Buck2 gives an attribute value (`CoercedAttr::to_json`).
    fn value(j: *Json, a: Allocator, v: Value, failure: *Failure) Error!void {
        switch (v) {
            .none => try j.w.writeAll("null"),
            .bool => |b| try j.w.writeAll(if (b) "true" else "false"),
            .int => |n| try j.w.print("{d}", .{n}),
            .string, .text => |s| try j.string(s),
            .list, .tuple => |items| {
                try j.open('[');
                for (items) |x| {
                    try j.item();
                    try j.value(a, x, failure);
                }
                try j.close(']');
            },
            .dict => |entries| {
                var keyed: std.ArrayList(Keyed) = .empty;
                for (entries) |entry| {
                    const k = switch (entry.key) {
                        .string, .text => |s| s,
                        else => return graph.fail(a, failure, .output, &.{"Cannot serialize dict attr with non-string key type"}),
                    };
                    try keyed.append(a, .{ .key = k, .value = entry.value });
                }
                try j.object(a, keyed.items, failure);
            },
            .select => |s| {
                var keyed: std.ArrayList(Keyed) = .empty;
                for (s.entries) |entry| try keyed.append(a, .{ .key = entry.key, .value = entry.value });
                if (s.default) |d| try keyed.append(a, .{ .key = "DEFAULT", .value = d.* });
                try j.open('{');
                try j.key("__type");
                try j.string("selector");
                try j.key("entries");
                try j.object(a, keyed.items, failure);
                try j.close('}');
            },
            .concat => |items| {
                try j.open('{');
                try j.key("__type");
                try j.string("concat");
                try j.key("items");
                try j.value(a, .{ .list = items }, failure);
                try j.close('}');
            },
            .select_fail, .select_incompatible => |m| {
                try j.open('{');
                try j.key("__type");
                try j.string(@tagName(v));
                try j.key("message");
                try j.string(m);
                try j.close('}');
            },
        }
    }

    /// An object of `entries`, its keys sorted by their bytes and, for a key given twice, the last value kept (serde_json's `Map`).
    fn object(j: *Json, a: Allocator, entries: []Keyed, failure: *Failure) Error!void {
        std.mem.sort(Keyed, entries, {}, Keyed.less);
        try j.open('{');
        for (entries, 0..) |entry, i| {
            if (i + 1 < entries.len and std.mem.eql(u8, entries[i + 1].key, entry.key)) continue;
            try j.key(entry.key);
            try j.value(a, entry.value, failure);
        }
        try j.close('}');
    }
};

const Keyed = struct {
    key: []const u8,
    value: Value,

    fn less(_: void, x: Keyed, y: Keyed) bool {
        return std.mem.lessThan(u8, x.key, y.key);
    }
};
