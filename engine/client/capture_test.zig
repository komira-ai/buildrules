//! The capture of a working tree: the same tree gives the same T, whatever order it was made in and wherever it is checked out; an edit
//! writes the file's bytes and its ancestors' records and nothing else; what an ignore names stays out of T; links, modes and empty files
//! are stored as they are; the digest cache spares reading files; and every refusal names what was refused.
const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const store = @import("store");
const tree_mod = @import("tree");
const DirTree = tree_mod.DirTree;
const capture = @import("capture.zig");
const digest_cache = @import("digest_cache.zig");
const kit = @import("kit_test.zig");

const tstr = store.tstr;
const Digest = tstr.Digest;

/// A scratch directory of a test, opened to be iterated.
fn scratch() t.TmpDir {
    return t.tmpDir(.{ .iterate = true });
}

/// `capture.capture` of the directory `dir`, read through a `DirTree`.
fn captureDir(a: Allocator, gpa: Allocator, objects: @import("graph").ObjectStore, dir: std.fs.Dir, options: capture.Options, refusal: *capture.Refusal) capture.Error!capture.Capture {
    var tree = DirTree.init(dir);
    return capture.capture(a, gpa, objects, &tree, options, refusal);
}

/// The clock time a cache is parsed at: after `kit.long_ago` and after the times of the files a test writes now.
const now: i128 = 4_000_000_000 * std.time.ns_per_s;

/// The digest cache of a caller: its bytes between captures, kept as a caller keeps them in a file.
const CacheFile = struct {
    bytes: []const u8 = "",

    /// The cache of the bytes kept, for the directory at the absolute path `root_path`.
    fn load(cf: *const CacheFile, a: Allocator, root_path: []const u8) !digest_cache.DigestCache {
        return digest_cache.DigestCache.parse(a, cf.bytes, try std.mem.concat(a, u8, &.{ root_path, "/" }), now);
    }

    /// Keeps the bytes of `c`.
    fn keep(cf: *CacheFile, a: Allocator, c: *const digest_cache.DigestCache) !void {
        const bytes = try c.encode(t.allocator);
        defer t.allocator.free(bytes);
        cf.bytes = try a.dupe(u8, bytes);
    }

    /// Captures `dir`, at the absolute path `root_path`, into `m` with `options` and the cache, and keeps the cache.
    fn captured(cf: *CacheFile, a: Allocator, m: *kit.MemStore, dir: std.fs.Dir, root_path: []const u8, options: capture.Options) !capture.Capture {
        var c = try cf.load(a, root_path);
        var with = options;
        with.cache = &c;
        const got = try run(a, m, dir, with);
        try cf.keep(a, &c);
        return got;
    }
};

/// Captures `dir` into `m` with `options`, the bytes of files in the testing allocator.
fn run(a: Allocator, m: *kit.MemStore, dir: std.fs.Dir, options: capture.Options) !capture.Capture {
    var refusal: capture.Refusal = .{};
    return captureDir(a, t.allocator, m.store(), dir, options, &refusal);
}

/// The record `digest` as `m` holds it.
fn recordOf(a: Allocator, m: *kit.MemStore, digest: Digest) !tstr.Record {
    return tstr.parse(a, m.objects.get(&tstr.keyOf(digest)).?);
}

/// The names of the children of `r`.
fn names(a: Allocator, r: tstr.Record) ![]const []const u8 {
    const out = try a.alloc([]const u8, r.children.len);
    for (r.children, out) |c, *n| n.* = c.name();
    return out;
}

/// The digest of the directory `path` (`/`-separated) below the root `root`.
fn dirDigest(a: Allocator, m: *kit.MemStore, root: Digest, path: []const u8) !Digest {
    var d = root;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |n| d = (try recordOf(a, m, d)).child(n).?.dir.digest;
    return d;
}

/// The files of the tree of the first tests, written in the order given.
const Plain = struct { path: []const u8, bytes: []const u8, mode: std.fs.File.Mode };

