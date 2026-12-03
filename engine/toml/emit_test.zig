//! The canonical text `emit` writes for each shape of tree, that the text parses back to an equal tree, that a failed write or allocation is
//! reported, and the equality of trees it is checked by.

const std = @import("std");
const toml = @import("toml.zig");
const t = std.testing;

fn parseOk(arena: std.mem.Allocator, src: []const u8) !*toml.Table {
    var report: toml.Report = .{};
    return toml.parse(arena, src, .{}, &report) catch |e| {
        std.debug.print("{s} ({any}) for: {s}\n", .{ @errorName(e), report.failure, src });
        return e;
    };
}

/// `src` parses, emits as `want`, and `want` parses back to a tree equal to the first and emits as itself.
fn expectCanonical(src: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parseOk(a, src);
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try toml.emit(&out.writer, t.allocator, root);
    try t.expectEqualStrings(want, out.written());
    const again = try parseOk(a, out.written());
    try t.expect(toml.Value.eql(.{ .table = root }, .{ .table = again }));
    var twice: std.Io.Writer.Allocating = .init(t.allocator);
    defer twice.deinit();
    try toml.emit(&twice.writer, t.allocator, again);
    try t.expectEqualStrings(want, twice.written());
}

test "keys are sorted, key/value pairs come before tables, and each table and array of tables gets its headers" {
    try expectCanonical(
        \\b = 1
        \\a = "s"
        \\[t]
        \\z = true
        \\[t.u]
        \\[[arr]]
        \\x = 1
        \\[[arr]]
        \\
    ,
        \\a = "s"
        \\b = 1
        \\
        \\[[arr]]
        \\x = 1
        \\
        \\[[arr]]
        \\
        \\[t]
        \\z = true
        \\
        \\[t.u]
        \\
    );
    try expectCanonical("a.b.c = 1\n", "[a]\n\n[a.b]\nc = 1\n");
    try expectCanonical("", "");
    try expectCanonical("[e]\n", "[e]\n");
}

test "an array of tables nested under an array of tables keeps its elements in order" {
    try expectCanonical(
        \\[[a]]
        \\n = 1
        \\[[a.b]]
        \\m = 1
        \\[[a.b]]
        \\m = 2
        \\[a.c]
        \\[[a]]
        \\n = 2
        \\
    ,
        \\[[a]]
        \\n = 1
        \\
        \\[[a.b]]
        \\m = 1
        \\
        \\[[a.b]]
        \\m = 2
        \\
        \\[a.c]
        \\
        \\[[a]]
        \\n = 2
        \\
    );
}

test "inline values: arrays inline with their tables as inline tables, an array of only tables as an array of tables" {
    try expectCanonical(
        \\a = { y = 1, x = [1, { b = 2, a = 1 }], e = {} }
        \\m = [[1, 2], [], "s", [{}]]
        \\p = [{ a = 1 }, { b = 2 }]
        \\
    ,
        \\m = [[1, 2], [], "s", [{}]]
        \\
        \\[a]
        \\x = [1, { a = 1, b = 2 }]
        \\y = 1
        \\
        \\[a.e]
        \\
        \\[[p]]
        \\a = 1
        \\
        \\[[p]]
        \\b = 2
        \\
    );
}

test "strings are basic strings with every control character escaped, keys bare when they can be" {
    try expectCanonical(
        "s = \"a\\\"b\\\\c\\b\\t\\n\\f\\r\\u0001\\u000b\\u001F\\u007f \u{e9}\"\n\"\" = 1\n\"a b\" = 2\na-b_C9 = 3\n\"a.b\" = 4\n",
        "\"\" = 1\n\"a b\" = 2\na-b_C9 = 3\n\"a.b\" = 4\ns = \"a\\\"b\\\\c\\b\\t\\n\\f\\r\\u0001\\u000B\\u001F\\u007F \u{e9}\"\n",
    );
    try expectCanonical("[\"x y\".z]\n", "[\"x y\"]\n\n[\"x y\".z]\n");
}

test "floats are the shortest text that reads back, integers and booleans and date-times as they are" {
    try expectCanonical(
        \\a = 1.0
        \\b = -0.0
        \\c = 1e300
        \\d = 1.5e-7
        \\e = inf
        \\f = -inf
        \\g = nan
        \\h = 0.1
        \\i = 1e16
        \\j = 123.456
        \\k = 1e15
        \\l = -2.5
        \\m = 0x10
        \\n = false
        \\o = 2026-12-01 07:32:00z
        \\p = 07:32:00
        \\
    ,
        \\a = 1.0
        \\b = -0.0
        \\c = 1e300
        \\d = 1.5e-7
        \\e = inf
        \\f = -inf
        \\g = nan
        \\h = 0.1
        \\i = 1e16
        \\j = 123.456
        \\k = 1000000000000000.0
        \\l = -2.5
        \\m = 16
        \\n = false
        \\o = 2026-12-01T07:32:00Z
        \\p = 07:32:00
        \\
    );
}

