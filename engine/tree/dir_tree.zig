//! `DirTree`: a tree that is a directory of this machine, for the tests, the local runner and the capture of a working tree. The one
//! file of engine/, outside the tests, that calls the operating system's file functions (//ci:engine_names_check).
//!
//! It never follows a symlink: each directory above a path and the path itself are stat-ed without following one (`tree.resolve`),
//! before the path is opened, read or listed. The tree is read-only and read by one process, so a path changing between the stat and
//! the open is not guarded against. A digest is never known without reading the file: `digest` answers null for a file.
//!
//! Besides the calls of a `Tree`, a `DirTree` answers what a capture of the directory keeps of a path (engine/client/capture.zig): its
//! mode bits, modification time and inode (`detail`, `listDetail`) and the target of a symlink (`readLink`).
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

    /// What `detail` answers of a path: its kind and size as `stat` gives them, and what the operating system keeps besides.
    pub const Detail = struct {
        kind: module.Kind,
        size: u64,
        /// The permission bits, with setuid, setgid and sticky.
        mode: u12,
        /// The modification time, in nanoseconds since the epoch.
        mtime: i128,
        inode: u64,
    };

    /// One entry of a directory with its detail.
    pub const Detailed = struct { name: []const u8, detail: Detail };

    /// A directory as `listDetail` answers it: its own detail and its entries.
    pub const Listing = struct { self: Detail, entries: []const Detailed };

    /// The detail of `path`, never following a symlink; it fails as `stat` does.
    pub fn detail(self: *DirTree, a: Allocator, path: []const u8, failure: *Failure) Error!Detail {
        try module.checkPath(a, path, failure);
        // `resolve` asks for the path itself last, so the detail kept is the path's.
        var last: Last = .{ .root = self.root };
        _ = try module.resolve(&last, Last.lstat, a, path, failure);
        return last.detail;
    }

    /// The directory `path`: its own detail and its entries with theirs, sorted by name (byte order). It fails as `list` does; an entry
    /// removed since the directory was read is left out, as a listing taken a moment later would.
    pub fn listDetail(self: *DirTree, a: Allocator, path: []const u8, failure: *Failure) Error!Listing {
        const own = try self.detail(a, path, failure);
        try module.requireDirectory(a, failure, path, .{ .kind = own.kind, .size = own.size });
        var dir = self.root.openDir(dot(path), .{ .iterate = true, .no_follow = true }) catch |e| return osFail(a, failure, path, e);
        defer dir.close();
        var entries: std.ArrayList(Detailed) = .empty;
        var it = dir.iterate();
        while (it.next() catch |e| return osFail(a, failure, path, e)) |entry| {
            const name = try a.dupe(u8, entry.name);
            const d = try detailAt(a, failure, dir.fd, name, try module.join(a, path, name)) orelse continue;
            try entries.append(a, .{ .name = name, .detail = d });
        }
        std.mem.sort(Detailed, entries.items, {}, byName);
        return .{ .self = own, .entries = entries.items };
    }

    /// The target of the symlink `path`, not followed. It fails as `stat` does, and with class `unreadable` for anything that is not a
    /// symlink.
    pub fn readLink(self: *DirTree, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        _ = try self.detail(a, path, failure);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const target = self.root.readLink(dot(path), &buf) catch |e| return osFail(a, failure, path, e);
        return a.dupe(u8, target);
    }

    /// The stat of `path` without following a symlink; null when it does not exist (`tree.Lstat`).
    fn lstat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?Stat {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        const d = try detailAt(a, failure, self.root.fd, dot(path), path) orelse return null;
        return .{ .kind = d.kind, .size = d.size };
    }

    /// The `tree.Lstat` of `detail`: the root, and the detail of the path it last answered.
    const Last = struct {
        root: std.fs.Dir,
        detail: Detail = undefined,

        fn lstat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error!?Stat {
            const last: *Last = @ptrCast(@alignCast(ptr));
            last.detail = try detailAt(a, failure, last.root.fd, dot(path), path) orelse return null;
            return .{ .kind = last.detail.kind, .size = last.detail.size };
        }
    };

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const u8 {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        try module.requireFile(a, failure, path, try module.resolve(self, lstat, a, path, failure));
        return self.root.readFileAlloc(a, path, std.math.maxInt(usize)) catch |e| return osFail(a, failure, path, e);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *Failure) Error![]const module.Entry {
        const self: *DirTree = @ptrCast(@alignCast(ptr));
        const listing = try self.listDetail(a, path, failure);
        const entries = try a.alloc(module.Entry, listing.entries.len);
        for (listing.entries, entries) |l, *e| e.* = .{ .name = l.name, .kind = l.detail.kind, .size = l.detail.size };
        return entries;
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

fn byName(_: void, x: DirTree.Detailed, y: DirTree.Detailed) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The detail of `name` in the directory `fd`, not following a symlink; null when it does not exist. `path` is its path in the tree,
/// for the message.
fn detailAt(a: Allocator, failure: *Failure, fd: posix.fd_t, name: []const u8, path: []const u8) Error!?DirTree.Detail {
    const st = posix.fstatat(fd, name, posix.AT.SYMLINK_NOFOLLOW) catch |e| {
        if (e == error.FileNotFound) return null;
        return osFail(a, failure, path, e);
    };
    const ts = st.mtime();
    var d: DirTree.Detail = .{
        .kind = .other,
        .size = 0,
        .mode = @truncate(st.mode & 0o7777),
        .mtime = @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec,
        .inode = st.ino,
    };
    if (posix.S.ISREG(st.mode)) d.kind = .file;
    if (posix.S.ISDIR(st.mode)) d.kind = .directory;
    if (posix.S.ISLNK(st.mode)) d.kind = .symlink;
    // The size of a file, the length of the target of a symlink, and 0 for anything else, as `Stat` gives it.
    if (d.kind == .file or d.kind == .symlink) d.size = @intCast(st.size);
    return d;
}

fn osFail(a: Allocator, failure: *Failure, path: []const u8, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return module.fail(a, failure, .unreadable, path, &.{ "cannot read `", path, "`: ", @errorName(e) });
}
