//! The overlay (overlay.zig): a path at or below `.external/<cell>` of a mounted cell is answered by that cell's tree, `.external` is the
//! directory of the mounted cells, and every other path is the repository's. A recording over it keeps the path as the repository names
//! it, and a mounted tree that refuses its files refuses them through the overlay.

const std = @import("std");
const tree = @import("tree.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The repository, and two cells' trees: `prelude` and `zeta`.
const Fixture = struct {
    repository: tree.MemTree,
    prelude: tree.MemTree,
    zeta: tree.MemTree,
    mounts: [2]tree.loader.Mount,
    overlay: tree.Overlay,

    fn init(f: *Fixture, a: Allocator) !void {
        f.repository = try tree.MemTree.init(a);
        try f.repository.addFile("RULES.toml", "root\n");
        try f.repository.addFile("app/BUCK", "app\n");
        try f.repository.addFile(".externalx/y", "y\n");
        f.prelude = try tree.MemTree.init(a);
        try f.prelude.addFile("os/BUCK", "os\n");
        try f.prelude.addFile("os/sub/BUCK", "sub\n");
        try f.prelude.addFile("prelude.bzl", "p\n");
        f.zeta = try tree.MemTree.init(a);
        try f.zeta.addFile("z.bzl", "z\n");
        f.mounts = .{ .{ .cell = "zeta", .tree = f.zeta.tree() }, .{ .cell = "prelude", .tree = f.prelude.tree() } };
        f.overlay = tree.Overlay.init(f.repository.tree(), &f.mounts);
    }
};

fn expectCall(a: Allocator, f: *Fixture, op: kit.Op, path: []const u8, want: []const u8) !void {
    try t.expectEqualStrings(want, try kit.call(a, f.overlay.tree(), op, path));
}

test "overlay: a path below a mounted cell's mount point is that cell's file, and the repository's paths are the repository's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    try expectCall(a, &f, .read, ".external/prelude/os/BUCK", "read ok os\n");
    try expectCall(a, &f, .read, ".external/zeta/z.bzl", "read ok z\n");
    try expectCall(a, &f, .read, "app/BUCK", "read ok app\n");
    try expectCall(a, &f, .list, ".external/prelude", "list ok os directory 0, prelude.bzl file 2");
    try expectCall(a, &f, .list, ".external/prelude/os", "list ok BUCK file 3, sub directory 0");
    try expectCall(a, &f, .stat, ".external/prelude/os/sub/BUCK", "stat ok file 4");
    try expectCall(a, &f, .stat, ".external/prelude", "stat ok directory 0");
    try expectCall(a, &f, .digest, ".external/prelude/prelude.bzl", try std.mem.concat(a, u8, &.{ "digest ok ", try kit.hex(a, &tree.sha256("p\n")) }));
    try expectCall(a, &f, .digest, "app/BUCK", try std.mem.concat(a, u8, &.{ "digest ok ", try kit.hex(a, &tree.sha256("app\n")) }));
}

test "overlay: a name that only starts with the mount point, and a cell that is not mounted, are paths of the repository" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    try expectCall(a, &f, .read, ".externalx/y", "read ok y\n");
    try expectCall(a, &f, .read, ".external/absent/x", "read failed not_found: `.external/absent/x` does not exist in the tree");
    try expectCall(a, &f, .read, ".external/prelude/missing.bzl", "read failed not_found: `missing.bzl` does not exist in the tree");
    // The root listing of the repository does not show the mount point.
    try expectCall(a, &f, .list, "", "list ok .externalx directory 0, RULES.toml file 5, app directory 0");
}

test "overlay: the mount point is a directory that lists the mounted cells sorted by name, and is not a file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    try expectCall(a, &f, .list, ".external", "list ok prelude directory 0, zeta directory 0");
    try expectCall(a, &f, .stat, ".external", "stat ok directory 0");
    try expectCall(a, &f, .read, ".external", "read failed not_file: `.external` is a directory, not a file");
    try expectCall(a, &f, .digest, ".external", "digest failed not_file: `.external` is a directory, not a file");
}

test "overlay: a recording over it keeps each read at the repository's path, and a path it refuses is not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var rec = tree.Recording.init(a, f.overlay.tree());
    var failure: tree.Failure = .{};
    _ = try rec.tree().read(a, ".external/prelude/os/BUCK", &failure);
    _ = try rec.tree().list(a, ".external/prelude/os", &failure);
    try t.expectError(error.TreeFailed, rec.tree().read(a, ".external/prelude/../x", &failure));
    try t.expectEqual(@as(usize, 2), rec.records.items.len);
    try t.expectEqualStrings(".external/prelude/os/BUCK", rec.records.items[0].path);
    try t.expectEqualSlices(u8, &tree.sha256("os\n"), &rec.records.items[0].seen.digest);
    try t.expectEqualStrings(".external/prelude/os", rec.records.items[1].path);
}

fn listMountPoint(f: *Fixture, a: Allocator) !void {
    _ = try kit.call(a, f.overlay.tree(), .list, ".external");
}

test "overlay: every allocation of a listing of the mount point failing is an error, not a wrong answer" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: Fixture = undefined;
    try f.init(arena.allocator());
    try kit.everyAllocationFails(&f, listMountPoint);
}
