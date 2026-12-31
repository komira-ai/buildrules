//! The directory tree (dir_tree.zig) where the operating system refuses it: a file, a directory and a directory's entries it may not
//! read, each failure naming its path; a FIFO, which is neither a file nor a directory; and what a capture keeps of a path besides its
//! kind and size (`detail`, `listDetail`, `readLink`).
//!
//! The permission tests need a user the permissions bind: root reads a file of mode 000. They skip, saying so, when run as root; the
//! farm runs tests as an unprivileged user (tools/farm_probe/README.md). Their directories are outside the checkout, and the modes are
//! given with `lock` (outside_scratch, tools/testkit/README.md): in a local run `std.testing.tmpDir` is in the checkout, which buck2's file
//! watcher watches, and a directory there that it may not list, or whose entries it may not stat, fails buck2's next command.

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const outside_scratch = @import("outside_scratch");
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
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/secret.c", .data = "int s;\n" });
    var file = try tmp.dir.openFile("pkg/secret.c", .{});
    defer file.close();
    try outside_scratch.lock(tmp.dir, "pkg/secret.c", 0o000);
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
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.makePath("locked/inner");
    try tmp.dir.makePath("unsearchable");
    try tmp.dir.writeFile(.{ .sub_path = "unsearchable/x.c", .data = "x" });
    // Opened to iterate, for the defers that give the modes back: a directory opened only to resolve paths below it is a handle that
    // refuses fchmod.
    var locked = try tmp.dir.openDir("locked", .{ .iterate = true });
    defer locked.close();
    var unsearchable = try tmp.dir.openDir("unsearchable", .{ .iterate = true });
    defer unsearchable.close();
    try outside_scratch.lock(tmp.dir, "locked", 0o000);
    defer locked.chmod(0o755) catch {};
    // Read but no search: its names can be listed, not stat-ed.
    try outside_scratch.lock(tmp.dir, "unsearchable", 0o400);
    defer unsearchable.chmod(0o755) catch {};
    var dir = tree.DirTree.init(tmp.dir);
    try t.expectEqualStrings("list failed unreadable: cannot read `locked`: AccessDenied", try kit.call(a, dir.tree(), .list, "locked"));
    try t.expectEqualStrings("stat failed unreadable: cannot read `locked/inner`: AccessDenied", try kit.call(a, dir.tree(), .stat, "locked/inner"));
    // A directory above the path that it may not stat: the failure names that directory, the input the path asked for.
    try t.expectEqualStrings("read failed unreadable: cannot read `locked/inner`: AccessDenied", try kit.call(a, dir.tree(), .read, "locked/inner/x.c"));
    try t.expectEqualStrings("list failed unreadable: cannot read `unsearchable/x.c`: AccessDenied", try kit.call(a, dir.tree(), .list, "unsearchable"));
}

test "dir tree: detail and listDetail name the path they could not stat, as list and stat do" {
    try skipAsRoot();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try outside_scratch.tmpDir();
    defer tmp.cleanup();
    try tmp.dir.makePath("locked/inner");
    try tmp.dir.makePath("unsearchable");
    try tmp.dir.writeFile(.{ .sub_path = "unsearchable/x.c", .data = "x" });
    var locked = try tmp.dir.openDir("locked", .{ .iterate = true });
    defer locked.close();
    var unsearchable = try tmp.dir.openDir("unsearchable", .{ .iterate = true });
    defer unsearchable.close();
    try outside_scratch.lock(tmp.dir, "locked", 0o000);
    defer locked.chmod(0o755) catch {};
    try outside_scratch.lock(tmp.dir, "unsearchable", 0o400);
    defer unsearchable.chmod(0o755) catch {};
    var dir = tree.DirTree.init(tmp.dir);
    var f: tree.Failure = .{};
    try t.expectError(error.TreeFailed, dir.detail(a, "locked/inner", &f));
    try t.expectEqual(tree.Class.unreadable, f.class);
    try t.expectEqualStrings("locked/inner", f.input);
    try t.expectEqualStrings("cannot read `locked/inner`: AccessDenied", f.message);
    var g: tree.Failure = .{};
    try t.expectError(error.TreeFailed, dir.listDetail(a, "unsearchable", &g));
    try t.expectEqual(tree.Class.unreadable, g.class);
    try t.expectEqualStrings("unsearchable/x.c", g.input);
    try t.expectEqualStrings("cannot read `unsearchable/x.c`: AccessDenied", g.message);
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

test "dir tree: the detail of a path is its kind, size, mode bits, time and inode; a listing gives each entry's and the directory's own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg/sub");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/run.sh", .data = "echo\n" });
    var run = try tmp.dir.openFile("pkg/run.sh", .{});
    try run.chmod(0o4750);
    const st = try run.stat();
    run.close();
    try tmp.dir.symLink("run.sh", "pkg/link", .{});
    var dir = tree.DirTree.init(tmp.dir);
    var f: tree.Failure = .{};

    const d = try dir.detail(a, "pkg/run.sh", &f);
    try t.expectEqual(tree.DirTree.Detail{ .kind = .file, .size = 5, .mode = 0o4750, .mtime = st.mtime, .inode = st.inode }, d);
    try t.expectEqual(tree.Kind.directory, (try dir.detail(a, "", &f)).kind);

    const l = try dir.listDetail(a, "pkg", &f);
    try t.expectEqual(tree.Kind.directory, l.self.kind);
    try t.expectEqual(@as(usize, 3), l.entries.len);
    try t.expectEqualStrings("link", l.entries[0].name);
    try t.expectEqual(tree.Kind.symlink, l.entries[0].detail.kind);
    try t.expectEqual(@as(u64, "run.sh".len), l.entries[0].detail.size);
    try t.expectEqualStrings("run.sh", l.entries[1].name);
    try t.expectEqual(d, l.entries[1].detail);
    try t.expectEqualStrings("sub", l.entries[2].name);
    try t.expectEqual(tree.Kind.directory, l.entries[2].detail.kind);
    try t.expectEqual(@as(u64, 0), l.entries[2].detail.size);
    try t.expectEqualStrings("run.sh", try dir.readLink(a, "pkg/link", &f));
}

