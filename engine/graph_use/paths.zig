//! The state of each path a target names, as the `files` table keeps it (graphstore's `from_buck2.Paths`), read through a tree.
//!
//! `Reader` reads a path of the tree (`mounted` is the tree a run reads: the repository with each external cell at its mount point): a
//! directory is `directory`; a file is `file` with the digest the tree knows of it, else the SHA-256 of what `read` gives; a path that
//! is not there, a path below a file and a path that runs through a symlink are `absent` (the tree follows no symlink, so nothing is
//! at such a path); a symlink, a FIFO, a socket or a device is `file` with the digest of its stat (engine/tree's `statDigest`: its kind and
//! size), the digest engine/key keeps of a read of one. Any other failure of the tree (an unreadable path, a path the tree refuses) is
//! refused: `fb.Problem` says which path and why, and the call answers `error.PathFailed`.
//!
//! `Delta` is the reader of a delta: a path that no edit touches (engine/graph_use's `Edits.affects`) is answered by the row the base
//! graph's `files` table holds for it, with no read of the tree; any other path is read as `Reader` reads it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const bg = @import("buck2_graph");
const base = @import("base.zig");
const edit = @import("edits.zig");
const fb = bg.from_buck2;
const gt = bg.tables;
const table = bg.graph.table;

/// What `state` answers for a path of the tree it cannot read.
pub const PathFailed = error{PathFailed};

/// The tree a run reads: `repository` with the tree of each of `external` mounted where the repository's cells mount it (engine/tree's
/// `Overlay`); `repository` itself when there is none.
pub fn mounted(a: Allocator, repository: tree.Tree, external: []const tree.loader.Mount) Allocator.Error!tree.Tree {
    if (external.len == 0) return repository;
    const overlay = try a.create(tree.Overlay);
    overlay.* = tree.Overlay.init(repository, external);
    return overlay.tree();
}

pub const Reader = struct {
    t: tree.Tree,
    /// Where a refusal says what it refused (the one `from_buck2.rows` is given, so that its caller reads both the same way).
    problem: *fb.Problem,

    pub fn paths(r: *Reader) fb.Paths {
        return .{ .ctx = r, .state = stateOf };
    }

    fn stateOf(ctx: *anyopaque, gpa: Allocator, path: []const u8) anyerror!fb.PathState {
        const r: *Reader = @ptrCast(@alignCast(ctx));
        return r.read(gpa, path);
    }

    /// The state of `path` in the tree (the file comment). The reads are made in an arena over `gpa`, freed before it returns.
    pub fn read(r: *Reader, gpa: Allocator, path: []const u8) (Allocator.Error || PathFailed)!fb.PathState {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        var tf: tree.Failure = .{};
        return look(r.t, arena.allocator(), path, &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => switch (tf.class) {
                .not_found, .not_directory, .symlink => return .{ .state = .absent, .sha256 = @splat(0) },
                else => return r.fail(path, tf.message),
            },
        };
    }

    /// Says what was refused, in the room `fb.Problem` has (a message longer than it is cut), and answers `error.PathFailed`.
    fn fail(r: *Reader, path: []const u8, message: []const u8) PathFailed {
        var w = std.Io.Writer.fixed(&r.problem.buf);
        w.print("cannot read `{s}`: {s}", .{ path, message }) catch {};
        r.problem.len = w.end;
        return error.PathFailed;
    }
};

fn look(t: tree.Tree, a: Allocator, path: []const u8, tf: *tree.Failure) tree.Error!fb.PathState {
    const st = try t.stat(a, path, tf);
    return switch (st.kind) {
        .directory => .{ .state = .directory, .sha256 = @splat(0) },
        .file => .{ .state = .file, .sha256 = try t.digest(a, path, tf) orelse tree.sha256(try t.read(a, path, tf)) },
        .symlink, .other => .{ .state = .file, .sha256 = tree.statDigest(st) },
    };
}

pub const Delta = struct {
    reader: Reader,
    edits: *const edit.Edits,
    /// The base graph's `files` rows, sorted by key.
    files: []const table.Entry,

    pub fn paths(d: *Delta) fb.Paths {
        return .{ .ctx = d, .state = stateOf };
    }

    fn stateOf(ctx: *anyopaque, gpa: Allocator, path: []const u8) anyerror!fb.PathState {
        const d: *Delta = @ptrCast(@alignCast(ctx));
        if (!d.edits.affects(path)) {
            if (try d.held(gpa, path)) |s| return s;
        }
        return d.reader.read(gpa, path);
    }

    /// The state the base's row of `path` holds; null when the base has no row of it, the row is of another path (two paths with one h64)
    /// or the row cannot be read.
    fn held(d: *const Delta, gpa: Allocator, path: []const u8) Allocator.Error!?fb.PathState {
        const row = base.find(d.files, &table.keys.h64(path)) orelse return null;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const f = gt.decodeFile(arena.allocator(), row.value) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnknownRowVersion, error.BadRow => return null,
        };
        if (!std.mem.eql(u8, f.path, path)) return null;
        return .{ .state = f.state, .sha256 = f.sha256 };
    }
};
