//! Output placement (place.zig): what the host is told to write for a file, a symbolic link and a directory of a result record, in what
//! order, and how a store that lacks an object, holds a wrong one or fails is told apart.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const store_mod = @import("store");
const ac = store_mod.ac_record;
const records = store_mod.records;
const tstr = store_mod.tstr;
const kit = @import("local_kit_test.zig");
const local = @import("local.zig");
const place = @import("place.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A host over a store in memory, nothing built.
fn setup(a: Allocator, s: *kit.Setup, m: *kit.MemStore) !void {
    try s.init(a, try kit.Checkout.memory(a, &.{}), .{ .store = m.store() });
}

fn blobOf(m: *kit.MemStore, bytes: []const u8) !ac.Blob {
    return records.put_blob(m.store(), bytes);
}

/// The digest of the folder record of `r`, which is stored.
fn putFolder(a: Allocator, m: *kit.MemStore, r: tstr.Record) !tstr.Digest {
    var fault: tstr.Fault = .{};
    const bytes = try tstr.encode(a, r, &fault);
    const d = tstr.digestOf(bytes);
    try m.store().put_create_only(&tstr.keyOf(d), bytes);
    return d;
}

fn showPlaces(h: *const kit.Host) void {
    std.debug.print("the host was asked to write {d} paths:\n", .{h.places.items.len});
    for (h.places.items) |p| std.debug.print("  {s} ({s})\n", .{ p.path, @tagName(p.what) });
}

/// Fails, printing what the host was asked to write, unless that is `n` paths.
fn expectPlaces(h: *const kit.Host, n: usize) !void {
    if (h.places.items.len == n) return;
    std.debug.print("expected {d} paths written\n", .{n});
    showPlaces(h);
    return error.TestUnexpectedResult;
}

/// What the host was asked to write `at`th; when it was asked for fewer, prints what it was asked and fails.
fn placeAt(h: *const kit.Host, at: usize) !kit.Place {
    if (at < h.places.items.len) return h.places.items[at];
    std.debug.print("expected a path written {d}th\n", .{at});
    showPlaces(h);
    return error.TestUnexpectedResult;
}

const File = struct { bytes: []const u8, executable: bool };

/// The `at`th write, which must be a file.
fn fileAt(h: *const kit.Host, at: usize) !File {
    const p = try placeAt(h, at);
    switch (p.what) {
        .file => |f| return .{ .bytes = f.bytes, .executable = f.executable },
        else => {
            std.debug.print("`{s}` was written as {s}, not as a file\n", .{ p.path, @tagName(p.what) });
            showPlaces(h);
            return error.TestUnexpectedResult;
        },
    }
}

/// The text of the `at`th write, which must be a symbolic link.
fn linkAt(h: *const kit.Host, at: usize) ![]const u8 {
    const p = try placeAt(h, at);
    switch (p.what) {
        .symlink => |text| return text,
        else => {
            std.debug.print("`{s}` was written as {s}, not as a link\n", .{ p.path, @tagName(p.what) });
            showPlaces(h);
            return error.TestUnexpectedResult;
        },
    }
}

/// Fails unless the `at`th write is a directory.
fn expectDirectoryAt(h: *const kit.Host, at: usize) !void {
    const p = try placeAt(h, at);
    if (p.what == .directory) return;
    std.debug.print("`{s}` was written as {s}, not as a directory\n", .{ p.path, @tagName(p.what) });
    showPlaces(h);
    return error.TestUnexpectedResult;
}

test "place: a file is written with its bytes, executable when any execute bit is set (defect: the mode of a file lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    var f: place.Failure = .{};
    const modes = [_]tstr.Mode{ 0o644, 0o755, 0o700, 0o010, 0o600 };
    const expect = [_]bool{ false, true, true, true, false };
    for (modes, expect, 0..) |mode, want, i| {
        const path = try std.fmt.allocPrint(a, "out/f{d}", .{i});
        try place.output(a, m.store(), s.host.host(), .{ .path = path, .what = .{ .file = .{ .mode = mode, .blob = try blobOf(&m, "bytes") } } }, &f);
        const got = try fileAt(s.host, i);
        try t.expectEqual(want, got.executable);
        try t.expectEqualStrings(path, (try placeAt(s.host, i)).path);
        try t.expectEqualStrings("bytes", got.bytes);
    }
    // An empty file has no blob in the store, and is written all the same.
    try place.output(a, m.store(), s.host.host(), .{ .path = "out/empty", .what = .{ .file = .{ .mode = 0o644, .blob = ac.Blob.empty } } }, &f);
    try t.expectEqualStrings("", (try fileAt(s.host, 5)).bytes);
}

