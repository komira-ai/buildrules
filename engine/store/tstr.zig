//! The folder record (`TSTR`, version 1): the canonical bytes of one directory of a tree, stored as the object `trees/<sha256 of the bytes>`.
//! A record is
//!
//!     "TSTR"  version u8 (1)  mode u16 (big endian)  count uvarint  child*
//!     child:  kind u8 (1 file, 2 dir, 3 symlink)  name_len uvarint  name
//!             file:    mode u16 (big endian)  size uvarint  sha256 (32 bytes)
//!             dir:     sha256 of the child's record (32 bytes)
//!             symlink: target_len uvarint  target
//!
//! with the children strictly sorted by name, bytewise, and every varint in its shortest form, so one directory has one encoding. `parse`
//! reads one record and refuses whatever is not that canonical form. A parsed record borrows its names and targets from the bytes. `encode`
//! writes a record in that form and refuses a record it cannot write so, so the bytes it writes are bytes `parse` reads back.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// A SHA-256: of a record's bytes (its digest), or of a file's contents.
pub const Digest = [Sha256.digest_length]u8;

/// Permission bits with setuid, setgid and sticky: 0 to 07777. The kind of an entry says its type.
pub const Mode = u12;

/// The mode of a directory no record gives one to: 0755.
pub const dir_mode: Mode = 0o755;

/// The prefix of the key of every record.
pub const key_prefix = "trees/";

/// The key of a record: `trees/<64 lowercase hex>`.
pub const Key = [key_prefix.len + 2 * Sha256.digest_length]u8;

pub fn digestOf(bytes: []const u8) Digest {
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return d;
}

/// The key the record `digest` is stored under.
pub fn keyOf(digest: Digest) Key {
    var k: Key = undefined;
    @memcpy(k[0..key_prefix.len], key_prefix);
    k[key_prefix.len..].* = std.fmt.bytesToHex(digest, .lower);
    return k;
}

/// Why bytes are not a record.
pub const ParseError = error{
    /// The bytes do not begin with `TSTR`.
    BadMagic,
    /// A version other than 1.
    UnsupportedVersion,
    /// The bytes end inside a field.
    Truncated,
    /// Bytes after the last child.
    TrailingBytes,
    /// A varint with a last byte of zero after the first: not in its shortest form.
    NonMinimalVarint,
    /// A varint that does not fit in 64 bits.
    VarintOverflow,
    /// A child kind other than 1, 2 and 3.
    UnknownKind,
    /// A name or a target that is not UTF-8.
    NotUtf8,
    /// A mode with a bit above 07777.
    ModeTooLarge,
    /// A name that is empty, `.`, `..`, or has a `/` or a NUL.
    UnsupportedName,
    /// A name that does not sort after the one before it, or equals it.
    Unsorted,
};

/// One child of a directory.
pub const Child = union(enum) {
    file: struct { name: []const u8, mode: Mode, size: u64, sha256: Digest },
    /// A directory, by the digest of its record.
    dir: struct { name: []const u8, digest: Digest },
    symlink: struct { name: []const u8, target: []const u8 },

    pub fn name(c: Child) []const u8 {
        return switch (c) {
            inline else => |v| v.name,
        };
    }
};

/// One directory: its own mode and its children, sorted by name.
pub const Record = struct {
    mode: Mode,
    children: []const Child,

    /// The child named `name`.
    pub fn child(r: Record, name: []const u8) ?Child {
        var lo: usize = 0;
        var hi: usize = r.children.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, r.children[mid].name(), name)) {
                .lt => lo = mid + 1,
                .gt => hi = mid,
                .eq => return r.children[mid],
            }
        }
        return null;
    }
};

/// Whether `name` may be the name of an entry: not empty, `.` or `..`, and without a `/` or a NUL.
pub fn isValidName(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    return std.mem.indexOfAny(u8, name, "/\x00") == null;
}

/// Reads one record from `bytes`, which the result borrows; the children are allocated from `arena`. The checks and their order are
/// those of the format: magic, version, mode, each child as it is read (its kind after its name), trailing bytes, then the names and
/// their order.
pub fn parse(arena: Allocator, bytes: []const u8) (ParseError || Allocator.Error)!Record {
    var r: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(4), "TSTR")) return error.BadMagic;
    if (try r.byte() != 1) return error.UnsupportedVersion;
    const mode = try r.mode();
    const count = try r.uvarint();
    var children: std.ArrayList(Child) = .empty;
    var i: u64 = 0;
    while (i < count) : (i += 1) try children.append(arena, try r.child());
    if (r.bytes.len != 0) return error.TrailingBytes;
    for (children.items) |c| if (!isValidName(c.name())) return error.UnsupportedName;
    var at: usize = 1;
    while (at < children.items.len) : (at += 1) {
        if (std.mem.order(u8, children.items[at - 1].name(), children.items[at].name()) != .lt) return error.Unsorted;
    }
    return .{ .mode = mode, .children = children.items };
}

/// Why a record cannot be written in the canonical form: `UnsupportedName`, `NotUtf8` (a name or a target) and `Unsorted`, as `parse`
/// names them. `Fault.at` is the index of the child refused.
pub const EncodeError = error{ UnsupportedName, NotUtf8, Unsorted };

