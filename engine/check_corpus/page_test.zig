//! docs/corpus-differences.md, read as `check-corpus --listed` reads it: every row of its table is a difference with its question, and
//! no two rows list the same difference (the second could never be matched: the command would call it stale).

const std = @import("std");
const listed = @import("listed.zig");
const t = std.testing;

test "check_corpus page: docs/corpus-differences.md reads as rows of differences, each with a question, none listed twice" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const page = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, "corpus-differences.md" }), 1 << 20);
    var why: []const u8 = "";
    const rows = listed.parse(a, "docs/corpus-differences.md", page, &why) catch |e| {
        std.debug.print("{s}\n", .{why});
        return e;
    };
    // The page has its table, whose header row is the first line that starts `| kind |`.
    try t.expect(std.mem.indexOf(u8, page, "\n| kind | node | attribute | Buck2 | engine | question |\n|---|") != null);
    for (rows, 0..) |r, i| {
        try t.expect(std.mem.endsWith(u8, r.question, "?"));
        try t.expectEqual(@as(?usize, i), listed.find(rows, r.difference));
    }
}
