// SPDX-License-Identifier: Apache-2.0
//! The tarball of a bundle: a gzip stream holding a ustar archive whose entries are `<name>/` and the files and directories below it.
//!
//! `gunzip` inflates the stream with the standard library's decoder and compares its trailer (CRC-32 and length, which that decoder reads
//! but does not compare) with the bytes it gave. `parse` reads the archive with every bound checked: each header's checksum, its `ustar`
//! magic, its octal fields, its size against the bytes that are left, and the end (two zero blocks, then only zero bytes). It takes
//! regular files (type `0` or NUL) and directories (type `5`), the name joined to the prefix field when that is set; any other type (a
//! link, a pax or GNU header) is refused, as the assembler writes none.
//!
//! `unpacksTo` holds the entries to the tree: every entry is `<name>` or below `<name>/` with no empty, `.` or `..` part, none is there
//! twice, each file's bytes equal the tree's, each directory is one of the tree, and each file of the tree is an entry. `stable` holds the
//! entries to what the assembler writes so that two builds give equal bytes: time 0, owner and group 0 with no names, mode 0644 or 0755
//! (0755 for a directory), names in byte order.

const std = @import("std");
const tree = @import("tree.zig");
const Allocator = std.mem.Allocator;

/// The tree of a bundle directory and its reader, for a caller that imports this file as the module :skill_tarball: docsite's check-dist
/// builds the tree `unpacksTo` holds a tarball to from the files of dist, and `docsite render` reads the tree `skillbundle assemble`
/// wrote with `readTree` before it copies it into dist.
pub const Tree = tree.Tree;
pub const TreeFile = tree.File;
pub const TreeRead = tree.Read;
pub const readTree = tree.read;

/// The most bytes a tarball may inflate to.
pub const max_tar: usize = 256 << 20;

pub const Inflated = union(enum) { tar: []const u8, bad: []const u8 };

/// The bytes the gzip stream `gz` holds, or why it is not a whole gzip stream of at most `max_tar` bytes.
pub fn gunzip(alloc: Allocator, gz: []const u8) Allocator.Error!Inflated {
    return gunzipAtMost(alloc, gz, max_tar);
}

/// `gunzip`, with the bound `limit` in place of `max_tar`.
pub fn gunzipAtMost(alloc: Allocator, gz: []const u8, limit: usize) Allocator.Error!Inflated {
    if (gz.len < 18 or gz[0] != 0x1f or gz[1] != 0x8b) return .{ .bad = "not a gzip stream" };
    var in: std.Io.Reader = .fixed(gz);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var d: std.compress.flate.Decompress = .init(&in, .gzip, &window);
    const tar = d.reader.allocRemaining(alloc, .limited(limit)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => return .{ .bad = try std.fmt.allocPrint(alloc, "inflates to more than {d} bytes", .{limit}) },
        error.ReadFailed => return .{ .bad = "the gzip stream is broken" },
    };
    const trailer = d.container_metadata.gzip;
    if (trailer.crc != std.hash.Crc32.hash(tar) or trailer.count != @as(u32, @truncate(tar.len))) return .{ .bad = "the gzip trailer does not match the bytes it holds" };
    return .{ .tar = tar };
}

pub const Kind = enum { file, dir };

/// An entry of the archive, with the fields `stable` reads.
pub const Entry = struct {
    /// As the archive spells it, without a trailing `/`.
    name: []const u8,
    kind: Kind,
    bytes: []const u8,
    mode: u64,
    mtime: u64,
    uid: u64,
    gid: u64,
    /// The user and group names, as written (empty when the field is all NUL).
    uname: []const u8,
    gname: []const u8,
};

pub const Parsed = union(enum) { entries: []const Entry, bad: []const u8 };

/// The value of an octal field: digits, then NULs or spaces (leading spaces allowed); an empty field is 0. Null when it is not that.
fn octal(field: []const u8) ?u64 {
    var i: usize = 0;
    while (i < field.len and field[i] == ' ') i += 1;
    var v: u64 = 0;
    while (i < field.len and field[i] >= '0' and field[i] <= '7') : (i += 1) {
        // A field is at most 12 bytes: 36 bits, so no u64 overflows.
        v = v * 8 + (field[i] - '0');
    }
    for (field[i..]) |c| {
        if (c != 0 and c != ' ') return null;
    }
    return v;
}

