//! dir_store_operations: the directory store does the four operations as the interface says, in a scratch directory. A create-only put of a
//! key that exists is `Exists` and leaves it; a replace lands only over the tag of the bytes there (`Conflict` otherwise, `NotFound` with no
//! object); ranges past the end are `ShortRead`; keys outside the rules are `BadKey` for every operation; no temporary file is left after a
//! put; two stores over one directory see each other's objects and cannot both create a key; the head moves over it as over any store. File
//! system failures reach the caller as their own errors. Red if a put replaces an existing key or a replace ignores its tag.
const std = @import("std");
const os = @import("object_store.zig");
const hd = @import("head.zig");
const t = std.testing;

fn expectBytes(st: os.ObjectStore, key: []const u8, want: []const u8) !void {
    const got = try st.get(t.allocator, key);
    defer t.allocator.free(got);
    try t.expectEqualSlices(u8, want, got);
}

/// The names in directory `sub` of `dir`, sorted, joined by spaces.
fn listing(dir: std.fs.Dir, sub: []const u8, out: *std.ArrayList(u8)) !void {
    var d = try dir.openDir(sub, .{ .iterate = true });
    defer d.close();
    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |n| t.allocator.free(n);
        names.deinit(t.allocator);
    }
    var it = d.iterate();
    while (try it.next()) |e| try names.append(t.allocator, try t.allocator.dupe(u8, e.name));
    std.mem.sort([]u8, names.items, {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    out.clearRetainingCapacity();
    for (names.items) |n| {
        try out.appendSlice(t.allocator, n);
        try out.append(t.allocator, ' ');
    }
}

test "dir_store_operations: get, ranges, create-only puts and replaces by tag" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ds = os.DirStore.init(t.allocator, tmp.dir);
    const st = ds.store();

    try t.expectError(error.NotFound, st.get(t.allocator, "cas/l/a"));
    try t.expectError(error.NotFound, st.get_range("cas/l/a", 0, &.{}));
    try st.put_create_only("cas/l/a", "hello world");
    try expectBytes(st, "cas/l/a", "hello world");
    try t.expectError(error.Exists, st.put_create_only("cas/l/a", "other"));
    try expectBytes(st, "cas/l/a", "hello world");

    var buf: [5]u8 = undefined;
    try st.get_range("cas/l/a", 6, &buf);
    try t.expectEqualStrings("world", &buf);
    try st.get_range("cas/l/a", 0, buf[0..0]);
    try t.expectError(error.ShortRead, st.get_range("cas/l/a", 7, &buf));
    try t.expectError(error.ShortRead, st.get_range("cas/l/a", 100, &buf));

    try st.put_create_only("top", "");
    try expectBytes(st, "top", "");

    // Replace: only over the tag of the bytes there.
    try st.put_create_only("graph/main/head", "one");
    try t.expectError(error.Conflict, st.put_replace("graph/main/head", "two", os.tagOf("not one")));
    try expectBytes(st, "graph/main/head", "one");
    try st.put_replace("graph/main/head", "two", os.tagOf("one"));
    try expectBytes(st, "graph/main/head", "two");
    try t.expectError(error.Conflict, st.put_replace("graph/main/head", "three", os.tagOf("one")));
    try t.expectError(error.NotFound, st.put_replace("graph/main/none", "x", os.tagOf("")));

    // No temporary file is left: only the objects and the replaced key's lock file.
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(t.allocator);
    try listing(tmp.dir, "cas/l", &names);
    try t.expectEqualStrings("a ", names.items);
    try listing(tmp.dir, "graph/main", &names);
    try t.expectEqualStrings(".head.lock .none.lock head ", names.items);
}

test "dir_store_operations: keys outside the rules are refused by every operation" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ds = os.DirStore.init(t.allocator, tmp.dir);
    const st = ds.store();
    const long = "a" ** (os.max_key_len + 1);
    for ([_][]const u8{ "", "/a", "a/", "a//b", "a/../b", "..", ".hidden", "a/.b", "a b", "a\\b", "a%2f", long }) |key| {
        try t.expectError(error.BadKey, st.get(t.allocator, key));
        try t.expectError(error.BadKey, st.get_range(key, 0, &.{}));
        try t.expectError(error.BadKey, st.put_create_only(key, "x"));
        try t.expectError(error.BadKey, st.put_replace(key, "x", os.tagOf("")));
    }
    try os.checkKey("a" ** os.max_key_len);
    try os.checkKey("A-z_0.9/x..y");
}

test "dir_store_operations: two stores over one directory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var one = os.DirStore.init(t.allocator, tmp.dir);
    var two = os.DirStore.init(t.allocator, tmp.dir);
    try one.store().put_create_only("k", "first");
    try t.expectError(error.Exists, two.store().put_create_only("k", "second"));
    try expectBytes(two.store(), "k", "first");
    try two.store().put_replace("k", "second", os.tagOf("first"));
    try t.expectError(error.Conflict, one.store().put_replace("k", "third", os.tagOf("first")));
    try expectBytes(one.store(), "k", "second");
}

test "dir_store_operations: the head moves over a directory store" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ds = os.DirStore.init(t.allocator, tmp.dir);
    const st = ds.store();
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = @splat(1) }));
    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 2, .manifest = @splat(2) }));
    try t.expectError(error.HeadConflict, hd.advance(t.allocator, st, "main", .{ .trunk = 2, .manifest = @splat(3) }));
    try t.expectEqual(@as(u64, 2), (try hd.read(t.allocator, st, "main")).head.trunk);
}

test "dir_store_operations: file system failures reach the caller" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var ds = os.DirStore.init(t.allocator, tmp.dir);
    const st = ds.store();
    try st.put_create_only("d/f", "x");
    // A key that names a directory.
    try t.expectError(error.IsDir, st.get(t.allocator, "d"));
    var b: [1]u8 = undefined;
    try t.expectError(error.IsDir, st.get_range("d", 0, &b));
    // A key under a file: its directory cannot be made.
    if (st.put_create_only("d/f/g", "x")) |_| return error.TestExpectedError else |e| try t.expect(e != error.BadKey and e != error.Exists);
    if (st.put_replace("d/f/g", "y", os.tagOf("x"))) |_| return error.TestExpectedError else |e| try t.expect(e != error.Conflict and e != error.NotFound);
    // The lock file of a replace is a directory.
    try st.put_create_only("r", "x");
    try tmp.dir.makeDir(".r.lock");
    if (st.put_replace("r", "y", os.tagOf("x"))) |_| return error.TestExpectedError else |e| try t.expect(e != error.Conflict);
    // The temporary file's name is taken: the put fails and the key is not written.
    var fixed = os.DirStore{ .gpa = t.allocator, .root = tmp.dir, .nonce = 0 };
    const taken = ".n.tmp-" ++ "0" ** 16 ++ "-" ++ "01" ++ "0" ** 14;
    try tmp.dir.writeFile(.{ .sub_path = taken, .data = "" });
    try t.expectError(error.PathAlreadyExists, fixed.store().put_create_only("n", "x"));
    try t.expectError(error.NotFound, st.get(t.allocator, "n"));
    try st.put_create_only("m", "x");
    const taken_m = ".m.tmp-" ++ "0" ** 16 ++ "-" ++ "02" ++ "0" ** 14;
    try tmp.dir.writeFile(.{ .sub_path = taken_m, .data = "" });
    try t.expectError(error.PathAlreadyExists, fixed.store().put_replace("m", "y", os.tagOf("x")));
    try expectBytes(st, "m", "x");
}
