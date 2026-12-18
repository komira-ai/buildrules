//! The action cache record (`ACR`, version 1): what one run of an action gave, stored as the object `ac/<key>` of the store, the key
//! the action key of the action (engine/key/action_key.zig). It names the key it answers, each output's digest, the exit code, the
//! digests of what the command wrote to stdout and stderr, and how long it ran. engine/key/docs/action-cache.md says how a job uses it.
//!
//! The bytes:
//!
//!     "ACR"  version u8 (1)  key (32 bytes)  output_count uvarint  output*  exit_code int  stdout blob  stderr blob
//!     duration_us uvarint
//!     output:  path str  kind u8, then what the kind says:
//!              1 file:       mode u16 (big endian)  blob
//!              2 directory:  tree (32 bytes: the digest of the folder record of its root, the object `trees/<hex>`, tstr.zig)
//!              3 symlink:    target str
//!     blob:    size uvarint  sha256 (32 bytes)     (the bytes are the object `cas/l/<hex>`; a blob of size 0 has no object, and its
//!                                                   sha256 is the SHA-256 of nothing)
//!     str: length uvarint, then the bytes.  int: the zigzag varint of the number (0, -1, 1, -2, ... are 0, 1, 2, 3, ...).
//!
//! Every varint is in its shortest form; the exit code fits 32 bits; the outputs are sorted by path, bytewise, each path once; a path
//! is below the project's root (not empty, not absolute, no name of it empty, `.` or `..`); a mode has no bit above 07777; a blob of
//! size 0 has the SHA-256 of nothing. So one record has one encoding: `decode` refuses whatever is not that form, `encode` a record
//! that breaks those rules.
//!
//! `load` reads the record of a key and refuses one whose key is not the key it was read under: a record stored under a wrong key
//! answers another action. `blobs_missing` names each object a record needs and the store does not hold.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const ObjectStore = @import("graph").ObjectStore;
const action_key = @import("key").action_key;
const tstr = @import("tstr.zig");

pub const magic = "ACR";
pub const version: u8 = 1;

/// A SHA-256.
pub const Digest = [Sha256.digest_length]u8;

/// The SHA-256 of nothing: the digest of every blob of size 0.
pub const empty_sha256: Digest = .{
    0xe3, 0xb0, 0xc4, 0x42, 0x98, 0xfc, 0x1c, 0x14, 0x9a, 0xfb, 0xf4, 0xc8, 0x99, 0x6f, 0xb9, 0x24,
    0x27, 0xae, 0x41, 0xe4, 0x64, 0x9b, 0x93, 0x4c, 0xa4, 0x95, 0x99, 0x1b, 0x78, 0x52, 0xb8, 0x55,
};

/// Bytes of the store by their SHA-256 and size.
pub const Blob = struct {
    size: u64,
    sha256: Digest,

    /// The blob of size 0.
    pub const empty: Blob = .{ .size = 0, .sha256 = empty_sha256 };
};

/// What an output is.
pub const What = union(enum) {
    file: struct { mode: tstr.Mode, blob: Blob },
    /// The digest of the folder record of its root.
    directory: Digest,
    symlink: []const u8,
};

/// One output of the run.
pub const Output = struct {
    /// Below the project's root.
    path: []const u8,
    what: What,
};

/// One run of an action.
pub const Record = struct {
    /// The action key the record answers.
    key: Digest,
    /// Sorted by path.
    outputs: []const Output,
    exit_code: i32,
    stdout: Blob,
    stderr: Blob,
    /// How long the command ran, in microseconds.
    duration_us: u64,
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

/// The canonical bytes of `r`, made in `a`; `error.NotCanonical` when `r` breaks a rule of the form (see the file comment).
pub fn encode(a: Allocator, r: Record) (Allocator.Error || error{NotCanonical})![]u8 {
    check(r) catch return error.NotCanonical;
    var measure: Out = .{};
    emit(&measure, r);
    var w: Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r);
    return w.buf;
}

/// Whether the outputs and blobs of `r` are in the form; the refusal `decode` gives when they are not.
fn check(r: Record) Form!void {
    for (r.outputs, 0..) |o, i| {
        if (!relative(o.path)) return error.BadPath;
        if (i != 0 and std.mem.order(u8, r.outputs[i - 1].path, o.path) != .lt) return error.Unsorted;
        switch (o.what) {
            .file => |f| try blobForm(f.blob),
            .directory, .symlink => {},
        }
    }
    try blobForm(r.stdout);
    try blobForm(r.stderr);
}

const Form = error{ BadPath, Unsorted, NotEmptyDigest };

fn blobForm(b: Blob) Form!void {
    if (b.size == 0 and !std.mem.eql(u8, &b.sha256, &empty_sha256)) return error.NotEmptyDigest;
}

