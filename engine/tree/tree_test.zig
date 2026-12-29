//! The tests of the `tree` module, one file each: the directory tree's operating-system failures (dir_tree_test.zig), the recording
//! (recording_test.zig), glob() (glob_test.zig), Buck2's glob cases as a table (cases_test.zig), the tree of an external cell
//! (external_test.zig), the loader (loader_test.zig), the repository with its external cells mounted (overlay_test.zig), and the prelude of this repository's RULES.toml mounted from the archive of its
//! pinned commit (upstream_test.zig). This file tests the calls of a tree: the paths it refuses, and MemTree and DirTree answering every
//! call alike over the same files.

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

test {
    _ = @import("dir_tree_test.zig");
    _ = @import("recording_test.zig");
    _ = @import("glob_test.zig");
    _ = @import("cases_test.zig");
    _ = @import("external_test.zig");
    _ = @import("loader_test.zig");
    _ = @import("overlay_test.zig");
    _ = @import("upstream_test.zig");
}

test "tree: a path that escapes the tree with .. is refused before any tree sees it, and is not recorded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/a.c", "int a;\n");
    var rec = tree.Recording.init(a, mem.tree());
    const tr = rec.tree();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "..", "`..` has a `..` part; a path of the tree never leaves the directory it names" },
        .{ "../x", "`../x` has a `..` part; a path of the tree never leaves the directory it names" },
        .{ "pkg/../../x", "`pkg/../../x` has a `..` part; a path of the tree never leaves the directory it names" },
        .{ "pkg/./a.c", "`pkg/./a.c` has a `.` part; a path of the tree never leaves the directory it names" },
        .{ "/etc/passwd", "`/etc/passwd` is absolute; a path of the tree is relative to its root" },
        .{ "pkg//a.c", "`pkg//a.c` has an empty part" },
        .{ "pkg/", "`pkg/` has an empty part" },
        .{ "pkg/a\x00.c", "`pkg/a\x00.c` holds a NUL byte" },
    };
    for (cases) |c| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| {
            try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ @tagName(op), " failed path: ", c[1] }), try kit.call(a, tr, op, c[0]));
        }
    }
    try t.expectEqual(@as(usize, 0), rec.records.items.len);
}

/// The files both trees of the next test hold.
fn fill(mem: *tree.MemTree, dir: std.fs.Dir) !void {
    const files = [_]struct { []const u8, []const u8 }{
        .{ "pkg/BUCK", "load()\n" },
        .{ "pkg/a.c", "int a;\n" },
        .{ "pkg/sub/b.c", "b" },
    };
    for (files) |f| {
        try mem.addFile(f[0], f[1]);
        try dir.makePath(std.fs.path.dirname(f[0]).?);
        try dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
    }
    try mem.addDir("pkg/empty");
    try dir.makePath("pkg/empty");
    for ([_]struct { []const u8, []const u8 }{ .{ "pkg/link_file", "a.c" }, .{ "pkg/link_dir", "sub" }, .{ "pkg/dangling", "nowhere" } }) |l| {
        try mem.addSymlink(l[0], l[1]);
        try dir.symLink(l[1], l[0], .{});
    }
}

test "tree: MemTree and DirTree answer read, list, stat and digest alike over the same files" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var mem = try tree.MemTree.init(a);
    try fill(&mem, tmp.dir);
    var dir = tree.DirTree.init(tmp.dir);
    const paths = [_][]const u8{
        "",               "pkg",          "pkg/BUCK",   "pkg/a.c",   "pkg/sub",     "pkg/sub/b.c",      "pkg/empty", "pkg/link_file",
        "pkg/link_dir",   "pkg/dangling", "pkg/link_dir/b.c", "pkg/a.c/x", "pkg/missing", "missing/x",   "pkg/sub/missing",
    };
    for (paths) |p| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| {
            const m = try kit.call(a, mem.tree(), op, p);
            const d = try kit.call(a, dir.tree(), op, p);
            // MemTree knows the digest of each file; DirTree knows none without reading the file.
            if (op == .digest and std.mem.startsWith(u8, m, "digest ok ")) {
                try t.expectEqualStrings("digest ok unknown", d);
                var f: tree.Failure = .{};
                try t.expectEqualStrings(try kit.hex(a, &tree.sha256(try mem.tree().read(a, p, &f))), m["digest ok ".len..]);
                continue;
            }
            try t.expectEqualStrings(m, d);
        }
    }
    // What both answered, call by call.
    const want = [_]struct { kit.Op, []const u8, []const u8 }{
        .{ .list, "pkg", "list ok BUCK file 7, a.c file 7, dangling symlink 7, empty directory 0, link_dir symlink 3, link_file symlink 3, sub directory 0" },
        .{ .list, "", "list ok pkg directory 0" },
        .{ .list, "pkg/empty", "list ok " },
        .{ .read, "pkg/a.c", "read ok int a;\n" },
        .{ .stat, "pkg/sub/b.c", "stat ok file 1" },
        .{ .stat, "pkg/link_dir", "stat ok symlink 3" },
        .{ .read, "pkg/sub", "read failed not_file: `pkg/sub` is a directory, not a file" },
        .{ .read, "pkg/link_file", "read failed not_file: `pkg/link_file` is a symlink, not a file" },
        .{ .digest, "pkg/link_dir", "digest failed not_file: `pkg/link_dir` is a symlink, not a file" },
        .{ .list, "pkg/a.c", "list failed not_directory: `pkg/a.c` is a file, not a directory" },
        .{ .list, "pkg/link_dir", "list failed not_directory: `pkg/link_dir` is a symlink, not a directory" },
        .{ .read, "pkg/link_dir/b.c", "read failed symlink: `pkg/link_dir/b.c` runs through the symlink `pkg/link_dir`; the tree follows no symlink" },
        .{ .stat, "pkg/a.c/x", "stat failed not_directory: `pkg/a.c/x` is below `pkg/a.c`, which is not a directory" },
        .{ .read, "pkg/missing", "read failed not_found: `pkg/missing` does not exist in the tree" },
        .{ .list, "missing/x", "list failed not_found: `missing/x` does not exist in the tree" },
    };
    for (want) |w| try t.expectEqualStrings(w[2], try kit.call(a, mem.tree(), w[0], w[1]));
}