const plain = [_]Plain{
    .{ .path = "z.txt", .bytes = "zed\n", .mode = 0o644 },
    .{ .path = "a/b.txt", .bytes = "bee\n", .mode = 0o600 },
    .{ .path = "a/c/x", .bytes = "ex", .mode = 0o755 },
    .{ .path = "a/c/y", .bytes = "why", .mode = 0o644 },
    .{ .path = "m/n/o.txt", .bytes = "deep", .mode = 0o644 },
};

fn writeAll(dir: std.fs.Dir, files: []const Plain, reverse: bool) !void {
    var i: usize = 0;
    while (i < files.len) : (i += 1) {
        const f = files[if (reverse) files.len - 1 - i else i];
        try kit.write(dir, f.path, f.bytes, f.mode);
    }
    try dir.symLink("a/c", "link", .{});
}

test "capture: an unchanged tree gives the same T twice, and a tree made in another order gives the same T" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var one = scratch();
    defer one.cleanup();
    try writeAll(one.dir, &plain, false);
    var m: kit.MemStore = .{ .a = a };
    const first = try run(a, &m, one.dir, .{});
    try t.expectEqual(@as(u64, 5), first.stats.files);
    try t.expectEqual(@as(u64, 5), first.stats.dirs);
    try t.expectEqual(@as(u64, 1), first.stats.symlinks);
    try t.expectEqual(@as(u64, 5), first.stats.blobs_written);
    try t.expectEqual(@as(u64, 5), first.stats.records_written);
    try t.expectEqual(@as(u64, 4 + 4 + 2 + 3 + 4), first.stats.bytes_written);
    try t.expectEqualStrings("trees/", first.key[0..6]);
    try t.expectEqualStrings(&std.fmt.bytesToHex(first.root, .lower), first.key[6..]);

    m.clearLog();
    const again = try run(a, &m, one.dir, .{});
    try t.expectEqual(first.root, again.root);
    try t.expectEqual(@as(usize, 0), m.puts.items.len);
    try t.expectEqual(@as(u64, 0), again.stats.blobs_written + again.stats.records_written);

    var other = scratch();
    defer other.cleanup();
    try writeAll(other.dir, &plain, true);
    var fresh: kit.MemStore = .{ .a = a };
    try t.expectEqual(first.root, (try run(a, &fresh, other.dir, .{})).root);

    const root = try recordOf(a, &m, first.root);
    try t.expectEqualDeep(&[_][]const u8{ "a", "link", "m", "z.txt" }, try names(a, root));
    try t.expectEqualStrings("a/c", root.child("link").?.symlink.target);
    try t.expectEqualDeep(&[_][]const u8{ "b.txt", "c" }, try names(a, try recordOf(a, &m, root.child("a").?.dir.digest)));
}

test "capture: one edited file writes its bytes and the records of its ancestors, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    try writeAll(tmp.dir, &plain, false);
    try kit.write(tmp.dir, "a/c/sibling/s.txt", "untouched", 0o644);
    var m: kit.MemStore = .{ .a = a };
    const before = try run(a, &m, tmp.dir, .{});

    m.clearLog();
    try kit.write(tmp.dir, "a/c/y", "why not", 0o644);
    const after = try run(a, &m, tmp.dir, .{});
    try t.expect(!std.mem.eql(u8, &before.root, &after.root));
    var expected = [_][]const u8{
        try kit.blobKey(a, "why not"),
        try a.dupe(u8, &tstr.keyOf(after.root)),
        try a.dupe(u8, &tstr.keyOf(try dirDigest(a, &m, after.root, "a"))),
        try a.dupe(u8, &tstr.keyOf(try dirDigest(a, &m, after.root, "a/c"))),
    };
    std.mem.sort([]const u8, &expected, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    try t.expectEqualDeep(@as([]const []const u8, &expected), try m.sortedPuts());
    try t.expectEqual(@as(u64, 1), after.stats.blobs_written);
    try t.expectEqual(@as(u64, 3), after.stats.records_written);
    // The records off the edited path are the ones of the first capture.
    try t.expectEqual(try dirDigest(a, &m, before.root, "m"), try dirDigest(a, &m, after.root, "m"));
    try t.expectEqual(try dirDigest(a, &m, before.root, "a/c/sibling"), try dirDigest(a, &m, after.root, "a/c/sibling"));
}

