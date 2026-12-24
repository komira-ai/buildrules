//! `--out DIR`: the outputs of the built targets copied out of where the runner put them, as `buck2 build --out` copies them. One output is
//! copied to DIR itself: a file becomes the file DIR, a directory's tree is copied into the directory DIR. More than one output is each
//! copied into the directory DIR under its own name, and two outputs of one name are refused before anything is copied. A copy adds and
//! replaces files and leaves what DIR already holds that the outputs do not (a caller that wants only the outputs starts from nothing).
//! `-` writes the bytes of the one output, a file, to standard output.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// An output to copy: the target it is of, and where the runner put it (relative to the working directory, or absolute).
pub const Item = struct { label: []const u8, path: []const u8 };

/// An output and where it goes.
pub const Copy = struct { label: []const u8, from: []const u8, to: []const u8 };

pub const Error = error{ OutOfMemory, Refused };

/// Where each of `items` goes for `--out dest`. A refusal is `error.Refused` with its message in `message`, made in `a`.
pub fn plan(a: Allocator, dest: []const u8, items: []const Item, message: *[]const u8) Error![]const Copy {
    if (items.len == 0) return refuse(a, message, "--out {s}: the targets have no outputs", .{dest});
    const out = try a.alloc(Copy, items.len);
    if (items.len == 1) {
        out[0] = .{ .label = items[0].label, .from = items[0].path, .to = dest };
        return out;
    }
    if (std.mem.eql(u8, dest, "-")) return refuse(a, message, "--out -: the targets have {d} outputs, and - takes one file", .{items.len});
    for (items, out, 0..) |item, *c, i| {
        const name = std.fs.path.basename(item.path);
        for (items[0..i]) |before| {
            if (std.mem.eql(u8, std.fs.path.basename(before.path), name)) return refuse(a, message, "--out {s}: two outputs are named {s}: {s} and {s}", .{ dest, name, before.path, item.path });
        }
        c.* = .{ .label = item.label, .from = item.path, .to = try std.fs.path.join(a, &.{ dest, name }) };
    }
    return out;
}

/// Copies the output `from` (a file or a directory) to `to`, both relative to `dir` or absolute, making the directories above `to`.
pub fn copy(a: Allocator, dir: std.fs.Dir, from: []const u8, to: []const u8) !void {
    var src = dir.openDir(from, .{ .iterate = true }) catch |e| switch (e) {
        error.NotDir => {
            if (std.fs.path.dirname(to)) |up| try dir.makePath(up);
            return dir.copyFile(from, dir, to, .{});
        },
        else => return e,
    };
    defer src.close();
    try dir.makePath(to);
    var dst = try dir.openDir(to, .{});
    defer dst.close();
    var walker = try src.walk(a);
    defer walker.deinit();
    while (try walker.next()) |entry| switch (entry.kind) {
        .directory => try dst.makePath(entry.path),
        .sym_link => {
            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const target = try src.readLink(entry.path, &buf);
            dst.deleteFile(entry.path) catch {};
            try dst.symLink(target, entry.path, .{});
        },
        else => try src.copyFile(entry.path, dst, entry.path, .{}),
    };
}

fn refuse(a: Allocator, message: *[]const u8, comptime fmt: []const u8, values: anytype) Error {
    message.* = std.fmt.allocPrint(a, fmt, values) catch return error.OutOfMemory;
    return error.Refused;
}
