//! What a read of the key sees (`see`, `look`) for each kind of path and each failure, and whether a validity set holds at another tree
//! (`validAt`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const key = @import("key.zig");
const kit = @import("kit_test.zig");
const validity = key.validity;
const t = std.testing;

fn memOf(a: Allocator) !*tree.MemTree {
    const m = try kit.memTree(a, &.{ .{ "p/a.c", "int a;\n" }, .{ "p/d/x.txt", "x" }, .{ "p/d/y/z.txt", "zz" } });
    try m.addSymlink("p/l", "a.c");
    return m;
}

test "validity: a file is seen by the digest of its bytes, a directory by its listing, a link by its stat, a missing path by its class (defect: a kind read as another)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try memOf(a);
    const mt = m.tree();
    try t.expectEqual(validity.Seen{ .file = tree.sha256("int a;\n") }, try validity.see(a, mt, "p/a.c"));
    var tf: tree.Failure = .{};
    try t.expectEqual(validity.Seen{ .directory = tree.listingDigest(try mt.list(a, "p/d", &tf)) }, try validity.see(a, mt, "p/d"));
    try t.expectEqual(validity.Seen{ .other = tree.statDigest(try mt.stat(a, "p/l", &tf)) }, try validity.see(a, mt, "p/l"));
    try t.expectEqual(validity.Seen{ .failed = .not_found }, try validity.see(a, mt, "p/gone.c"));
    // A directory's read gives its entries; a file's none.
    const look = try validity.look(a, mt, "p/d");
    try t.expectEqual(@as(usize, 2), look.entries.len);
    try t.expectEqualStrings("x.txt", look.entries[0].name);
    try t.expectEqual(@as(usize, 0), (try validity.look(a, mt, "p/a.c")).entries.len);
}

test "validity: a directory of this machine is seen as the same tree in memory is, though it knows no digest (defect: a digest of the tree's kind, not of the bytes)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try memOf(a);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try kit.writeFiles(tmp.dir, &.{ .{ "p/a.c", "int a;\n" }, .{ "p/d/x.txt", "x" }, .{ "p/d/y/z.txt", "zz" } });
    var dir = tree.DirTree.init(tmp.dir);
    for ([_][]const u8{ "p/a.c", "p/d", "p/d/y", "p/d/y/z.txt", "p/gone.c" }) |path| {
        try t.expectEqual(try validity.see(a, m.tree(), path), try validity.see(a, dir.tree(), path));
    }
}

test "validity: a file whose bytes cannot be read, or a directory that cannot be listed, after its stat, is seen as that failure (defect: a stat taken for the content)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try memOf(a);
    var no_digest: kit.FaultTree = .{ .inner = m.tree(), .op = .digest, .path = "p/a.c" };
    try t.expectEqual(validity.Seen{ .failed = .unreadable }, try validity.see(a, no_digest.view(), "p/a.c"));
    var no_list: kit.FaultTree = .{ .inner = m.tree(), .op = .list, .path = "p/d", .class = .not_directory };
    const look = try validity.look(a, no_list.view(), "p/d");
    try t.expectEqual(validity.Seen{ .failed = .not_directory }, look.seen);
    try t.expectEqual(@as(usize, 0), look.entries.len);
    // A tree that does not know a file's digest reads its bytes; a read that fails is that failure.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try kit.writeFiles(tmp.dir, &.{.{ "p/a.c", "int a;\n" }});
    var dir = tree.DirTree.init(tmp.dir);
    var no_read: kit.FaultTree = .{ .inner = dir.tree(), .op = .read, .path = "p/a.c" };
    try t.expectEqual(validity.Seen{ .failed = .unreadable }, try validity.see(a, no_read.view(), "p/a.c"));
}

test "validity: a validity set holds at a tree where every call and read sees what it saw, and only there (defect: a read or a package call not checked)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = [_][2][]const u8{ .{ "p/RULES", "r(name = \"t\")\n" }, .{ "p/a.c", "int a;\n" }, .{ "p/b.c", "int b;\n" }, .{ "defs.bzl", "X = 1\n" } };
    const here = (try kit.memTree(a, &fs)).tree();
    const v: key.Validity = .{
        .package = &.{
            .{ .op = .read, .path = "p/RULES", .seen = .{ .digest = tree.sha256("r(name = \"t\")\n") } },
            .{ .op = .read, .path = "p/PACKAGE", .seen = .{ .failed = .not_found } },
        },
        .reads = &.{
            .{ .path = "p/a.c", .seen = try validity.see(a, here, "p/a.c") },
            .{ .path = "p/gone.c", .seen = .{ .failed = .not_found } },
            .{ .path = "defs.bzl", .seen = try validity.see(a, here, "defs.bzl") },
        },
    };
    try t.expect(try key.validAt(a, v, here));
    // A file neither read nor called changed: it holds.
    try t.expect(try key.validAt(a, v, (try kit.memTree(a, try kit.edited(a, &fs, "p/b.c", "int c;\n"))).tree()));
    // A source read changed, a module changed, the build file changed: it does not.
    try t.expect(!try key.validAt(a, v, (try kit.memTree(a, try kit.edited(a, &fs, "p/a.c", "int z;\n"))).tree()));
    try t.expect(!try key.validAt(a, v, (try kit.memTree(a, try kit.edited(a, &fs, "defs.bzl", "X = 2\n"))).tree()));
    try t.expect(!try key.validAt(a, v, (try kit.memTree(a, try kit.edited(a, &fs, "p/RULES", "r(name = \"u\")\n"))).tree()));
    // A path that was missing and is there now: it does not.
    const more = fs ++ [_][2][]const u8{.{ "p/gone.c", "" }};
    try t.expect(!try key.validAt(a, v, (try kit.memTree(a, &more)).tree()));
}

test "validity: validAt and see give their answer or OutOfMemory at any allocation, in memory and over a directory (defect: an allocation failure taken for a changed tree)" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.writeFiles(tmp.dir, &.{ .{ "p/a.c", "int a;\n" }, .{ "p/d/x.txt", "x" }, .{ "p/d/y/z.txt", "zz" } });
    const Run = struct {
        fn run(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
            const m = try memOf(a);
            // A directory reads the bytes of a file, through the allocator, for the package's call and for the key's read alike.
            var dt = tree.DirTree.init(dir);
            for ([_]tree.Tree{ m.tree(), dt.tree() }) |at| {
                const v: key.Validity = .{
                    .package = &.{.{ .op = .read, .path = "p/a.c", .seen = .{ .digest = tree.sha256("int a;\n") } }},
                    .reads = &.{ .{ .path = "p/d", .seen = try validity.see(a, at, "p/d") }, .{ .path = "p/a.c", .seen = .{ .file = tree.sha256("int a;\n") } } },
                };
                const holds = try key.validAt(a, v, at);
                if (!refused) try t.expect(holds);
            }
        }
    };
    try kit.sweepRuns(tmp.dir, Run.run);
}
