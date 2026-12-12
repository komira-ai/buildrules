// SPDX-License-Identifier: Apache-2.0
//! The tarball of a skill's tree for the tests that give docsite a skill (check_dist_test.zig, check_skills_test.zig, dist_test.zig and
//! llms_dist_test.zig): `<name>/` and every directory and file of the tree below it, in byte order, mode 0755 for a
//! directory and 0644 for a file, owner 0, time 0, in a gzip member of stored blocks, as `skillbundle assemble` writes it
//! (tools/docs/README.md, "assemble"). It is written with the standard library's tar writer, not with the assembler's, and no tarball is
//! checked in: each test writes the ones it reads. Not a test of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A file of a tree, by its path below the tree.
pub const File = struct { path: []const u8, bytes: []const u8 };

/// An entry of the archive: a directory (no bytes) or a file.
const Entry = struct { path: []const u8, bytes: ?[]const u8 };

fn entryBefore(_: void, x: Entry, y: Entry) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

fn has(entries: []const Entry, path: []const u8) bool {
    for (entries) |e| if (std.mem.eql(u8, e.path, path)) return true;
    return false;
}

/// The tarball of the tree `files` of the skill `name`.
pub fn of(a: Allocator, name: []const u8, files: []const File) ![]u8 {
    var entries: std.ArrayList(Entry) = .empty;
    try entries.append(a, .{ .path = name, .bytes = null });
    for (files) |f| {
        const path = try std.mem.concat(a, u8, &.{ name, "/", f.path });
        for (path, 0..) |c, i| {
            if (c == '/' and i > name.len and !has(entries.items, path[0..i])) try entries.append(a, .{ .path = path[0..i], .bytes = null });
        }
        try entries.append(a, .{ .path = path, .bytes = f.bytes });
    }
    std.mem.sort(Entry, entries.items, {}, entryBefore);
    var buf = std.Io.Writer.Allocating.init(a);
    var w: std.tar.Writer = .{ .underlying_writer = &buf.writer };
    for (entries.items) |e| {
        if (e.bytes) |b| {
            try w.writeFileBytes(e.path, b, .{ .mode = 0o644, .mtime = 0 });
        } else {
            try w.writeDir(e.path, .{ .mode = 0o755, .mtime = 0 });
        }
    }
    try w.finishPedantically();
    return gzipStored(a, buf.written());
}

/// The tarball of the tree of the skill `name` among `files`, the files of a dist (each with a `path` and `bytes`): those under
/// `skills/<name>/`.
pub fn ofDist(a: Allocator, name: []const u8, files: anytype) ![]u8 {
    const prefix = try std.mem.concat(a, u8, &.{ "skills/", name, "/" });
    var tree: std.ArrayList(File) = .empty;
    for (files) |f| {
        if (std.mem.startsWith(u8, f.path, prefix)) try tree.append(a, .{ .path = f.path[prefix.len..], .bytes = f.bytes });
    }
    return of(a, name, tree.items);
}

/// `data` as a gzip member of stored (uncompressed) deflate blocks.
pub fn gzipStored(a: Allocator, data: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });
    var rest = data;
    while (true) {
        const n: u16 = @intCast(@min(rest.len, 0xffff));
        const last = n == rest.len;
        try out.append(a, if (last) 1 else 0);
        try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, n)));
        try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~n)));
        try out.appendSlice(a, rest[0..n]);
        rest = rest[n..];
        if (last) break;
    }
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, std.hash.Crc32.hash(data))));
    try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, @as(u32, @truncate(data.len)))));
    return out.items;
}
