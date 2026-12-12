//! The real machine: a directory read as a tree, a missing one refused, the report written into its directory, and a
//! report that cannot be written refused.

const std = @import("std");
const t = std.testing;
const sys = @import("sys.zig");
const tree = @import("testdata").tree;

/// The absolute path of `sub` in the test's own temporary directory (`.` for the directory itself).
fn pathIn(a: std.mem.Allocator, tmp: std.testing.TmpDir, sub: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), sub });
}

test "a directory opens as a tree whose files read back; a missing one is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("d/sub");
    try tmp.dir.writeFile(.{ .sub_path = "d/sub/.buckconfig", .data = "[cells]\n" });
    const s = sys.real();
    const tr = try s.openTree(s.ctx, a, try pathIn(a, tmp, "d"));
    var f: tree.Failure = .{};
    try t.expectEqualStrings("[cells]\n", try tr.read(a, "sub/.buckconfig", &f));
    const entries = try tr.list(a, "sub", &f);
    try t.expectEqual(@as(usize, 1), entries.len);
    try t.expectEqualStrings(".buckconfig", entries[0].name);
    try t.expectError(error.FileNotFound, s.openTree(s.ctx, a, try pathIn(a, tmp, "missing")));
}

test "a directory opens only when the tree can be allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    const s = sys.real();
    try t.expectError(error.OutOfMemory, s.openTree(s.ctx, failing.allocator(), try pathIn(arena.allocator(), tmp, ".")));
}

test "the report is written into its existing directory; a missing directory, a file in the way or a directory at the path is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const s = sys.real();
    try s.writeFile(s.ctx, try pathIn(a, tmp, "report.txt"), "cases 1/1 excluded 0\n");
    try t.expectEqualStrings("cases 1/1 excluded 0\n", try tmp.dir.readFileAlloc(a, "report.txt", 1 << 10));
    try t.expectError(error.FileNotFound, s.writeFile(s.ctx, try pathIn(a, tmp, "out/report.txt"), ""));
    try t.expectError(error.NotDir, s.writeFile(s.ctx, try pathIn(a, tmp, "report.txt/x"), ""));
    try tmp.dir.makePath("out");
    try t.expectError(error.IsDir, s.writeFile(s.ctx, try pathIn(a, tmp, "out"), ""));
}
