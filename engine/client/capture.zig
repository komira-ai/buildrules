//! The capture of a working tree: the tree of a directory, stored as folder records (`TSTR`, engine/store/tstr.zig) and file blobs in an
//! object store, and named by the digest of its root record, the tree T a build reads.
//!
//! `capture` walks the directory depth first, each directory's entries in the bytewise order of their names. A regular file is its mode
//! bits (permissions with setuid, setgid and sticky), its size and the SHA-256 of its bytes; a symbolic link is its target, never followed;
//! a directory is the digest of its record. A path the `ignore` entries of RULES.toml or a `.gitignore` of the tree names is left out
//! (ignore.zig), and so is every `.git`. Anything else (a socket, a pipe, a device) is left out and listed in `Capture.skipped`.
//!
//! What is stored is only what the store lacks, and it is stored create-only: a file's bytes as the object `cas/l/<sha256>` (a file of
//! size 0 has none), each record as `trees/<sha256 of the record>` once every object it names is stored, so an interrupted capture never
//! leaves a record that names a missing object. Whether the store has an object is asked of it by reading its first byte; an object asked
//! about once is not asked about again in the same capture. So a capture of an unchanged tree writes nothing, and one of a tree with one
//! file edited writes that file's bytes and the records of the directories above it.
//!
//! A file's digest is taken from its bytes, or from the digest cache (digest_cache.zig) when its absolute path, size, modification time
//! and inode are those the cache holds and the store holds the bytes of that digest; when it does not, the file is read. A file is checked
//! against a change while it is read: its inode, size and modification time when opened, and again after it is read, must be those the
//! walk listed, with as many bytes read as its size. A file that fails the check is refused by its path (`error.FileChanged`).
//!
//! The same tree gives the same T wherever it is checked out: nothing of the directory's own path, of times or of owners goes in it.
const std = @import("std");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const ObjectStore = @import("graph").ObjectStore;
const store = @import("store");
const ignore = @import("ignore.zig");
const digest_cache = @import("digest_cache.zig");

const tstr = store.tstr;
const tstree = store.tstree;

pub const Digest = tstr.Digest;

/// Called with the path of each file whose bytes are read, once it is open and checked against its listing and before its bytes are read:
/// what a caller that reports progress listens to.
pub const Hook = struct {
    ctx: *anyopaque,
    read: *const fn (ctx: *anyopaque, path: []const u8) void,
};

pub const Options = struct {
    /// The `ignore` entries of the RULES.toml at the root of the directory.
    ignore: []const []const u8 = &.{},
    /// The digest cache; with none, every file is read.
    cache: ?Cache = null,
    hook: ?Hook = null,
};

pub const Cache = struct {
    /// The directory of the cache file: the user's cache directory.
    dir: std.fs.Dir,
    /// The absolute path of the directory captured, which the cache keeps its files' digests by.
    root_path: []const u8,
};

/// What a capture found and wrote.
pub const Stats = struct {
    files: u64 = 0,
    dirs: u64 = 0,
    symlinks: u64 = 0,
    /// Files whose bytes were read to take their digest.
    hashed: u64 = 0,
    /// Files whose digest came from the digest cache.
    cached: u64 = 0,
    /// Objects of file bytes written, and their bytes.
    blobs_written: u64 = 0,
    bytes_written: u64 = 0,
    /// Folder records written.
    records_written: u64 = 0,
};

pub const Capture = struct {
    /// T: the digest of the root's record.
    root: Digest,
    /// `trees/<hex of root>`.
    key: tstr.Key,
    stats: Stats,
    /// The paths left out for being neither a file, a directory nor a link, in the order of the walk.
    skipped: []const []const u8,
    /// Why the digest cache was not written, when it was not; the capture holds either way.
    cache_error: ?anyerror,
};

