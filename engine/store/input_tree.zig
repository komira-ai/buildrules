//! The input tree of one job: the version 2 tree list (`TSTREE`, tstree.zig) of the paths of a tree the job reads and of the files it is
//! given that are not in the tree (the outputs of its dependencies), made from the folder records (`TSTR`, tstr.zig) of the tree.
//!
//! `inputTree` walks from the root to each path, reading the record of each directory on the way, each record at most once a call. A path
//! that names a directory brings in everything below it, so the records below it are read too. No other record is read: a sibling of a
//! directory on a path is only a name in its parent's record, and is left out. The entries of the list are the paths, the directories
//! above them (with the modes of their records), everything below a path that is a directory, and the extra files; a directory only an
//! extra file implies is 0755. A file of the tree is read from the whole object `cas/l/<sha256>`, as is an extra file with no source.
//!
//! The order of the paths and of the extra files, a path asked twice and a path below another one asked change nothing: the same inputs
//! give the same bytes and the same key. No paths and no extra files give the list of an empty tree, and read nothing. Nothing is written
//! here: the caller stores `InputTree.bytes` create-only under `InputTree.key` (`cas/l/<sha256 of the bytes>`), the ref of the job's tree.
const std = @import("std");
const Allocator = std.mem.Allocator;
const ObjectStore = @import("buck2_graph").graph.ObjectStore;
const tstr = @import("tstr.zig");
const tstree = @import("tstree.zig");

const Digest = tstr.Digest;
const Mode = tstr.Mode;
const Record = tstr.Record;

/// A file of the input tree that is not in the tree, such as the output of a dependency.
pub const Extra = struct {
    /// The `/`-separated names from the root.
    path: []const u8,
    /// The SHA-256 of the contents.
    sha256: Digest,
    /// The length of the contents.
    size: u64,
    mode: Mode,
    /// Where the bytes are; with none, a file of size above 0 is the whole object `cas/l/<sha256>`. A file of size 0 has none.
    from: ?tstree.Source = null,
};

/// The bytes of a version 2 tree list, their SHA-256 and the key the caller writes them under.
pub const InputTree = struct {
    bytes: []u8,
    digest: Digest,
    /// `cas/l/<hex of digest>`.
    key: tstree.Key,
};

pub const Error = error{
    /// A path that is not in the tree, the empty path among them: `Refusal.path`.
    PathMissing,
    /// A path that goes on below a file or a link of the tree: `Refusal.path`, through `Refusal.other`.
    PathThroughFile,
    /// An extra file whose path is empty, has a name that is empty, `.`, `..` or has a NUL, or is over 4096 bytes: `Refusal.path`.
    ExtraBadPath,
    /// An extra file of size 0 with a source, or with a source whose key is empty or over 1024 bytes, or that ends past 2^64.
    ExtraBadSource,
    /// An extra file at a path of the tree, below a file or a link of the tree, or at a directory of the tree, as far as the records read
    /// show the tree: the extra file is `Refusal.path`, the path of the tree `Refusal.other`.
    ExtraCollidesWithTree,
    /// Two extra files at one path, or one below the other: `Refusal.path`, and the same path or the one above it, `Refusal.other`.
    ExtrasCollide,
    /// No object has the key of a record (`Refusal.key`).
    RecordMissing,
    /// The object under a record's key hashes to another digest (`Refusal.actual`).
    RecordWrongDigest,
    /// The object hashes to its digest but is not a record: `Refusal.parse`.
    RecordUnreadable,
    /// The store failed the read of a record: `Refusal.store`.
    StoreFailed,
    /// A name over 255 bytes, which a list cannot hold: `Refusal.path`.
    NameTooLong,
    /// A list over 256 MiB: `Refusal.size`.
    TooLarge,
} || Allocator.Error;

/// What was refused. A path is a slice of a path or an extra file `inputTree` was handed, or made from the arena it was handed.
pub const Refusal = struct {
    path: []const u8 = "",
    other: []const u8 = "",
    /// The key of a record that was not read.
    key: tstr.Key = undefined,
    actual: Digest = undefined,
    parse: tstr.ParseError = error.Truncated,
    store: anyerror = error.Unexpected,
    size: usize = 0,
};

