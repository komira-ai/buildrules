//! The page of listed differences (listed.zig): its rows read from pages written here, a difference written as a row and read back, a
//! row found, and each malformed row refused with its line.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compare = @import("compare.zig");
const listed = @import("listed.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const page =
    \\# Differences
    \\
    \\Some text with a | bar.
    \\
    \\| kind | node | attribute | Buck2 | engine | question |
    \\|---|---|---|---|---|---|
    \\| attribute | `r//:a` | `srcs` | `["x","y"]` | `["y","x"]` | Is the order kept? |
    \\| missing node | `r//:b` |  | `present` | `absent` | Why\? |
    \\| package | `r//c` | | `` 0 `targets` `` | `a\|b` | Which? |
    \\
    \\| not | a | row | of | the | table |
    \\
;

test "check_corpus listed: the rows of the page's table, their cells out of their code spans, and nothing after the table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try listed.parse(a, "p.md", page, &why);
    try t.expectEqual(@as(usize, 3), rows.len);
    try t.expectEqual(@as(usize, 7), rows[0].line);
    try t.expect(rows[0].difference.eql(.{ .kind = .attribute, .node = "r//:a", .attribute = "srcs", .buck2 = "[\"x\",\"y\"]", .engine = "[\"y\",\"x\"]" }));
    try t.expectEqualStrings("Is the order kept?", rows[0].question);
    try t.expect(rows[1].difference.eql(.{ .kind = .missing_node, .node = "r//:b", .buck2 = "present", .engine = "absent" }));
    try t.expectEqualStrings("Why\\?", rows[1].question);
    try t.expect(rows[2].difference.eql(.{ .kind = .package, .node = "r//c", .buck2 = "0 `targets`", .engine = "a|b" }));
    try t.expectEqual(@as(?usize, 2), listed.find(rows, rows[2].difference));
    try t.expectEqual(@as(?usize, null), listed.find(rows, .{ .kind = .extra_node, .node = "r//:b", .buck2 = "absent", .engine = "present" }));
}

test "check_corpus listed: a page with no table, or a table of no rows, lists nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    try t.expectEqual(@as(usize, 0), (try listed.parse(a, "p.md", "# Differences\n\nNone.\n", &why)).len);
    try t.expectEqual(@as(usize, 0), (try listed.parse(a, "p.md", "| a |\n|---|\n", &why)).len);
}

test "check_corpus listed: a difference written as a row reads back as itself, a backquote or a bar in it escaped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ds = [_]compare.Difference{
        .{ .kind = .attribute, .node = "r//:a", .attribute = "srcs", .buck2 = "[\"a|b\"]", .engine = "absent" },
        .{ .kind = .package, .node = "r//p", .buck2 = "2 targets", .engine = "Error: `x` and ``y``" },
        .{ .kind = .extra_node, .node = "r//:e", .buck2 = "`", .engine = "a`" },
    };
    try t.expectEqualStrings("| attribute | `r//:a` | `srcs` | `[\"a\\|b\"]` | `absent` |", try listed.row(a, ds[0]));
    try t.expectEqualStrings("| package | `r//p` |  | `2 targets` | ``` Error: `x` and ``y`` ``` |", try listed.row(a, ds[1]));
    try t.expectEqualStrings("| extra node | `r//:e` |  | `` ` `` | `` a` `` |", try listed.row(a, ds[2]));
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "| kind | node | attribute | Buck2 | engine | question |\n|---|---|---|---|---|---|\n");
    for (ds) |d| try text.appendSlice(a, try std.mem.concat(a, u8, &.{ try listed.row(a, d), " Why? |\n" }));
    var why: []const u8 = "";
    const rows = try listed.parse(a, "p.md", text.items, &why);
    try t.expectEqual(ds.len, rows.len);
    for (ds, rows) |d, r| try t.expect(d.eql(r.difference));
    // An empty text, which no difference has, is the two backquotes of an empty span.
    try t.expectEqualStrings("| missing node | `r//:m` |  | `` | `absent` |", try listed.row(a, .{ .kind = .missing_node, .node = "r//:m", .buck2 = "", .engine = "absent" }));
}

