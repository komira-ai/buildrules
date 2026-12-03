//! `MemTree`: a tree held in memory, a map of paths to files, directories and symlinks, for the tests. It answers every call as a
//! directory holding the same entries would (dir_tree.zig), and it knows the digest of each of its files.

const std = @import("std");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;
const Stat = module.Stat;

pub const MemTree = struct {
    /// Where the tree's paths, bytes and maps live: meant to be an arena that outlives the tree.
    a: Allocator,
    /// Every path of the tree, the root (`""`) included.
    nodes: std.StringHashMapUnmanaged(Node) = .empty,

    const Node = union(enum) {
        file: struct { bytes: []const u8, digest: module.Digest },
        /// The names of the directory's entries, in the order they were added.
        directory: std.ArrayList([]const u8),
        /// The target, kept as written; the tree never follows it.
        symlink: []const u8,
    };

    /// `add`, `addFile`, `addDir` and `addSymlink` fail with `PathTaken` when the path is in the tree already, or a part above it is in
    /// the tree as something other than a directory.
    pub const AddError = error{ OutOfMemory, PathTaken };

    /// An empty tree: its root directory and nothing in it.
    pub fn init(a: Allocator) Allocator.Error!MemTree {
        var self: MemTree = .{ .a = a };
        try self.nodes.put(a, "", .{ .directory = .empty });
        return self;
    }

    pub fn tree(self: *MemTree) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    /// Adds the file `path` (a path of the tree, `tree.checkPath`) holding `bytes`, and each directory above it that is not there yet.
    pub fn addFile(self: *MemTree, path: []const u8, bytes: []const u8) AddError!void {
        return self.add(path, .{ .file = .{ .bytes = try self.a.dupe(u8, bytes), .digest = module.sha256(bytes) } });
    }

    /// Adds the empty directory `path`, and each directory above it that is not there yet.
    pub fn addDir(self: *MemTree, path: []const u8) AddError!void {
        return self.add(path, .{ .directory = .empty });
    }

    /// Adds the symlink `path` to `target`, and each directory above it that is not there yet.
    pub fn addSymlink(self: *MemTree, path: []const u8, target: []const u8) AddError!void {
        return self.add(path, .{ .symlink = try self.a.dupe(u8, target) });
    }

    fn add(self: *MemTree, path: []const u8, node: Node) AddError!void {
        const slash = std.mem.lastIndexOfScalar(u8, path, '/');
        const parent = if (slash) |i| path[0..i] else "";
        const key = try self.a.dupe(u8, path);
        const name = if (slash) |i| key[i + 1 ..] else key;
        try self.makeDirectory(parent);
        const slot = try self.nodes.getOrPut(self.a, key);
        if (slot.found_existing) return error.PathTaken;
        slot.value_ptr.* = node;
        // Looked up after the insertion, which may have moved the map's values; makeDirectory made it a directory.
        try self.nodes.getPtr(parent).?.directory.append(self.a, name);
    }

    /// Makes the directory `path`, and each directory above it, unless it is in the tree already as a directory.
    fn makeDirectory(self: *MemTree, path: []const u8) AddError!void {
        const node = self.nodes.get(path) orelse return self.add(path, .{ .directory = .empty });
        if (node != .directory) return error.PathTaken;
    }

    /// The stat of `path`; null when it is not in the tree (`tree.Lstat`).
    fn lstat(ptr: *anyopaque, _: Allocator, path: []const u8, _: *Failure) Error!?Stat {
        const self: *MemTree = @ptrCast(@alignCast(ptr));
        const node = self.nodes.get(path) orelse return null;
        return statOf(node);
    }

    fn statOf(node: Node) Stat {
        return switch (node) {
            .file => |f| .{ .kind = .file, .size = f.bytes.len },
            .directory => .{ .kind = .directory, .size = 0 },
            .symlink => |target| .{ .kind = .symlink, .size = target.len },
        };
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *MemTree = @ptrCast(@alignCast(ptr));
        try module.requireFile(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        return a.dupe(u8, self.nodes.get(path).?.file.bytes);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *MemTree = @ptrCast(@alignCast(ptr));
        try module.requireDirectory(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        const names = self.nodes.get(path).?.directory.items;
        const entries = try a.alloc(module.Entry, names.len);
        for (names, entries) |name, *e| {
            const s = statOf(self.nodes.get(try module.join(a, path, name)).?);
            e.* = .{ .name = try a.dupe(u8, name), .kind = s.kind, .size = s.size };
        }
        module.sortEntries(entries);
        return entries;
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!Stat {
        const self: *MemTree = @ptrCast(@alignCast(ptr));
        return module.resolve(self, lstat, a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?module.Digest {
        const self: *MemTree = @ptrCast(@alignCast(ptr));
        try module.requireFile(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        return self.nodes.get(path).?.file.digest;
    }
};
