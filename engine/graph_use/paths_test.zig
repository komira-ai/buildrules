//! paths.zig: the state of a path as the `files` table keeps it, read through a tree (a directory, a file, a file the tree knows no digest of,
//! a symlink, another kind of file, a path that is not there, a path the tree refuses), the tree a run reads, and the reader of a delta, which
//! answers a path no edit touches from the base graph's row and reads every other.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const bg = @import("buck2_graph");
const edits = @import("edits.zig");
const kit = @import("kit_test.zig");
const paths = @import("paths.zig");
const fb = bg.from_buck2;
const gt = bg.tables;
const table = bg.graph.table;
const t = std.testing;

/// A tree of which every path is of one kind; every read answers the same bytes.
const Probe = struct {
    kind: tree.Kind,
    size: u64 = 7,
    /// What `digest` answers; null: the tree holds no digest of the file.
    known: ?tree.Digest = null,
    bytes: []const u8 = "bytes\n",
    /// The class the stat of each path fails with; null: it does not fail.
    refuse: ?tree.Class = null,
    /// How many times a file was read.
    reads: usize = 0,

    fn asTree(self: *Probe) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = readFn, .list = listFn, .stat = statFn, .digest = digestFn };

    fn readFn(ptr: *anyopaque, a: Allocator, _: []const u8, _: *tree.Failure) tree.Error![]const u8 {
        const self: *Probe = @ptrCast(@alignCast(ptr));
        self.reads += 1;
        return a.dupe(u8, self.bytes);
    }

    fn listFn(_: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        return tree.fail(a, failure, .unreadable, path, &.{"not listed"});
    }

    fn statFn(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *Probe = @ptrCast(@alignCast(ptr));
        if (self.refuse) |class| return tree.fail(a, failure, class, path, &.{"refused by the test"});
        return .{ .kind = self.kind, .size = self.size };
    }

    fn digestFn(ptr: *anyopaque, _: Allocator, _: []const u8, _: *tree.Failure) tree.Error!?tree.Digest {
        const self: *Probe = @ptrCast(@alignCast(ptr));
        return self.known;
    }
};

/// The state `Reader` reads of `path` in the tree `p`.
fn stateIn(p: *Probe, path: []const u8, problem: *fb.Problem) !fb.PathState {
    var r: paths.Reader = .{ .t = p.asTree(), .problem = problem };
    return r.read(t.allocator, path);
}

const zero: [32]u8 = @splat(0);

test "paths: a directory, a file, a file with no digest known, a symlink and another kind of file are each the state the table keeps" {
    var problem: fb.Problem = .{};
    var dir: Probe = .{ .kind = .directory };
    const d = try stateIn(&dir, "a", &problem);
    try t.expectEqual(gt.FileState.directory, d.state);
    try t.expectEqualSlices(u8, &zero, &d.sha256);
    try t.expectEqual(@as(usize, 0), dir.reads);

    // The digest the tree holds is the file's: the file is not read.
    const known = tree.sha256("known\n");
    var held: Probe = .{ .kind = .file, .known = known };
    const h = try stateIn(&held, "a", &problem);
    try t.expectEqual(gt.FileState.file, h.state);
    try t.expectEqualSlices(u8, &known, &h.sha256);
    try t.expectEqual(@as(usize, 0), held.reads);

    // A tree that holds none: the SHA-256 of what is read.
    var plain: Probe = .{ .kind = .file };
    const f = try stateIn(&plain, "a", &problem);
    try t.expectEqual(gt.FileState.file, f.state);
    try t.expectEqualSlices(u8, &tree.sha256("bytes\n"), &f.sha256);
    try t.expectEqual(@as(usize, 1), plain.reads);

    // A symlink and another kind of file are files, of the digest of their stat: their kind and size.
    var link: Probe = .{ .kind = .symlink, .size = 9 };
    const l = try stateIn(&link, "a", &problem);
    try t.expectEqual(gt.FileState.file, l.state);
    try t.expectEqualSlices(u8, &tree.statDigest(.{ .kind = .symlink, .size = 9 }), &l.sha256);
    var other: Probe = .{ .kind = .other, .size = 9 };
    const o = try stateIn(&other, "a", &problem);
    try t.expectEqualSlices(u8, &tree.statDigest(.{ .kind = .other, .size = 9 }), &o.sha256);
    try t.expect(!std.mem.eql(u8, &l.sha256, &o.sha256));
    try t.expectEqual(@as(usize, 0), link.reads + other.reads);
}

test "paths: a path that is not there, below a file or through a symlink is absent, and any other failure is refused with the path and the reason" {
    var problem: fb.Problem = .{};
    for ([_]tree.Class{ .not_found, .not_directory, .symlink }) |class| {
        var p: Probe = .{ .kind = .file, .refuse = class };
        const s = try stateIn(&p, "a/b", &problem);
        try t.expectEqual(gt.FileState.absent, s.state);
        try t.expectEqualSlices(u8, &zero, &s.sha256);
    }
    var refused: Probe = .{ .kind = .file, .refuse = .unreadable };
    try t.expectError(error.PathFailed, stateIn(&refused, "a/b", &problem));
    try t.expectEqualStrings("cannot read `a/b`: refused by the test", problem.text());

    // The room a refusal has is `fb.Problem`'s: a longer message is cut.
    const long = try t.allocator.alloc(u8, 3 * problem.buf.len);
    defer t.allocator.free(long);
    @memset(long, 'x');
    try t.expectError(error.PathFailed, stateIn(&refused, long, &problem));
    try t.expectEqual(problem.buf.len, problem.text().len);
    try t.expect(std.mem.startsWith(u8, problem.text(), "cannot read `xxx"));
}

