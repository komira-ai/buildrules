//! docs/graph-differences.md, read as `graph diff --listed` reads it: the table the command reads is the page's table of differences (the
//! first line that starts `|---` begins it, so no other table may come before it), every row of it is a difference with its cause, and no two
//! rows list the same difference (the second could never be matched: the command would call it stale).

const std = @import("std");
const diff = @import("buck2_graph").diff;
const t = std.testing;

test "graph_use page: docs/graph-differences.md reads as rows of differences, each with a cause, none listed twice" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const page = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, "graph-differences.md" }), 1 << 20);
    var why: []const u8 = "";
    const rows = diff.parse(a, "docs/graph-differences.md", page, &why) catch |e| {
        std.debug.print("{s}\n", .{why});
        return e;
    };
    // The first table of the page is the table of differences: its header is the line before the first line that starts `|---`.
    const rule = std.mem.indexOf(u8, page, "\n|---").?;
    const header_start = std.mem.lastIndexOfScalar(u8, page[0..rule], '\n').? + 1;
    try t.expectEqualStrings("| table | node | field | against | space | cause |", page[header_start..rule]);
    for (rows, 0..) |r, i| {
        try t.expect(r.cause.len > 0);
        try t.expectEqual(@as(?usize, i), diff.find(rows, r.difference));
    }
}