test "capture: two checkouts at different paths, with different times, give one T" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cf: CacheFile = .{};
    var roots: [2]Digest = undefined;
    for (&roots, 0..) |*root, i| {
        var tmp = scratch();
        defer tmp.cleanup();
        try writeAll(tmp.dir, &plain, i == 1);
        if (i == 1) for (plain) |f| try kit.setMtime(tmp.dir, f.path, kit.long_ago);
        const path = try tmp.dir.realpathAlloc(a, ".");
        var m: kit.MemStore = .{ .a = a };
        root.* = (try cf.captured(a, &m, tmp.dir, path, .{})).root;
    }
    try t.expectEqual(roots[0], roots[1]);
}

test "capture: what RULES.toml's ignore and the .gitignore files name does not enter T" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const gitignore = "# build outputs\n*.log\n!keep.log\nbuild/\n/out\n";
    const sub_gitignore = "!*.log\n";
    const kept = [_]Plain{
        .{ .path = ".gitignore", .bytes = gitignore, .mode = 0o644 },
        .{ .path = "keep.log", .bytes = "kept", .mode = 0o644 },
        .{ .path = "src/build", .bytes = "a file named like the directory pattern", .mode = 0o644 },
        .{ .path = "src/out/z", .bytes = "not at the root", .mode = 0o644 },
        .{ .path = "sub/.gitignore", .bytes = sub_gitignore, .mode = 0o644 },
        .{ .path = "sub/again.log", .bytes = "brought back below", .mode = 0o644 },
        .{ .path = "third_party/small/x", .bytes = "kept", .mode = 0o644 },
    };
    const left_out = [_]Plain{
        .{ .path = "a.log", .bytes = "log", .mode = 0o644 },
        .{ .path = "build/x", .bytes = "built", .mode = 0o644 },
        .{ .path = "src/deep/build/y", .bytes = "built", .mode = 0o644 },
        .{ .path = "out/y", .bytes = "out", .mode = 0o644 },
        .{ .path = "third_party/big/blob", .bytes = "big", .mode = 0o644 },
        .{ .path = "src/scratch.tmp", .bytes = "tmp", .mode = 0o644 },
    };
    const options: capture.Options = .{ .ignore = &.{ "third_party/big", "**/*.tmp" } };

    var full = scratch();
    defer full.cleanup();
    for (kept ++ left_out) |f| try kit.write(full.dir, f.path, f.bytes, f.mode);
    var m: kit.MemStore = .{ .a = a };
    const with = try run(a, &m, full.dir, options);

    var clean = scratch();
    defer clean.cleanup();
    for (kept) |f| try kit.write(clean.dir, f.path, f.bytes, f.mode);
    try clean.dir.makePath("src/deep");
    try clean.dir.makePath("third_party");
    var other: kit.MemStore = .{ .a = a };
    try t.expectEqual((try run(a, &other, clean.dir, .{})).root, with.root);
    try t.expectEqual(@as(u64, kept.len), with.stats.files);
    for (left_out) |f| for (m.puts.items) |k| try t.expect(!std.mem.eql(u8, k, try kit.blobKey(a, f.bytes)));
}

/// A hook that does one thing to the tree when a file is read: appends to a file, sets its time, or deletes an entry.
const Meddler = struct {
    dir: std.fs.Dir,
    /// The path whose read sets it off.
    when: []const u8,
    action: union(enum) { append: []const u8, retime: []const u8, delete_file: []const u8, delete_dir: []const u8 },
    err: ?anyerror = null,
    done: bool = false,

    fn hook(x: *Meddler) capture.Hook {
        return .{ .ctx = x, .read = read };
    }

    fn read(ctx: *anyopaque, path: []const u8) void {
        const x: *Meddler = @ptrCast(@alignCast(ctx));
        if (x.done or !std.mem.eql(u8, path, x.when)) return;
        x.done = true;
        x.act() catch |e| {
            x.err = e;
        };
    }

    fn act(x: *Meddler) !void {
        switch (x.action) {
            .append => |p| {
                const f = try x.dir.openFile(p, .{ .mode = .read_write });
                defer f.close();
                try f.seekFromEnd(0);
                try f.writeAll("more");
            },
            .retime => |p| try kit.setMtime(x.dir, p, kit.long_ago),
            .delete_file => |p| try x.dir.deleteFile(p),
            .delete_dir => |p| try x.dir.deleteDir(p),
        }
    }
};

