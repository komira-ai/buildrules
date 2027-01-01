//! The toolbox's file system over the real files (disk_fs.zig), in the test's own temporary directory, every path absolute.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const disk_fs = @import("disk_fs.zig");
const outside_scratch = @import("outside_scratch");

fn pathIn(a: Allocator, tmp: std.testing.TmpDir, sub: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), sub });
}

test "disk fs: a file written with its mode reads back with it, through a link too; a directory, a missing file, a path below a file refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = disk_fs.fs();
    try fs.vtable.makePath(fs.ctx, try pathIn(a, tmp, "d/e"));
    try fs.vtable.write(fs.ctx, try pathIn(a, tmp, "d/e/f"), .{ .bytes = "hello\n", .mode = 0o755 });
    const f = try fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "d/e/f"));
    try t.expectEqualStrings("hello\n", f.bytes);
    try t.expectEqual(@as(u12, 0o755), f.mode);
    try fs.vtable.symlink(fs.ctx, try pathIn(a, tmp, "l"), "d/e/f");
    try t.expectEqualStrings("hello\n", (try fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "l"))).bytes);
    try t.expectError(error.IsDir, fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "d")));
    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "missing")));
    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "d/e/f/g")));
    try t.expectError(error.PathAlreadyExists, fs.vtable.symlink(fs.ctx, try pathIn(a, tmp, "l"), "x"));
    // A write into a directory that is not there fails with the file system's error.
    try t.expectError(error.FileNotFound, fs.vtable.write(fs.ctx, try pathIn(a, tmp, "no/f"), .{ .bytes = "", .mode = 0o644 }));
    try t.expectError(error.NotDir, fs.vtable.makePath(fs.ctx, try pathIn(a, tmp, "d/e/f/g")));
}

test "disk fs: an unlink removes a link and never what it leads to; a file or a missing path is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const fs = disk_fs.fs();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "x" });
    try tmp.dir.symLink("f", "l", .{});
    try fs.vtable.unlink(fs.ctx, try pathIn(a, tmp, "l"));
    var buf: [64]u8 = undefined;
    try t.expectError(error.FileNotFound, tmp.dir.readLink("l", &buf));
    try t.expectEqualStrings("x", try tmp.dir.readFileAlloc(a, "f", 16));
    try t.expectError(error.NotLink, fs.vtable.unlink(fs.ctx, try pathIn(a, tmp, "f")));
    try t.expectEqualStrings("x", try tmp.dir.readFileAlloc(a, "f", 16));
    try t.expectError(error.FileNotFound, fs.vtable.unlink(fs.ctx, try pathIn(a, tmp, "missing")));
}

test "disk fs: a read that cannot allocate is out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "x" });
    var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    const fs = disk_fs.fs();
    try t.expectError(error.OutOfMemory, fs.vtable.read(fs.ctx, failing.allocator(), try pathIn(a, tmp, "f")));
}

test "disk fs: a read through a link that leads to itself is the file system's error, not a missing file (defect: a link loop read as no file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Outside the checkout (tools/testkit/README.md): buck2's file watcher of a local run fails its next command on a link loop below the
    // root.
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.symLink("loop", "loop", .{});
    const fs = disk_fs.fs();
    try t.expectError(error.SymLinkLoop, fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "loop")));
}

test "disk fs: a file that is there but may not be read is the file system's error, not a missing file (defect: a refused read taken for no file)" {
    // The superuser is not held back by the mode this test leaves on the file.
    if (std.posix.geteuid() == 0) {
        std.debug.print("skipped: the superuser is not held back by the permissions this test leaves on a file ", .{});
        return error.SkipZigTest;
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Outside the checkout (`outside_scratch`), as the link loop above: nothing that may not be read is left below the root that a local
    // run's buck2 file watcher reads.
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "f", .data = "x", .flags = .{ .mode = 0o000 } });
    const fs = disk_fs.fs();
    try t.expectError(error.AccessDenied, fs.vtable.read(fs.ctx, a, try pathIn(a, tmp, "f")));
}
