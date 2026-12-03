//! The recording (recording.zig): what it keeps of each call, and that its records tell a tree where a glob would answer otherwise.

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The records as lines `<op> <path> <seen>`, `<seen>` a digest's hex, `unknown`, or `failed <class>`.
fn records(a: Allocator, rec: *const tree.Recording) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (rec.records.items) |r| {
        const seen = switch (r.seen) {
            .digest => |d| try kit.hex(a, &d),
            .unknown => "unknown",
            .failed => |class| try std.mem.concat(a, u8, &.{ "failed ", @tagName(class) }),
        };
        try out.appendSlice(a, try std.mem.concat(a, u8, &.{ @tagName(r.op), " ", r.path, " ", seen, "\n" }));
    }
    return out.items;
}

fn package(a: Allocator) !tree.MemTree {
    var mem = try tree.MemTree.init(a);
    try mem.addFile("pkg/BUCK", "glob([\"**/*.c\"])\n");
    try mem.addFile("pkg/a.c", "int a;\n");
    try mem.addFile("pkg/sub/b.c", "int b;\n");
    try mem.addFile("pkg/sub/notes.txt", "notes\n");
    return mem;
}

test "recording: sees a file read by glob and a directory listed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try package(a);
    var rec = tree.Recording.init(a, mem.tree());
    var f: tree.Failure = .{};
    // What evaluating pkg/BUCK reads: the build file, then the files of its glob().
    const buck = try rec.tree().read(a, "pkg/BUCK", &f);
    const pkg: tree.glob.Package = .{ .tree = rec.tree(), .dir = "pkg", .build_files = &.{"BUCK"} };
    const got = try tree.glob.glob(a, pkg, &.{"**/*.c"}, &.{}, true, &f);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("a.c", got[0]);
    try t.expectEqualStrings("sub/b.c", got[1]);

    const pkg_listing = try mem.tree().list(a, "pkg", &f);
    const sub_listing = try mem.tree().list(a, "pkg/sub", &f);
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
        "read pkg/BUCK ",  try kit.hex(a, &tree.sha256(buck)),                     "\n",
        "list pkg ",       try kit.hex(a, &tree.listingDigest(pkg_listing)), "\n",
        "list pkg/sub ",   try kit.hex(a, &tree.listingDigest(sub_listing)), "\n",
    }), try records(a, &rec));

    // A file added to a globbed directory: the listing the record kept no longer holds at the new tree, so the stored result of the
    // package is not reused there, and glob() there answers the new file.
    var edited = try package(a);
    try edited.addFile("pkg/sub/c.c", "int c;\n");
    const again = try edited.tree().list(a, "pkg/sub", &f);
    try t.expect(!std.mem.eql(u8, &rec.records.items[2].seen.digest, &tree.listingDigest(again)));
    const now = try tree.glob.glob(a, .{ .tree = edited.tree(), .dir = "pkg", .build_files = &.{"BUCK"} }, &.{"**/*.c"}, &.{}, true, &f);
    try t.expectEqual(@as(usize, 3), now.len);
    // A file edited without a change of size keeps every listing: the read of the build file is what tells.
    var same_size = try tree.MemTree.init(a);
    try same_size.addFile("pkg/BUCK", "glob([\"**/*.h\"])\n");
    try same_size.addFile("pkg/a.c", "int a;\n");
    try same_size.addFile("pkg/sub/b.c", "int b;\n");
    try same_size.addFile("pkg/sub/notes.txt", "notes\n");
    try t.expect(std.mem.eql(u8, &rec.records.items[1].seen.digest, &tree.listingDigest(try same_size.tree().list(a, "pkg", &f))));
    try t.expect(!std.mem.eql(u8, &rec.records.items[0].seen.digest, &tree.sha256(try same_size.tree().read(a, "pkg/BUCK", &f))));
}

test "recording: each call is recorded with the digest it saw, a failure with its class, a refused path not at all" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try package(a);
    try mem.addSymlink("pkg/link", "a.c");
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "a.c", .data = "int a;\n" });
    var dir = tree.DirTree.init(tmp.dir);

    var rec = tree.Recording.init(a, mem.tree());
    try t.expectEqualStrings("stat ok file 7", try kit.call(a, rec.tree(), .stat, "pkg/a.c"));
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "digest ok ", try kit.hex(a, &tree.sha256("int a;\n")) }), try kit.call(a, rec.tree(), .digest, "pkg/a.c"));
    try t.expectEqualStrings("read failed not_found: `pkg/gone.c` does not exist in the tree", try kit.call(a, rec.tree(), .read, "pkg/gone.c"));
    try t.expectEqualStrings("list failed not_directory: `pkg/a.c` is a file, not a directory", try kit.call(a, rec.tree(), .list, "pkg/a.c"));
    try t.expectEqualStrings("stat failed symlink: `pkg/link/x` runs through the symlink `pkg/link`; the tree follows no symlink", try kit.call(a, rec.tree(), .stat, "pkg/link/x"));
    try t.expectEqualStrings("digest failed not_file: `pkg/sub` is a directory, not a file", try kit.call(a, rec.tree(), .digest, "pkg/sub"));
    try t.expectEqualStrings("read failed path: `../x` has a `..` part; a path of the tree never leaves the directory it names", try kit.call(a, rec.tree(), .read, "../x"));
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
        "stat pkg/a.c ",      try kit.hex(a, &tree.statDigest(.{ .kind = .file, .size = 7 })), "\n",
        "digest pkg/a.c ",    try kit.hex(a, &tree.sha256("int a;\n")),                           "\n",
        "read pkg/gone.c failed not_found\n",
        "list pkg/a.c failed not_directory\n",
        "stat pkg/link/x failed symlink\n",
        "digest pkg/sub failed not_file\n",
    }), try records(a, &rec));

    // A tree that does not know a file's digest: the record says so.
    var on_disk = tree.Recording.init(a, dir.tree());
    try t.expectEqualStrings("digest ok unknown", try kit.call(a, on_disk.tree(), .digest, "a.c"));
    try t.expectEqualStrings("digest a.c unknown\n", try records(a, &on_disk));
}

fn recordedCalls(_: void, a: Allocator) !void {
    var mem = try package(a);
    var rec = tree.Recording.init(a, mem.tree());
    for ([_][]const u8{ "pkg", "pkg/a.c", "pkg/nope" }) |p| {
        for ([_]kit.Op{ .read, .list, .stat, .digest }) |op| _ = try kit.call(a, rec.tree(), op, p);
    }
}

test "recording: every allocation of a recorded call may fail, and fails the call with OutOfMemory" {
    try kit.everyAllocationFails({}, recordedCalls);
}
