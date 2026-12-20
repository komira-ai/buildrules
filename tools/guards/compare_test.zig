//! compare.zig: the exclusions file read and refused, the lines of a script's output, and the differences of two sets of lines with and
//! without accepted differences.

const std = @import("std");
const compare = @import("compare.zig");
const t = std.testing;

test "an exclusions file: comments and blank lines skipped, each row a script, a line and a reason" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var bad: compare.BadRow = .{};
    const rows = try compare.parseExclusions(arena.allocator(), "# script\tline\treason\n\ncompleteness\tx is uncovered\tBuck2 lists it, the engine does not\n", &bad);
    try t.expectEqual(1, rows.len);
    try t.expectEqualStrings("completeness", rows[0].script);
    try t.expectEqualStrings("x is uncovered", rows[0].line);
    try t.expectEqualStrings("Buck2 lists it, the engine does not", rows[0].reason);
}

test "an exclusions row that is not three fields with none empty is refused with its row" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, usize, []const u8 }{
        .{ "# c\ns\tl\tr\tmore\n", 2, "more than three fields" },
        .{ "s\tl\n", 1, "not a script, a line and a reason separated by tabs" },
        .{ "s\n", 1, "not a script, a line and a reason separated by tabs" },
        .{ "\tl\tr\n", 1, "not a script, a line and a reason separated by tabs" },
        .{ "s\t\tr\n", 1, "not a script, a line and a reason separated by tabs" },
    };
    for (cases) |c| {
        var bad: compare.BadRow = .{};
        try t.expectError(error.BadExclusions, compare.parseExclusions(arena.allocator(), c[0], &bad));
        try t.expectEqual(c[1], bad.row);
        try t.expectEqualStrings(c[2], bad.what);
    }
}

test "the lines of a script's output leave out blank lines" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const lines = try compare.linesOf(arena.allocator(), "a\n\nb\n");
    try t.expectEqual(2, lines.len);
    try t.expectEqualStrings("a", lines[0]);
    try t.expectEqualStrings("b", lines[1]);
}

fn expectDifferences(old: []const []const u8, new: []const []const u8, exclusions: []const compare.Exclusion, want: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const got = try compare.differences(arena.allocator(), "completeness", old, new, exclusions);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the same lines in another order and with a line given twice are no difference" {
    try expectDifferences(&.{ "b", "a", "a" }, &.{ "a", "b" }, &.{}, &.{});
    try expectDifferences(&.{}, &.{}, &.{}, &.{});
}

test "a line only one side gives is a difference, named for its side, each once and sorted" {
    try expectDifferences(&.{ "z", "x", "x", "common" }, &.{ "common", "y" }, &.{}, &.{
        "only the BXL script gives: x",
        "only the BXL script gives: z",
        "only the query gives: y",
    });
}

test "an accepted difference is no difference, a row of another script is not read, and a row that accepts nothing is named" {
    const rows = [_]compare.Exclusion{
        .{ .script = "completeness", .line = "x", .reason = "r" },
        .{ .script = "completeness", .line = "y", .reason = "r" },
        .{ .script = "other", .line = "z", .reason = "r" },
        .{ .script = "completeness", .line = "stale", .reason = "r" },
    };
    try expectDifferences(&.{ "x", "z" }, &.{"y"}, &rows, &.{
        "only the BXL script gives: z",
        "the exclusion of completeness `stale` accepts no difference (remove it)",
    });
}

test "a file's lines against the query's: each line one side lacks, sorted and once, the file's first" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const got = try compare.against(arena.allocator(), "f.txt", &.{ "b", "a", "a", "same" }, &.{ "same", "c" });
    try t.expectEqual(3, got.len);
    try t.expectEqualStrings("f.txt: the query does not give: a", got[0]);
    try t.expectEqualStrings("f.txt: the query does not give: b", got[1]);
    try t.expectEqualStrings("f.txt: the query gives, and the file does not list: c", got[2]);
    try t.expectEqual(0, (try compare.against(arena.allocator(), "f.txt", &.{"x"}, &.{"x"})).len);
}

test "each allocation failing in turn is OutOfMemory, on every line each step adds" {
    const rows = [_]compare.Exclusion{
        .{ .script = "completeness", .line = "stale", .reason = "r" },
        .{ .script = "completeness", .line = "b", .reason = "r" },
    };
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const a = failing.allocator();
        const got = steps(a, &rows) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            continue;
        };
        try t.expectEqual(5, got);
        break;
    }
}

/// Every step on inputs that make each add lines: the number of lines `differences` and `against` give.
fn steps(a: std.mem.Allocator, rows: []const compare.Exclusion) !usize {
    var bad: compare.BadRow = .{};
    _ = try compare.parseExclusions(a, "s\tl\tr\ns\tm\tr\n", &bad);
    _ = try compare.linesOf(a, "a\nb\nc\n");
    const d = try compare.differences(a, "completeness", &.{ "a", "b" }, &.{"c"}, rows);
    const w = try compare.against(a, "f", &.{"a"}, &.{"c"});
    return d.len + w.len;
}
