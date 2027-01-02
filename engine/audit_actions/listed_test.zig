//! listed.zig: the rows of a page read and each malformed row refused by its exact words, a difference found by its field, target and
//! action whatever its texts, and the cells the report prints; each again with every allocation refused in turn (kit_test.zig's `sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const listed = @import("listed.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const page =
    \\# Differences
    \\
    \\| field | target | action | reason |
    \\|---|---|---|---|
    \\| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | the flags differ |
    \\| analysis | `root//pkg:f` | | it fails on purpose |
    \\|   kind   |  `_files`  |   |  no target of it is compatible  |
    \\
    \\Text after the table is not read | even with a bar.
    \\
;

fn readsRows(a: Allocator) !void {
    var why: []const u8 = "";
    const rows = try listed.parse(a, "p.md", page, &why);
    try t.expectEqual(@as(usize, 3), rows.len);
    try t.expectEqual(@as(usize, 5), rows[0].line);
    try t.expectEqual(.argv, rows[0].field);
    try t.expectEqualStrings("root//pkg:t", rows[0].target);
    try t.expectEqualStrings("$OUT(root//pkg:t)/t.o", rows[0].action);
    try t.expectEqualStrings("the flags differ", rows[0].reason);
    try t.expectEqualStrings("", rows[1].action);
    try t.expectEqual(.kind, rows[2].field);
    try t.expectEqualStrings("_files", rows[2].target);
    try t.expectEqualStrings("no target of it is compatible", rows[2].reason);
    try t.expectEqual(@as(?usize, 0), listed.find(rows, .{ .target = "root//pkg:t", .action = "$OUT(root//pkg:t)/t.o", .field = .argv, .buck2 = "any", .engine = "text" }));
    try t.expectEqual(@as(?usize, 1), listed.find(rows, .{ .target = "root//pkg:f", .field = .analysis, .buck2 = "", .engine = "" }));
    try t.expectEqual(@as(?usize, null), listed.find(rows, .{ .target = "root//pkg:t", .action = "$OUT(root//pkg:t)/t.o", .field = .inputs, .buck2 = "", .engine = "" }));
    try t.expectEqual(@as(?usize, null), listed.find(rows, .{ .target = "root//pkg:u", .action = "$OUT(root//pkg:t)/t.o", .field = .argv, .buck2 = "", .engine = "" }));
    try t.expectEqual(@as(?usize, null), listed.find(rows, .{ .target = "root//pkg:t", .action = "$OUT(root//pkg:t)/u.o", .field = .argv, .buck2 = "", .engine = "" }));
    try t.expectEqual(@as(usize, 0), (try listed.parse(a, "p.md", "no table\n", &why)).len);
}

test "listed: the rows of the page's table are read, and a difference is found by its field, target and action, whatever its texts" {
    try kit.sweep(readsRows);
}

fn refused(a: Allocator, row: []const u8) ![]const u8 {
    var why: []const u8 = "";
    const text = try std.mem.concat(a, u8, &.{ "|---|---|---|---|\n", row, "\n" });
    if (listed.parse(a, "p.md", text, &why)) |_| return error.TestUnexpectedResult else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return why,
    }
}

fn refusesEachMalformedRow(a: Allocator) !void {
    const cases = [_][2][]const u8{
        .{ "| argv | `t` | `a` | why", "p.md:2: a row ends with `|`" },
        .{ "|", "p.md:2: a row has 4 cells, and this one has 0" },
        .{ "| argv | `t` | why |", "p.md:2: a row has 4 cells, and this one has 3" },
        .{ "| cmd | `t` | `a` | why |", "p.md:2: `cmd` is not a field: analysis, action, category, identifier, argv, contents, inputs, outputs or kind" },
        .{ "| argv | t | `a` | why |", "p.md:2: the target is a code span, `cell//pkg:name`" },
        .{ "| argv | `` | `a` | why |", "p.md:2: the target is a code span, `cell//pkg:name`" },
        .{ "| argv | `t | `a` | why |", "p.md:2: the target is a code span, `cell//pkg:name`" },
        .{ "| argv | `t` | a | why |", "p.md:2: the action is a code span, or empty" },
        .{ "| argv | `t` | | why |", "p.md:2: a row of the field analysis or kind names no action, and a row of any other field names one" },
        .{ "| kind | `t` | `a` | why |", "p.md:2: a row of the field analysis or kind names no action, and a row of any other field names one" },
        .{ "| argv | `t` | `a` | |", "p.md:2: the row gives no reason" },
        .{ "| argv | `t` | `a` | why |\n| argv | `t` | `a` | again |", "p.md:3: the row lists what the row of line 2 lists" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try refused(a, c[0]));
    // Rows that differ in one of the three are not the same row.
    var why: []const u8 = "";
    const three = "|---|\n| argv | `t` | `a` | x |\n| argv | `t` | `b` | x |\n| argv | `u` | `a` | x |\n| inputs | `t` | `a` | x |\n";
    try t.expectEqual(@as(usize, 4), (try listed.parse(a, "p.md", three, &why)).len);
}

test "listed: each malformed row, and a row that lists what an earlier one does, is refused with its line and why" {
    try kit.sweep(refusesEachMalformedRow);
}

fn writesCells(a: Allocator) !void {
    try t.expectEqualStrings("| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` |", try listed.cells(a, .{ .target = "root//pkg:t", .action = "$OUT(root//pkg:t)/t.o", .field = .argv, .buck2 = "", .engine = "" }));
    try t.expectEqualStrings("| kind | `_files` | |", try listed.cells(a, .{ .target = "_files", .field = .kind, .buck2 = "", .engine = "" }));
}

test "listed: a difference's first three cells, as the report prints them and a row of the page begins" {
    try kit.sweep(writesCells);
}
