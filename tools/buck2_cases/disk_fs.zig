//! The file system of the toolbox program (toolbox_main.zig) inside the Linux sandbox: engine/testdata/toolbox.zig's `Fs` over the real
//! files, paths relative to the working directory or absolute.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testdata = @import("testdata");
const toolbox = testdata.toolbox;

var no_state: u8 = 0;

pub fn fs() toolbox.Fs {
    return .{ .ctx = &no_state, .vtable = &vtable };
}

const vtable = toolbox.Fs.VTable{ .read = read, .write = write, .makePath = makePath, .symlink = symlink, .unlink = unlink };

fn read(_: *anyopaque, a: Allocator, path: []const u8) anyerror!toolbox.File {
    const st = std.fs.cwd().statFile(path) catch |e| return if (e == error.FileNotFound or e == error.NotDir) error.NotFound else e;
    if (st.kind == .directory) return error.IsDir;
    const f = try std.fs.cwd().openFile(path, .{});
    defer f.close();
    var buf: [4096]u8 = undefined;
    var r = f.reader(&buf);
    return .{ .bytes = try r.interface.allocRemaining(a, .unlimited), .mode = @intCast(st.mode & 0o7777) };
}

fn write(_: *anyopaque, path: []const u8, f: toolbox.File) anyerror!void {
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = f.bytes, .flags = .{ .mode = f.mode } });
}

fn makePath(_: *anyopaque, path: []const u8) anyerror!void {
    try std.fs.cwd().makePath(path);
}

fn symlink(_: *anyopaque, path: []const u8, text: []const u8) anyerror!void {
    try std.fs.cwd().symLink(text, path, .{});
}

fn unlink(_: *anyopaque, path: []const u8) anyerror!void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    // A path that is not a link is refused (`error.NotLink`): the launcher removes only the links it made.
    _ = try std.fs.cwd().readLink(path, &buf);
    return std.fs.cwd().deleteFile(path);
}
