//! The fake sandbox and what both sandboxes share (sandboxes.zig): the file system in memory, an input laid out from the store, the
//! launcher's command line, and a run of the fake sandbox.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const sandboxes = @import("sandboxes.zig");
const query = @import("query");
const store = @import("store");
const job = @import("job");
const executor = job.executor;
const tstr = store.tstr;
const MemFs = sandboxes.MemFs;
const kit = @import("kit_test.zig");

test "MemFs: paths are made absolute below the working directory, `.` and `..` read, a `..` past the root kept at the root" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m: MemFs = .{ .a = a };
    try t.expectEqualStrings("/project/a/b", try m.absolute(a, "a/./b"));
    try t.expectEqualStrings("/project/b", try m.absolute(a, "a/../b"));
    try t.expectEqualStrings("/x", try m.absolute(a, "/x/"));
    try t.expectEqualStrings("/", try m.absolute(a, "/../.."));
}

test "MemFs: links on the way are followed, relative to their directory or absolute; the last one only when asked" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try m.makePath("/i/d");
    try m.put("/i/d/f", .{ .file = .{ .bytes = "f", .mode = 0o644 } });
    try m.makePath("/project");
    try m.put("/project/rel", .{ .symlink = "../i/d" });
    try m.put("/project/abs", .{ .symlink = "/i/d/f" });
    try t.expectEqualStrings("/i/d/f", try m.resolve(a, "rel/f", false));
    try t.expectEqualStrings("/project/abs", try m.resolve(a, "abs", false));
    try t.expectEqualStrings("/i/d/f", try m.resolve(a, "abs", true));
    // A path below a file, below a missing directory, and a loop of links.
    try t.expectError(error.NotDir, m.resolve(a, "/i/d/f/g", false));
    try t.expectError(error.NotFound, m.resolve(a, "/nope/g", false));
    try t.expectEqualStrings("/nope", try m.resolve(a, "/nope", true));
    try m.put("/project/loop", .{ .symlink = "loop" });
    try t.expectError(error.SymLinkLoop, m.resolve(a, "loop", true));
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/nope/g"));
    try t.expectError(error.NotDir, m.get(a, "/i/d/f/g"));
}

test "MemFs: a put needs its directory; a directory stays a directory; a file cannot replace one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try t.expectError(error.NotFound, m.put("/a/b", .{ .directory = 0o755 }));
    try m.makePath("/a");
    try m.put("/a/f", .{ .file = .{ .bytes = "", .mode = 0o644 } });
    try t.expectError(error.NotDir, m.put("/a/f/g", .{ .directory = 0o755 }));
    try m.put("/a", .{ .directory = 0o700 });
    try t.expectEqual(@as(u12, 0o755), (try m.get(a, "/a")).?.directory);
    try t.expectError(error.IsDir, m.put("/a", .{ .file = .{ .bytes = "", .mode = 0o644 } }));
    try t.expectError(error.NotDir, m.makePath("/a/f/g"));
}

test "MemFs as the toolbox's: a read follows links and refuses a directory or a path below a file; an unlink removes only a link" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try m.makePath("/project/d");
    try m.put("/project/f", .{ .file = .{ .bytes = "x", .mode = 0o600 } });
    const fs = m.files();
    try t.expectEqualStrings("x", (try fs.vtable.read(fs.ctx, a, "f")).bytes);
    try t.expectError(error.IsDir, fs.vtable.read(fs.ctx, a, "d"));
    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, "f/g"));
    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, "missing"));
    try t.expectError(error.NotLink, fs.vtable.unlink(fs.ctx, "f"));
    try t.expectError(error.NotFound, fs.vtable.unlink(fs.ctx, "missing"));
    try fs.vtable.symlink(fs.ctx, "l", "f");
    try t.expectError(error.PathAlreadyExists, fs.vtable.symlink(fs.ctx, "l", "f"));
    // A write through a link writes what it leads to.
    try fs.vtable.write(fs.ctx, "l", .{ .bytes = "y", .mode = 0o644 });
    try t.expectEqualStrings("y", (try m.get(a, "/project/f")).?.file.bytes);
    try fs.vtable.unlink(fs.ctx, "l");
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "l"));
}

