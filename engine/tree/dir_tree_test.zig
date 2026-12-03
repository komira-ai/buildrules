//! The directory tree (dir_tree.zig) where the operating system refuses it: a file, a directory and a directory's entries it may not
//! read, each failure naming its path; and a FIFO, which is neither a file nor a directory.
//!
//! The permission tests need a user the permissions bind: root reads a file of mode 000. They skip, saying so, when run as root; the
//! farm runs tests as an unprivileged user (tools/farm_probe/README.md).

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const linux = std.os.linux;

fn skipAsRoot() !void {
    if (linux.geteuid() == 0) {
        std.debug.print("skipped: run as root, which reads a file of mode 000, so there is no permission failure to see\n", .{});
        return error.SkipZigTest;
    }
}

test "dir tree: an unreadable file reports its path" {
    try skipAsRoot();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/secret.c", .data = "int s;\n" });
    var file = try tmp.dir.openFile("pkg/secret.c", .{});
    defer file.close();
    try file.chmod(0o000);
    defer file.chmod(0o644) catch {};
    var dir = tree.DirTree.init(tmp.dir);
    try t.expectEqualStrings("read failed unreadable: cannot read `pkg/secret.c`: AccessDenied", try kit.call(a, dir.tree(), .read, "pkg/secret.c"));
    var f: tree.Failure = .{};
    try t.expectError(error.TreeFailed, dir.tree().read(a, "pkg/secret.c", &f));
    try t.expectEqualStrings("pkg/secret.c", f.input);
    // Its stat and the listing of its directory need no read of it.
    try t.expectEqualStrings("stat ok file 7", try kit.call(a, dir.tree(), .stat, "pkg/secret.c"));
    try t.expectEqualStrings("list ok secret.c file 7", try kit.call(a, dir.tree(), .list, "pkg"));
}

test "dir tree: a directory it may not read, and one whose entries it may not stat, report their paths" {
    try skipAsRoot();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("locked/inner");
    try tmp.dir.makePath("unsearchable");
    try tmp.dir.writeFile(.{ .sub_path = "unsearchable/x.c", .data = "x" });
    // Opened to iterate: a directory opened only to resolve paths below it is a handle that refuses fchmod.
    var locked = try tmp.dir.openDir("locked", .{ .iterate = true });
    defer locked.close();
    var unsearchable = try tmp.dir.openDir("unsearchable", .{ .iterate = true });
    defer unsearchable.close();
    try locked.chmod(0o000);
    defer locked.chmod(0o755) catch {};
    // Read but no search: its names can be listed, not stat-ed.
    try unsearchable.chmod(0o400);
    defer unsearchable.chmod(0o755) catch {};
    var dir = tree.DirTree.init(tmp.dir);
    try t.expectEqualStrings("list failed unreadable: cannot read `locked`: AccessDenied", try kit.call(a, dir.tree(), .list, "locked"));
    try t.expectEqualStrings("stat failed unreadable: cannot read `locked/inner`: AccessDenied", try kit.call(a, dir.tree(), .stat, "locked/inner"));
    // A directory above the path that it may not stat: the failure names that directory, the input the path asked for.
    try t.expectEqualStrings("read failed unreadable: cannot read `locked/inner`: AccessDenied", try kit.call(a, dir.tree(), .read, "locked/inner/x.c"));
    try t.expectEqualStrings("list failed unreadable: cannot read `unsearchable/x.c`: AccessDenied", try kit.call(a, dir.tree(), .list, "unsearchable"));
}

test "dir tree: a FIFO is listed as neither file nor directory, and is not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try t.expectEqual(@as(usize, 0), linux.mknodat(tmp.dir.fd, "pipe", linux.S.IFIFO | 0o600, 0));
    var dir = tree.DirTree.init(tmp.dir);
    try t.expectEqualStrings("list ok pipe other 0", try kit.call(a, dir.tree(), .list, ""));
    try t.expectEqualStrings("read failed not_file: `pipe` is a FIFO, socket or device, not a file", try kit.call(a, dir.tree(), .read, "pipe"));
    try t.expectEqualStrings("list failed not_directory: `pipe` is a FIFO, socket or device, not a directory", try kit.call(a, dir.tree(), .list, "pipe"));
}

fn dirCalls(dir: *tree.DirTree, a: std.mem.Allocator) !void {
    for ([_][]const u8{ "", "pkg", "pkg/a.c", "pkg/nope", "pkg/a.c/x" }) |p| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| _ = try kit.call(a, dir.tree(), op, p);
    }
}

test "dir tree: every allocation of its calls may fail, and fails the call with OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg/sub");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/a.c", .data = "int a;\n" });
    var dir = tree.DirTree.init(tmp.dir);
    try kit.everyAllocationFails(&dir, dirCalls);
}