test "place: a symbolic link is written with its text, and is not followed (defect: a link written as a file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    var f: place.Failure = .{};
    try place.output(a, m.store(), s.host.host(), .{ .path = "out/l", .what = .{ .symlink = "../elsewhere" } }, &f);
    try expectPlaces(s.host, 1);
    try t.expectEqualStrings("out/l", (try placeAt(s.host, 0)).path);
    try t.expectEqualStrings("../elsewhere", try linkAt(s.host, 0));
}

test "place: a directory is written, then each child at its own path, a child directory in turn (defect: a nested directory left empty)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    const inner = try blobOf(&m, "inner bytes");
    const sub = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{.{ .file = .{ .name = "inner", .mode = 0o755, .size = inner.size, .sha256 = inner.sha256 } }} });
    const top = try blobOf(&m, "top");
    const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{
        .{ .symlink = .{ .name = "a_link", .target = "top" } },
        .{ .dir = .{ .name = "b_dir", .digest = sub } },
        .{ .file = .{ .name = "c_top", .mode = 0o644, .size = top.size, .sha256 = top.sha256 } },
    } });
    var f: place.Failure = .{};
    try place.output(a, m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = root } }, &f);
    const h = s.host;
    try expectPlaces(h, 5);
    try t.expectEqualStrings("out/d", (try placeAt(h, 0)).path);
    try expectDirectoryAt(h, 0);
    try t.expectEqualStrings("out/d/a_link", (try placeAt(h, 1)).path);
    try t.expectEqualStrings("top", try linkAt(h, 1));
    try t.expectEqualStrings("out/d/b_dir", (try placeAt(h, 2)).path);
    try expectDirectoryAt(h, 2);
    try t.expectEqualStrings("out/d/b_dir/inner", (try placeAt(h, 3)).path);
    const inner_file = try fileAt(h, 3);
    try t.expect(inner_file.executable);
    try t.expectEqualStrings("inner bytes", inner_file.bytes);
    try t.expectEqualStrings("out/d/c_top", (try placeAt(h, 4)).path);
    try t.expect(!(try fileAt(h, 4)).executable);
}

test "place: a blob or a folder record the store lacks is MissingObject at the path it was met at, and what was written before stays (defect: a half-written output taken for whole)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    var f: place.Failure = .{};
    const lost = ac.Blob{ .size = 4, .sha256 = kit.sha("lost") };
    try t.expectError(error.MissingObject, place.output(a, m.store(), s.host.host(), .{ .path = "out/f", .what = .{ .file = .{ .mode = 0o644, .blob = lost } } }, &f));
    try t.expectEqualStrings("out/f", f.path);
    try expectPlaces(s.host, 0);

    try t.expectError(error.MissingObject, place.output(a, m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = kit.sha("no record") } }, &f));
    try t.expectEqualStrings("out/d", f.path);

    // A directory whose child is lost: the directory and the children before it are written.
    const have = try blobOf(&m, "have");
    const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{
        .{ .file = .{ .name = "a", .mode = 0o644, .size = have.size, .sha256 = have.sha256 } },
        .{ .file = .{ .name = "b", .mode = 0o644, .size = lost.size, .sha256 = lost.sha256 } },
    } });
    try t.expectError(error.MissingObject, place.output(a, m.store(), s.host.host(), .{ .path = "out/e", .what = .{ .directory = root } }, &f));
    try t.expectEqualStrings("out/e/b", f.path);
    try expectPlaces(s.host, 2);
    try t.expectEqualStrings("out/e/a", (try placeAt(s.host, 1)).path);
}

test "place: a folder record that is not the one its digest names, or not a record, is BadFolderRecord (defect: a damaged directory written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    var f: place.Failure = .{};
    // Other bytes under the key of a digest.
    const named = kit.sha("what the key names");
    try m.store().put_create_only(&tstr.keyOf(named), "other bytes");
    try t.expectError(error.BadFolderRecord, place.output(a, m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = named } }, &f));
    try t.expectEqualStrings("out/d", f.path);
    // Bytes of their own digest that are not a record.
    const junk = "not a record";
    const d = tstr.digestOf(junk);
    try m.store().put_create_only(&tstr.keyOf(d), junk);
    try t.expectError(error.BadFolderRecord, place.output(a, m.store(), s.host.host(), .{ .path = "out/j", .what = .{ .directory = d } }, &f));
    try expectPlaces(s.host, 0);
}

