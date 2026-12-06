// SPDX-License-Identifier: Apache-2.0
//! tree.zig: the files and directories of a bundle in byte order whatever order they were made in, lookups, a symbolic link and a file
//! too large refused with their reason, and every allocation failing.

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn readOk(a: Allocator, dir: std.fs.Dir) !tree.Tree {
    return switch (try tree.read(a, dir, "demo")) {
        .tree => |x| x,
        .unreadable => |why| {
            std.debug.print("unreadable: {s}\n", .{why});
            return error.Unreadable;
        },
    };
}

fn unreadable(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    return switch (try tree.read(a, dir, "demo")) {
        .tree => error.Readable,
        .unreadable => |why| why,
    };
}

test "tree_sorted_whatever_the_order_made: files with their bytes, directories, get and isDir" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("references/api");
    try tmp.dir.makePath("examples");
    try tmp.dir.makePath("empty");
    try tmp.dir.writeFile(.{ .sub_path = "references/z.md", .data = "z" });
    try tmp.dir.writeFile(.{ .sub_path = "SKILL.md", .data = "s" });
    try tmp.dir.writeFile(.{ .sub_path = "references/api/index.md", .data = "i" });
    try tmp.dir.writeFile(.{ .sub_path = "examples/b.toml", .data = "b" });
    try tmp.dir.writeFile(.{ .sub_path = "references/a.md", .data = "a" });
    const got = try readOk(a, tmp.dir);
    var paths: std.ArrayList(u8) = .empty;
    for (got.files) |f| try paths.print(a, "{s}={s} ", .{ f.path, f.bytes });
    try t.expectEqualStrings("SKILL.md=s examples/b.toml=b references/a.md=a references/api/index.md=i references/z.md=z ", paths.items);
    try t.expectEqual(@as(usize, 4), got.dirs.len);
    try t.expectEqualStrings("empty", got.dirs[0]);
    try t.expectEqualStrings("examples", got.dirs[1]);
    try t.expectEqualStrings("references", got.dirs[2]);
    try t.expectEqualStrings("references/api", got.dirs[3]);
    try t.expectEqualStrings("a", got.get("references/a.md").?);
    try t.expectEqual(@as(?[]const u8, null), got.get("references/b.md"));
    try t.expectEqual(@as(?[]const u8, null), got.get("references"));
    try t.expect(got.isDir("references/api"));
    try t.expect(!got.isDir("references/a.md"));
    try t.expect(!got.isDir("scripts"));
}

test "tree_refuses_a_symbolic_link_and_a_file_too_large" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("references");
    try tmp.dir.symLink("../SKILL.md", "references/link.md", .{});
    try t.expectEqualStrings("demo/references/link.md is a sym_link; a bundle holds files and directories", try unreadable(a, tmp.dir));
    try tmp.dir.deleteFile("references/link.md");
    const big = try tmp.dir.createFile("big.bin", .{});
    try big.setEndPos(tree.max_file + 1);
    big.close();
    try t.expectEqualStrings("cannot read demo/big.bin: FileTooBig", try unreadable(a, tmp.dir));
    try tmp.dir.deleteFile("big.bin");
    try tmp.dir.writeFile(.{ .sub_path = "two.txt", .data = "ab" });
    switch (try tree.readAtMost(a, tmp.dir, "demo", 1)) {
        .tree => return error.Readable,
        .unreadable => |why| try t.expectEqualStrings("cannot read demo/two.txt: FileTooBig", why),
    }
}

fn readAll(a: Allocator, dir: std.fs.Dir) !void {
    _ = try tree.read(a, dir, "demo");
    _ = try tree.readAtMost(a, dir, "demo", 1);
}

test "every allocation of read failing in turn returns OutOfMemory" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.makePath("references");
    try tmp.dir.writeFile(.{ .sub_path = "SKILL.md", .data = "s" });
    try tmp.dir.writeFile(.{ .sub_path = "references/a.md", .data = "a" });
    try kit.everyAllocationFails(readAll, .{tmp.dir});
    try tmp.dir.symLink("SKILL.md", "link", .{});
    try kit.everyAllocationFails(readAll, .{tmp.dir});
}
