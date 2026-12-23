//! The table of docs/prelude-stubs.md against the stubs of the code (engine/rule's stubs.zig): each stub of the code has a row, and each
//! row is a stub of the code. The page is the test's data.

const std = @import("std");
const rule = @import("rule");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The first cell of each row of the page's table, its backquotes removed: the rows after the header row and its `|---|` line.
fn tableNames(a: Allocator, page: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var in_table = false;
    var lines = std.mem.splitScalar(u8, page, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "|---")) {
            in_table = true;
            continue;
        }
        if (!in_table) continue;
        if (!std.mem.startsWith(u8, line, "| `")) break;
        const rest = line["| `".len..];
        const end = std.mem.indexOfScalar(u8, rest, '`') orelse return error.UnclosedName;
        try out.append(a, rest[0..end]);
    }
    return out.items;
}

/// What differs between the table's names and the code's: `missing: X` for a stub of the code with no row, `extra: X` for a row that
/// is no stub; empty when they are the same set.
fn differences(a: Allocator, table: []const []const u8, code: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    for (code) |c| if (!has(table, c)) try out.writer.print("missing: {s}\n", .{c});
    for (table) |x| if (!has(code, x)) try out.writer.print("extra: {s}\n", .{x});
    return out.written();
}

fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

test "check_load: the table of docs/prelude-stubs.md lists each stub of the code, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const page = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, "prelude-stubs.md" }), 1 << 20);
    const names = try tableNames(a, page);
    try t.expectEqualStrings("", try differences(a, names, &rule.stubs.all));
    try t.expectEqual(rule.stubs.all.len, names.len);
}

test "check_load: a stub with no row, a row with no stub, and a row whose name is not closed are each found" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = "# x\n\n| stub | what |\n|---|---|\n| `a` | one |\n| `gone` | two |\n\nafter\n| `b` | not in the table |\n";
    const names = try tableNames(a, page);
    try t.expectEqual(@as(usize, 2), names.len);
    try t.expectEqualStrings("missing: c\nextra: gone\n", try differences(a, names, &.{ "a", "c" }));
    try t.expectError(error.UnclosedName, tableNames(a, "|---|\n| `open | x |\n"));
    try t.expectEqual(@as(usize, 0), (try tableNames(a, "no table here\n| `a` |\n")).len);
}
