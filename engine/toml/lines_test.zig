//! lines.zig and `parseLines`: the line of every key, value and element of a parsed tree, a table a later header defines, the records a
//! tree built by hand or added to after the parse does not have, the line of an offset, and every allocation failing in turn.

const std = @import("std");
const toml = @import("toml.zig");
const t = std.testing;

/// Parses `src` with its lines; a failure fails the test.
fn parsed(arena: std.mem.Allocator, src: []const u8, lines: *toml.Lines) !*toml.Table {
    var report: toml.Report = .{};
    return toml.parseLines(arena, src, .{}, &report, lines) catch |e| {
        std.debug.print("{s} ({any}) for: {s}\n", .{ @errorName(e), report.failure, src });
        return e;
    };
}

fn expectEntry(lines: *const toml.Lines, table: *const toml.Table, key: []const u8, key_line: u32, value_line: u32) !void {
    errdefer std.debug.print("key: {s}\n", .{key});
    const i = table.index.get(key) orelse return error.NoSuchKey;
    try t.expectEqual(toml.Place{ .key = key_line, .value = value_line }, lines.entry(table, i).?);
}

fn sub(table: *const toml.Table, key: []const u8) !*toml.Table {
    return switch (table.get(key) orelse return error.NoSuchKey) {
        .table => |x| x,
        else => error.NotATable,
    };
}

fn list(table: *const toml.Table, key: []const u8) !*toml.Array {
    return switch (table.get(key) orelse return error.NoSuchKey) {
        .array => |x| x,
        else => error.NotAnArray,
    };
}

const every_shape =
    \\# a comment
    \\name = "pages"
    \\dotted.inner = 1
    \\inline = { k = 1, j = [2, 3] }
    \\list = [
    \\  "one",
    \\
    \\  "two", # a comment
    \\]
    \\text = """
    \\line
    \\"""
    \\[server]
    \\port = 8080
    \\[[page]]
    \\path = "a.md"
    \\[[page]]
    \\path = "b.md"
    \\
;

/// The lines of `every_shape`, whatever its line endings.
fn expectEveryShape(src: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var lines: toml.Lines = .{};
    const root = try parsed(arena.allocator(), src, &lines);
    try expectEntry(&lines, root, "name", 2, 2);
    try expectEntry(&lines, root, "dotted", 3, 3);
    try expectEntry(&lines, try sub(root, "dotted"), "inner", 3, 3);
    try expectEntry(&lines, root, "inline", 4, 4);
    const inline_table = try sub(root, "inline");
    try expectEntry(&lines, inline_table, "k", 4, 4);
    try expectEntry(&lines, inline_table, "j", 4, 4);
    const j = try list(inline_table, "j");
    try t.expectEqual(@as(?u32, 4), lines.element(j, 0));
    try t.expectEqual(@as(?u32, 4), lines.element(j, 1));
    // An array's elements are each at the line they start on, a comment and an empty line between them.
    try expectEntry(&lines, root, "list", 5, 5);
    const l = try list(root, "list");
    try t.expectEqual(@as(?u32, 6), lines.element(l, 0));
    try t.expectEqual(@as(?u32, 8), lines.element(l, 1));
    // A multi-line string is at the line it starts on.
    try expectEntry(&lines, root, "text", 10, 10);
    try expectEntry(&lines, root, "server", 13, 13);
    try expectEntry(&lines, try sub(root, "server"), "port", 14, 14);
    // An array of tables is at its first header, each element at its own.
    try expectEntry(&lines, root, "page", 15, 15);
    const page = try list(root, "page");
    try t.expectEqual(@as(?u32, 15), lines.element(page, 0));
    try t.expectEqual(@as(?u32, 17), lines.element(page, 1));
    try expectEntry(&lines, page.items.items[0].table, "path", 16, 16);
    try expectEntry(&lines, page.items.items[1].table, "path", 18, 18);
}

test "every key, value and element of a tree is at the line it is written on" {
    try expectEveryShape(every_shape);
}

test "a CR LF line ending counts one line, as a LF does" {
    const crlf = try std.mem.replaceOwned(u8, t.allocator, every_shape, "\n", "\r\n");
    defer t.allocator.free(crlf);
    try expectEveryShape(crlf);
}