/// Captures `dir` with the meddler as its hook; returns the refusal of the error `want`.
fn refused(a: Allocator, dir: std.fs.Dir, x: *Meddler, want: capture.Error) !capture.Refusal {
    var m: kit.MemStore = .{ .a = a };
    var refusal: capture.Refusal = .{};
    try t.expectError(want, captureDir(a, t.allocator, m.store(), dir, .{ .hook = x.hook() }, &refusal));
    try t.expect(x.done);
    try t.expectEqual(@as(?anyerror, null), x.err);
    return refusal;
}

test "capture: a file modified while it is read, or after it was listed, is refused by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var tmp = scratch();
        defer tmp.cleanup();
        try kit.write(tmp.dir, "dir/f.txt", "first", 0o644);
        var x: Meddler = .{ .dir = tmp.dir, .when = "dir/f.txt", .action = .{ .append = "dir/f.txt" } };
        const r = try refused(a, tmp.dir, &x, error.FileChanged);
        try t.expectEqualStrings("dir/f.txt", r.path);
        try t.expectEqual(@as(anyerror, error.FileChanged), r.cause);
    }
    {
        // The same size: the time tells.
        var tmp = scratch();
        defer tmp.cleanup();
        try kit.write(tmp.dir, "f.txt", "same size", 0o644);
        var x: Meddler = .{ .dir = tmp.dir, .when = "f.txt", .action = .{ .retime = "f.txt" } };
        try t.expectEqualStrings("f.txt", (try refused(a, tmp.dir, &x, error.FileChanged)).path);
    }
    {
        var tmp = scratch();
        defer tmp.cleanup();
        try kit.write(tmp.dir, "a", "read first", 0o644);
        try kit.write(tmp.dir, "b", "listed, then changed", 0o644);
        var x: Meddler = .{ .dir = tmp.dir, .when = "a", .action = .{ .append = "b" } };
        try t.expectEqualStrings("b", (try refused(a, tmp.dir, &x, error.FileChanged)).path);
    }
}

test "capture: an entry gone after it was listed, or a file gone once it was read, is refused by its path and what the tree answered" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { make: enum { file, dir, link }, when: []const u8 = "a", action: @FieldType(Meddler, "action") };
    const cases = [_]Case{
        .{ .make = .file, .action = .{ .delete_file = "b" } },
        .{ .make = .dir, .action = .{ .delete_dir = "b" } },
        .{ .make = .link, .action = .{ .delete_file = "b" } },
        // Read, then gone before it is checked.
        .{ .make = .file, .when = "b", .action = .{ .delete_file = "b" } },
    };
    for (cases) |c| {
        var tmp = scratch();
        defer tmp.cleanup();
        try kit.write(tmp.dir, "a", "read first", 0o644);
        switch (c.make) {
            .file => try kit.write(tmp.dir, "b", "gone", 0o644),
            .dir => try tmp.dir.makeDir("b"),
            .link => try tmp.dir.symLink("a", "b", .{}),
        }
        var x: Meddler = .{ .dir = tmp.dir, .when = c.when, .action = c.action };
        const r = try refused(a, tmp.dir, &x, error.ReadFailed);
        try t.expectEqualStrings("b", r.path);
        try t.expectEqual(tree_mod.Class.not_found, r.failure.class);
        try t.expectEqualStrings("b", r.failure.input);
        try t.expectEqualStrings("`b` does not exist in the tree", r.failure.message);
    }
}