const every_shape =
    \\s = "a\"\\\b\t\n\f\r\u0001"
    \\w = 2.0
    \\i = 1
    \\f = 1.5
    \\g = 1e300
    \\h = nan
    \\j = inf
    \\b = true
    \\d = 2026-12-01
    \\"k y" = [1, [2], { a = 1, b = 2 }, {}]
    \\[t]
    \\[t.u]
    \\v = 1
    \\[[a]]
    \\[[a]]
    \\x = 1
    \\
;

test "a failed write anywhere in the text is reported, and nothing past it is written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = try parseOk(arena.allocator(), every_shape);
    var full: std.Io.Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    try toml.emit(&full.writer, t.allocator, root);
    const len = full.written().len;
    const buf = try t.allocator.alloc(u8, len);
    defer t.allocator.free(buf);
    for (0..len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, toml.emit(&w, t.allocator, root));
    }
    var w: std.Io.Writer = .fixed(buf);
    try toml.emit(&w, t.allocator, root);
    try t.expectEqualStrings(full.written(), w.buffered());
}

fn emitDiscarding(gpa: std.mem.Allocator, root: *const toml.Table) !void {
    var buf: [64]u8 = undefined;
    var d: std.Io.Writer.Discarding = .init(&buf);
    try toml.emit(&d.writer, gpa, root);
}

test "a failed allocation anywhere in an emit is reported as out of memory and leaks nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = try parseOk(arena.allocator(), every_shape);
    try t.checkAllAllocationFailures(t.allocator, emitDiscarding, .{root});
    // A table as the first thing that grows the path of headers, before any array of tables does.
    const tables_only = try parseOk(arena.allocator(), "[t.u]\n");
    try t.checkAllAllocationFailures(t.allocator, emitDiscarding, .{tables_only});
}

test "trees are equal by type and value, whatever order their keys were defined in" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = try parseOk(a, "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n");
    const same = try parseOk(a, "t = { k = 1 }\nl = [1, 2]\nd = 2026-12-01\nb = true\nn = -nan\nf = 1.5\ni = 1\ns = 'x'\n");
    try t.expect(toml.Value.eql(.{ .table = base }, .{ .table = same }));
    const differ = [_][]const u8{
        "s = 'y'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 2\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 2.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = 1.0\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = false\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-02\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01T00:00:00\nl = [1, 2]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 3]\nt = { k = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 2 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { j = 1 }\n",
        "s = 'x'\ni = 1\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1, j = 1 }\n",
        "s = 'x'\ni = 1.0\nf = 1.5\nn = nan\nb = true\nd = 2026-12-01\nl = [1, 2]\nt = { k = 1 }\n",
    };
    for (differ) |src| {
        errdefer std.debug.print("source: {s}\n", .{src});
        const other = try parseOk(a, src);
        try t.expect(!toml.Value.eql(.{ .table = base }, .{ .table = other }));
        try t.expect(!toml.Value.eql(.{ .table = other }, .{ .table = base }));
    }
    // Zero and negative zero are different floats.
    try t.expect(!toml.Value.eql(.{ .float = 0.0 }, .{ .float = -0.0 }));
}

test "a key put twice keeps its first value, and a tree built by hand emits like a parsed one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root: toml.Table = .{};
    try t.expect(try root.put(a, "k", .{ .integer = 1 }));
    try t.expect(!try root.put(a, "k", .{ .integer = 2 }));
    try t.expectEqual(@as(i64, 1), root.get("k").?.integer);
    try t.expectEqual(@as(usize, 1), root.count());
    var arr: toml.Array = .{};
    try arr.append(a, .{ .string = "x" });
    try t.expect(try root.put(a, "l", .{ .array = &arr }));
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try toml.emit(&out.writer, t.allocator, &root);
    try t.expectEqualStrings("k = 1\nl = [\"x\"]\n", out.written());
}

test "a failed allocation in put leaves the table as it was" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var table: toml.Table = .{};
        if (table.put(failing.allocator(), "k", .{ .boolean = true })) |added| {
            try t.expect(added);
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expectEqual(@as(usize, 0), table.count());
            try t.expectEqual(@as(usize, 0), table.lines.items.len);
            try t.expect(table.get("k") == null);
        }
    }
    // Four allocations, each failed in turn: the index, the keys, the values and the lines.
    try t.expect(i == 4);
}