test "MemFs: what is at an output, a link not followed and a directory with its entries by name; nothing, or a path below a file, is missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try m.makePath("/project/out/sub");
    try m.put("/project/out/f", .{ .file = .{ .bytes = "f", .mode = 0o755 } });
    try m.put("/project/out/sub/l", .{ .symlink = "../f" });
    const p = try m.produced(a, "out");
    try t.expectEqual(@as(usize, 2), p.directory.entries.len);
    try t.expectEqualStrings("f", p.directory.entries[0].name);
    try t.expectEqual(@as(u12, 0o755), p.directory.entries[0].node.file.mode);
    try t.expectEqualStrings("sub", p.directory.entries[1].name);
    try t.expectEqualStrings("../f", p.directory.entries[1].node.directory.entries[0].node.symlink);
    try t.expect(try m.produced(a, "nothing") == .missing);
    try t.expect(try m.produced(a, "out/f/g") == .missing);
    try t.expect(try m.produced(a, "no/dir") == .missing);
    try m.put("/project/loop", .{ .symlink = "loop" });
    try t.expectError(error.SymLinkLoop, m.produced(a, "loop/x"));
}

/// A store in memory holding the blobs and folder records of a directory `d` with a file `f` (755), a link `l` and a directory `s`
/// holding the file `g`.
const Stored = struct { m: *query.write_graph.MemoryStore, dir: tstr.Digest, f: executor.Blob };

fn stored(a: Allocator) !Stored {
    const m = try a.create(query.write_graph.MemoryStore);
    m.* = .{ .a = a };
    const s = m.store();
    const f = try store.records.put_blob(s, "f bytes");
    const g = try store.records.put_blob(s, "g bytes");
    var fault: tstr.Fault = .{};
    const sub = try tstr.encode(a, .{ .mode = 0o700, .children = &.{.{ .file = .{ .name = "g", .mode = 0o644, .size = g.size, .sha256 = g.sha256 } }} }, &fault);
    const sub_digest = tstr.digestOf(sub);
    try s.put_create_only(&tstr.keyOf(sub_digest), sub);
    const top = try tstr.encode(a, .{ .mode = 0o755, .children = &.{
        .{ .file = .{ .name = "f", .mode = 0o755, .size = f.size, .sha256 = f.sha256 } },
        .{ .symlink = .{ .name = "l", .target = "f" } },
        .{ .dir = .{ .name = "s", .digest = sub_digest } },
    } }, &fault);
    const dir = tstr.digestOf(top);
    try s.put_create_only(&tstr.keyOf(dir), top);
    return .{ .m = m, .dir = dir, .f = f };
}

const Seen = struct {
    a: Allocator,
    items: std.ArrayList(sandboxes.Item) = .empty,

    fn visit(ctx: *anyopaque, it: sandboxes.Item) anyerror!void {
        const s: *Seen = @ptrCast(@alignCast(ctx));
        try s.items.append(s.a, it);
    }
};

test "layout: a file with its mode, a link with its text, a directory before its entries, by name, each from the store" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stored(a);
    var seen: Seen = .{ .a = a };
    try sandboxes.layout(a, st.m.store(), .{ .path = "in/d", .mode = 0o755, .what = .{ .directory = st.dir } }, &seen, Seen.visit);
    const want = [_][]const u8{ "in/d", "in/d/f", "in/d/l", "in/d/s", "in/d/s/g" };
    try t.expectEqual(want.len, seen.items.items.len);
    for (want, seen.items.items) |w, it| try t.expectEqualStrings(w, it.path);
    try t.expectEqual(@as(u12, 0o755), seen.items.items[1].what.file.mode);
    try t.expectEqualStrings("f bytes", seen.items.items[1].what.file.bytes);
    try t.expectEqualStrings("f", seen.items.items[2].what.symlink);
    try t.expectEqual(@as(u12, 0o700), seen.items.items[3].what.directory);
    try t.expectEqualStrings("g bytes", seen.items.items[4].what.file.bytes);

    var one: Seen = .{ .a = a };
    try sandboxes.layout(a, st.m.store(), .{ .path = "x", .mode = 0o644, .what = .{ .file = st.f } }, &one, Seen.visit);
    try sandboxes.layout(a, st.m.store(), .{ .path = "y", .mode = 0o777, .what = .{ .symlink = "x" } }, &one, Seen.visit);
    try t.expectEqualStrings("f bytes", one.items.items[0].what.file.bytes);
    try t.expectEqualStrings("x", one.items.items[1].what.symlink);
}