test "capture: a read refused while the walk's allocations fail in turn fails with OutOfMemory, and with all of them it is refused" {
    var index: usize = 0;
    while (true) : (index += 1) {
        var tmp = scratch();
        defer tmp.cleanup();
        try kit.write(tmp.dir, "a", "read first", 0o644);
        try kit.write(tmp.dir, "b", "gone", 0o644);
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        var x: Meddler = .{ .dir = tmp.dir, .when = "a", .action = .{ .delete_file = "b" } };
        var m: kit.MemStore = .{ .a = backing.allocator() };
        var refusal: capture.Refusal = .{};
        _ = captureDir(failing.allocator(), t.allocator, m.store(), tmp.dir, .{ .hook = x.hook() }, &refusal) catch |e| {
            if (e == error.OutOfMemory) continue;
            try t.expectEqual(@as(capture.Error, error.ReadFailed), e);
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualStrings("`b` does not exist in the tree", refusal.failure.message);
            break;
        };
        return error.TestUnexpectedResult;
    }
}

test "capture: links are stored as links, modes as they are, an empty file with no object; .git and a pipe are left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    try kit.write(tmp.dir, "bin/tool", "#!", 0o4755);
    try kit.write(tmp.dir, "empty", "", 0o640);
    try kit.write(tmp.dir, ".git/HEAD", "ref", 0o644);
    try kit.write(tmp.dir, "sub/.git", "gitdir: elsewhere", 0o644);
    try tmp.dir.makeDir("shared");
    try tmp.dir.chmod(0o755);
    var shared = try tmp.dir.openDir("shared", .{ .iterate = true });
    try shared.chmod(0o1777);
    shared.close();
    try tmp.dir.symLink("bin", "to_dir", .{});
    try tmp.dir.symLink("nowhere/at/all", "dangling", .{});
    const rc = std.os.linux.mknodat(tmp.dir.fd, "pipe", std.os.linux.S.IFIFO | 0o644, 0);
    try t.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.E.init(rc));

    var m: kit.MemStore = .{ .a = a };
    const c = try run(a, &m, tmp.dir, .{});
    try t.expectEqualDeep(@as([]const []const u8, &.{"pipe"}), c.skipped);
    const root = try recordOf(a, &m, c.root);
    try t.expectEqual(@as(tstr.Mode, 0o755), root.mode);
    try t.expectEqualDeep(&[_][]const u8{ "bin", "dangling", "empty", "shared", "sub", "to_dir" }, try names(a, root));
    try t.expectEqualStrings("bin", root.child("to_dir").?.symlink.target);
    try t.expectEqualStrings("nowhere/at/all", root.child("dangling").?.symlink.target);
    const empty = root.child("empty").?.file;
    try t.expectEqual(@as(tstr.Mode, 0o640), empty.mode);
    try t.expectEqual(@as(u64, 0), empty.size);
    try t.expectEqual(tstr.digestOf(""), empty.sha256);
    try t.expectEqual(@as(tstr.Mode, 0o1777), (try recordOf(a, &m, root.child("shared").?.dir.digest)).mode);
    const tool = (try recordOf(a, &m, root.child("bin").?.dir.digest)).child("tool").?.file;
    try t.expectEqual(@as(tstr.Mode, 0o4755), tool.mode);
    try t.expectEqual(@as(usize, 0), (try recordOf(a, &m, root.child("sub").?.dir.digest)).children.len);
    // One blob (the tool's): the empty file has none.
    try t.expectEqual(@as(u64, 1), c.stats.blobs_written);
}

test "capture: a captured tree reads back as the input tree of a job" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    try writeAll(tmp.dir, &plain, false);
    var m: kit.MemStore = .{ .a = a };
    const c = try run(a, &m, tmp.dir, .{});
    var refusal: store.input_tree.Refusal = .{};
    const tree = try store.inputTree(a, m.store(), c.root, &.{ "a/c/x", "link" }, &.{}, &refusal);
    try t.expectEqualStrings("cas/l/", tree.key[0..6]);
    // Every file the list names by its digest is an object the capture stored, holding the file's bytes.
    try t.expectEqualStrings("ex", m.objects.get(try kit.blobKey(a, "ex")).?);
}