fn cstr(field: []const u8) []const u8 {
    return field[0 .. std.mem.indexOfScalar(u8, field, 0) orelse field.len];
}

fn allZero(bytes: []const u8) bool {
    for (bytes) |c| {
        if (c != 0) return false;
    }
    return true;
}

/// `v` written in `base` (8 or 10) in `buf`, without a leading zero.
fn digits(buf: *[24]u8, v: u64, base: u64) []const u8 {
    var i: usize = buf.len;
    var x = v;
    while (true) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(x % base));
        x /= base;
        if (x == 0) return buf[i..];
    }
}

/// The header at `at` refused: `what` (its parts joined) says why.
fn badAt(alloc: Allocator, at: usize, what: []const []const u8) Allocator.Error!Parsed {
    var buf: [24]u8 = undefined;
    return .{ .bad = try std.mem.concat(alloc, u8, &.{ "the header at byte ", digits(&buf, at, 10), " ", try std.mem.concat(alloc, u8, what) }) };
}

/// The entries of the ustar archive `tar`, or why it is not one this reader takes.
pub fn parse(alloc: Allocator, tar: []const u8) Allocator.Error!Parsed {
    var out: std.ArrayList(Entry) = .empty;
    var at: usize = 0;
    while (true) {
        if (at + 512 > tar.len) return .{ .bad = "the archive ends without its two zero blocks" };
        const h = tar[at..][0..512];
        if (allZero(h)) {
            if (at + 1024 > tar.len or !allZero(tar[at + 512 .. at + 1024])) return .{ .bad = "the archive ends without its two zero blocks" };
            if (!allZero(tar[at + 1024 ..])) return .{ .bad = "bytes other than zero after the end of the archive" };
            return .{ .entries = out.items };
        }
        // The sum of the header's bytes with the checksum field read as eight spaces.
        var sum: u64 = 8 * ' ';
        for (h[0..148]) |c| sum += c;
        for (h[156..]) |c| sum += c;
        if (octal(h[148..156]) != sum) return badAt(alloc, at, &.{"has a wrong checksum"});
        if (!std.mem.eql(u8, h[257..263], "ustar\x00") or !std.mem.eql(u8, h[263..265], "00")) return badAt(alloc, at, &.{"is not a ustar header"});
        const fields = [_][]const u8{ h[100..108], h[108..116], h[116..124], h[124..136], h[136..148] };
        var values: [fields.len]u64 = undefined;
        for (fields, &values) |f, *v| v.* = octal(f) orelse return badAt(alloc, at, &.{"has a field that is not octal"});
        const size = values[3];
        const kind: Kind = switch (h[156]) {
            '0', 0 => .file,
            '5' => .dir,
            else => return badAt(alloc, at, &.{ "is of type '", h[156..157], "'; a bundle's tarball holds files and directories" }),
        };
        if (kind == .dir and size != 0) return badAt(alloc, at, &.{"is a directory with a size"});
        const prefix = cstr(h[345..500]);
        const base = cstr(h[0..100]);
        const joined = if (prefix.len == 0) try alloc.dupe(u8, base) else try std.mem.concat(alloc, u8, &.{ prefix, "/", base });
        const name = if (std.mem.endsWith(u8, joined, "/")) joined[0 .. joined.len - 1] else joined;
        const data = at + 512;
        if (size > tar.len - data) return badAt(alloc, at, &.{"has a size past the end of the archive"});
        const padded = std.mem.alignForward(usize, @intCast(size), 512);
        try out.append(alloc, .{
            .name = name,
            .kind = kind,
            .bytes = tar[data..][0..@intCast(size)],
            .mode = values[0],
            .uid = values[1],
            .gid = values[2],
            .mtime = values[4],
            .uname = cstr(h[265..297]),
            .gname = cstr(h[297..329]),
        });
        at = @min(tar.len, data + padded);
    }
}

/// A finding of `unpacksTo` or `stable`: what is wrong, for a person to read.
pub const Findings = std.ArrayList([]const u8);