pub const Error = error{
    /// An `ignore` entry of RULES.toml that is not a glob of the form the schema gives: `Refusal.path` is the entry, `Refusal.cause`
    /// the `ignore.GlobError`.
    BadIgnoreEntry,
    /// A file that changed while it was read: `Refusal.path`.
    FileChanged,
    /// A name, or the target of a link, that a folder record cannot hold (it is not UTF-8): `Refusal.path` is the entry, `Refusal.cause`
    /// the `tstr.EncodeError`.
    Unrecordable,
    /// A directory, a file or a link that could not be listed, read or opened: `Refusal.path` (empty for the root), `Refusal.cause`.
    ReadFailed,
    /// The store failed to answer whether it has an object, or to write one: `Refusal.key`, `Refusal.cause`.
    StoreFailed,
} || Allocator.Error;

/// What was refused (see `Error`).
pub const Refusal = struct {
    path: []const u8 = "",
    key: []const u8 = "",
    cause: anyerror = error.Unexpected,
};

/// Captures the directory `root` (opened to be iterated) into `objects` and returns T. `arena` holds the result and what the walk keeps
/// (paths, records), and the caller frees it; `gpa` holds the bytes of one file at a time. On an error, `refusal` says what was refused.
pub fn capture(arena: Allocator, gpa: Allocator, objects: ObjectStore, root: std.fs.Dir, options: Options, refusal: *Refusal) Error!Capture {
    var w: Walk = .{ .arena = arena, .gpa = gpa, .objects = objects, .hook = options.hook, .refusal = refusal };
    var bad: []const u8 = "";
    w.ignores = ignore.Ignores.init(arena, options.ignore, &bad) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        refusal.* = .{ .path = bad, .cause = e };
        return error.BadIgnoreEntry;
    };
    if (options.cache) |c| {
        w.cache = try digest_cache.DigestCache.load(arena, c.dir, try std.mem.concat(arena, u8, &.{ c.root_path, "/" }));
    }
    const digest = try w.directory(root, "");
    var cache_error: ?anyerror = null;
    if (options.cache) |c| w.cache.?.save(gpa, c.dir) catch |e| {
        cache_error = e;
    };
    return .{ .root = digest, .key = tstr.keyOf(digest), .stats = w.stats, .skipped = w.skipped.items, .cache_error = cache_error };
}

fn modeOf(st: posix.Stat) tstr.Mode {
    return @truncate(st.mode & 0o7777);
}