/// Files whose times are long ago, so a cache written now trusts them.
fn oldTree(dir: std.fs.Dir) !void {
    try writeAll(dir, &plain, false);
    for (plain) |f| try kit.setMtime(dir, f.path, kit.long_ago);
}

test "capture: the digest cache spares reading unchanged files, and a file it cannot trust is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    var cf: CacheFile = .{};
    try oldTree(tmp.dir);
    const path = try tmp.dir.realpathAlloc(a, ".");
    var m: kit.MemStore = .{ .a = a };
    const first = try cf.captured(a, &m, tmp.dir, path, .{});
    try t.expectEqual(@as(u64, 5), first.stats.hashed);
    try t.expectEqual(@as(u64, 0), first.stats.cached);

    const second = try cf.captured(a, &m, tmp.dir, path, .{});
    try t.expectEqual(first.root, second.root);
    try t.expectEqual(@as(u64, 0), second.stats.hashed);
    try t.expectEqual(@as(u64, 5), second.stats.cached);

    // A store that lacks the bytes of a cached digest gets them from the files, read again.
    var empty: kit.MemStore = .{ .a = a };
    const third = try cf.captured(a, &empty, tmp.dir, path, .{});
    try t.expectEqual(first.root, third.root);
    try t.expectEqual(@as(u64, 0), third.stats.cached);
    try t.expectEqual(@as(u64, 5), third.stats.hashed);
    try t.expectEqual(@as(u64, 5), third.stats.blobs_written);

    // An edited file is read again, and so is one whose time is not before the cache's.
    try kit.write(tmp.dir, "z.txt", "zed again\n", 0o644);
    try kit.setMtime(tmp.dir, "z.txt", kit.long_ago);
    try kit.setMtime(tmp.dir, "a/b.txt", std.math.maxInt(i64));
    const fourth = try cf.captured(a, &m, tmp.dir, path, .{});
    try t.expectEqual(@as(u64, 2), fourth.stats.hashed);
    try t.expectEqual(@as(u64, 3), fourth.stats.cached);
}

test "capture: a cached digest whose bytes the store lacks is not trusted: the file is read, and T holds the digest of its bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    var cf: CacheFile = .{};
    try oldTree(tmp.dir);
    const path = try tmp.dir.realpathAlloc(a, ".");
    var m: kit.MemStore = .{ .a = a };
    _ = try cf.captured(a, &m, tmp.dir, path, .{});
    // The same size, inode and time, other bytes: the cache cannot tell them from the old ones.
    const f = try tmp.dir.openFile("a/b.txt", .{ .mode = .read_write });
    try f.writeAll("BEE\n");
    f.close();
    try kit.setMtime(tmp.dir, "a/b.txt", kit.long_ago);
    var empty: kit.MemStore = .{ .a = a };
    const got = try cf.captured(a, &empty, tmp.dir, path, .{});
    var plain_store: kit.MemStore = .{ .a = a };
    try t.expectEqual((try run(a, &plain_store, tmp.dir, .{})).root, got.root);
    try t.expectEqualStrings("BEE\n", empty.objects.get(try kit.blobKey(a, "BEE\n")).?);
}

test "capture: an ignore entry that is not a glob of the schema's form is refused by the entry and why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    var m: kit.MemStore = .{ .a = a };
    var refusal: capture.Refusal = .{};
    try t.expectError(error.BadIgnoreEntry, captureDir(a, t.allocator, m.store(), tmp.dir, .{ .ignore = &.{ "ok", "bad[" } }, &refusal));
    try t.expectEqualStrings("bad[", refusal.path);
    try t.expectEqual(@as(anyerror, error.UnclosedClass), refusal.cause);
}