test "check_corpus listed: a cell of backquotes alone, or a code span not closed, is its text as written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try listed.parse(a, "p.md", "|---|\n| attribute | `r//:a | ` | `` | `x` | q |\n", &why);
    try t.expect(rows[0].difference.eql(.{ .kind = .attribute, .node = "`r//:a", .attribute = "`", .buck2 = "``", .engine = "x" }));
    // A space on one side only is the span's text: only a space on both sides is dropped.
    const one_side = try listed.parse(a, "p.md", "|---|\n| attribute | `r//:a` | ` a` | `x ` | ` y ` | q |\n", &why);
    try t.expect(one_side[0].difference.eql(.{ .kind = .attribute, .node = "r//:a", .attribute = " a", .buck2 = "x ", .engine = "y" }));
}

/// What `parse` refuses `text` with.
fn refusal(a: Allocator, text: []const u8) ![]const u8 {
    var why: []const u8 = "";
    try t.expectError(error.Refused, listed.parse(a, "p.md", text, &why));
    return why;
}

test "check_corpus listed: a row of another number of cells, of no kind, of no target, with an attribute out of place, or asking nothing is refused with its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const head = "| h |\n|---|\n";
    try t.expectEqualStrings("p.md:3: a row has 6 cells, and this one has 2", try refusal(a, head ++ "| a | b |\n"));
    try t.expectEqualStrings("p.md:3: a row has 6 cells, and this one has 1", try refusal(a, head ++ "|\n"));
    try t.expectEqualStrings("p.md:3: a row has 6 cells, and this one has 7", try refusal(a, head ++ "| a | b | c | d | e | f | g\\\n"));
    try t.expectEqualStrings("p.md:3: `node` is not a kind: package, missing node, extra node or attribute", try refusal(a, head ++ "| node | `r//:a` | | `x` | `y` | q |\n"));
    try t.expectEqualStrings("p.md:3: the target is empty", try refusal(a, head ++ "| extra node | | | `x` | `y` | q |\n"));
    try t.expectEqualStrings("p.md:3: an attribute is named in a row of the kind attribute, and in no other", try refusal(a, head ++ "| extra node | `r//:a` | `x` | `x` | `y` | q |\n"));
    try t.expectEqualStrings("p.md:3: an attribute is named in a row of the kind attribute, and in no other", try refusal(a, head ++ "| attribute | `r//:a` | | `x` | `y` | q |\n"));
    try t.expectEqualStrings("p.md:3: the row asks no question", try refusal(a, head ++ "| extra node | `r//:a` | | `x` | `y` | |\n"));
}

const Swept = struct {
    fn run(_: void, a: Allocator, _: bool) !void {
        var why: []const u8 = "";
        const rows = try listed.parse(a, "p.md", page, &why);
        try t.expectEqual(@as(usize, 3), rows.len);
        try t.expectEqualStrings("| package | `r//c` |  | `` 0 `targets` `` | `a\\|b` |", try listed.row(a, rows[2].difference));
        try t.expectEqualStrings("| attribute | `r//:a` | `srcs` | `[\"x\",\"y\"]` | `[\"y\",\"x\"]` |", try listed.row(a, rows[0].difference));
        // Out of memory passes through; with memory, the row is refused.
        if (listed.parse(a, "p.md", "|---|\n| x |\n", &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
        if (listed.parse(a, "p.md", "|---|\n| node | `r//:a` | | `x` | `y` | q |\n", &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
        try t.expectEqualStrings("p.md:2: `node` is not a kind: package, missing node, extra node or attribute", why);
    }
};

test "check_corpus listed: with each allocation refused in turn, reading and writing rows runs out of memory or gives the rows" {
    try kit.sweep({}, Swept.run);
}
