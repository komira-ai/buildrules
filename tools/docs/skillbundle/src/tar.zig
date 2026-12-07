// SPDX-License-Identifier: Apache-2.0
//! The tarball of a skill: a ustar archive in a gzip member, the same bytes for the same entries on every machine. Pure: no I/O.
//!
//! `archive` sorts the entries by name (a directory's without its closing `/`); each header has owner and group 0 with no user or group
//! name, modification time 0, mode 0755 for a directory and an executable file and 0644 for any other file. A path longer than the 100-byte
//! name field is split at a `/` into the 155-byte prefix field and the name (`split`); a path no split fits is refused
//! (`error.PathTooLong`), as is a name given twice (a file or a directory). The archive ends with two zero blocks.
//!
//! `gzip` writes deflate's stored blocks (RFC 1951, 3.2.4) in a gzip member (RFC 1952) whose header holds no time, no file name and the
//! operating system "unknown" (255): any gzip reader reads it, and nothing in it depends on the machine. The pinned Zig's library has
//! no deflate compressor (its `Compress` is not written yet), so nothing is compressed; a skill is a few small text files.
//!
//! What `skillbundle validate` holds a tarball to (tarball.zig: `unpacksTo` and `stable`) is what this writes; tarball.zig is also the
//! reader the tests unpack it with.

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

/// The name of `e` in the archive's order: its path without a directory's closing `/`, as a reader names the entry. Sorted so, a
/// directory `a/b/` comes before a file `a/b-c`, as `skillbundle validate` (tarball.zig, `stable`) holds the names; with its `/` it would
/// come after (`-` is below `/`).
fn entryName(e: Entry) []const u8 {
    return std.mem.trimRight(u8, e.path, "/");
}

fn lessThan(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, entryName(a), entryName(b));
}

/// `n` in octal into `buf`: `buf.len - 1` digits with leading zeros, then a NUL.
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

/// The zero bytes that fill data of `n` bytes to a whole block.
fn padding(n: usize) usize {
    return (512 - n % 512) % 512;
}

/// The ustar archive of `entries`, in the order of their names (`entryName`); a name given twice, as a file or a directory, is refused.
pub fn archive(a: Allocator, entries: []const Entry) Error![]u8 {
    const sorted = try a.dupe(Entry, entries);
    std.mem.sort(Entry, sorted, {}, lessThan);
    // The archive's size is known before it is written: one allocation holds it.
    var size: usize = 1024;
    for (sorted) |e| size += 512 + e.data.len + padding(e.data.len);
    var out = try std.ArrayList(u8).initCapacity(a, size);
    for (sorted, 0..) |e, i| {
        if (i > 0 and std.mem.eql(u8, entryName(sorted[i - 1]), entryName(e))) return error.DuplicatePath;
        const fields = split(e.path) orelse return error.PathTooLong;
        out.appendSliceAssumeCapacity(&header(e, fields.prefix, fields.name));
        out.appendSliceAssumeCapacity(e.data);
        out.appendNTimesAssumeCapacity(0, padding(e.data.len));
    }
    out.appendNTimesAssumeCapacity(0, 1024);
    return out.items;
}

/// The longest stored block.
const max_block = 65535;

/// `bytes` as one gzip member of stored deflate blocks.
pub fn gzip(a: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    // The member's size is known before it is written: the header, a 5-byte head for each block (one at least), the bytes, the trailer.
    const blocks = @max(1, (bytes.len + max_block - 1) / max_block);
    var out = try std.ArrayList(u8).initCapacity(a, 10 + 5 * blocks + bytes.len + 8);
    // ID1 ID2, deflate, no flags, time 0, no extra flags, operating system unknown.
    out.appendSliceAssumeCapacity(&.{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff });
    var k: usize = 0;
    while (true) {
        const n = @min(max_block, bytes.len - k);
        const last = k + n == bytes.len;
        var head: [5]u8 = undefined;
        head[0] = @intFromBool(last);
        std.mem.writeInt(u16, head[1..3], @intCast(n), .little);
        std.mem.writeInt(u16, head[3..5], ~@as(u16, @intCast(n)), .little);
        out.appendSliceAssumeCapacity(&head);
        out.appendSliceAssumeCapacity(bytes[k .. k + n]);
        k += n;
        if (last) break;
    }
    var tail: [8]u8 = undefined;
    std.mem.writeInt(u32, tail[0..4], std.hash.Crc32.hash(bytes), .little);
    std.mem.writeInt(u32, tail[4..8], @truncate(bytes.len), .little);
    out.appendSliceAssumeCapacity(&tail);
    return out.items;
}
