//! The digest cache of a capture: the SHA-256 of a file's contents, kept by its absolute path, its size, its modification time and its
//! inode, so a capture that finds a file unchanged does not read it again. It is a cache: a file that is missing, unreadable or not of
//! this form is an empty cache, and a capture is the same with it or without it.
//!
//! It is one file, `capture-digests` in the directory the caller names (the user's cache directory):
//!
//!     "BRDC"  version u8 (1)  entry*
//!     entry:  path_len u32  path  size u64  mtime i128 (nanoseconds)  inode u64  sha256 (32 bytes)     (integers little endian)
//!
//! An entry is trusted only if its file's modification time is before the cache file's own: a file changed in the same tick of the clock
//! as the cache was written, after its digest was taken, would keep its time and its size, so its digest is taken again. `save` writes
//! the entries this capture remembered and keeps those of other roots, and puts the file in place with a rename, so a reader never sees
//! half of it.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Digest = [32]u8;

/// The name of the cache file.
pub const file_name = "capture-digests";

const magic = "BRDC\x01";

/// What the digest of a file is kept by, besides its path.
pub const Stamp = struct { size: u64, mtime: i128, inode: u64 };

const Entry = struct { stamp: Stamp, sha256: Digest };

pub const DigestCache = struct {
    /// The entries read from the file.
    old: std.StringHashMapUnmanaged(Entry) = .empty,
    /// The modification time of the file read: entries of files modified at it or after it are not trusted.
    written: i128 = std.math.minInt(i128),
    /// The entries remembered by this capture.
    fresh: std.StringArrayHashMapUnmanaged(Entry) = .empty,
    /// The absolute path of the root of this capture and a `/`: `save` drops the old entries below it.
    prefix: []const u8,

    /// The cache read from `dir`, for a capture of the root whose absolute path and a `/` is `prefix`. Read from the file or empty, never
    /// a refusal.
    pub fn load(arena: Allocator, dir: std.fs.Dir, prefix: []const u8) Allocator.Error!DigestCache {
        var c: DigestCache = .{ .prefix = prefix };
        const st = dir.statFile(file_name) catch return c;
        const bytes = dir.readFileAlloc(arena, file_name, std.math.maxInt(u32)) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return c;
        };
        if (!std.mem.startsWith(u8, bytes, magic)) return c;
        var rest = bytes[magic.len..];
        while (rest.len > 0) {
            if (rest.len < 4) return .{ .prefix = prefix };
            const path_len = std.mem.readInt(u32, rest[0..4], .little);
            if (rest.len - 4 < @as(u64, path_len) + 64) return .{ .prefix = prefix };
            const path = rest[4..][0..path_len];
            const fixed = rest[4 + path_len ..][0..64];
            try c.old.put(arena, path, .{
                .stamp = .{
                    .size = std.mem.readInt(u64, fixed[0..8], .little),
                    .mtime = std.mem.readInt(i128, fixed[8..24], .little),
                    .inode = std.mem.readInt(u64, fixed[24..32], .little),
                },
                .sha256 = fixed[32..64].*,
            });
            rest = rest[4 + path_len + 64 ..];
        }
        c.written = st.mtime;
        return c;
    }

    /// The digest of the file at `path` (absolute) if the cache holds it for `stamp` and it was modified before the cache was written.
    pub fn lookup(c: *const DigestCache, path: []const u8, stamp: Stamp) ?Digest {
        const e = c.old.get(path) orelse return null;
        if (!std.meta.eql(e.stamp, stamp) or stamp.mtime >= c.written) return null;
        return e.sha256;
    }

    /// Keeps the digest of the file at `path` (absolute; the cache keeps the slice) for `save`.
    pub fn remember(c: *DigestCache, arena: Allocator, path: []const u8, stamp: Stamp, sha256: Digest) Allocator.Error!void {
        try c.fresh.put(arena, path, .{ .stamp = stamp, .sha256 = sha256 });
    }

    /// Writes the cache to `dir`: the old entries outside this capture's root, then the remembered ones. A temporary file beside it is
    /// written and renamed over it; on a failure the temporary file is removed and the error returned.
    pub fn save(c: *const DigestCache, gpa: Allocator, dir: std.fs.Dir) !void {
        var len: usize = magic.len;
        var old = c.old.iterator();
        while (old.next()) |e| len += if (c.keeps(e.key_ptr.*)) entryLen(e.key_ptr.*) else 0;
        for (c.fresh.keys()) |path| len += entryLen(path);
        const out = try gpa.alloc(u8, len);
        defer gpa.free(out);
        @memcpy(out[0..magic.len], magic);
        var at: usize = magic.len;
        old = c.old.iterator();
        while (old.next()) |e| {
            if (c.keeps(e.key_ptr.*)) at = put(out, at, e.key_ptr.*, e.value_ptr.*);
        }
        for (c.fresh.keys(), c.fresh.values()) |path, e| at = put(out, at, path, e);

        // `.capture-digests.<16 hex>`, ended by a NUL for the call that removes it.
        var tmp: TempName = [_:0]u8{0} ** temp_name_len;
        tmp[0] = '.';
        @memcpy(tmp[1..][0..file_name.len], file_name);
        tmp[1 + file_name.len] = '.';
        const hex = std.fmt.bytesToHex(std.mem.toBytes(std.crypto.random.int(u64)), .lower);
        @memcpy(tmp[2 + file_name.len ..][0..16], &hex);
        dir.writeFile(.{ .sub_path = &tmp, .data = out, .flags = .{ .exclusive = true } }) catch |e| {
            removeTemp(dir, &tmp);
            return e;
        };
        dir.rename(&tmp, file_name) catch |e| {
            removeTemp(dir, &tmp);
            return e;
        };
    }

    /// Whether `save` keeps the old entry of `path`: it is outside this capture's root.
    fn keeps(c: *const DigestCache, path: []const u8) bool {
        return !std.mem.startsWith(u8, path, c.prefix);
    }
};

/// The bytes of the entry of `path`.
fn entryLen(path: []const u8) usize {
    return 4 + path.len + 64;
}

/// Writes the entry of `path` at `at` in `out`; returns where it ends.
fn put(out: []u8, at: usize, path: []const u8, e: Entry) usize {
    const end = at + entryLen(path);
    const b = out[at..end];
    std.mem.writeInt(u32, b[0..4], @intCast(path.len), .little);
    @memcpy(b[4..][0..path.len], path);
    const fixed = b[4 + path.len ..][0..64];
    std.mem.writeInt(u64, fixed[0..8], e.stamp.size, .little);
    std.mem.writeInt(i128, fixed[8..24], e.stamp.mtime, .little);
    std.mem.writeInt(u64, fixed[24..32], e.stamp.inode, .little);
    fixed[32..64].* = e.sha256;
    return end;
}

const temp_name_len = 1 + file_name.len + 1 + 16;

/// The name of a temporary file of `save`.
const TempName = [temp_name_len:0]u8;

/// Removes the temporary file `name` of `dir`, if there is one: a write that failed may have left it, or not. What the call answers
/// changes nothing, so it is not read.
fn removeTemp(dir: std.fs.Dir, name: *const TempName) void {
    _ = std.posix.system.unlinkat(dir.fd, name, 0);
}