test "paths: a read that runs out of memory is out of memory, not a state" {
    var problem: fb.Problem = .{};
    var p: Probe = .{ .kind = .file };
    var r: paths.Reader = .{ .t = p.asTree(), .problem = &problem };
    try t.expectError(error.OutOfMemory, r.read(t.failing_allocator, "a"));
    // Through the function the reader hands out.
    const via = r.paths();
    try t.expectError(error.OutOfMemory, via.state(via.ctx, t.failing_allocator, "a"));
    const state = try via.state(via.ctx, t.allocator, "a");
    try t.expectEqual(gt.FileState.file, state.state);
}

test "paths: the tree a run reads is the repository with each external cell below the mount point, and the repository when there is none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try tree.MemTree.init(a);
    try repo.addFile("a.c", "repo\n");
    var ext = try tree.MemTree.init(a);
    try ext.addFile("defs.bzl", "ext\n");

    const bare = try paths.mounted(a, repo.tree(), &.{});
    try t.expectEqual(repo.tree().ptr, bare.ptr);

    const mounts = [_]tree.loader.Mount{.{ .cell = "ext", .tree = ext.tree() }};
    const over = try paths.mounted(a, repo.tree(), &mounts);
    var tf: tree.Failure = .{};
    try t.expectEqualStrings("repo\n", try over.read(a, "a.c", &tf));
    const below = try std.mem.concat(a, u8, &.{ labels.cells.external_mount, "/ext/defs.bzl" });
    try t.expectEqualStrings("ext\n", try over.read(a, below, &tf));
}

/// A `files` row of `path`: its state, and a digest of the byte `fill`. The row has an owner, so that decoding it allocates.
fn rowOf(a: Allocator, path: []const u8, state: gt.FileState, fill: u8) !table.Entry {
    const value = try gt.encodeFile(a, .{ .path = path, .owners = &.{"root//p:owner"}, .language = "", .state = state, .sha256 = @splat(fill), .symbols = 0 });
    return .{ .key = try a.dupe(u8, &table.keys.h64(path)), .value = value };
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

test "paths: a delta answers a path no edit touches from the base graph's row, and reads every other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try tree.MemTree.init(a);
    try repo.addFile("held.c", "held now\n");
    try repo.addFile("edited.c", "edited now\n");
    try repo.addFile("collided.c", "collided now\n");
    try repo.addFile("corrupt.c", "corrupt now\n");
    try repo.addFile("new.c", "new now\n");
    // The base's rows: each says the path is absent, which the tree does not.
    var rows = [_]table.Entry{
        try rowOf(a, "held.c", .absent, 1),
        try rowOf(a, "edited.c", .absent, 2),
        // The row of `collided.c`'s key holds the row of another path: two paths with one h64.
        .{ .key = try a.dupe(u8, &table.keys.h64("collided.c")), .value = (try rowOf(a, "other.c", .absent, 3)).value },
        // And the row of `corrupt.c`'s key holds no row.
        .{ .key = try a.dupe(u8, &table.keys.h64("corrupt.c")), .value = "\xff" },
    };
    std.mem.sort(table.Entry, &rows, {}, lessEntry);
    var set = try edits.Edits.init(a, &.{"edited.c"});
    var problem: fb.Problem = .{};
    var d: paths.Delta = .{ .reader = .{ .t = repo.tree(), .problem = &problem }, .edits = &set, .files = &rows };
    const p = d.paths();

    // Held: the row's state, from no read of the tree (the tree does hold a file there).
    const held = try p.state(p.ctx, t.allocator, "held.c");
    try t.expectEqual(gt.FileState.absent, held.state);
    try t.expectEqualSlices(u8, &@as([32]u8, @splat(1)), &held.sha256);
    // Edited: the tree's.
    const edited = try p.state(p.ctx, t.allocator, "edited.c");
    try t.expectEqual(gt.FileState.file, edited.state);
    try t.expectEqualSlices(u8, &tree.sha256("edited now\n"), &edited.sha256);
    // A row of another path, a row that does not decode and no row at all: the tree's.
    for ([_][]const u8{ "collided.c", "corrupt.c", "new.c" }) |path| {
        const s = try p.state(p.ctx, t.allocator, path);
        try t.expectEqual(gt.FileState.file, s.state);
    }
    // A path below no edit that is not in the tree, with no row, is absent.
    try t.expectEqual(gt.FileState.absent, (try p.state(p.ctx, t.allocator, "nowhere.c")).state);
    // A row that cannot be decoded for lack of memory is out of memory.
    try t.expectError(error.OutOfMemory, p.state(p.ctx, t.failing_allocator, "held.c"));
}
