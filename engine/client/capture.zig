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
//! The directory is read through a `DirTree` (engine/tree), the one reader of the operating system's files in the engine: its listings
//! give each entry's mode bits, size, modification time and inode, and the target of a link.
//!
//! A file's digest is taken from its bytes, or from the digest cache (digest_cache.zig) when its absolute path, size, modification time
//! and inode are those the cache holds and the store holds the bytes of that digest; when it does not, the file is read. A file is checked
//! against a change while it is read: as many bytes as its size must be read, and its inode, size and modification time after the read
//! must be those the walk listed. A file that fails the check is refused by its path (`error.FileChanged`).
//!
//! The same tree gives the same T wherever it is checked out: nothing of the directory's own path, of times or of owners goes in it.
const std = @import("std");
const Allocator = std.mem.Allocator;
const ObjectStore = @import("buck2_graph").graph.ObjectStore;
const store = @import("store");
const tree = @import("tree");
const ignore = @import("ignore.zig");
const digest_cache = @import("digest_cache.zig");

const tstr = store.tstr;
const tstree = store.tstree;
const DirTree = tree.DirTree;
const Detail = DirTree.Detail;

pub const Digest = tstr.Digest;

/// Called with the path of each file whose bytes are read, once they are read and before the file is checked against a change: what a
/// caller that reports progress listens to.
pub const Hook = struct {
    ctx: *anyopaque,
    read: *const fn (ctx: *anyopaque, path: []const u8) void,
};

pub const Options = struct {
    /// The `ignore` entries of the RULES.toml at the root of the directory.
    ignore: []const []const u8 = &.{},
    /// The digest cache, whose prefix is the absolute path of the directory captured and a `/`; with none, every file is read. The
    /// capture remembers in it the digest of each file; the caller encodes it after the capture and keeps the bytes.
    cache: ?*digest_cache.DigestCache = null,
    hook: ?Hook = null,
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
    /// A directory, a file or a link that could not be listed or read: `Refusal.path` (empty for the root), and what the tree answered,
    /// `Refusal.failure`.
    ReadFailed,
    /// The store failed to answer whether it has an object, or to write one: `Refusal.key`, `Refusal.cause`.
    StoreFailed,
} || Allocator.Error;

/// What was refused (see `Error`).
pub const Refusal = struct {
    path: []const u8 = "",
    key: []const u8 = "",
    cause: anyerror = error.Unexpected,
    failure: tree.Failure = .{},
};

/// Captures the directory of `root` into `objects` and returns T. `arena` holds the result and what the walk keeps (paths, records),
/// and the caller frees it; `gpa` holds the bytes of one file at a time. On an error, `refusal` says what was refused.
pub fn capture(arena: Allocator, gpa: Allocator, objects: ObjectStore, root: *DirTree, options: Options, refusal: *Refusal) Error!Capture {
    var w: Walk = .{ .arena = arena, .gpa = gpa, .objects = objects, .dir = root, .hook = options.hook, .cache = options.cache, .refusal = refusal };
    var bad: []const u8 = "";
    w.ignores = ignore.Ignores.init(arena, options.ignore, &bad) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        refusal.* = .{ .path = bad, .cause = e };
        return error.BadIgnoreEntry;
    };
    const digest = try w.directory("");
    return .{ .root = digest, .key = tstr.keyOf(digest), .stats = w.stats, .skipped = w.skipped.items };
}

fn stampOf(d: Detail) digest_cache.Stamp {
    return .{ .size = d.size, .mtime = d.mtime, .inode = d.inode };
}

