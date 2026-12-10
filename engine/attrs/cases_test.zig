//! Buck2's attribute cases (cases.tsv), each row run as a program in a session of the interpreter with the kit (kit_test.zig): a `repr`
//! row asserts the `repr` of its attribute, a `made` row the error of making it, an `ok`, `canonical` or `target` row the text of its value
//! coerced, an `error` or `refused` row the error of coercing it.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

const table = @embedFile("cases.tsv");

const Row = struct { case: []const u8, kind: []const u8, attr: []const u8, value: []const u8, expect: []const u8 };

/// The rows of the table: its lines that are not comments, the header left out.
fn rows(a: Allocator) ![]const Row {
    var out: std.ArrayList(Row) = .empty;
    var lines = std.mem.splitScalar(u8, table, '\n');
    var header = true;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        if (header) {
            header = false;
            continue;
        }
        var cols = std.mem.splitScalar(u8, line, '\t');
        var row: Row = undefined;
        inline for (.{ "case", "kind", "attr", "value", "expect" }) |field| @field(row, field) = cols.next() orelse return error.ShortRow;
        if (cols.next() != null) return error.LongRow;
        row.expect = try unescape(a, row.expect);
        try out.append(a, row);
    }
    return out.items;
}

/// The expectation column: `\n` a newline, `\\` a backslash, every other character itself.
fn unescape(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 1 < s.len and (s[i + 1] == 'n' or s[i + 1] == '\\')) {
            i += 1;
            try out.append(a, if (s[i] == 'n') '\n' else '\\');
        } else try out.append(a, s[i]);
    }
    return out.items;
}

/// `s` as a Starlark string literal.
fn literal(a: Allocator, s: []const u8) ![]const u8 {
    var out: Writer.Allocating = .init(a);
    try out.writer.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try out.writer.writeAll("\\\""),
        '\\' => try out.writer.writeAll("\\\\"),
        '\n' => try out.writer.writeAll("\\n"),
        '\r' => try out.writer.writeAll("\\r"),
        '\t' => try out.writer.writeAll("\\t"),
        else => try out.writer.writeByte(c),
    };
    try out.writer.writeByte('"');
    return out.written();
}

fn runRow(a: Allocator, row: Row) !void {
    const is = struct {
        fn f(kind: []const u8, name: []const u8) bool {
            return std.mem.eql(u8, kind, name);
        }
    }.f;
    if (is(row.kind, "repr")) {
        return kit.expectRuns(try std.fmt.allocPrint(a, "assert_eq(repr({s}), {s})", .{ row.attr, try literal(a, row.expect) }));
    }
    if (is(row.kind, "made")) return kit.expectError(try std.fmt.allocPrint(a, "{s}", .{row.attr}), row.expect);
    const call: []const u8 = if (is(row.kind, "ok") or is(row.kind, "error"))
        "coerced"
    else if (is(row.kind, "canonical"))
        "canonical"
    else if (is(row.kind, "target") or is(row.kind, "refused"))
        "target"
    else
        return error.UnknownKind;
    const expr = try std.fmt.allocPrint(a, "{s}({s}, {s})", .{ call, row.attr, row.value });
    if (is(row.kind, "error") or is(row.kind, "refused")) return kit.expectError(expr, row.expect);
    return kit.expectRuns(try std.fmt.allocPrint(a, "assert_eq({s}, {s})", .{ expr, try literal(a, row.expect) }));
}

test "every row of cases.tsv: the attribute's repr, the error of making it, its value coerced, or the error of coercing it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = try rows(a);
    try t.expect(all.len != 0);
    var failed: usize = 0;
    for (all) |row| {
        runRow(a, row) catch |e| {
            std.debug.print("case {s} ({s}) failed: {}\n", .{ row.case, row.kind, e });
            failed += 1;
        };
    }
    try t.expectEqual(@as(usize, 0), failed);
}

test "the table's cases are named once each" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const all = try rows(arena.allocator());
    for (all, 0..) |p, i| for (all[i + 1 ..]) |q| try t.expect(!std.mem.eql(u8, p.case, q.case));
}
