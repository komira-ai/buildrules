// SPDX-License-Identifier: Apache-2.0
//! The files of a bundle directory: every regular file below it with its bytes, and every directory, each by its path relative to the
//! bundle (`/` between parts), sorted byte-wise so nothing depends on the order the file system lists them in.
//!
//! A bundle holds files and directories only: a symbolic link, or any other kind of entry, makes the tree unreadable, as does a file
//! larger than `max_file` or one that cannot be opened or read.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The largest file a bundle may hold.
pub const max_file: usize = 64 << 20;

pub const File = struct { path: []const u8, bytes: []const u8 };

pub const Tree = struct {
    /// Sorted by path.
    files: []const File,
    /// Sorted; the bundle directory itself is not among them.
    dirs: []const []const u8,

    /// The bytes of the file at `path`, or null when the tree has no such file.
    pub fn get(self: Tree, path: []const u8) ?[]const u8 {
        const i = std.sort.binarySearch(File, self.files, path, cmpFile) orelse return null;
        return self.files[i].bytes;
    }

    /// Whether `path` is a directory of the tree.
    pub fn isDir(self: Tree, path: []const u8) bool {
        return std.sort.binarySearch([]const u8, self.dirs, path, cmpPath) != null;
    }
};

fn cmpFile(key: []const u8, f: File) std.math.Order {
    return std.mem.order(u8, key, f.path);
}

fn cmpPath(key: []const u8, p: []const u8) std.math.Order {
    return std.mem.order(u8, key, p);
}

fn fileBefore(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

fn pathBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub const Read = union(enum) { tree: Tree, unreadable: []const u8 };

/// The tree of `dir` (opened with `.iterate = true`); `name` is how the reason a tree cannot be read names the directory.
pub fn read(alloc: Allocator, dir: std.fs.Dir, name: []const u8) Allocator.Error!Read {
    return readAtMost(alloc, dir, name, max_file);
}

/// `read`, with the bound `max` in place of `max_file`.
pub fn readAtMost(alloc: Allocator, dir: std.fs.Dir, name: []const u8, max: usize) Allocator.Error!Read {
    var files: std.ArrayList(File) = .empty;
    var dirs: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(alloc);
    while (true) {
        const e = walker.next() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .unreadable = try std.fmt.allocPrint(alloc, "cannot list {s}: {s}", .{ name, @errorName(err) }) },
        } orelse break;
        const path = try alloc.dupe(u8, e.path);
        switch (e.kind) {
            .directory => try dirs.append(alloc, path),
            .file => {
                const bytes = dir.readFileAlloc(alloc, path, max) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return .{ .unreadable = try std.fmt.allocPrint(alloc, "cannot read {s}/{s}: {s}", .{ name, path, @errorName(err) }) },
                };
                try files.append(alloc, .{ .path = path, .bytes = bytes });
            },
            else => return .{ .unreadable = try std.fmt.allocPrint(alloc, "{s}/{s} is a {s}; a bundle holds files and directories", .{ name, path, @tagName(e.kind) }) },
        }
    }
    std.mem.sort(File, files.items, {}, fileBefore);
    std.mem.sort([]const u8, dirs.items, {}, pathBefore);
    return .{ .tree = .{ .files = files.items, .dirs = dirs.items } };
}