/// The state of one capture.
const Walk = struct {
    arena: Allocator,
    gpa: Allocator,
    objects: ObjectStore,
    dir: *DirTree,
    hook: ?Hook,
    cache: ?*digest_cache.DigestCache,
    refusal: *Refusal,
    ignores: ignore.Ignores = .{},
    /// The names of the path of the directory being walked, from the root.
    names: std.ArrayList([]const u8) = .empty,
    /// The keys the store is known to hold.
    known: std.StringHashMapUnmanaged(void) = .empty,
    skipped: std.ArrayList([]const u8) = .empty,
    stats: Stats = .{},

    /// Refuses `path`, which the tree failed to list or read (`failure`, whose message is kept in the walk's arena), or passes on
    /// OutOfMemory.
    fn readFailed(w: *Walk, e: tree.Error, path: []const u8, failure: tree.Failure) Error {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        const message = try w.arena.dupe(u8, failure.message);
        w.refusal.* = .{ .path = path, .cause = e, .failure = .{ .class = failure.class, .input = path, .message = message } };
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

    /// The record of the directory at `path` (empty for the root), stored; returns its digest.
    fn directory(w: *Walk, path: []const u8) Error!Digest {
        w.stats.dirs += 1;
        var failure: tree.Failure = .{};
        const listing = w.dir.listDetail(w.arena, path, &failure) catch |e| return w.readFailed(e, path, failure);
        const frames = w.ignores.frames.items.len;
        defer w.ignores.frames.shrinkRetainingCapacity(frames);
        for (listing.entries) |l| {
            if (!std.mem.eql(u8, l.name, ".gitignore") or l.detail.kind != .file) continue;
            const bytes = try w.read(w.arena, try tree.join(w.arena, path, l.name), l.detail);
            const rules = try ignore.parseGitignore(w.arena, bytes);
            try w.ignores.frames.append(w.arena, .{ .depth = w.names.items.len, .rules = rules });
        }

        var children: std.ArrayList(tstr.Child) = .empty;
        var paths: std.ArrayList([]const u8) = .empty;
        for (listing.entries) |l| {
            if (std.mem.eql(u8, l.name, ".git")) continue;
            try w.names.append(w.arena, l.name);
            defer w.names.items.len -= 1;
            if (w.ignores.ignored(w.names.items, l.detail.kind == .directory)) continue;
            const child_path = try tree.join(w.arena, path, l.name);
            const child: tstr.Child = switch (l.detail.kind) {
                .directory => .{ .dir = .{ .name = l.name, .digest = try w.directory(child_path) } },
                .file => blk: {
                    w.stats.files += 1;
                    break :blk .{ .file = .{ .name = l.name, .mode = l.detail.mode, .size = l.detail.size, .sha256 = try w.file(child_path, l.detail) } };
                },
                .symlink => blk: {
                    w.stats.symlinks += 1;
                    const target = w.dir.readLink(w.arena, child_path, &failure) catch |e| return w.readFailed(e, child_path, failure);
                    break :blk .{ .symlink = .{ .name = l.name, .target = target } };
                },
                .other => {
                    try w.skipped.append(w.arena, child_path);
                    continue;
                },
            };
            try children.append(w.arena, child);
            try paths.append(w.arena, child_path);
        }

        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(w.arena, .{ .mode = listing.self.mode, .children = children.items }, &fault) catch |e| {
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

    /// The digest of the regular file at `path`, listed as `listed`, its bytes stored if the store lacks them.
    fn file(w: *Walk, path: []const u8, listed: Detail) Error!Digest {
        const stamp = stampOf(listed);
        if (stamp.size == 0) return tstr.digestOf("");
        const abs = if (w.cache) |c| try std.mem.concat(w.arena, u8, &.{ c.prefix, path }) else "";
        const hit: ?Digest = if (w.cache) |c| c.lookup(abs, stamp) else null;
        if (hit) |cached| {
            if (try w.has(try w.arena.dupe(u8, &tstree.keyOf(cached)))) {
                w.stats.cached += 1;
                try w.cache.?.remember(w.arena, abs, stamp, cached);
                return cached;
            }
        }
        // The bytes of one file at a time, freed once they are stored.
        var bytes_arena = std.heap.ArenaAllocator.init(w.gpa);
        defer bytes_arena.deinit();
        const bytes = try w.read(bytes_arena.allocator(), path, listed);
        w.stats.hashed += 1;
        const digest = tstr.digestOf(bytes);
        if (w.cache) |c| try c.remember(w.arena, abs, stamp, digest);
        const key = try w.arena.dupe(u8, &tstree.keyOf(digest));
        if (!try w.has(key)) try w.putBlob(key, bytes);
        return digest;
    }

    /// The bytes of the regular file at `path`, listed as `listed` (allocated with `a`), checked against a change: see the file comment.
    fn read(w: *Walk, a: Allocator, path: []const u8, listed: Detail) Error![]const u8 {
        var failure: tree.Failure = .{};
        const bytes = w.dir.tree().read(a, path, &failure) catch |e| return w.readFailed(e, path, failure);
        if (w.hook) |h| h.read(h.ctx, path);
        const after = w.dir.detail(a, path, &failure) catch |e| return w.readFailed(e, path, failure);
        if (bytes.len != listed.size or !std.meta.eql(stampOf(after), stampOf(listed))) return w.changed(path);
        return bytes;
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