test "layout: a blob or a folder record the store lacks is error.InputMissing; another error of the store is its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stored(a);
    var seen: Seen = .{ .a = a };
    const s = st.m.store();
    try t.expectError(error.InputMissing, sandboxes.layout(a, s, .{ .path = "x", .mode = 0o644, .what = .{ .file = .{ .size = 3, .sha256 = @splat(1) } } }, &seen, Seen.visit));
    try t.expectError(error.InputMissing, sandboxes.layout(a, s, .{ .path = "x", .mode = 0o755, .what = .{ .directory = @splat(2) } }, &seen, Seen.visit));
    // A sub-directory's record lost: the walk stops there.
    var copy: query.write_graph.MemoryStore = .{ .a = a };
    for (st.m.objects.keys(), st.m.objects.values()) |k, v| {
        if (std.mem.startsWith(u8, k, "trees/") and !std.mem.eql(u8, k, &tstr.keyOf(st.dir))) continue;
        try copy.objects.put(a, k, v);
    }
    try t.expectError(error.InputMissing, sandboxes.layout(a, copy.store(), .{ .path = "x", .mode = 0o755, .what = .{ .directory = st.dir } }, &seen, Seen.visit));
    // A folder record that does not parse.
    var bad: query.write_graph.MemoryStore = .{ .a = a };
    try bad.store().put_create_only(&tstr.keyOf(st.dir), "not a record");
    try t.expect(std.meta.isError(sandboxes.layout(a, bad.store(), .{ .path = "x", .mode = 0o755, .what = .{ .directory = st.dir } }, &seen, Seen.visit)));
}

test "launcherArgs: each input linked (a link input with its text), the directory of each output, then the command" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const req: executor.Request = .{
        .argv = &.{ "cp", "a", "o/b" },
        .env = &.{},
        .inputs = &.{
            .{ .path = "a", .mode = 0o644, .what = .{ .file = executor.Blob.empty } },
            .{ .path = "l", .mode = 0o777, .what = .{ .symlink = "a" } },
            .{ .path = "d", .mode = 0o755, .what = .{ .directory = @splat(0) } },
        },
        .tools = &.{},
        .outputs = &.{ .{ .path = "o/b", .type = .file, .content_based = false }, .{ .path = "top", .type = .file, .content_based = false } },
        .timeout_seconds = null,
    };
    const got = try sandboxes.launcherArgs(a, req);
    const want = [_][]const u8{ "--input", "a", "--link", "l", "a", "--input", "d", "--dir", "o", "--", "cp", "a", "o/b" };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the fake sandbox: a declared input is copied, its outputs read back, its exit status and logs given; each run a fresh file system" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stored(a);
    var f: sandboxes.Fake = .{ .store = st.m.store() };
    const sb = f.sandbox();
    const ok = try sb.run(a, .{
        .argv = &.{ "cp", "src/d/s/g", "buck-out/t/out" },
        .env = &.{.{ .key = "X", .value = "1" }},
        .inputs = &.{.{ .path = "src/d", .mode = 0o755, .what = .{ .directory = st.dir } }},
        .tools = &.{},
        .outputs = &.{ .{ .path = "buck-out/t/out", .type = .file, .content_based = false }, .{ .path = "buck-out/t/none", .type = .file, .content_based = false } },
        .timeout_seconds = null,
    });
    try t.expectEqual(executor.Status{ .exited = 0 }, ok.status);
    try t.expectEqualStrings("g bytes", ok.outputs[0].file.bytes);
    try t.expect(ok.outputs[1] == .missing);
    // A second run does not see the first's output, nor an input it does not declare.
    const second = try sb.run(a, .{
        .argv = &.{ "cp", "buck-out/t/out", "x" },
        .env = &.{},
        .inputs = &.{.{ .path = "l", .mode = 0o777, .what = .{ .symlink = "nowhere" } }},
        .tools = &.{},
        .outputs = &.{.{ .path = "x", .type = .file, .content_based = false }},
        .timeout_seconds = 5,
    });
    try t.expectEqual(executor.Status{ .exited = 1 }, second.status);
    try t.expectEqualStrings("cp: cannot stat 'buck-out/t/out': No such file or directory\n", second.stderr);
    try t.expectEqual(@as(usize, 2), f.runs);
    // An input the store lacks is the sandbox's error.
    try t.expectError(error.InputMissing, sb.run(a, .{
        .argv = &.{"true"},
        .env = &.{},
        .inputs = &.{.{ .path = "a/b", .mode = 0o644, .what = .{ .file = .{ .size = 1, .sha256 = @splat(3) } } }},
        .tools = &.{},
        .outputs = &.{},
        .timeout_seconds = null,
    }));
}

