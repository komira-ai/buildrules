//! graph_diff_page: the page of listed differences (docs/graph-differences.md) as `graph_diff.parse` reads it, and a difference as `row` writes it.
//! The rows of the table after its `|---` line are read, each with its line, and the table ends at the first line that is not a row. A cell is out
//! of its code span, the `|` escaped; a row written by `row` reads back as the difference it was made of, for every text a node or a value can
//! be. Each refusal is named with the page and the line: no table, a row of another number of cells, a table that is not one of the three, an
//! empty node, a field the table does not have, no cause. A difference is found among the rows by each of its five parts. Every allocation,
//! refused in turn, is `OutOfMemory`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const gd = @import("graph_diff.zig");
const Bulk = @import("bulk.zig").Bulk;
const B = @import("buck2_testkit.zig");
const t = std.testing;

const sample =
    \\# Differences
    \\
    \\Some text, and a line that starts with a pipe later.
    \\
    \\| table | node | field | against | space | cause |
    \\|---|---|---|---|---|---|
    \\| targets | `r//a:b` | kind | `zig_library` | `zig_test` | a test rule |
    \\| edges | `r//a:b -> r//c:d` | row | present | absent | a dropped dependency |
    \\| files | `a/b.zig` | sha256 | `11` | `22` | another copy |
    \\| files | `x` | row | absent | present | no trailing pipe
    \\
    \\| targets | `r//not:a_row` | row | present | absent | after the table |
;

fn parseOk(a: Allocator, page: []const u8) ![]const gd.Row {
    var why: []const u8 = "";
    return gd.parse(a, "page.md", page, &why) catch |e| {
        std.debug.print("{s}\n", .{why});
        return e;
    };
}

test "graph_diff_page: the rows of the table are read with their lines, and the table ends at the first line that is not a row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = try parseOk(arena.allocator(), sample);
    try t.expectEqual(@as(usize, 4), rows.len);
    try t.expectEqual(@as(usize, 7), rows[0].line);
    try t.expect(rows[0].difference.eql(.{ .table = .targets, .node = "r//a:b", .field = "kind", .against = "zig_library", .space = "zig_test" }));
    try t.expectEqualStrings("a test rule", rows[0].cause);
    try t.expect(rows[1].difference.eql(.{ .table = .edges, .node = "r//a:b -> r//c:d", .field = "row", .against = "present", .space = "absent" }));
    try t.expectEqualStrings("a dropped dependency", rows[1].cause);
    try t.expectEqual(@as(usize, 10), rows[3].line);
    try t.expectEqualStrings("no trailing pipe", rows[3].cause);
    try t.expectEqual(@as(?usize, 2), gd.find(rows, rows[2].difference));
}

test "graph_diff_page: a page whose table has no rows has none, and a row ends at a carriage return" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(usize, 0), (try parseOk(a, "| table | node | field | against | space | cause |\n|---|---|---|---|---|---|\n")).len);
    const crlf = try parseOk(a, "|---|\r\n| edges | `x -> y` | row | absent | present | why |\r\n");
    try t.expectEqual(@as(usize, 1), crlf.len);
    try t.expectEqualStrings("why", crlf[0].cause);
}

/// The texts a node or a value can be: plain, with a space, with a backquote at either end or inside, with a pipe, with runs of backquotes.
const texts = [_][]const u8{ "plain", "two words", "`lead", "trail`", "in`side", "a | b", "``double``", "` both `", "x\\|y" };

test "graph_diff_page: a row written by `row` reads back as the difference it was made of, whatever the text of its node and values" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (texts) |text| {
        const d = gd.Difference{ .table = .files, .node = text, .field = "language", .against = text, .space = "(none)" };
        const page = try std.mem.concat(a, u8, &.{ "|---|\n", try gd.row(a, d), " why |\n" });
        const rows = try parseOk(a, page);
        try t.expectEqual(@as(usize, 1), rows.len);
        t.expect(rows[0].difference.eql(d)) catch |e| {
            std.debug.print("text {s}: page {s}\n", .{ text, page });
            return e;
        };
    }
}

test "graph_diff_page: a row is the difference with its values as code spans, or the bare words of a row only one space holds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("| targets | `r//a:b` | kind | `x` | `y` |", try gd.row(a, .{ .table = .targets, .node = "r//a:b", .field = "kind", .against = "x", .space = "y" }));
    try t.expectEqualStrings("| edges | `a -> b` | row | present | absent |", try gd.row(a, .{ .table = .edges, .node = "a -> b", .field = "row", .against = "present", .space = "absent" }));
    try t.expectEqualStrings("| files | `` `p `` | state | `file` | `absent` |", try gd.row(a, .{ .table = .files, .node = "`p", .field = "state", .against = "file", .space = "absent" }));
    try t.expectEqualStrings("| files | `a \\| b` | owners | `(none)` | `x` |", try gd.row(a, .{ .table = .files, .node = "a | b", .field = "owners", .against = "(none)", .space = "x" }));
}

