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
        try t.expectEqual(want, s.host.places.items[i].what.file.executable);
        try t.expectEqualStrings(path, s.host.places.items[i].path);
        try t.expectEqualStrings("bytes", s.host.places.items[i].what.file.bytes);
    }
    // An empty file has no blob in the store, and is written all the same.
    try place.output(a, m.store(), s.host.host(), .{ .path = "out/empty", .what = .{ .file = .{ .mode = 0o644, .blob = ac.Blob.empty } } }, &f);
    try t.expectEqualStrings("", s.host.places.items[5].what.file.bytes);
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
    try t.expectEqual(@as(usize, 1), s.host.places.items.len);
    try t.expectEqualStrings("out/l", s.host.places.items[0].path);
    try t.expectEqualStrings("../elsewhere", s.host.places.items[0].what.symlink);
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
    const got = s.host.places.items;
    try t.expectEqual(@as(usize, 5), got.len);
    try t.expectEqualStrings("out/d", got[0].path);
    try t.expect(got[0].what == .directory);
    try t.expectEqualStrings("out/d/a_link", got[1].path);
    try t.expectEqualStrings("top", got[1].what.symlink);
    try t.expectEqualStrings("out/d/b_dir", got[2].path);
    try t.expect(got[2].what == .directory);
    try t.expectEqualStrings("out/d/b_dir/inner", got[3].path);
    try t.expect(got[3].what.file.executable);
    try t.expectEqualStrings("inner bytes", got[3].what.file.bytes);
    try t.expectEqualStrings("out/d/c_top", got[4].path);
    try t.expect(!got[4].what.file.executable);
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
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);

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
    try t.expectEqual(@as(usize, 2), s.host.places.items.len);
    try t.expectEqualStrings("out/e/a", s.host.places.items[1].path);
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
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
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
