//! A tree written as canonical TOML: one spelling for each tree, so two equal trees write the same bytes.
//!
//! The keys of every table are written in byte order. A table writes its key/value pairs first, then each table and array of tables it
//! holds, in key order, under a `[header]` or one `[[header]]` per element (a table always gets its header, even an empty one), with an
//! empty line before every header but a first line. An array whose elements are all tables, and that has at least one, is an array of
//! tables; every other array is written inline, `[a, b]`, its tables as inline tables, `{ k = v }`. A key is bare when it can be, else a
//! basic string. Strings are basic strings, with the escapes `\b \t \n \f \r \" \\` and `\u00XX` for any other control character. Floats
//! are the shortest text that reads back as the same value, with `.0` after one that would read as an integer; every NaN is `nan`. A
//! date-time is its text.

const std = @import("std");
const tree = @import("toml.zig");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Value = tree.Value;
const Table = tree.Table;

pub const Error = Allocator.Error || Writer.Error;

/// Writes the tree under `root` to `w` as canonical TOML. `gpa` holds the sorted order of one table's keys at a time, and is freed before
/// the call returns.
pub fn emit(w: *Writer, gpa: Allocator, root: *const Table) Error!void {
    var path: std.ArrayList([]const u8) = .empty;
    defer path.deinit(gpa);
    var e: Emitter = .{ .gpa = gpa, .w = w, .path = &path };
    try e.table(root);
}

const Emitter = struct {
    gpa: Allocator,
    w: *Writer,
    /// The keys of the table being written, from the root.
    path: *std.ArrayList([]const u8),
    /// Whether a line has been written: every header but a first line has an empty line before it.
    started: bool = false,

    fn table(e: *Emitter, t: *const Table) Error!void {
        const order = try sortedKeys(e.gpa, t);
        defer e.gpa.free(order);
        for (order) |i| {
            const v = t.values.items[i];
            if (v == .table or isArrayOfTables(v)) continue;
            try writeKey(e.w, t.keys.items[i]);
            try e.w.writeAll(" = ");
            try e.inlineValue(v);
            try e.w.writeAll("\n");
            e.started = true;
        }
        for (order) |i| {
            const v = t.values.items[i];
            switch (v) {
                .table => |child| {
                    try e.path.append(e.gpa, t.keys.items[i]);
                    defer _ = e.path.pop();
                    try e.header("[", "]");
                    try e.table(child);
                },
                .array => |arr| if (isArrayOfTables(v)) {
                    try e.path.append(e.gpa, t.keys.items[i]);
                    defer _ = e.path.pop();
                    for (arr.items.items) |elem| {
                        try e.header("[[", "]]");
                        try e.table(elem.table);
                    }
                },
                else => {},
            }
        }
    }

    fn header(e: *Emitter, open: []const u8, close: []const u8) Error!void {
        if (e.started) try e.w.writeAll("\n");
        e.started = true;
        try e.w.writeAll(open);
        for (e.path.items, 0..) |k, n| {
            if (n != 0) try e.w.writeAll(".");
            try writeKey(e.w, k);
        }
        try e.w.writeAll(close);
        try e.w.writeAll("\n");
    }

    fn inlineValue(e: *Emitter, v: Value) Error!void {
        switch (v) {
            .string => |s| try writeString(e.w, s),
            .integer => |i| try e.w.print("{d}", .{i}),
            .float => |f| try writeFloat(e.w, f),
            .boolean => |b| try e.w.writeAll(if (b) "true" else "false"),
            .datetime => |d| try e.w.writeAll(d.text),
            .array => |arr| {
                try e.w.writeAll("[");
                for (arr.items.items, 0..) |item, n| {
                    if (n != 0) try e.w.writeAll(", ");
                    try e.inlineValue(item);
                }
                try e.w.writeAll("]");
            },
            .table => |t| {
                const order = try sortedKeys(e.gpa, t);
                defer e.gpa.free(order);
                try e.w.writeAll("{");
                for (order, 0..) |i, n| {
                    try e.w.writeAll(if (n == 0) " " else ", ");
                    try writeKey(e.w, t.keys.items[i]);
                    try e.w.writeAll(" = ");
                    try e.inlineValue(t.values.items[i]);
                }
                try e.w.writeAll(if (order.len == 0) "}" else " }");
            },
        }
    }
};

fn isArrayOfTables(v: Value) bool {
    const arr = switch (v) {
        .array => |x| x,
        else => return false,
    };
    if (arr.items.items.len == 0) return false;
    for (arr.items.items) |item| {
        if (item != .table) return false;
    }
    return true;
}

/// The indexes of `t`'s keys, in byte order of the keys.
fn sortedKeys(gpa: Allocator, t: *const Table) Allocator.Error![]u32 {
    const order = try gpa.alloc(u32, t.count());
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, t, keyLess);
    return order;
}

fn keyLess(t: *const Table, x: u32, y: u32) bool {
    return std.mem.order(u8, t.keys.items[x], t.keys.items[y]) == .lt;
}

fn writeKey(w: *Writer, k: []const u8) Writer.Error!void {
    if (k.len == 0) return writeString(w, k);
    for (k) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return writeString(w, k);
    }
    try w.writeAll(k);
}

fn writeString(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeAll("\"");
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            0x08 => try w.writeAll("\\b"),
            '\t' => try w.writeAll("\\t"),
            '\n' => try w.writeAll("\\n"),
            0x0C => try w.writeAll("\\f"),
            '\r' => try w.writeAll("\\r"),
            0x00...0x07, 0x0B, 0x0E...0x1F, 0x7F => try w.print("\\u{X:0>4}", .{c}),
            else => try w.writeByte(c),
        }
    }
    try w.writeAll("\"");
}

fn writeFloat(w: *Writer, f: f64) Writer.Error!void {
    if (std.math.isNan(f)) return w.writeAll("nan");
    if (std.math.isInf(f)) return w.writeAll(if (f > 0) "inf" else "-inf");
    const magnitude = @abs(f);
    // Scientific notation for the very large and the very small, where decimal would run long. Both print the shortest digits that read
    // back as `f`; scientific always holds an `e`, and decimal holds a `.` exactly when `f` is not a whole number.
    if (magnitude != 0 and (magnitude < 1e-5 or magnitude >= 1e16)) return w.print("{e}", .{f});
    try w.print("{d}", .{f});
    if (f == @trunc(f)) try w.writeAll(".0");
}
