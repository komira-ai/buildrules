// SPDX-License-Identifier: Apache-2.0
//! The tarball of a skill: a ustar archive in a gzip member, the same bytes for the same entries on every machine. Pure: no I/O.
//!
//! `archive` sorts the entries by path; each header has owner and group 0 (names `root`), modification time 0, mode 0755 for a directory
//! and an executable file and 0644 for any other file. A path longer than the 100-byte name field is split at a `/` into the 155-byte
//! prefix field and the name (`split`); a path no split fits is refused (`error.PathTooLong`), as is a path given twice. The archive ends
//! with two zero blocks.
//!
//! `gzip` writes deflate's stored blocks (RFC 1951, 3.2.4) in a gzip member (RFC 1952) whose header holds no time, no file name and the
//! operating system "unknown" (255): any gzip reader reads it, and nothing in it depends on the machine. The pinned Zig's library has
//! no deflate compressor (its `Compress` is not written yet), so nothing is compressed; a skill is a few small text files.
//!
//! `read` reads an archive back into its members: the tests unpack the tarball with it.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    /// Relative, `/` between its parts; a directory's path ends with `/`.
    path: []const u8,
    /// A file's bytes; empty for a directory.
    data: []const u8 = "",
    /// A file that is a program: mode 0755.
    exec: bool = false,
};

pub const Error = error{ PathTooLong, DuplicatePath } || Allocator.Error;

/// The prefix and name fields of `path`: `path` itself in the name when it fits 100 bytes, else split at the last `/` that leaves at most
/// 100 bytes after it and at most 155 before it; null when no `/` does.
pub fn split(path: []const u8) ?struct { prefix: []const u8, name: []const u8 } {
    if (path.len <= 100) return .{ .prefix = "", .name = path };
    var k = path.len;
    while (k > 0) {
        k -= 1;
        if (path[k] != '/' or k == path.len - 1) continue;
        if (path.len - k - 1 > 100) return null;
        if (k <= 155) return .{ .prefix = path[0..k], .name = path[k + 1 ..] };
    }
    return null;
}