/// The child an `EncodeError` refused.
pub const Fault = struct { at: usize = 0 };

/// The canonical bytes of `r`, allocated from `a`. A child whose name is not a valid name or not UTF-8, a link whose target is not UTF-8,
/// and a child whose name does not sort after the name before it are refused, with `fault.at` the index of the first such child.
pub fn encode(a: Allocator, r: Record, fault: *Fault) (EncodeError || Allocator.Error)![]u8 {
    for (r.children, 0..) |c, i| {
        fault.at = i;
        if (!std.unicode.utf8ValidateSlice(c.name())) return error.NotUtf8;
        if (!isValidName(c.name())) return error.UnsupportedName;
        if (c == .symlink and !std.unicode.utf8ValidateSlice(c.symlink.target)) return error.NotUtf8;
        if (i > 0 and std.mem.order(u8, r.children[i - 1].name(), c.name()) != .lt) return error.Unsorted;
    }
    var len: usize = 4 + 1 + 2 + uvarintLen(r.children.len);
    for (r.children) |c| {
        len += 1 + uvarintLen(c.name().len) + c.name().len;
        len += switch (c) {
            .file => |f| 2 + uvarintLen(f.size) + 32,
            .dir => 32,
            .symlink => |l| uvarintLen(l.target.len) + l.target.len,
        };
    }
    var w: Writer = .{ .out = try a.alloc(u8, len) };
    w.put("TSTR\x01");
    w.mode(r.mode);
    w.uvarint(r.children.len);
    for (r.children) |c| switch (c) {
        .file => |f| {
            w.text(1, f.name);
            w.mode(f.mode);
            w.uvarint(f.size);
            w.put(&f.sha256);
        },
        .dir => |d| {
            w.text(2, d.name);
            w.put(&d.digest);
        },
        .symlink => |l| {
            w.text(3, l.name);
            w.uvarint(l.target.len);
            w.put(l.target);
        },
    };
    return w.out;
}

/// The bytes of `value` in its shortest varint form.
fn uvarintLen(value: u64) usize {
    return @max(1, (64 - @as(usize, @clz(value)) + 6) / 7);
}

/// A record being written into bytes of its exact length.
const Writer = struct {
    out: []u8,
    at: usize = 0,

    fn put(w: *Writer, bytes: []const u8) void {
        @memcpy(w.out[w.at..][0..bytes.len], bytes);
        w.at += bytes.len;
    }

    fn mode(w: *Writer, m: Mode) void {
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, m, .big);
        w.put(&b);
    }

    /// `value` in its shortest varint form.
    fn uvarint(w: *Writer, value: u64) void {
        var v = value;
        while (v >= 0x80) : (v >>= 7) w.put(&.{@as(u8, @truncate(v)) | 0x80});
        w.put(&.{@as(u8, @truncate(v))});
    }

    /// A child's kind, then its name with its length.
    fn text(w: *Writer, kind: u8, name: []const u8) void {
        w.put(&.{kind});
        w.uvarint(name.len);
        w.put(name);
    }
};

/// The unread rest of a record.
const Reader = struct {
    bytes: []const u8,

    fn take(r: *Reader, len: u64) ParseError![]const u8 {
        if (len > r.bytes.len) return error.Truncated;
        const n: usize = @intCast(len);
        const head = r.bytes[0..n];
        r.bytes = r.bytes[n..];
        return head;
    }

    fn byte(r: *Reader) ParseError!u8 {
        return (try r.take(1))[0];
    }

    fn mode(r: *Reader) ParseError!Mode {
        const bits = std.mem.readInt(u16, (try r.take(2))[0..2], .big);
        if (bits > 0o7777) return error.ModeTooLarge;
        return @truncate(bits);
    }

    fn digest(r: *Reader) ParseError!Digest {
        return (try r.take(32))[0..32].*;
    }

    /// A varint of at most 64 bits in its shortest form.
    fn uvarint(r: *Reader) ParseError!u64 {
        var value: u64 = 0;
        var shift: u6 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift == 63 and b > 1) return error.VarintOverflow;
            value |= @as(u64, b & 0x7f) << shift;
            if (b & 0x80 == 0) {
                if (b == 0 and shift > 0) return error.NonMinimalVarint;
                return value;
            }
        }
    }

    /// A length and that many bytes of UTF-8.
    fn text(r: *Reader) ParseError![]const u8 {
        const t = try r.take(try r.uvarint());
        if (!std.unicode.utf8ValidateSlice(t)) return error.NotUtf8;
        return t;
    }

    fn child(r: *Reader) ParseError!Child {
        const kind = try r.byte();
        const name = try r.text();
        switch (kind) {
            1 => {
                const m = try r.mode();
                const size = try r.uvarint();
                return .{ .file = .{ .name = name, .mode = m, .size = size, .sha256 = try r.digest() } };
            },
            2 => return .{ .dir = .{ .name = name, .digest = try r.digest() } },
            3 => return .{ .symlink = .{ .name = name, .target = try r.text() } },
            else => return error.UnknownKind,
        }
    }
};