test "parentOf: the directory of an absolute path, `/` for the root and for a path just below it" {
    try t.expectEqualStrings("/a/b", sandboxes.parentOf("/a/b/c"));
    try t.expectEqualStrings("/", sandboxes.parentOf("/a"));
    try t.expectEqualStrings("/", sandboxes.parentOf("/"));
}

/// A visitor that answers `error.Stopped` at its `stop`th item, as a file system that cannot take one.
const Stopping = struct {
    stop: usize,
    seen: usize = 0,

    fn visit(ctx: *anyopaque, _: sandboxes.Item) anyerror!void {
        const s: *Stopping = @ptrCast(@alignCast(ctx));
        defer s.seen += 1;
        if (s.seen == s.stop) return error.Stopped;
    }
};

test "layout: a visitor's error at any item ends the walk with it, nothing given after (defect: an input half laid out taken for whole)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stored(a);
    const s = st.m.store();
    // The directory gives five items: itself, f, l, s and s/g.
    for (0..5) |stop| {
        var v: Stopping = .{ .stop = stop };
        try t.expectError(error.Stopped, sandboxes.layout(a, s, .{ .path = "d", .mode = 0o755, .what = .{ .directory = st.dir } }, &v, Stopping.visit));
        try t.expectEqual(stop + 1, v.seen);
    }
    var file: Stopping = .{ .stop = 0 };
    try t.expectError(error.Stopped, sandboxes.layout(a, s, .{ .path = "x", .mode = 0o644, .what = .{ .file = st.f } }, &file, Stopping.visit));
    var link: Stopping = .{ .stop = 0 };
    try t.expectError(error.Stopped, sandboxes.layout(a, s, .{ .path = "y", .mode = 0o777, .what = .{ .symlink = "x" } }, &link, Stopping.visit));
}

test "the fake sandbox: under each allocation's failure in turn a run is out of memory, and the first run with memory enough answers as one that had all it needs (defect: a failure taken for another answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const st = try stored(a);
    const req: executor.Request = .{
        .argv = &.{ "cp", "src/d/s/g", "buck-out/t/out" },
        .env = &.{},
        .inputs = &.{
            .{ .path = "src/d", .mode = 0o755, .what = .{ .directory = st.dir } },
            .{ .path = "src/f", .mode = 0o644, .what = .{ .file = st.f } },
            .{ .path = "src/l", .mode = 0o777, .what = .{ .symlink = "f" } },
        },
        .tools = &.{},
        .outputs = &.{
            .{ .path = "buck-out/t/out", .type = .file, .content_based = false },
            .{ .path = "src", .type = .directory, .content_based = false },
            .{ .path = "none", .type = .file, .content_based = false },
        },
        .timeout_seconds = null,
    };
    var whole: sandboxes.Fake = .{ .store = st.m.store() };
    const want = try whole.sandbox().run(a, req);
    try t.expectEqual(executor.Status{ .exited = 0 }, want.status);
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (fa.i < 1_000_000) {
        var f: sandboxes.Fake = .{ .store = st.m.store() };
        const got = f.sandbox().run(fa.allocator(), req) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqual(want.status, got.status);
        try t.expectEqualStrings(want.stdout, got.stdout);
        try t.expectEqualStrings(want.stderr, got.stderr);
        try t.expectEqualStrings(want.outputs[0].file.bytes, got.outputs[0].file.bytes);
        try t.expectEqual(want.outputs[1].directory.entries.len, got.outputs[1].directory.entries.len);
        try t.expect(got.outputs[2] == .missing);
        break;
    } else return error.TestNeverHadMemoryEnough;
}