fn mtimeOf(st: posix.Stat) i128 {
    const ts = st.mtime();
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

fn stampOf(st: posix.Stat) digest_cache.Stamp {
    return .{ .size = @intCast(st.size), .mtime = mtimeOf(st), .inode = st.ino };
}

/// The stamp of an open file. `fstat` of an open descriptor fails only for a descriptor that is not open; were it to fail, the status
/// stays all zero, whose stamp (size, time and inode 0) is no listed file's, so the file is refused as changed. So what the call answers
/// is not read.
fn stampOfFd(fd: posix.fd_t) digest_cache.Stamp {
    var st = std.mem.zeroes(posix.Stat);
    _ = posix.system.fstat(fd, &st);
    return stampOf(st);
}

/// The state of one capture.
const Walk = struct {
    arena: Allocator,
    gpa: Allocator,
    objects: ObjectStore,
    hook: ?Hook,
    refusal: *Refusal,
    ignores: ignore.Ignores = .{},
    cache: ?digest_cache.DigestCache = null,
    /// The names of the path of the directory being walked, from the root.
    names: std.ArrayList([]const u8) = .empty,
    /// The keys the store is known to hold.
    known: std.StringHashMapUnmanaged(void) = .empty,
    skipped: std.ArrayList([]const u8) = .empty,
    stats: Stats = .{},

    fn readFailed(w: *Walk, path: []const u8, cause: anyerror) Error {
        w.refusal.* = .{ .path = path, .cause = cause };
        return error.ReadFailed;
    }

    fn changed(w: *Walk, path: []const u8) Error {
        w.refusal.* = .{ .path = path, .cause = error.FileChanged };
        return error.FileChanged;
    }

    fn storeFailed(w: *Walk, key: []const u8, cause: anyerror) Error {
        w.refusal.* = .{ .key = key, .cause = cause };
        return error.StoreFailed;
    }

    /// One entry of a directory, as the walk listed it.
    const Listed = struct { name: []const u8, path: []const u8, stat: posix.Stat };

    /// A directory as the walk listed it: its own status and its entries.
    const Listing = struct { self: posix.Stat, entries: []const Listed };

    /// The record of the directory `dir` at `path` (empty for the root), stored; returns its digest.
    fn directory(w: *Walk, dir: std.fs.Dir, path: []const u8) Error!Digest {
        w.stats.dirs += 1;
        const listing = try w.list(dir, path);
        const frames = w.ignores.frames.items.len;
        defer w.ignores.frames.shrinkRetainingCapacity(frames);
        for (listing.entries) |l| {
            if (!std.mem.eql(u8, l.name, ".gitignore") or !posix.S.ISREG(l.stat.mode)) continue;
            const bytes = try w.read(dir, l);
            defer w.gpa.free(bytes);
            const rules = try ignore.parseGitignore(w.arena, try w.arena.dupe(u8, bytes));
            try w.ignores.frames.append(w.arena, .{ .depth = w.names.items.len, .rules = rules });
        }

        var children: std.ArrayList(tstr.Child) = .empty;
        var paths: std.ArrayList([]const u8) = .empty;
        for (listing.entries) |l| {
            try w.names.append(w.arena, l.name);
            defer w.names.items.len -= 1;
            const is_dir = posix.S.ISDIR(l.stat.mode);
            if (w.ignores.ignored(w.names.items, is_dir)) continue;
            const child: tstr.Child = if (is_dir) blk: {
                var sub = dir.openDir(l.name, .{ .iterate = true, .no_follow = true }) catch |e| return w.readFailed(l.path, e);
                defer sub.close();
                break :blk .{ .dir = .{ .name = l.name, .digest = try w.directory(sub, l.path) } };
            } else if (posix.S.ISREG(l.stat.mode)) blk: {
                w.stats.files += 1;
                break :blk .{ .file = .{ .name = l.name, .mode = modeOf(l.stat), .size = @intCast(l.stat.size), .sha256 = try w.file(dir, l) } };
            } else if (posix.S.ISLNK(l.stat.mode)) blk: {
                w.stats.symlinks += 1;
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                const target = dir.readLink(l.name, &buf) catch |e| return w.readFailed(l.path, e);
                break :blk .{ .symlink = .{ .name = l.name, .target = try w.arena.dupe(u8, target) } };
            } else {
                try w.skipped.append(w.arena, l.path);
                continue;
            };
            try children.append(w.arena, child);
            try paths.append(w.arena, l.path);
        }

        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(w.arena, .{ .mode = modeOf(listing.self), .children = children.items }, &fault) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            w.refusal.* = .{ .path = paths.items[fault.at], .cause = e };
            return error.Unrecordable;
        };
        const digest = tstr.digestOf(bytes);
        const key = try w.arena.dupe(u8, &tstr.keyOf(digest));
        if (!try w.has(key)) {
            if (try w.put(key, bytes)) w.stats.records_written += 1;
        }
        return digest;
    }

    /// The status of `dir` itself and its entries other than `.git`, sorted by name, each with its path and its status (a link's own).
    fn list(w: *Walk, dir: std.fs.Dir, path: []const u8) Error!Listing {
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (it.next() catch |e| return w.readFailed(path, e)) |entry| {
            if (!std.mem.eql(u8, entry.name, ".git")) try names.append(w.arena, try w.arena.dupe(u8, entry.name));
        }
        std.mem.sort([]const u8, names.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        // The directory's own status is the first asked for, by the name `.`.
        const entries = try w.arena.alloc(Listed, names.items.len + 1);
        for (entries, 0..) |*l, i| {
            const name = if (i == 0) "." else names.items[i - 1];
            const child_path = if (i == 0) path else if (path.len == 0) name else try std.mem.concat(w.arena, u8, &.{ path, "/", name });
            const st = posix.fstatat(dir.fd, name, posix.AT.SYMLINK_NOFOLLOW) catch |e| return w.readFailed(child_path, e);
            l.* = .{ .name = name, .path = child_path, .stat = st };
        }
        return .{ .self = entries[0].stat, .entries = entries[1..] };
    }

    /// The digest of the regular file `l` of `dir`, its bytes stored if the store lacks them.
    fn file(w: *Walk, dir: std.fs.Dir, l: Listed) Error!Digest {
        const stamp = stampOf(l.stat);
        if (stamp.size == 0) return tstr.digestOf("");
        const abs = if (w.cache) |c| try std.mem.concat(w.arena, u8, &.{ c.prefix, l.path }) else "";
        const hit: ?Digest = if (w.cache) |c| c.lookup(abs, stamp) else null;
        if (hit) |cached| {
            if (try w.has(try w.arena.dupe(u8, &tstree.keyOf(cached)))) {
                w.stats.cached += 1;
                try w.cache.?.remember(w.arena, abs, stamp, cached);
                return cached;
            }
        }
        const bytes = try w.read(dir, l);
        defer w.gpa.free(bytes);
        w.stats.hashed += 1;
        const digest = tstr.digestOf(bytes);
        if (w.cache) |*c| try c.remember(w.arena, abs, stamp, digest);
        const key = try w.arena.dupe(u8, &tstree.keyOf(digest));
        if (!try w.has(key)) try w.putBlob(key, bytes);
        return digest;
    }

    /// The bytes of the regular file `l` of `dir` (allocated with `gpa`), checked against a change: see the file comment.
    fn read(w: *Walk, dir: std.fs.Dir, l: Listed) Error![]u8 {
        const listed = stampOf(l.stat);
        const f = dir.openFile(l.name, .{}) catch |e| return w.readFailed(l.path, e);
        defer f.close();
        if (!std.meta.eql(stampOfFd(f.handle), listed)) return w.changed(l.path);
        if (w.hook) |h| h.read(h.ctx, l.path);
        // One byte more than the size, so a file that grew is seen.
        const buf = try w.gpa.alloc(u8, listed.size + 1);
        errdefer w.gpa.free(buf);
        const n = f.preadAll(buf, 0) catch |e| return w.readFailed(l.path, e);
        if (n != listed.size or !std.meta.eql(stampOfFd(f.handle), listed)) return w.changed(l.path);
        return w.gpa.realloc(buf, listed.size);
    }

    /// Whether the store holds `key`: known from earlier in this capture, or its first byte read.
    fn has(w: *Walk, key: []const u8) Error!bool {
        if (w.known.contains(key)) return true;
        var first: [1]u8 = undefined;
        w.objects.get_range(key, 0, &first) catch |e| {
            if (e == error.NotFound) return false;
            return w.storeFailed(key, e);
        };
        try w.known.put(w.arena, key, {});
        return true;
    }

    /// Writes `bytes` under `key`, create-only; returns whether this capture wrote it (a key another writer wrote meanwhile is as good).
    fn put(w: *Walk, key: []const u8, bytes: []const u8) Error!bool {
        try w.known.put(w.arena, key, {});
        w.objects.put_create_only(key, bytes) catch |e| {
            if (e == error.Exists) return false;
            return w.storeFailed(key, e);
        };
        return true;
    }

    fn putBlob(w: *Walk, key: []const u8, bytes: []const u8) Error!void {
        if (!try w.put(key, bytes)) return;
        w.stats.blobs_written += 1;
        w.stats.bytes_written += bytes.len;
    }
};