test "a table a later header defines is at that header; one nothing defines is at its first mention" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var lines: toml.Lines = .{};
        const root = try parsed(a, "[a.b]\nx = 1\n\n[a]\ny = 2\n", &lines);
        try expectEntry(&lines, root, "a", 4, 4);
        const ta = try sub(root, "a");
        try expectEntry(&lines, ta, "b", 1, 1);
        try expectEntry(&lines, ta, "y", 5, 5);
        try expectEntry(&lines, try sub(ta, "b"), "x", 2, 2);
    }
    {
        var lines: toml.Lines = .{};
        const root = try parsed(a, "a.b.c = 1\na.d = 2\n", &lines);
        try expectEntry(&lines, root, "a", 1, 1);
        const ta = try sub(root, "a");
        try expectEntry(&lines, ta, "b", 1, 1);
        try expectEntry(&lines, ta, "d", 2, 2);
    }
    {
        var lines: toml.Lines = .{};
        const root = try parsed(a, "\n[[a.b]]\n[[a.b]]\n", &lines);
        try expectEntry(&lines, root, "a", 2, 2);
        const ta = try sub(root, "a");
        try expectEntry(&lines, ta, "b", 2, 2);
        const b = try list(ta, "b");
        try t.expectEqual(@as(?u32, 2), lines.element(b, 0));
        try t.expectEqual(@as(?u32, 3), lines.element(b, 1));
    }
}

test "a tree parse made, built by hand or added to after the parse has no record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lines: toml.Lines = .{};
    const root = try parsed(a, "x = [1]\n[t]\n", &lines);
    // A table and an array the parse did not make.
    var hand: toml.Table = .{};
    try t.expect(try hand.put(a, "k", .{ .integer = 1 }));
    try t.expectEqual(@as(?toml.Place, null), lines.entry(&hand, 0));
    var hand_array: toml.Array = .{};
    try hand_array.append(a, .{ .integer = 1 });
    try t.expectEqual(@as(?u32, null), lines.element(&hand_array, 0));
    // A key and an element added after the parse.
    try t.expect(try root.put(a, "late", .{ .integer = 2 }));
    try t.expectEqual(@as(?toml.Place, null), lines.entry(root, root.index.get("late").?));
    const x = try list(root, "x");
    try x.append(a, .{ .integer = 2 });
    try t.expectEqual(@as(?u32, 1), lines.element(x, 0));
    try t.expectEqual(@as(?u32, null), lines.element(x, 1));
    // `define` changes nothing for a table, a key or a record the parse did not make.
    lines.define(&hand, "k", 0);
    lines.define(root, "absent", 0);
    lines.define(root, "late", 0);
    try t.expectEqual(toml.Place{ .key = 1, .value = 1 }, lines.entry(root, 0).?);
    try t.expectEqual(toml.Place{ .key = 2, .value = 2 }, lines.entry(root, 1).?);
    // `parse` makes no record at all.
    var report: toml.Report = .{};
    const bare = try toml.parse(a, "x = 1\n", .{}, &report);
    const empty: toml.Lines = .{};
    try t.expectEqual(@as(?toml.Place, null), empty.entry(bare, 0));
    // A second `parseLines` starts from no record.
    const again = try parsed(a, "\ny = 1\n", &lines);
    try t.expectEqual(@as(?toml.Place, null), lines.entry(root, 0));
    try t.expectEqual(toml.Place{ .key = 2, .value = 2 }, lines.entry(again, 0).?);
}

test "the line of an offset: a line feed ends its line, and an offset past the end is on the last line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const none = try toml.Lines.index(arena.allocator(), "");
    try t.expectEqual(@as(u32, 1), none.lineOf(0));
    try t.expectEqual(@as(u32, 1), none.lineOf(9));
    const three = try toml.Lines.index(arena.allocator(), "a\nb\r\n\n");
    try t.expectEqualSlices(usize, &.{ 0, 2, 5, 6 }, three.starts);
    const want = [_]u32{ 1, 1, 2, 2, 2, 3, 4, 4 };
    for (want, 0..) |line, offset| try t.expectEqual(line, three.lineOf(offset));
    const default: toml.Lines = .{};
    try t.expectEqual(@as(u32, 1), default.lineOf(3));
}

/// Parses `src` with its lines and the `i`th allocation failing, for every `i` until the parse succeeds; answers how many failed.
fn parseFailing(src: []const u8) !usize {
    var failures: usize = 0;
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var report: toml.Report = .{};
        var lines: toml.Lines = .{};
        if (toml.parseLines(failing.allocator(), src, .{}, &report, &lines)) |_| {
            return failures;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            failures += 1;
        }
    }
}

test "a failed allocation anywhere in a parse that records lines is reported as out of memory" {
    try t.expect(try parseFailing(every_shape) > 20);
    // The first record of the root and of `a` are made by a header's path and by a new array of tables, and the elements of `a.b`
    // outgrow the first capacity of its list of lines (a cache line of them).
    try t.expect(try parseFailing("[[a.b]]\n" ** 40) > 20);
}