test "place: a blob whose bytes are not its digest's, a failing store and a failing host are theirs, unchanged (defect: an error of the store or the host turned into a missing object)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    var f: place.Failure = .{};
    const claimed = kit.sha("claimed");
    try m.store().put_create_only(&ac.blobKey(claimed), "something else");
    try t.expectError(error.BlobWrongDigest, place.output(a, m.store(), s.host.host(), .{ .path = "out/f", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = 7, .sha256 = claimed } } } }, &f));

    const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{} });
    s.host.fail_place = true;
    try t.expectError(error.DiskFull, place.output(a, m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = root } }, &f));
    try t.expectError(error.DiskFull, place.output(a, m.store(), s.host.host(), .{ .path = "out/l", .what = .{ .symlink = "x" } }, &f));
    s.host.fail_place = false;

    m.fail_at = m.calls;
    try t.expectError(error.Transport, place.output(a, m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = root } }, &f));
}

test "place: every allocation that fails is out of memory (defect: an allocation failure swallowed)" {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        const a = ar.allocator();
        var m: kit.MemStore = .{ .a = a };
        var s: kit.Setup = undefined;
        try setup(a, &s, &m);
        defer s.deinit();
        const have = try blobOf(&m, "have");
        const sub = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{.{ .file = .{ .name = "x", .mode = 0o644, .size = have.size, .sha256 = have.sha256 } }} });
        const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{.{ .dir = .{ .name = "sub", .digest = sub } }} });
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        var f: place.Failure = .{};
        place.output(failing.allocator(), m.store(), s.host.host(), .{ .path = "out/d", .what = .{ .directory = root } }, &f) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// A host that writes through the kit's host until its `fail_at`th write (from 0), and that write and every one after it fail with
/// `error.DiskFull`; it opens and starts nothing.
const FailingHost = struct {
    inner: *kit.Host,
    fail_at: usize,
    calls: usize = 0,

    fn host(f: *FailingHost) local.Host {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = local.Host.VTable{ .open = noOpen, .place = write, .start = noStart, .wait = noWait };

    fn noOpen(_: *anyopaque, _: Allocator, _: ?[]const u8) anyerror!local.Opened {
        return error.Unsupported;
    }

    fn write(ctx: *anyopaque, a: Allocator, path: []const u8, what: local.Placed) anyerror!void {
        const f: *FailingHost = @ptrCast(@alignCast(ctx));
        defer f.calls += 1;
        if (f.calls >= f.fail_at) return error.DiskFull;
        return f.inner.host().place(a, path, what);
    }

    fn noStart(_: *anyopaque, _: Allocator, _: []const []const u8) anyerror!u32 {
        return error.Unsupported;
    }

    fn noWait(_: *anyopaque, _: Allocator) anyerror!local.Ended {
        return error.Unsupported;
    }
};

fn fileChild(name: []const u8, mode: tstr.Mode, b: ac.Blob) tstr.Child {
    return .{ .file = .{ .name = name, .mode = mode, .size = b.size, .sha256 = b.sha256 } };
}

fn dirChild(name: []const u8, digest: tstr.Digest) tstr.Child {
    return .{ .dir = .{ .name = name, .digest = digest } };
}

/// Places the directory of the folder record `root` at `path` through `h`.
fn placeDir(a: Allocator, m: *kit.MemStore, h: local.Host, path: []const u8, root: tstr.Digest, f: *place.Failure) anyerror!void {
    return place.output(a, m.store(), h, .{ .path = path, .what = .{ .directory = root } }, f);
}

test "place: a host that fails to write a file, a link or a directory, at the top or below, gives its error and what was written before stays (defect: a failed write below a directory swallowed)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    const inner = try blobOf(&m, "inner bytes");
    const sub = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{fileChild("inner", 0o755, inner)} });
    const top = try blobOf(&m, "top");
    const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{
        .{ .symlink = .{ .name = "a_link", .target = "top" } },
        dirChild("b_dir", sub),
        fileChild("c_top", 0o644, top),
    } });
    const order = [_][]const u8{ "out/d", "out/d/a_link", "out/d/b_dir", "out/d/b_dir/inner", "out/d/c_top" };
    // Each write in turn is the one that fails: the directory, the link, the child directory, the file in it, the file after it.
    for (0..order.len + 1) |fail_at| {
        s.host.places.clearRetainingCapacity();
        var failing: FailingHost = .{ .inner = s.host, .fail_at = fail_at };
        var f: place.Failure = .{};
        if (fail_at == order.len) {
            try placeDir(a, &m, failing.host(), "out/d", root, &f);
        } else {
            placeDir(a, &m, failing.host(), "out/d", root, &f) catch |e| {
                try t.expectEqual(error.DiskFull, e);
                try expectPlaces(s.host, fail_at);
                for (order[0..fail_at], 0..) |want, i| try t.expectEqualStrings(want, (try placeAt(s.host, i)).path);
                continue;
            };
            std.debug.print("the write number {d} failed and the output was placed all the same\n", .{fail_at});
            return error.TestUnexpectedResult;
        }
        try expectPlaces(s.host, order.len);
    }

    // A file at the top of an output.
    s.host.places.clearRetainingCapacity();
    var file_host: FailingHost = .{ .inner = s.host, .fail_at = 0 };
    var file_failure: place.Failure = .{};
    const file_out: ac.Output = .{ .path = "out/f", .what = .{ .file = .{ .mode = 0o644, .blob = try blobOf(&m, "bytes") } } };
    try t.expectError(error.DiskFull, place.output(a, m.store(), file_host.host(), file_out, &file_failure));
    try expectPlaces(s.host, 0);
}