fn lessThan(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

/// `n` in octal, `width - 1` digits with leading zeros, then a NUL, at `field`.
fn octal(buf: []u8, n: u64) void {
    var v = n;
    var k = buf.len - 1;
    buf[k] = 0;
    while (k > 0) {
        k -= 1;
        buf[k] = '0' + @as(u8, @intCast(v & 7));
        v >>= 3;
    }
}

fn header(e: Entry, prefix: []const u8, name: []const u8) [512]u8 {
    var h = [_]u8{0} ** 512;
    const dir = std.mem.endsWith(u8, e.path, "/");
    @memcpy(h[0..name.len], name);
    octal(h[100..108], if (dir or e.exec) 0o755 else 0o644);
    octal(h[108..116], 0);
    octal(h[116..124], 0);
    octal(h[124..136], e.data.len);
    octal(h[136..148], 0);
    h[156] = if (dir) '5' else '0';
    @memcpy(h[257..263], "ustar\x00");
    @memcpy(h[263..265], "00");
    @memcpy(h[265..269], "root");
    @memcpy(h[297..301], "root");
    octal(h[329..337], 0);
    octal(h[337..345], 0);
    @memcpy(h[345 .. 345 + prefix.len], prefix);
    // The checksum: the sum of the header's bytes with its own field as spaces, six octal digits, a NUL and a space.
    @memset(h[148..156], ' ');
    var sum: u64 = 0;
    for (h) |c| sum += c;
    octal(h[148..155], sum);
    h[155] = ' ';
    return h;
}

/// The ustar archive of `entries`, in path order.
pub fn archive(a: Allocator, entries: []const Entry) Error![]u8 {
    const sorted = try a.dupe(Entry, entries);
    std.mem.sort(Entry, sorted, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    for (sorted, 0..) |e, i| {
        if (i > 0 and std.mem.eql(u8, sorted[i - 1].path, e.path)) return error.DuplicatePath;
        const fields = split(e.path) orelse return error.PathTooLong;
        try out.appendSlice(a, &header(e, fields.prefix, fields.name));
        try out.appendSlice(a, e.data);
        try out.appendNTimes(a, 0, (512 - e.data.len % 512) % 512);
    }
    try out.appendNTimes(a, 0, 1024);
    return out.items;
}

/// The longest stored block.
const max_block = 65535;

/// `bytes` as one gzip member of stored deflate blocks.
pub fn gzip(a: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    // ID1 ID2, deflate, no flags, time 0, no extra flags, operating system unknown.
    try out.appendSlice(a, &.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });
    var k: usize = 0;
    while (true) {
        const n = @min(max_block, bytes.len - k);
        const last = k + n == bytes.len;
        var head: [5]u8 = undefined;
        head[0] = @intFromBool(last);
        std.mem.writeInt(u16, head[1..3], @intCast(n), .little);
        std.mem.writeInt(u16, head[3..5], ~@as(u16, @intCast(n)), .little);
        try out.appendSlice(a, &head);
        try out.appendSlice(a, bytes[k .. k + n]);
        k += n;
        if (last) break;
    }
    var tail: [8]u8 = undefined;
    std.mem.writeInt(u32, tail[0..4], std.hash.Crc32.hash(bytes), .little);
    std.mem.writeInt(u32, tail[4..8], @truncate(bytes.len), .little);
    try out.appendSlice(a, &tail);
    return out.items;
}

/// A member of an archive as `read` finds it.
pub const Member = struct {
    path: []const u8,
    /// `0` for a file, `5` for a directory.
    kind: u8,
    mode: u64,
    uid: u64,
    gid: u64,
    mtime: u64,
    uname: []const u8,
    gname: []const u8,
    data: []const u8,
};

pub const ReadError = error{Corrupt} || Allocator.Error;

fn field(h: []const u8) []const u8 {
    return h[0 .. std.mem.indexOfScalar(u8, h, 0) orelse h.len];
}

fn parseOctal(h: []const u8) ReadError!u64 {
    return std.fmt.parseInt(u64, field(h), 8) catch error.Corrupt;
}

/// The members of the ustar archive `bytes`, in its order, up to the first zero block; `error.Corrupt` for a header whose checksum, magic
/// or numbers do not read, or a member past the end. A reader for what `archive` writes, for its tests and the tools' own.
pub fn read(a: Allocator, bytes: []const u8) ReadError![]Member {
    var out: std.ArrayList(Member) = .empty;
    var k: usize = 0;
    while (k + 512 <= bytes.len) {
        const h = bytes[k .. k + 512];
        if (std.mem.allEqual(u8, h, 0)) return out.items;
        var copy: [512]u8 = h[0..512].*;
        @memset(copy[148..156], ' ');
        var sum: u64 = 0;
        for (copy) |c| sum += c;
        if (sum != try parseOctal(h[148..155]) or !std.mem.eql(u8, h[257..263], "ustar\x00")) return error.Corrupt;
        const size: usize = std.math.cast(usize, try parseOctal(h[124..136])) orelse return error.Corrupt;
        const prefix = field(h[345..500]);
        const name = field(h[0..100]);
        const path = if (prefix.len == 0) name else try std.mem.concat(a, u8, &.{ prefix, "/", name });
        k += 512;
        if (size > bytes.len - k) return error.Corrupt;
        try out.append(a, .{
            .path = path,
            .kind = h[156],
            .mode = try parseOctal(h[100..108]),
            .uid = try parseOctal(h[108..116]),
            .gid = try parseOctal(h[116..124]),
            .mtime = try parseOctal(h[136..148]),
            .uname = field(h[265..297]),
            .gname = field(h[297..329]),
            .data = bytes[k .. k + size],
        });
        k += (size + 511) / 512 * 512;
    }
    return error.Corrupt;
}
