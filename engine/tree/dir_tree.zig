//! `DirTree`: a tree that is a directory of this machine, for the tests and the local runner. The one file of engine/, outside the
//! tests, that calls the operating system's file functions (//ci:engine_names_check).
//!
//! It never follows a symlink: each directory above a path and the path itself are stat-ed without following one (`tree.resolve`),
//! before the path is opened, read or listed. The tree is read-only and read by one process, so a path changing between the stat and
//! the open is not guarded against. A digest is never known without reading the file: `digest` answers null for a file.
//!
//! An error of the operating system fails the call with class `unreadable` and the error's name (`cannot read `x`: AccessDenied`).

const std = @import("std");
const module = @import("tree.zig");
const posix = std.posix;
const Allocator = std.mem.Allocator;
const Error = module.Error;
const Failure = module.Failure;
const Stat = module.Stat;

pub const DirTree = struct {
    /// The directory at the root of the tree, opened by the caller, who closes it after the tree's last call.
    root: std.fs.Dir,

    pub fn init(root: std.fs.Dir) DirTree {
        return .{ .root = root };
    }

    pub fn tree(self: *DirTree) module.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: module.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    /// The stat of `path` without following a symlink; null when it does not exist (`tree.Lstat`).
    fn lstat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?Stat {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        return statAt(a, failure, self.root.fd, dot(path), path);
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        try module.requireFile(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        return self.root.readFileAlloc(a, path, std.math.maxInt(usize)) catch |e| return osFail(a, failure, path, e);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        try module.requireDirectory(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        var dir = self.root.openDir(dot(path), .{ .iterate = true, .no_follow = true }) catch |e| return osFail(a, failure, path, e);
        defer dir.close();
        var entries: std.ArrayList(module.Entry) = .empty;
        var it = dir.iterate();
        while (it.next() catch |e| return osFail(a, failure, path, e)) |entry| {
            const name = try a.dupe(u8, entry.name);
            // An entry removed since the directory was read is left out, as a listing taken a moment later would.
            const s = try statAt(a, failure, dir.fd, name, try module.join(a, path, name)) orelse continue;
            try entries.append(a, .{ .name = name, .kind = s.kind, .size = s.size });
        }
        module.sortEntries(entries.items);
        return entries.items;
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!Stat {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        return module.resolve(self, lstat, a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?module.Digest {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        try module.requireFile(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        return null;
    }
};

/// `.` for the root, the path otherwise: what the operating system's calls take.
fn dot(path: []const u8) []const u8 {
    return if (path.len == 0) "." else path;
}

/// The stat of `name` in the directory `fd`, not following a symlink; null when it does not exist. `path` is its path in the tree, for
/// the message.
fn statAt(a: Allocator, failure: *Failure, fd: posix.fd_t, name: []const u8, path: []const u8) Error!?Stat {
    const st = posix.fstatat(fd, name, posix.AT.SYMLINK_NOFOLLOW) catch |e| {
        if (e == error.FileNotFound) return null;
        return osFail(a, failure, path, e);
    };
    const size: u64 = @intCast(st.size);
    if (posix.S.ISREG(st.mode)) return .{ .kind = .file, .size = size };
    if (posix.S.ISDIR(st.mode)) return .{ .kind = .directory, .size = 0 };
    if (posix.S.ISLNK(st.mode)) return .{ .kind = .symlink, .size = size };
    return .{ .kind = .other, .size = 0 };
}

fn osFail(a: Allocator, failure: *Failure, path: []const u8, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return module.fail(a, failure, .unreadable, path, &.{ "cannot read `", path, "`: ", @errorName(e) });
}
