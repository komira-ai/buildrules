//! `Overlay`: the tree of a repository with the tree of each external cell mounted at the cell's path in the repository
//! (`.external/<cell>`, labels' `cells.external_mount`), so that one `Tree` reads the build file, the `glob()` listings and the sources of a
//! package of an external cell as it reads those of any other cell: by the cell's project path. The loader (loader.zig) reads a `load()` of an external cell
//! from the same mounts directly; the overlay is what the rest of an evaluation reads through.
//!
//! A call of a path at or below `.external/<cell>` of a mounted cell is answered by that cell's tree, at the rest of the path (the
//! root of the cell's tree for `.external/<cell>`); a failure of it names the path in the cell's tree. The path `.external` is a directory
//! of the overlay itself: it lists the mounted cells, sorted by name, each a directory. Every other path is answered by the repository's
//! tree, so a cell that is not mounted reads as a path of the repository, and the repository's own root listing is unchanged (the
//! mount point is not an entry of it, so a `glob()` of the root package never meets an external cell).

const std = @import("std");
const labels = @import("labels");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;

pub const Overlay = struct {
    /// The repository's tree.
    base: module.Tree,
    /// The tree of each external cell, by the cell's name.
    mounts: []const module.loader.Mount,

    pub fn init(base: module.Tree, mounts: []const module.loader.Mount) Overlay {
        return .{ .base = base, .mounts = mounts };
    }

    pub fn tree(self: *Overlay) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    /// Where a path is answered.
    const Route = union(enum) {
        /// By the repository's tree.
        base,
        /// By the tree of a mounted cell, at `path`.
        mounted: struct { tree: module.Tree, path: []const u8 },
        /// By the overlay: the directory of the mount points.
        mount_point,
    };

    fn route(self: *const Overlay, path: []const u8) Route {
        const point = labels.cells.external_mount;
        if (!std.mem.startsWith(u8, path, point)) return .base;
        if (path.len == point.len) return .mount_point;
        if (path[point.len] != '/') return .base;
        const below = path[point.len + 1 ..];
        const slash = std.mem.indexOfScalar(u8, below, '/');
        const cell = if (slash) |i| below[0..i] else below;
        for (self.mounts) |m| {
            if (std.mem.eql(u8, m.cell, cell)) return .{ .mounted = .{ .tree = m.tree, .path = if (slash) |i| below[i + 1 ..] else "" } };
        }
        return .base;
    }

    fn notFile(a: Allocator, failure: *Failure, path: []const u8) Error {
        return module.fail(a, failure, .not_file, path, &.{ "`", path, "` is a directory, not a file" });
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *Overlay = @ptrCast(@alignCast(ptr));
        switch (self.route(path)) {
            .base => return self.base.read(a, path, failure),
            .mounted => |m| return m.tree.read(a, m.path, failure),
            .mount_point => return notFile(a, failure, path),
        }
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *Overlay = @ptrCast(@alignCast(ptr));
        switch (self.route(path)) {
            .base => return self.base.list(a, path, failure),
            .mounted => |m| return m.tree.list(a, m.path, failure),
            .mount_point => {
                const out = try a.alloc(module.Entry, self.mounts.len);
                for (out, self.mounts) |*o, m| o.* = .{ .name = m.cell, .kind = .directory, .size = 0 };
                module.sortEntries(out);
                return out;
            },
        }
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!module.Stat {
        const self: *Overlay = @ptrCast(@alignCast(ptr));
        return switch (self.route(path)) {
            .base => self.base.stat(a, path, failure),
            .mounted => |m| m.tree.stat(a, m.path, failure),
            .mount_point => .{ .kind = .directory, .size = 0 },
        };
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?module.Digest {
        const self: *Overlay = @ptrCast(@alignCast(ptr));
        switch (self.route(path)) {
            .base => return self.base.digest(a, path, failure),
            .mounted => |m| return m.tree.digest(a, m.path, failure),
            .mount_point => return notFile(a, failure, path),
        }
    }
};