test "capture: a name or a link target that is not UTF-8 is refused by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var tmp = try kit.outsideScratch();
        defer tmp.cleanup();
        try kit.expectOutsideCwd(tmp.dir);
        try kit.write(tmp.dir, "d/ok", "fine", 0o644);
        try kit.write(tmp.dir, "d/bad\xff", "name", 0o644);
        var m: kit.MemStore = .{ .a = a };
        var refusal: capture.Refusal = .{};
        try t.expectError(error.Unrecordable, captureDir(a, t.allocator, m.store(), tmp.dir, .{}, &refusal));
        try t.expectEqualStrings("d/bad\xff", refusal.path);
        try t.expectEqual(@as(anyerror, error.NotUtf8), refusal.cause);
    }
    {
        var tmp = scratch();
        defer tmp.cleanup();
        try tmp.dir.symLink("\xc3", "link", .{});
        var m: kit.MemStore = .{ .a = a };
        var refusal: capture.Refusal = .{};
        try t.expectError(error.Unrecordable, captureDir(a, t.allocator, m.store(), tmp.dir, .{}, &refusal));
        try t.expectEqualStrings("link", refusal.path);
    }
}

test "kit: a path is below a directory when it is the directory or under it, not when it only shares a prefix" {
    try t.expect(kit.below("/w/p", "/w/p"));
    try t.expect(kit.below("/w/p", "/w/p/.zig-cache/tmp/x"));
    try t.expect(kit.below("/", "/tmp/x"));
    try t.expect(!kit.below("/w/p", "/w/pq"));
    try t.expect(!kit.below("/w/p", "/w"));
    try t.expect(!kit.below("/w/p", "/tmp/x"));
}

test "kit: a scratch directory below the working directory is refused as a place for a name that is not UTF-8" {
    var tmp = scratch();
    defer tmp.cleanup();
    try t.expectError(error.InsideWorkingDirectory, kit.expectOutsideCwd(tmp.dir));
    var cwd = try std.fs.cwd().openDir(".", .{});
    defer cwd.close();
    try t.expectError(error.InsideWorkingDirectory, kit.expectOutsideCwd(cwd));
}

test "kit: an outside scratch directory is outside the working directory, and its cleanup removes a name that is not UTF-8 in it" {
    var tmp = try kit.outsideScratch();
    var cleaned = false;
    defer if (!cleaned) tmp.cleanup();
    try kit.expectOutsideCwd(tmp.dir);
    try kit.write(tmp.dir, "d/bad\xff", "name", 0o644);
    var parent = try std.fs.openDirAbsolute(kit.system_tmp, .{});
    defer parent.close();
    const name = tmp.sub_path;
    try parent.access(&name, .{});
    cleaned = true;
    tmp.cleanup();
    try t.expectError(error.FileNotFound, parent.access(&name, .{}));
}

test "kit: a scratch directory is refused in a parent that is missing or is a file" {
    var tmp = try kit.outsideScratch();
    defer tmp.cleanup();
    const base = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(base);
    const missing = try std.fs.path.join(t.allocator, &.{ base, "missing" });
    defer t.allocator.free(missing);
    try t.expectError(error.FileNotFound, kit.scratchIn(missing));
    try kit.write(tmp.dir, "file", "", 0o644);
    const file = try std.fs.path.join(t.allocator, &.{ base, "file" });
    defer t.allocator.free(file);
    try t.expectError(error.NotDir, kit.scratchIn(file));
}