/// Makes the input tree of `paths` of the tree whose root record is `root`, and of the files `extras`, reading from `store` the record of
/// each directory on a path and below a path that is a directory, and no other, each at most once. Writes nothing. On an error,
/// `refusal` says what was refused (see `Error`); a path refused is the first in sorted order. The result, the records read and the
/// paths of a refusal are allocated from `arena`, which the caller frees.
pub fn inputTree(
    arena: Allocator,
    store: ObjectStore,
    root: Digest,
    paths: []const []const u8,
    extras: []const Extra,
    refusal: *Refusal,
) Error!InputTree {
    const sorted = try arena.dupe([]const u8, paths);
    std.mem.sort([]const u8, sorted, {}, bytesLess);
    var walk: Walk = .{ .arena = arena, .store = store, .refusal = refusal };
    for (sorted, 0..) |path, i| {
        if (i > 0 and std.mem.eql(u8, sorted[i - 1], path)) continue;
        try walk.addPath(root, path);
    }
    const by_path = try extrasByPath(arena, extras, refusal);
    for (by_path) |extra| try walk.checkExtra(root, extra);

    var entries: std.ArrayList(tstree.Entry) = .empty;
    var it = walk.entries.iterator();
    while (it.next()) |e| try entries.append(arena, .{ .path = e.key_ptr.*, .kind = e.value_ptr.* });
    for (by_path) |extra| {
        const source = extra.from orelse try whole(arena, extra.sha256, extra.size);
        try entries.append(arena, .{ .path = extra.path, .kind = .{ .file = .{
            .mode = extra.mode,
            .size = extra.size,
            .source = source,
            .sha256 = extra.sha256,
        } } });
    }
    var fault: tstree.Fault = .{};
    const bytes = tstree.encode(arena, entries.items, &fault) catch |e| {
        refusal.* = .{ .path = fault.path, .size = fault.size };
        return e;
    };
    const digest = tstr.digestOf(bytes);
    return .{ .bytes = bytes, .digest = digest, .key = tstree.keyOf(digest) };
}