/// Whether `p` is a path below a root: not empty, not absolute, and no name of it empty, `.` or `..`.
fn relative(p: []const u8) bool {
    if (p.len == 0) return false;
    var names = std.mem.splitScalar(u8, p, '/');
    while (names.next()) |n| {
        if (n.len == 0 or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    }
    return true;
}

fn emit(w: *Out, r: Record) void {
    w.bytes(magic);
    w.byte(version);
    w.bytes(&r.key);
    w.uvarint(r.outputs.len);
    for (r.outputs) |o| {
        w.str(o.path);
        switch (o.what) {
            .file => |f| {
                w.byte(1);
                w.byte(@intCast(f.mode >> 8));
                w.byte(@truncate(f.mode));
                w.blob(f.blob);
            },
            .directory => |d| {
                w.byte(2);
                w.bytes(&d);
            },
            .symlink => |target| {
                w.byte(3);
                w.str(target);
            },
        }
    }
    // Zigzag: 0, -1, 1, -2, ... are 0, 1, 2, 3, ...
    const n: i64 = r.exit_code;
    w.uvarint(@bitCast((n << 1) ^ (n >> 63)));
    w.blob(r.stdout);
    w.blob(r.stderr);
    w.uvarint(r.duration_us);
}

/// Where `emit` writes: `buf`, or, while it is empty, nowhere (the length is measured).
const Out = struct {
    buf: []u8 = &.{},
    len: usize = 0,

    fn byte(w: *Out, b: u8) void {
        w.bytes(&.{b});
    }

    fn bytes(w: *Out, s: []const u8) void {
        if (w.buf.len != 0) @memcpy(w.buf[w.len..][0..s.len], s);
        w.len += s.len;
    }

    fn uvarint(w: *Out, n: u64) void {
        var x = n;
        while (x >= 0x80) : (x >>= 7) w.byte(@as(u8, @truncate(x)) | 0x80);
        w.byte(@truncate(x));
    }

    fn str(w: *Out, s: []const u8) void {
        w.uvarint(s.len);
        w.bytes(s);
    }

    fn blob(w: *Out, b: Blob) void {
        w.uvarint(b.size);
        w.bytes(&b.sha256);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not a record.
pub const DecodeError = Allocator.Error || Form || error{
    /// The bytes do not begin with `ACR`.
    BadMagic,
    /// A version other than 1.
    UnsupportedVersion,
    /// The bytes end inside a field, or a count is larger than the bytes left.
    Truncated,
    /// Bytes after the duration.
    TrailingBytes,
    /// A varint with a last byte of zero after the first: not in its shortest form.
    NonMinimalVarint,
    /// A varint that does not fit in 64 bits, or an exit code that does not fit 32.
    VarintOverflow,
    /// An output's kind other than 1, 2 and 3.
    UnknownValue,
    /// A mode with a bit above 07777.
    ModeTooLarge,
};

/// The record `bytes` hold, its strings borrowed from `bytes` and its outputs made in `a`.
pub fn decode(a: Allocator, bytes: []const u8) DecodeError!Record {
    var r: In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    if (try r.byte() != version) return error.UnsupportedVersion;
    const key = (try r.take(32))[0..32].*;
    const outputs = try a.alloc(Output, try r.count());
    for (outputs) |*o| {
        const path = try r.str();
        const what: What = switch (try r.byte()) {
            1 => .{ .file = .{ .mode = try r.mode(), .blob = try r.blob() } },
            2 => .{ .directory = (try r.take(32))[0..32].* },
            3 => .{ .symlink = try r.str() },
            else => return error.UnknownValue,
        };
        o.* = .{ .path = path, .what = what };
    }
    const zigzag = try r.uvarint();
    const n: i64 = @bitCast((zigzag >> 1) ^ (0 -% (zigzag & 1)));
    const exit_code = std.math.cast(i32, n) orelse return error.VarintOverflow;
    const rec: Record = .{
        .key = key,
        .outputs = outputs,
        .exit_code = exit_code,
        .stdout = try r.blob(),
        .stderr = try r.blob(),
        .duration_us = try r.uvarint(),
    };
    if (r.at != bytes.len) return error.TrailingBytes;
    try check(rec);
    return rec;
}

const In = struct {
    bytes: []const u8,
    at: usize = 0,

    fn take(r: *In, n: u64) DecodeError![]const u8 {
        if (n > r.bytes.len - r.at) return error.Truncated;
        const s = r.bytes[r.at..][0..@intCast(n)];
        r.at += @intCast(n);
        return s;
    }

    fn byte(r: *In) DecodeError!u8 {
        return (try r.take(1))[0];
    }

    fn uvarint(r: *In) DecodeError!u64 {
        var n: u64 = 0;
        var shift: u7 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift == 63 and b > 1) return error.VarintOverflow;
            n |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) {
                if (b == 0 and shift != 0) return error.NonMinimalVarint;
                return n;
            }
        }
    }

    /// A count of outputs, each at least two bytes long: more than the bytes left is truncated before anything is allocated for them.
    fn count(r: *In) DecodeError!usize {
        const n = try r.uvarint();
        if (n > r.bytes.len - r.at) return error.Truncated;
        return @intCast(n);
    }

    fn str(r: *In) DecodeError![]const u8 {
        return r.take(try r.uvarint());
    }

    fn mode(r: *In) DecodeError!tstr.Mode {
        const hi = try r.byte();
        const lo = try r.byte();
        const m = @as(u16, hi) << 8 | lo;
        return std.math.cast(tstr.Mode, m) orelse error.ModeTooLarge;
    }

    fn blob(r: *In) DecodeError!Blob {
        const size = try r.uvarint();
        return .{ .size = size, .sha256 = (try r.take(32))[0..32].* };
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The store.

/// The record of `key`, read from `ac/<key>` of `store`, or null when there is none (the action has not run). Refused as `decode`
/// refuses bytes that are not a record, and with `error.KeyMismatch` when the record answers another key. Any other error of the
/// store is the store's, unchanged. The record's strings are borrowed from the bytes, which are made in `a` and kept there.
pub fn load(a: Allocator, store: ObjectStore, key: action_key.Key) anyerror!?Record {
    const path = key.path();
    const bytes = store.get(a, &path) catch |e| return if (e == error.NotFound) null else e;
    const r = try decode(a, bytes);
    if (!std.mem.eql(u8, &r.key, &key.digest)) return error.KeyMismatch;
    return r;
}

/// What a missing object was for.
pub const Need = enum {
    /// The bytes of a file output, or of a file below a directory output.
    file,
    /// The folder record of a directory output, or of a directory below one.
    tree,
    stdout,
    stderr,
};

/// An object a record needs that the store does not hold.
pub const Missing = struct {
    need: Need,
    /// Of a file or a tree: its path below the project's root. Empty for stdout and stderr.
    path: []const u8,
    /// The object: `cas/l/<hex>` for bytes, `trees/<hex>` for a folder record.
    key: []const u8,
};

/// Each object the record `r` needs that `store` does not hold, in the order of its outputs, then stdout, then stderr. Below a
/// directory output: its folder record, then the bytes of its files by name, then each directory in it by name, the same way.
/// A blob's object is held when it is at least as long as its size (its last byte is read, not the whole). A directory's folder
/// records are read, each once, to find the files and directories below it; nothing below a missing record is named. A blob of size
/// 0 needs no object. Made in `a`. An error of the store other than a missing object or a short read is the store's, unchanged; a
/// folder record whose bytes have another digest is `error.TreeWrongDigest`, and one that is not a record is refused as tstr.zig's
/// `parse` refuses it.
pub fn blobs_missing(a: Allocator, store: ObjectStore, r: Record) anyerror![]const Missing {
    var out: std.ArrayList(Missing) = .empty;
    var seen: std.AutoHashMapUnmanaged(Digest, void) = .empty;
    for (r.outputs) |o| switch (o.what) {
        .file => |f| try checkBlob(a, store, &out, .file, o.path, f.blob),
        .directory => |d| try checkTree(a, store, &out, &seen, o.path, d),
        .symlink => {},
    };
    try checkBlob(a, store, &out, .stdout, "", r.stdout);
    try checkBlob(a, store, &out, .stderr, "", r.stderr);
    return out.items;
}

fn checkBlob(a: Allocator, store: ObjectStore, out: *std.ArrayList(Missing), need: Need, path: []const u8, b: Blob) anyerror!void {
    if (b.size == 0) return;
    const key = try std.fmt.allocPrint(a, "cas/l/{s}", .{std.fmt.bytesToHex(b.sha256, .lower)});
    var last: [1]u8 = undefined;
    store.get_range(key, b.size - 1, &last) catch |e| switch (e) {
        error.NotFound, error.ShortRead => return out.append(a, .{ .need = need, .path = path, .key = key }),
        else => return e,
    };
}

/// The directory `path` whose root's folder record is `digest`, and everything below it, without recursion.
fn checkTree(a: Allocator, store: ObjectStore, out: *std.ArrayList(Missing), seen: *std.AutoHashMapUnmanaged(Digest, void), path: []const u8, digest: Digest) anyerror!void {
    const Dir = struct { path: []const u8, digest: Digest };
    var stack: std.ArrayList(Dir) = .empty;
    try stack.append(a, .{ .path = path, .digest = digest });
    while (stack.pop()) |d| {
        if ((try seen.getOrPut(a, d.digest)).found_existing) continue;
        const key = try a.dupe(u8, &tstr.keyOf(d.digest));
        const bytes = store.get(a, key) catch |e| {
            if (e != error.NotFound) return e;
            try out.append(a, .{ .need = .tree, .path = d.path, .key = key });
            continue;
        };
        if (!std.mem.eql(u8, &tstr.digestOf(bytes), &d.digest)) return error.TreeWrongDigest;
        const rec = try tstr.parse(a, bytes);
        // Pushed in reverse, so the children are visited by name.
        var i = rec.children.len;
        while (i > 0) {
            i -= 1;
            switch (rec.children[i]) {
                .dir => |c| try stack.append(a, .{ .path = try join(a, d.path, c.name), .digest = c.digest }),
                .file, .symlink => {},
            }
        }
        for (rec.children) |c| switch (c) {
            .file => |f| try checkBlob(a, store, out, .file, try join(a, d.path, f.name), .{ .size = f.size, .sha256 = f.sha256 }),
            .dir, .symlink => {},
        };
    }
}

fn join(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name });
}