test "capture: a store that fails a question or a write is refused by the key, and a key written meanwhile is as good" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = scratch();
    defer tmp.cleanup();
    try writeAll(tmp.dir, &plain, false);
    {
        var m: kit.MemStore = .{ .a = a, .fail_ask = error.ConnectionResetByPeer };
        var refusal: capture.Refusal = .{};
        try t.expectError(error.StoreFailed, captureDir(a, t.allocator, m.store(), tmp.dir, .{}, &refusal));
        try t.expectEqualStrings(m.asks.items[0], refusal.key);
        try t.expectEqual(@as(anyerror, error.ConnectionResetByPeer), refusal.cause);
    }
    {
        var m: kit.MemStore = .{ .a = a, .fail_put = error.AccessDenied };
        var refusal: capture.Refusal = .{};
        try t.expectError(error.StoreFailed, captureDir(a, t.allocator, m.store(), tmp.dir, .{}, &refusal));
        try t.expectEqualStrings("cas/l/", refusal.key[0..6]);
        try t.expectEqual(@as(anyerror, error.AccessDenied), refusal.cause);
    }
    {
        // A tree of directories and empty files has no bytes to store: the first write is a record.
        var bare = scratch();
        defer bare.cleanup();
        try kit.write(bare.dir, "d/empty", "", 0o644);
        var m: kit.MemStore = .{ .a = a, .fail_put = error.AccessDenied };
        var refusal: capture.Refusal = .{};
        try t.expectError(error.StoreFailed, captureDir(a, t.allocator, m.store(), bare.dir, .{}, &refusal));
        try t.expectEqualStrings("trees/", refusal.key[0..6]);
    }
    {
        // A digest from the cache is asked about too.
        var cf: CacheFile = .{};
        for (plain) |f| try kit.setMtime(tmp.dir, f.path, kit.long_ago);
        var warm: kit.MemStore = .{ .a = a };
        _ = try cf.captured(a, &warm, tmp.dir, "/checkout", .{});
        warm.fail_ask = error.ConnectionResetByPeer;
        var c = try cf.load(a, "/checkout");
        var refusal: capture.Refusal = .{};
        try t.expectError(error.StoreFailed, captureDir(a, t.allocator, warm.store(), tmp.dir, .{ .cache = &c }, &refusal));
        try t.expectEqualStrings(try kit.blobKey(a, "bee\n"), refusal.key);
    }
    var plain_store: kit.MemStore = .{ .a = a };
    const want = try run(a, &plain_store, tmp.dir, .{});
    var racing: kit.MemStore = .{ .a = a, .racing = true };
    const got = try run(a, &racing, tmp.dir, .{});
    try t.expectEqual(want.root, got.root);
    try t.expectEqual(@as(u64, 0), got.stats.blobs_written + got.stats.records_written);
}

/// A capture of a small tree with a `.gitignore`, a link and a cache, done twice (the second finds the digests in the cache), for the
/// allocation sweeps: `which` says which of the walk's allocator and the allocator of the files' bytes is the failing one.
const Sweep = struct {
    dir: std.fs.Dir,
    which: enum { arena, gpa },

    fn go(s: Sweep, alloc: Allocator) !void {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        const a = if (s.which == .arena) alloc else backing.allocator();
        const gpa = if (s.which == .gpa) alloc else t.allocator;
        var m: kit.MemStore = .{ .a = backing.allocator() };
        var refusal: capture.Refusal = .{};
        var bytes: []const u8 = "";
        for (0..2) |_| {
            var cache = try digest_cache.DigestCache.parse(a, bytes, "/sweep/", now);
            _ = try captureDir(a, gpa, m.store(), s.dir, .{ .ignore = &.{"*.tmp"}, .cache = &cache }, &refusal);
            const encoded = try cache.encode(gpa);
            defer gpa.free(encoded);
            bytes = try a.dupe(u8, encoded);
        }
    }
};

test "capture: every allocation that fails, of the walk or of a file's bytes, fails the capture with OutOfMemory and leaks nothing" {
    var tmp = scratch();
    defer tmp.cleanup();
    try writeAll(tmp.dir, &plain, false);
    try kit.write(tmp.dir, ".gitignore", "*.log\n", 0o644);
    try kit.write(tmp.dir, "x.log", "left out", 0o644);
    try t.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.E.init(std.os.linux.mknodat(tmp.dir.fd, "pipe", std.os.linux.S.IFIFO | 0o644, 0)));
    for (plain) |f| try kit.setMtime(tmp.dir, f.path, kit.long_ago);
    for ([_]@FieldType(Sweep, "which"){ .arena, .gpa }) |which| {
        const s: Sweep = .{ .dir = tmp.dir, .which = which };
        var index: usize = 0;
        while (true) : (index += 1) {
            // The walk's allocator is an arena's, so nothing it allocates is freed; the bytes' allocator is checked for leaks.
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = t.FailingAllocator.init(if (which == .arena) backing.allocator() else t.allocator, .{ .fail_index = index });
            s.go(failing.allocator()) catch |e| {
                try t.expect(e == error.OutOfMemory);
                continue;
            };
            try t.expect(!failing.has_induced_failure);
            break;
        }
    }
}
