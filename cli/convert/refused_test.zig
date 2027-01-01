//! The refused constructs: the table (read_differently and the engine's stubs), the README's copy of it, and the scan that finds each
//! use with its line, through the engine's lexer.
const std = @import("std");
const refused = @import("refused.zig");
const stubs = @import("rule").stubs;
const t = std.testing;

test "refused: the README's table lists each name of read_differently, with its reason, and no other (defect: a refused name the docs do not list)" {
    const readme = @embedFile("README.md");
    const head = "| name | why |\n|---|---|\n";
    const start = (std.mem.indexOf(u8, readme, head) orelse return error.TestUnexpectedResult) + head.len;
    var rows = std.mem.splitScalar(u8, readme[start..], '\n');
    var n: usize = 0;
    while (rows.next()) |row| {
        if (!std.mem.startsWith(u8, row, "|")) break;
        try t.expect(n < refused.read_differently.len);
        const c = refused.read_differently[n];
        var buf: [512]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&buf, "| `{s}` | {s} |", .{ c.name, c.why }), row);
        n += 1;
    }
    try t.expectEqual(refused.read_differently.len, n);
}

test "refused: read_differently is sorted by name, and names no stub of the engine" {
    for (refused.read_differently[1..], 0..) |c, i| try t.expect(std.mem.lessThan(u8, refused.read_differently[i].name, c.name));
    for (refused.read_differently) |c| for (stubs.all) |s| try t.expect(!std.mem.eql(u8, c.name, s));
}

test "refused: why is the reason for each name of the table and each stub of the engine, and null for any other name (defect: a stub of the engine copied into RULES)" {
    for (refused.read_differently) |c| try t.expectEqualStrings(c.why, refused.why(c.name).?);
    for (stubs.all) |s| try t.expectEqualStrings(refused.stub_why, refused.why(s).?);
    try t.expectEqual(@as(?[]const u8, null), refused.why("cxx_library"));
    try t.expectEqual(@as(?[]const u8, null), refused.why("enforce_visibility_intersection_x"));
    // A native the engine implements is read as Buck2 reads it, so a file that uses it is copied.
    try t.expectEqual(@as(?[]const u8, null), refused.why("call_stack"));
    try t.expectEqual(@as(?[]const u8, null), refused.why("TransitionInfo"));
    try t.expectEqual(@as(?[]const u8, null), refused.why(""));
}

fn usesOf(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    switch (try refused.scan(a, src)) {
        .uses => |uses| for (uses) |u| try lines.append(a, try std.fmt.allocPrint(a, "{d} {s}", .{ u.line, u.name })),
        .not_starlark => |n| try lines.append(a, try std.fmt.allocPrint(a, "not starlark {d}: {s}", .{ n.line, n.message })),
    }
    return std.mem.join(a, "\n", lines.items);
}

test "refused: scan finds each use of a refused name with its line, as a call, a value, a field and in an f-string's expression; not in a string or a comment (defect: a use in a comment refuses a file Buck2 and the engine read alike)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const src =
        \\load("//:defs.bzl", "enforce_visibility_intersection")
        \\# enforce_visibility_intersection() in a comment
        \\cxx_library(name = "enforce_visibility_intersection")
        \\x = enforce_visibility_intersection()
        \\y = native.enforce_visibility_intersection
        \\z = f"{enforce_visibility_intersection}"
        \\w = """
        \\enforce_visibility_intersection
        \\"""
        \\enforce_visibility_intersection(); enforce_visibility_intersection()
        \\
    ;
    try t.expectEqualStrings(
        \\4 enforce_visibility_intersection
        \\5 enforce_visibility_intersection
        \\6 enforce_visibility_intersection
        \\10 enforce_visibility_intersection
        \\10 enforce_visibility_intersection
    , try usesOf(ar.allocator(), src));
}

test "refused: a file with no refused name has no use, an empty file included" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    try t.expectEqualStrings("", try usesOf(ar.allocator(), "cxx_library(name = \"a\", srcs = glob([\"*.c\"]))\n"));
    try t.expectEqualStrings("", try usesOf(ar.allocator(), ""));
}

test "refused: a file that is not Starlark is the lexer's error with its line (defect: a file the scan cannot read copied unchecked)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    try t.expectEqualStrings("not starlark 3: Parse error: unfinished string literal", try usesOf(ar.allocator(), "a = 1\nenforce_visibility_intersection()\nb = \"open\n"));
    try t.expectEqualStrings("not starlark 2: Parse error: invalid input `$`", try usesOf(ar.allocator(), "a = 1\nunknown $ operator\n"));
}

test "refused: lineAt counts the lines before an offset, from 1" {
    try t.expectEqual(@as(usize, 1), refused.lineAt("", 0));
    try t.expectEqual(@as(usize, 1), refused.lineAt("ab\ncd", 2));
    try t.expectEqual(@as(usize, 2), refused.lineAt("ab\ncd", 3));
    try t.expectEqual(@as(usize, 3), refused.lineAt("\n\n", 2));
}

test "refused: an allocation that fails ends the scan with OutOfMemory, at every allocation, for a file with uses and one that is not Starlark" {
    inline for (.{ "a = enforce_visibility_intersection()\nb = enforce_visibility_intersection\n", "a = 1\nb = \"open\n" }) |src| {
        try t.checkAllAllocationFailures(t.allocator, struct {
            fn f(a: std.mem.Allocator) !void {
                var ar = std.heap.ArenaAllocator.init(a);
                defer ar.deinit();
                _ = try refused.scan(ar.allocator(), src);
            }
        }.f, .{});
    }
}
