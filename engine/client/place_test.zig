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