fn expectRefused(page: []const u8, says: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var why: []const u8 = "";
    try t.expectError(error.Refused, gd.parse(arena.allocator(), "page.md", page, &why));
    try t.expectEqualStrings(says, why);
}

test "graph_diff_page: each refusal names the page and the line" {
    try expectRefused("no table here\n", "page.md: the page has no table: no line starts with `|---`");
    try expectRefused("", "page.md: the page has no table: no line starts with `|---`");
    try expectRefused("|---|\n|\n", "page.md:2: a row has 6 cells, and this one has 1");
    try expectRefused("|---|\n| targets | `a` | row | absent | present |\n", "page.md:2: a row has 6 cells, and this one has 5");
    try expectRefused("|---|\n| targets | `a` | row | absent | present | why | more |\n", "page.md:2: a row has 6 cells, and this one has 7");
    try expectRefused("|---|\n| graph | `a` | row | absent | present | why |\n", "page.md:2: `graph` is not a table: targets, edges or files");
    try expectRefused("|---|\n| targets |  | row | absent | present | why |\n", "page.md:2: the node is empty");
    try expectRefused("|---|\n| edges | `a -> b` | kind | absent | present | why |\n", "page.md:2: `kind` is not a field of table edges: row");
    try expectRefused("|---|\n| files | `p` | deps | absent | present | why |\n", "page.md:2: `deps` is not a field of table files: row, owners, language, state, sha256");
    try expectRefused("|---|\n| targets | `p` |  | absent | present | why |\n", "page.md:2: `` is not a field of table targets: row, kind, deps, srcs");
    try expectRefused("|---|\n| targets | `a` | row | absent | present |  |\n", "page.md:2: the row gives no cause");
    // The line number is the page's, past the rows that read.
    try expectRefused("x\n|---|\n| targets | `a` | row | absent | present | why |\n| edges | `a` | row | absent | present |\n", "page.md:4: a row has 6 cells, and this one has 5");
}

test "graph_diff_page: a difference is found by its table, node, field and both values, and by nothing less" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = try parseOk(arena.allocator(), "|---|\n| targets | `n` | kind | `x` | `y` | why |\n");
    const d = gd.Difference{ .table = .targets, .node = "n", .field = "kind", .against = "x", .space = "y" };
    try t.expectEqual(@as(?usize, 0), gd.find(rows, d));
    var other = d;
    other.table = .files;
    try t.expectEqual(@as(?usize, null), gd.find(rows, other));
    other = d;
    other.node = "m";
    try t.expectEqual(@as(?usize, null), gd.find(rows, other));
    other = d;
    other.field = "deps";
    try t.expectEqual(@as(?usize, null), gd.find(rows, other));
    other = d;
    other.against = "z";
    try t.expectEqual(@as(?usize, null), gd.find(rows, other));
    other = d;
    other.space = "z";
    try t.expectEqual(@as(?usize, null), gd.find(rows, other));
}

test "graph_diff_page: the fields of each table" {
    try t.expectEqual(@as(usize, 4), gd.fields(.targets).len);
    try t.expectEqual(@as(usize, 1), gd.fields(.edges).len);
    try t.expectEqual(@as(usize, 5), gd.fields(.files).len);
}

/// Pages that are each refused, for a different reason (the last is a row of nine cells, which grows the list of cells twice).
const refused_pages = [_][]const u8{
    "no table\n",
    "|---|\n| targets | `a` | row | absent |\n",
    "|---|\n| targets | `a` | row | absent | present | why | 7 | 8 | 9 |\n",
    "|---|\n| graph | `a` | row | absent | present | why |\n",
    "|---|\n| targets |  | row | absent | present | why |\n",
    "|---|\n| targets | `a` | kind2 | absent | present | why |\n",
    "|---|\n| targets | `a` | row | absent | present |  |\n",
};

fn sweepParse(gpa: Allocator, _: void) anyerror!void {
    var bulk = Bulk.init(gpa);
    defer bulk.deinit();
    const a = bulk.allocator();
    var why: []const u8 = "";
    const rows = try gd.parse(a, "page.md", sample, &why);
    for (rows) |r| _ = try gd.row(a, r.difference);
    // A refusal is made of an allocation too.
    for (refused_pages) |page| {
        if (gd.parse(a, "page.md", page, &why)) |_| return error.ExpectedRefusal else |e| if (e != error.Refused) return e;
    }
}

test "graph_diff_page: every allocation of reading a page and writing a row, refused in turn, is OutOfMemory" {
    try B.sweepOom({}, sweepParse);
}

test "graph_diff_page: a value that is empty is a code span of no text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("| files | `x` | language | `` | `y` |", try gd.row(arena.allocator(), .{ .table = .files, .node = "x", .field = "language", .against = "", .space = "y" }));
}