fn bytesLess(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

fn extraLess(_: void, x: Extra, y: Extra) bool {
    return bytesLess({}, x.path, y.path);
}

/// The source of a file of `size` bytes that is the whole object `cas/l/<sha256>`; none for a file of size 0.
fn whole(arena: Allocator, sha256: Digest, size: u64) Allocator.Error!?tstree.Source {
    if (size == 0) return null;
    const key = tstree.keyOf(sha256);
    return .{ .key = try arena.dupe(u8, &key), .offset = 0 };
}

/// The first name of `rest` and what follows its `/`, if anything does.
fn firstName(rest: []const u8) struct { name: []const u8, tail: ?[]const u8 } {
    const at = std.mem.indexOfScalar(u8, rest, '/') orelse return .{ .name = rest, .tail = null };
    return .{ .name = rest[0..at], .tail = rest[at + 1 ..] };
}

/// The part of `path` up to and with the name before `tail` (all of it when there is no tail).
fn upTo(path: []const u8, tail: ?[]const u8) []const u8 {
    const cut = if (tail) |t| t.len + 1 else 0;
    return path[0 .. path.len - cut];
}

/// The extra files sorted by path, each checked alone (its path, then its source, in the order handed) and against the others.
fn extrasByPath(arena: Allocator, extras: []const Extra, refusal: *Refusal) Error![]const Extra {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (extras) |e| {
        var names = std.mem.splitScalar(u8, e.path, '/');
        var names_ok = true;
        while (names.next()) |n| names_ok = names_ok and tstr.isValidName(n);
        if (e.path.len > tstree.max_path_bytes or !names_ok) {
            refusal.* = .{ .path = e.path };
            return error.ExtraBadPath;
        }
        if (e.from) |from| {
            const past_end = std.math.add(u64, from.offset, e.size) catch null;
            if (e.size == 0 or from.key.len == 0 or from.key.len > tstree.max_key_bytes or past_end == null) {
                refusal.* = .{ .path = e.path };
                return error.ExtraBadSource;
            }
        }
        const slot = try seen.getOrPut(arena, e.path);
        if (slot.found_existing) {
            refusal.* = .{ .path = e.path, .other = e.path };
            return error.ExtrasCollide;
        }
    }
    const sorted = try arena.dupe(Extra, extras);
    std.mem.sort(Extra, sorted, {}, extraLess);
    for (sorted) |e| {
        var at: usize = 0;
        while (std.mem.indexOfScalarPos(u8, e.path, at, '/')) |cut| : (at = cut + 1) {
            if (seen.contains(e.path[0..cut])) {
                refusal.* = .{ .path = e.path, .other = e.path[0..cut] };
                return error.ExtrasCollide;
            }
        }
    }
    return sorted;
}

/// The records read so far and the entries of the tree they gave.
const Walk = struct {
    arena: Allocator,
    store: ObjectStore,
    refusal: *Refusal,
    records: std.AutoHashMapUnmanaged(Digest, Record) = .empty,
    entries: std.StringHashMapUnmanaged(tstree.Kind) = .empty,

    /// The record `digest`, read from the store the first time it is asked for: the object `trees/<digest>`, whose bytes must hash to
    /// `digest` and be a record.
    fn record(w: *Walk, digest: Digest) Error!Record {
        if (w.records.get(digest)) |known| return known;
        const key = tstr.keyOf(digest);
        const bytes = w.store.get(w.arena, &key) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            w.refusal.* = .{ .key = key, .store = e };
            return if (e == error.NotFound) error.RecordMissing else error.StoreFailed;
        };
        const actual = tstr.digestOf(bytes);
        if (!std.mem.eql(u8, &actual, &digest)) {
            w.refusal.* = .{ .key = key, .actual = actual };
            return error.RecordWrongDigest;
        }
        const parsed = tstr.parse(w.arena, bytes) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            w.refusal.* = .{ .key = key, .parse = @errorCast(e) };
            return error.RecordUnreadable;
        };
        try w.records.put(w.arena, digest, parsed);
        return parsed;
    }

    /// Walks from the root to `path`, adding each directory on the way, then the entry `path` names and, for a directory, everything
    /// below it.
    fn addPath(w: *Walk, root: Digest, path: []const u8) Error!void {
        var digest = root;
        var dir: []const u8 = "";
        var rest = path;
        while (true) {
            const step = firstName(rest);
            const here = upTo(path, step.tail);
            const rec = try w.record(digest);
            if (dir.len > 0) try w.entries.put(w.arena, dir, .{ .dir = rec.mode });
            const found = rec.child(step.name) orelse {
                w.refusal.* = .{ .path = path };
                return error.PathMissing;
            };
            const tail = step.tail orelse return w.take(here, found);
            switch (found) {
                .dir => |d| {
                    digest = d.digest;
                    dir = here;
                    rest = tail;
                },
                else => {
                    w.refusal.* = .{ .path = path, .other = here };
                    return error.PathThroughFile;
                },
            }
        }
    }

    /// Adds the entry `found` at `path` and, for a directory, everything below it.
    fn take(w: *Walk, path: []const u8, found: tstr.Child) Error!void {
        const Pending = struct { path: []const u8, child: tstr.Child };
        var stack: std.ArrayList(Pending) = .empty;
        try stack.append(w.arena, .{ .path = path, .child = found });
        while (stack.pop()) |p| {
            const kind: tstree.Kind = switch (p.child) {
                .dir => |d| blk: {
                    const rec = try w.record(d.digest);
                    for (rec.children) |kid| {
                        const below = try std.fmt.allocPrint(w.arena, "{s}/{s}", .{ p.path, kid.name() });
                        try stack.append(w.arena, .{ .path = below, .child = kid });
                    }
                    break :blk .{ .dir = rec.mode };
                },
                .file => |f| .{ .file = .{ .mode = f.mode, .size = f.size, .source = try whole(w.arena, f.sha256, f.size), .sha256 = f.sha256 } },
                .symlink => |l| .{ .symlink = l.target },
            };
            try w.entries.put(w.arena, p.path, kind);
        }
    }

    /// Refuses `extra` if, in the records read, its path is one of the tree, or a name above it is a file or a link of the tree. A
    /// directory whose record was not read is not looked into.
    fn checkExtra(w: *Walk, root: Digest, extra: Extra) Error!void {
        var digest = root;
        var rest = extra.path;
        while (w.records.get(digest)) |rec| {
            const step = firstName(rest);
            const found = rec.child(step.name) orelse return;
            if (step.tail) |tail| {
                if (found == .dir) {
                    digest = found.dir.digest;
                    rest = tail;
                    continue;
                }
            }
            w.refusal.* = .{ .path = extra.path, .other = upTo(extra.path, step.tail) };
            return error.ExtraCollidesWithTree;
        }
    }
};