test "MemFs: each operation gives the error of the path it was given, a link loop, a file on the way, a directory where a file goes and back, nothing at all, and only the last is the operation's own (defect: an error of the path taken for an answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try m.makePath("/p");
    try m.put("/p/f", .{ .file = .{ .bytes = "f", .mode = 0o644 } });
    // A link to itself, relative to its directory: followed past the limit.
    try m.put("/p/loop", .{ .symlink = "loop" });
    const fs = m.files();

    try t.expectError(error.SymLinkLoop, m.resolve(a, "/p/loop", true));
    try t.expectError(error.SymLinkLoop, m.get(a, "/p/loop/x"));
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/nope/x"));
    try t.expectError(error.NotDir, m.put("/p/f/x", .{ .file = .{ .bytes = "", .mode = 0o644 } }));
    try t.expectError(error.NotFound, m.put("/q/x", .{ .file = .{ .bytes = "", .mode = 0o644 } }));
    try t.expectError(error.IsDir, m.put("/p", .{ .file = .{ .bytes = "", .mode = 0o644 } }));
    try t.expectError(error.NotDir, m.put("/p/f", .{ .directory = 0o755 }));
    try t.expectError(error.NotDir, m.makePath("/p/f/g"));

    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, "/p/f/x"));
    try t.expectError(error.SymLinkLoop, fs.vtable.read(fs.ctx, a, "/p/loop"));
    try t.expectError(error.NotFound, fs.vtable.read(fs.ctx, a, "/p/none"));
    try t.expectError(error.IsDir, fs.vtable.read(fs.ctx, a, "/p"));

    try t.expectError(error.SymLinkLoop, fs.vtable.write(fs.ctx, "/p/loop", .{ .bytes = "", .mode = 0o644 }));
    try t.expectError(error.IsDir, fs.vtable.write(fs.ctx, "/p", .{ .bytes = "", .mode = 0o644 }));
    try t.expectError(error.NotDir, fs.vtable.makePath(fs.ctx, "/p/f/g"));

    try t.expectError(error.SymLinkLoop, fs.vtable.symlink(fs.ctx, "/p/loop/x", "t"));
    try t.expectError(error.PathAlreadyExists, fs.vtable.symlink(fs.ctx, "/p/f", "t"));
    try t.expectError(error.NotFound, fs.vtable.symlink(fs.ctx, "/q/x", "t"));

    try t.expectError(error.SymLinkLoop, m.produced(a, "/p/loop/x"));
    try t.expect(try m.produced(a, "/p/f/x") == .missing);

    try t.expectError(error.SymLinkLoop, fs.vtable.unlink(fs.ctx, "/p/loop/x"));
    try t.expectError(error.NotFound, fs.vtable.unlink(fs.ctx, "/p/none"));
    try t.expectError(error.NotLink, fs.vtable.unlink(fs.ctx, "/p/f"));
    try fs.vtable.unlink(fs.ctx, "/p/loop");
    try t.expectEqual(@as(?MemFs.Node, null), try m.get(a, "/p/loop"));
}

test "MemFs: a directory reached through a relative link, read back with its entries, under each allocation's failure in turn is out of memory, then the directory with each entry by name (defect: a failure taken for an entry or an empty directory)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: MemFs = .{ .a = a };
    try m.makePath("/p/d/sub/inner");
    try m.put("/p/d/sub/f", .{ .file = .{ .bytes = "f", .mode = 0o644 } });
    try m.put("/p/l", .{ .symlink = "d" });
    var i: usize = 0;
    while (i < 1000) : (i += 1) {
        var fa = std.testing.FailingAllocator.init(a, .{ .fail_index = i });
        const got = m.produced(fa.allocator(), "/p/l/sub") catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(i > 0);
        const entries = got.directory.entries;
        try t.expectEqual(@as(usize, 2), entries.len);
        try t.expectEqualStrings("f", entries[0].name);
        try t.expectEqualStrings("f", entries[0].node.file.bytes);
        try t.expectEqualStrings("inner", entries[1].name);
        try t.expectEqual(@as(usize, 0), entries[1].node.directory.entries.len);
        break;
    } else return error.TestNeverHadMemoryEnough;
}