test "tree: MemTree refuses a path it holds already, and one below a file or a symlink" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try tree.MemTree.init(a);
    try mem.addFile("a/b", "x");
    try mem.addSymlink("l", "a");
    try t.expectError(error.PathTaken, mem.addFile("a/b", "y"));
    try t.expectError(error.PathTaken, mem.addDir("a"));
    try t.expectError(error.PathTaken, mem.addDir(""));
    try t.expectError(error.PathTaken, mem.addFile("a/b/c", "y"));
    try t.expectError(error.PathTaken, mem.addSymlink("l/c", "y"));
    // Nothing was added by the refusals.
    try t.expectEqualStrings("list ok a directory 0, l symlink 1", try kit.call(a, mem.tree(), .list, ""));
    try t.expectEqualStrings("list ok b file 1", try kit.call(a, mem.tree(), .list, "a"));
}

test "tree: the digests a recording keeps of a listing and a stat are SHA-256 over their written encoding" {
    // Computed apart from this code: SHA-256 over u64-le name length, name, kind byte, u64-le size per entry; kind byte and u64-le size.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", try kit.hex(a, &tree.listingDigest(&.{})));
    try t.expectEqualStrings(
        "f976d46ca02a77fc9390c36a687710a286f14b38fbe247e71eb8e2fdac8b472b",
        try kit.hex(a, &tree.listingDigest(&.{ .{ .name = "a.c", .kind = .file, .size = 5 }, .{ .name = "sub", .kind = .directory, .size = 0 } })),
    );
    try t.expectEqualStrings("fadee97341d48aa37015edff6dfdd433ed192c94c0c3f14ca5b533d9547b3804", try kit.hex(a, &tree.statDigest(.{ .kind = .file, .size = 5 })));
    try t.expectEqualStrings("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", try kit.hex(a, &tree.sha256("hello")));
}

fn memCalls(_: void, a: Allocator) !void {
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/a.c", "int a;\n");
    try mem.addDir("pkg/sub/deep");
    try mem.addSymlink("pkg/l", "a.c");
    for ([_][]const u8{ "pkg", "pkg/a.c", "pkg/l", "pkg/l/x", "pkg/nope", "../x" }) |p| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| _ = try kit.call(a, mem.tree(), op, p);
    }
}

test "tree: every allocation of MemTree's calls and of a refused path's message may fail, and fails the call with OutOfMemory" {
    try kit.everyAllocationFails({}, memCalls);
}

fn swallows(_: void, a: Allocator) !void {
    const x = a.alloc(u8, 1) catch return;
    _ = x;
    _ = try a.alloc(u8, 1);
}

fn failsAtFirst(_: void, a: Allocator) !void {
    _ = try a.alloc(u8, 1);
    return error.OutOfMemory;
}

test "tree: the allocation-failure sweep fails a run that swallows an OutOfMemory, and one that fails with no allocation failed" {
    try t.expectError(error.SwallowedOutOfMemory, kit.everyAllocationFails({}, swallows));
    // OutOfMemory with no allocation failed is not the answer to a failed allocation.
    try t.expectError(error.OutOfMemory, kit.everyAllocationFails({}, failsAtFirst));
}