/// A finding: `parts` joined. One function for every message, so its allocations are one branch each.
fn add(alloc: Allocator, out: *Findings, parts: []const []const u8) Allocator.Error!void {
    try out.append(alloc, try std.mem.concat(alloc, u8, parts));
}

/// The path of `entry` below `<name>/`, "" for `<name>` itself; null when it is not there or has an empty, `.` or `..` part.
fn below(name: []const u8, entry: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, entry, name)) return "";
    if (!std.mem.startsWith(u8, entry, name) or entry.len < name.len + 2 or entry[name.len] != '/') return null;
    const rel = entry[name.len + 1 ..];
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return null;
    }
    return rel;
}

fn entryBefore(_: void, a: Entry, b: Entry) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// What keeps `entries` from unpacking to `t`, the tree of the bundle directory `name`, byte for byte.
pub fn unpacksTo(alloc: Allocator, out: *Findings, name: []const u8, entries: []const Entry, t: tree.Tree) Allocator.Error!void {
    const sorted = try alloc.dupe(Entry, entries);
    std.mem.sort(Entry, sorted, {}, entryBefore);
    for (sorted, 0..) |e, i| {
        if (i > 0 and std.mem.eql(u8, e.name, sorted[i - 1].name)) {
            try add(alloc, out, &.{ e.name, " is in the tarball twice" });
            continue;
        }
        const rel = below(name, e.name) orelse {
            try add(alloc, out, &.{ e.name, " is not below ", name, "/, or has an empty, `.` or `..` part" });
            continue;
        };
        switch (e.kind) {
            .dir => if (rel.len != 0 and !t.isDir(rel)) try add(alloc, out, &.{ "directory ", e.name, " is not in the tree" }),
            .file => if (rel.len == 0) {
                try add(alloc, out, &.{ e.name, " is a file where the bundle directory is" });
            } else if (t.get(rel)) |bytes| {
                if (!std.mem.eql(u8, bytes, e.bytes)) try add(alloc, out, &.{ e.name, " differs from ", name, "/", rel, " of the tree" });
            } else {
                try add(alloc, out, &.{ e.name, " is not a file of the tree" });
            },
        }
    }
    for (t.files) |f| {
        const want = try std.mem.concat(alloc, u8, &.{ name, "/", f.path });
        const found = for (sorted) |e| {
            if (e.kind == .file and std.mem.eql(u8, e.name, want)) break true;
        } else false;
        if (!found) try add(alloc, out, &.{ want, " of the tree is not in the tarball" });
    }
}

/// What in `entries` makes a tarball depend on the build that wrote it.
pub fn stable(alloc: Allocator, out: *Findings, entries: []const Entry) Allocator.Error!void {
    var b1: [24]u8 = undefined;
    var b2: [24]u8 = undefined;
    for (entries, 0..) |e, i| {
        if (e.mtime != 0) try add(alloc, out, &.{ e.name, " has the time ", digits(&b1, e.mtime, 10), ", not 0" });
        if (e.uid != 0 or e.gid != 0) try add(alloc, out, &.{ e.name, " has owner ", digits(&b1, e.uid, 10), " and group ", digits(&b2, e.gid, 10), ", not 0 and 0" });
        if (e.uname.len != 0 or e.gname.len != 0) try add(alloc, out, &.{ e.name, " names a user or group" });
        const want: []const u8 = if (e.kind == .dir) "0755" else "0644 or 0755";
        const ok = e.mode == 0o755 or (e.kind == .file and e.mode == 0o644);
        if (!ok) try add(alloc, out, &.{ e.name, " has mode ", digits(&b1, e.mode, 8), ", not ", want });
        if (i > 0 and !std.mem.lessThan(u8, entries[i - 1].name, e.name)) try add(alloc, out, &.{ e.name, " comes after ", entries[i - 1].name, "; the entries are in byte order" });
    }
}

/// Where `a` and `b` first differ, or null when they are equal.
pub fn firstDifference(a: []const u8, b: []const u8) ?usize {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n], 0..) |x, y, i| {
        if (x != y) return i;
    }
    return if (a.len == b.len) null else n;
}
