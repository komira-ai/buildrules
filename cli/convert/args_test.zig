//! The command line of `buildrules convert`: `--check` and the DIRs, each read as a path below the working directory.
const std = @import("std");
const convert = @import("convert.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn dirsOf(argv: []const []const u8) ![]const []const u8 {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var why: []const u8 = "";
    const args = (try convert.parseArgs(ar.allocator(), argv, &why)).?;
    var out: std.ArrayList([]const u8) = .empty;
    for (args.dirs) |d| try out.append(t.allocator, try t.allocator.dupe(u8, d));
    return out.toOwnedSlice(t.allocator);
}

fn expectDirs(argv: []const []const u8, want: []const []const u8) !void {
    const got = try dirsOf(argv);
    defer {
        for (got) |d| t.allocator.free(d);
        t.allocator.free(got);
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "args: no DIR is the working directory; each DIR is read with no empty or `.` part (defect: `./a/` and `a` walked as two trees)" {
    try expectDirs(&.{}, &.{"."});
    try expectDirs(&.{"--check"}, &.{"."});
    try expectDirs(&.{ "./a//b/", "a", ".", "./", "x/./y" }, &.{ "a/b", "a", ".", ".", "x/y" });
}

test "args: --check is read wherever it is on the line" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var why: []const u8 = "";
    const args = (try convert.parseArgs(ar.allocator(), &.{ "a", "--check", "b" }, &why)).?;
    try t.expect(args.check);
    try t.expectEqual(@as(usize, 2), args.dirs.len);
    const plain = (try convert.parseArgs(ar.allocator(), &.{"a"}, &why)).?;
    try t.expect(!plain.check);
}

fn expectUsage(argv: []const []const u8, message: []const u8) !void {
    var h = kit.Harness.init(&.{});
    defer h.deinit();
    const r = try h.run(argv);
    try t.expectEqual(convert.exit_usage, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: convert: {s}\n{s}", .{ message, convert.usage_text }), r.err);
}

test "args: a flag given twice, an unknown flag, and a DIR that is empty, absolute or climbs out are usage errors, exit 2 (defect: a DIR outside the working directory walked and written)" {
    try expectUsage(&.{ "--check", "--check" }, "--check given twice");
    try expectUsage(&.{"--force"}, "unknown flag --force");
    try expectUsage(&.{"-h"}, "unknown flag -h");
    try expectUsage(&.{""}, "a DIR is empty");
    try expectUsage(&.{"/abs/dir"}, "/abs/dir: a DIR is a path below the working directory, not an absolute path");
    try expectUsage(&.{"a/../.."}, "a/../..: a DIR is a path below the working directory, with no .. part");
    try expectUsage(&.{".."}, "..: a DIR is a path below the working directory, with no .. part");
}

test "args: out of memory with a standard error that cannot be written is still exit 1" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var out = std.Io.Writer.failing;
    var err = std.Io.Writer.failing;
    try t.expectEqual(convert.exit_fail, convert.run(.{ .arena = failing.allocator(), .dir = tmp.dir, .out = &out, .err = &err }, &.{}));
}