test "dir tree: detail, listDetail and readLink fail by class, naming the path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/a.c", .data = "a" });
    try tmp.dir.symLink("pkg", "link", .{});
    var dir = tree.DirTree.init(tmp.dir);
    const Case = struct { call: enum { detail, list, link }, path: []const u8, class: tree.Class, message: []const u8 };
    const cases = [_]Case{
        .{ .call = .detail, .path = "/abs", .class = .path, .message = "`/abs` is absolute; a path of the tree is relative to its root" },
        .{ .call = .detail, .path = "pkg/nope", .class = .not_found, .message = "`pkg/nope` does not exist in the tree" },
        .{ .call = .detail, .path = "link/a.c", .class = .symlink, .message = "`link/a.c` runs through the symlink `link`; the tree follows no symlink" },
        .{ .call = .list, .path = "pkg/nope", .class = .not_found, .message = "`pkg/nope` does not exist in the tree" },
        .{ .call = .list, .path = "pkg/a.c", .class = .not_directory, .message = "`pkg/a.c` is a file, not a directory" },
        .{ .call = .link, .path = "pkg/nope", .class = .not_found, .message = "`pkg/nope` does not exist in the tree" },
        .{ .call = .link, .path = "pkg/a.c", .class = .unreadable, .message = "cannot read `pkg/a.c`: NotLink" },
    };
    for (cases) |c| {
        var f: tree.Failure = .{};
        const got: tree.Error!void = switch (c.call) {
            .detail => if (dir.detail(a, c.path, &f)) |_| {} else |e| e,
            .list => if (dir.listDetail(a, c.path, &f)) |_| {} else |e| e,
            .link => if (dir.readLink(a, c.path, &f)) |_| {} else |e| e,
        };
        try t.expectError(error.TreeFailed, got);
        try t.expectEqual(c.class, f.class);
        try t.expectEqualStrings(c.path, f.input);
        try t.expectEqualStrings(c.message, f.message);
    }
}

fn dirCalls(dir: *tree.DirTree, a: std.mem.Allocator) !void {
    for ([_][]const u8{ "", "pkg", "pkg/a.c", "pkg/nope", "pkg/a.c/x", "pkg/link" }) |p| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| _ = try kit.call(a, dir.tree(), op, p);
        var f: tree.Failure = .{};
        if (dir.detail(a, p, &f)) |_| {} else |e| if (e == error.OutOfMemory) return e;
        if (dir.listDetail(a, p, &f)) |_| {} else |e| if (e == error.OutOfMemory) return e;
        if (dir.readLink(a, p, &f)) |_| {} else |e| if (e == error.OutOfMemory) return e;
    }
}

test "dir tree: every allocation of its calls may fail, and fails the call with OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("pkg/sub");
    try tmp.dir.writeFile(.{ .sub_path = "pkg/a.c", .data = "int a;\n" });
    try tmp.dir.symLink("a.c", "pkg/link", .{});
    var dir = tree.DirTree.init(tmp.dir);
    try kit.everyAllocationFails(&dir, dirCalls);
}
