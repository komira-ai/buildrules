//! How `buildrules convert` lists a directory and reads, writes and removes a file (`Fs`). The command is given one; `Fs.real` is the
//! file system's, and tests give one that fails where they say, so that every failure the command answers is one a test makes.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// An entry of a directory, as its listing gives it: a symbolic link is a link, not what it points at.
pub const Entry = struct { name: []const u8, kind: std.fs.File.Kind };

pub const Fs = struct {
    ctx: ?*anyopaque = null,
    /// The entries of the directory `path`, made in `a`. A `path` that is a symbolic link is refused (`NotDir`, as the link is not opened), not followed.
    list: *const fn (ctx: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const Entry = listReal,
    /// The whole of the file `path`, made in `a`.
    read: *const fn (ctx: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const u8 = readReal,
    /// Creates the file `path`, which must not exist, holding `bytes`; on a failure it leaves no file it created.
    write: *const fn (ctx: ?*anyopaque, dir: std.fs.Dir, path: []const u8, bytes: []const u8) anyerror!void = writeReal,
    remove: *const fn (ctx: ?*anyopaque, dir: std.fs.Dir, path: []const u8) anyerror!void = removeReal,

    pub const real: Fs = .{};
};

fn listReal(_: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const Entry {
    var d = try dir.openDir(path, .{ .iterate = true, .no_follow = true });
    defer d.close();
    var entries: std.ArrayList(Entry) = .empty;
    var it = d.iterate();
    // The iterator's name lives until its next entry: each is copied.
    while (try it.next()) |e| try entries.append(a, .{ .name = try a.dupe(u8, e.name), .kind = e.kind });
    return entries.items;
}

fn readReal(_: ?*anyopaque, a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const u8 {
    return dir.readFileAlloc(a, path, std.math.maxInt(usize));
}

fn writeReal(_: ?*anyopaque, dir: std.fs.Dir, path: []const u8, bytes: []const u8) anyerror!void {
    const file = try dir.createFile(path, .{ .exclusive = true });
    defer file.close();
    errdefer dir.deleteFile(path) catch {};
    try file.writeAll(bytes);
}

fn removeReal(_: ?*anyopaque, dir: std.fs.Dir, path: []const u8) anyerror!void {
    return dir.deleteFile(path);
}