test "place: a folder record or a blob below a directory that the store lacks or holds wrong is an error at the path of that child (defect: a damaged child written as an empty one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    const h = s.host.host();
    const have_file = fileChild("a", 0o644, try blobOf(&m, "have"));
    var f: place.Failure = .{};

    // A child directory whose folder record is not in the store.
    const lost_dir = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{ have_file, dirChild("b_dir", kit.sha("no such record")) } });
    try t.expectError(error.MissingObject, placeDir(a, &m, h, "out/n", lost_dir, &f));
    try t.expectEqualStrings("out/n/b_dir", f.path);
    try expectPlaces(s.host, 2);

    // A child directory whose record is other bytes than its digest names.
    const named = kit.sha("what the child names");
    try m.store().put_create_only(&tstr.keyOf(named), "other bytes");
    const wrong_dir = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{ have_file, dirChild("c_dir", named) } });
    try t.expectError(error.BadFolderRecord, placeDir(a, &m, h, "out/w", wrong_dir, &f));
    try t.expectEqualStrings("out/w/c_dir", f.path);
    try expectPlaces(s.host, 4);

    // A child directory whose record is its own digest's bytes, which are not a record.
    const junk = "not a folder record";
    const junk_digest = tstr.digestOf(junk);
    try m.store().put_create_only(&tstr.keyOf(junk_digest), junk);
    const junk_dir = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{dirChild("d_dir", junk_digest)} });
    try t.expectError(error.BadFolderRecord, placeDir(a, &m, h, "out/j", junk_dir, &f));
    try t.expectEqualStrings("out/j/d_dir", f.path);
    try expectPlaces(s.host, 5);

    // A file two directories down, whose blob is lost, and one whose bytes are not its digest's.
    const lost = ac.Blob{ .size = 4, .sha256 = kit.sha("lost") };
    const deep_lost = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{fileChild("x", 0o644, lost)} });
    const mid_lost = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{dirChild("deep", deep_lost)} });
    try t.expectError(error.MissingObject, placeDir(a, &m, h, "out/m", mid_lost, &f));
    try t.expectEqualStrings("out/m/deep/x", f.path);
    try expectPlaces(s.host, 7);

    const claimed = ac.Blob{ .size = 13, .sha256 = kit.sha("claimed below") };
    try m.store().put_create_only(&ac.blobKey(claimed.sha256), "something else");
    const deep_wrong = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{fileChild("y", 0o644, claimed)} });
    const mid_wrong = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{dirChild("deep", deep_wrong)} });
    try t.expectError(error.BlobWrongDigest, placeDir(a, &m, h, "out/q", mid_wrong, &f));
    try expectPlaces(s.host, 9);
}

test "place: a store that fails at any call of a walk through nested directories gives its own error (defect: a failing store taken for a missing object below a directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try setup(a, &s, &m);
    defer s.deinit();
    const have = try blobOf(&m, "have");
    const sub = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{fileChild("x", 0o644, have)} });
    const root = try putFolder(a, &m, .{ .mode = 0o755, .children = &.{ fileChild("a", 0o644, have), dirChild("sub", sub) } });
    // The walk reads the root's record, the blob of `a`, the record of `sub` and the blob of `x`: four calls.
    const reads = 4;
    for (0..reads + 1) |after| {
        s.host.places.clearRetainingCapacity();
        m.fail_at = m.calls + after;
        var f: place.Failure = .{};
        if (after == reads) {
            try placeDir(a, &m, s.host.host(), "out/d", root, &f);
            try expectPlaces(s.host, 4);
        } else {
            try t.expectError(error.Transport, placeDir(a, &m, s.host.host(), "out/d", root, &f));
        }
    }
}
