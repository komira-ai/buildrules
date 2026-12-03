//! The input tree of a job made from the folder records of a tree: which records it reads, what it holds, what it refuses, that the same
//! inputs give the same bytes, and the list of no paths and no extra files.
const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const store_mod = @import("input_tree.zig");
const tstr = @import("tstr.zig");
const tstree = @import("tstree.zig");
const kit = @import("kit_test.zig");

const Digest = tstr.Digest;
const Extra = store_mod.Extra;
const inputTree = store_mod.inputTree;

/// A tree of three levels with siblings at each: `src` (0750) beside `docs` and `README`; `src/lib` (0700) beside `src/bin` and
/// `src/main.rs`; in `src/lib` files, a link, a file of size 0 and `deep`, which holds a file and an empty directory (0711).
const Fixture = struct {
    m: kit.MemStore,
    root: Digest,
    docs: Digest,
    src: Digest,
    bin: Digest,
    lib: Digest,
    deep: Digest,
    empty: Digest,

    fn init(f: *Fixture, a: Allocator) !void {
        f.m = .{ .a = a };
        const m = &f.m;
        f.empty = try m.putRecord(try kit.record(a, 0o711, &.{}));
        f.deep = try m.putRecord(try kit.record(a, 0o755, &.{ kit.dir("empty", f.empty), kit.file("x.rs", 0o644, "x") }));
        f.lib = try m.putRecord(try kit.record(a, 0o700, &.{
            kit.file("a.rs", 0o755, "a"),
            kit.file("b.rs", 0o644, "b"),
            kit.dir("deep", f.deep),
            kit.link("link", "a.rs"),
            kit.file("zero", 0o644, ""),
        }));
        f.bin = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("tool.rs", 0o644, "tool")}));
        f.src = try m.putRecord(try kit.record(a, 0o750, &.{ kit.dir("bin", f.bin), kit.dir("lib", f.lib), kit.file("main.rs", 0o644, "main") }));
        f.docs = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("guide.md", 0o644, "guide")}));
        f.root = try m.putRecord(try kit.record(a, 0o755, &.{ kit.file("README", 0o644, "readme"), kit.dir("docs", f.docs), kit.dir("src", f.src) }));
    }

    fn make(f: *Fixture, a: Allocator, paths: []const []const u8, extras: []const Extra, refusal: *store_mod.Refusal) store_mod.Error!store_mod.InputTree {
        return inputTree(a, f.m.store(), f.root, paths, extras, refusal);
    }
};

/// The keys of the records `digests`, sorted.
fn keysOf(a: Allocator, digests: []const Digest) ![]const []const u8 {
    const out = try a.alloc([]const u8, digests.len);
    for (out, digests) |*k, d| k.* = try a.dupe(u8, &tstr.keyOf(d));
    std.mem.sort([]const u8, out, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return out;
}

fn extra(path: []const u8, content: []const u8, from: ?tstree.Source) Extra {
    return .{ .path = path, .sha256 = tstr.digestOf(content), .size = content.len, .mode = 0o644, .from = from };
}

test "input_tree: a store that counts record reads shows exactly the folders on the paths, each read once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    _ = try f.make(a, &.{ "src/lib/a.rs", "src/main.rs", "src/lib/b.rs", "src/lib/link" }, &.{}, &refusal);
    // Not docs, src/bin, src/lib/deep or its empty directory: siblings of the folders on the paths.
    try t.expectEqualDeep(try keysOf(a, &.{ f.root, f.src, f.lib }), try f.m.sortedGets());
}

test "input_tree: a path that is a directory brings in everything below it and reads its folders, and no others" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    // A second path inside the first reads nothing again.
    const tree = try f.make(a, &.{ "src/lib", "src/lib/deep/x.rs" }, &.{}, &refusal);
    try t.expectEqualDeep(try keysOf(a, &.{ f.root, f.src, f.lib, f.deep, f.empty }), try f.m.sortedGets());
    const rows = try kit.rows(a, tree.bytes);
    try t.expectEqualDeep(&[_][]const u8{
        "src",                "src/lib",          "src/lib/a.rs", "src/lib/b.rs", "src/lib/deep", "src/lib/deep/empty",
        "src/lib/deep/x.rs", "src/lib/link",     "src/lib/zero",
    }, try kit.paths(a, rows));
    try t.expectEqual(@as(u12, 0o711), kit.row(rows, "src/lib/deep/empty").?.mode);
    try t.expectEqual(@as(u64, 0), kit.row(rows, "src/lib/deep/empty").?.a);
}

test "input_tree: it holds exactly the paths, the directories above them with the modes of their records, and files read whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    const tree = try f.make(a, &.{ "README", "src/lib/a.rs", "src/lib/link", "src/lib/zero" }, &.{}, &refusal);
    const rows = try kit.rows(a, tree.bytes);
    try t.expectEqualDeep(&[_][]const u8{ "README", "src", "src/lib", "src/lib/a.rs", "src/lib/link", "src/lib/zero" }, try kit.paths(a, rows));
    try t.expectEqual(@as(u12, 0o750), kit.row(rows, "src").?.mode);
    try t.expectEqual(@as(u12, 0o700), kit.row(rows, "src/lib").?.mode);
    const file = kit.row(rows, "src/lib/a.rs").?;
    try t.expectEqual(@as(u12, 0o755), file.mode);
    try t.expectEqual(@as(u64, 1), file.b);
    try t.expectEqual(tstr.digestOf("a"), file.sha256);
    // Each file is the whole object cas/l/<its sha256>, the keys sorted; a file of size 0 has no key.
    const offsets_at = std.mem.readInt(u32, tree.bytes[32..36], .little);
    const keys_at = std.mem.readInt(u32, tree.bytes[40..44], .little);
    const key_count = std.mem.readInt(u32, tree.bytes[36..40], .little);
    try t.expectEqual(@as(u32, 2), key_count);
    const second = std.mem.readInt(u32, tree.bytes[offsets_at + 4 ..][0..4], .little);
    const first_key = tree.bytes[keys_at..][0..second];
    const readme_key = tstree.keyOf(tstr.digestOf("readme"));
    const a_key = tstree.keyOf(tstr.digestOf("a"));
    const low = if (std.mem.order(u8, &readme_key, &a_key) == .lt) readme_key else a_key;
    try t.expectEqualStrings(&low, first_key);
    try t.expectEqual(@as(u64, 0), kit.row(rows, "src/lib/zero").?.b);
    try t.expectEqual(@as(u32, 0), kit.row(rows, "src/lib/zero").?.x);
    try t.expectEqual(@as(u4, 2), kit.row(rows, "src/lib/link").?.kind);
    try t.expectEqualDeep(tree.digest, tstr.digestOf(tree.bytes));
    try t.expectEqualStrings("cas/l/" ++ std.fmt.bytesToHex(tree.digest, .lower), &tree.key);
}

test "input_tree: an extra colliding with a tree path is refused naming both" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    const Case = struct { paths: []const []const u8, extra: []const u8, tree: []const u8 };
    for ([_]Case{
        // At a file of the tree, below a file, at a directory, and below a link.
        .{ .paths = &.{"src/main.rs"}, .extra = "src/main.rs", .tree = "src/main.rs" },
        .{ .paths = &.{"README"}, .extra = "README/x", .tree = "README" },
        .{ .paths = &.{"src/main.rs"}, .extra = "src", .tree = "src" },
        .{ .paths = &.{"src/lib/a.rs"}, .extra = "src/lib/link/x", .tree = "src/lib/link" },
        // A sibling the walk read as a name only (its record unread) still collides by name.
        .{ .paths = &.{"README"}, .extra = "docs", .tree = "docs" },
        // Below a path that is a directory: a directory and a file it brought in.
        .{ .paths = &.{"src/lib"}, .extra = "src/lib/deep/empty", .tree = "src/lib/deep/empty" },
        .{ .paths = &.{"src/lib"}, .extra = "src/lib/deep/x.rs/y", .tree = "src/lib/deep/x.rs" },
    }) |c| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.ExtraCollidesWithTree, f.make(a, c.paths, &.{extra(c.extra, "e", null)}, &refusal));
        try t.expectEqualStrings(c.extra, refusal.path);
        try t.expectEqualStrings(c.tree, refusal.other);
    }
    // A new name in a directory whose record was read is no collision.
    var refusal: store_mod.Refusal = .{};
    const tree = try f.make(a, &.{"src/lib"}, &.{extra("src/lib/deep/new.rs", "n", null)}, &refusal);
    try t.expectEqual(tstr.digestOf("n"), kit.row(try kit.rows(a, tree.bytes), "src/lib/deep/new.rs").?.sha256);
}

test "input_tree: an extra below a folder no path goes through reads nothing more, and that folder is 0755" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    // src is 0750 in the tree, src/bin is not read; docs/guide.md is in the tree, but the record of docs is not read either.
    const tree = try f.make(a, &.{"README"}, &.{ extra("src/bin/new", "n", null), extra("docs/guide.md", "g", .{ .key = "pack", .offset = 7 }) }, &refusal);
    try t.expectEqualDeep(try keysOf(a, &.{f.root}), try f.m.sortedGets());
    const rows = try kit.rows(a, tree.bytes);
    try t.expectEqualDeep(&[_][]const u8{ "README", "docs", "docs/guide.md", "src", "src/bin", "src/bin/new" }, try kit.paths(a, rows));
    try t.expectEqual(@as(u12, 0o755), kit.row(rows, "src").?.mode);
    try t.expectEqual(@as(u64, 7), kit.row(rows, "docs/guide.md").?.a);
    try t.expectEqual(tstr.digestOf("g"), kit.row(rows, "docs/guide.md").?.sha256);
}

test "input_tree: two extras at one path, or one below the other, are refused naming both" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    const Case = struct { extras: []const Extra, path: []const u8, other: []const u8 };
    for ([_]Case{
        .{ .extras = &.{ extra("out/a", "1", null), extra("out/a", "2", null) }, .path = "out/a", .other = "out/a" },
        .{ .extras = &.{ extra("out/a/b/c", "1", null), extra("out/a", "2", null) }, .path = "out/a/b/c", .other = "out/a" },
        .{ .extras = &.{ extra("out/a", "1", null), extra("out/a/b", "2", null) }, .path = "out/a/b", .other = "out/a" },
    }) |c| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.ExtrasCollide, f.make(a, &.{}, c.extras, &refusal));
        try t.expectEqualStrings(c.path, refusal.path);
        try t.expectEqualStrings(c.other, refusal.other);
    }
    // Beside one another, and one whose name only begins as another's: not a collision.
    var refusal: store_mod.Refusal = .{};
    _ = try f.make(a, &.{}, &.{ extra("out/a", "1", null), extra("out/ab", "2", null), extra("out/b/a", "3", null) }, &refusal);
}

test "input_tree: an extra with a path a list cannot hold or a source a file cannot have is refused naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    const long_path = "d/" ** 2048 ++ "x";
    for ([_][]const u8{ "", "a//b", "/a", "a/", ".", "a/../b", "a/./b", "a\x00b", long_path }) |path| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.ExtraBadPath, f.make(a, &.{}, &.{extra(path, "x", null)}, &refusal));
        try t.expectEqualStrings(path, refusal.path);
    }
    const key_1024 = "k" ** 1024;
    const bad = [_]Extra{
        extra("zero", "", .{ .key = "k", .offset = 0 }),
        extra("nokey", "x", .{ .key = "", .offset = 0 }),
        extra("longkey", "x", .{ .key = key_1024 ++ "k", .offset = 0 }),
        extra("past", "xy", .{ .key = "k", .offset = std.math.maxInt(u64) - 1 }),
    };
    for (bad) |e| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.ExtraBadSource, f.make(a, &.{}, &.{e}, &refusal));
        try t.expectEqualStrings(e.path, refusal.path);
    }
    // The bounds themselves are held: a path of 4096 bytes, a key of 1024, a range that ends at 2^64 - 1.
    var refusal: store_mod.Refusal = .{};
    _ = try f.make(a, &.{}, &.{
        extra("d/" ** 2047 ++ "xy", "x", null),
        extra("k", "x", .{ .key = key_1024, .offset = 0 }),
        extra("end", "xy", .{ .key = "k", .offset = std.math.maxInt(u64) - 2 }),
    }, &refusal);
}

test "input_tree: a path missing from the tree is refused naming it, the empty path too, the first in sorted order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    const Case = struct { paths: []const []const u8, missing: []const u8 };
    for ([_]Case{
        .{ .paths = &.{"nope"}, .missing = "nope" },
        .{ .paths = &.{""}, .missing = "" },
        .{ .paths = &.{"src/"}, .missing = "src/" },
        .{ .paths = &.{"src//lib"}, .missing = "src//lib" },
        .{ .paths = &.{ "src/zz", "README", "src/lib/nope" }, .missing = "src/lib/nope" },
    }) |c| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.PathMissing, f.make(a, c.paths, &.{}, &refusal));
        try t.expectEqualStrings(c.missing, refusal.path);
    }
}

test "input_tree: a path through a file is refused naming the path and the file or link it goes through" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    const Case = struct { path: []const u8, through: []const u8 };
    for ([_]Case{
        .{ .path = "README/x", .through = "README" },
        .{ .path = "src/main.rs/y/z", .through = "src/main.rs" },
        .{ .path = "src/lib/link/a.rs", .through = "src/lib/link" },
    }) |c| {
        var refusal: store_mod.Refusal = .{};
        try t.expectError(error.PathThroughFile, f.make(a, &.{c.path}, &.{}, &refusal));
        try t.expectEqualStrings(c.path, refusal.path);
        try t.expectEqualStrings(c.through, refusal.other);
    }
}

test "input_tree: a record missing, under another digest, not a record, or a failed read is refused naming its key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    // Missing: a root no object holds.
    try t.expectError(error.RecordMissing, inputTree(a, f.m.store(), kit.fill(9), &.{"x"}, &.{}, &refusal));
    try t.expectEqualStrings(&tstr.keyOf(kit.fill(9)), &refusal.key);
    try t.expect(refusal.store == error.NotFound);
    // Another digest: the bytes under the key of src are those of docs.
    const src_key = tstr.keyOf(f.src);
    try f.m.objects.put(a, &src_key, f.m.objects.get(&tstr.keyOf(f.docs)).?);
    try t.expectError(error.RecordWrongDigest, f.make(a, &.{"src/main.rs"}, &.{}, &refusal));
    try t.expectEqualStrings(&src_key, &refusal.key);
    try t.expectEqual(f.docs, refusal.actual);
    // Not a record: bytes that hash to their key's digest but are not TSTR.
    const junk = "not a record";
    const junk_digest = try f.m.putRecord(junk);
    try t.expectError(error.RecordUnreadable, inputTree(a, f.m.store(), junk_digest, &.{"x"}, &.{}, &refusal));
    try t.expectEqualStrings(&tstr.keyOf(junk_digest), &refusal.key);
    try t.expect(refusal.parse == error.BadMagic);
    // A read that fails other than for a missing object.
    f.m.fail = error.ConnectionResetByPeer;
    try t.expectError(error.StoreFailed, f.make(a, &.{"README"}, &.{}, &refusal));
    try t.expectEqualStrings(&tstr.keyOf(f.root), &refusal.key);
    try t.expect(refusal.store == error.ConnectionResetByPeer);
}

test "input_tree: a name of the tree or of an extra over 255 bytes is refused naming its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const long = "n" ** 256;
    const root = try m.putRecord(try kit.record(a, 0o755, &.{kit.file(long, 0o644, "x")}));
    var refusal: store_mod.Refusal = .{};
    try t.expectError(error.NameTooLong, inputTree(a, m.store(), root, &.{long}, &.{}, &refusal));
    try t.expectEqualStrings(long, refusal.path);
    try t.expectError(error.NameTooLong, inputTree(a, m.store(), root, &.{}, &.{extra("d/" ++ long, "x", null)}, &refusal));
    try t.expectEqualStrings("d/" ++ long, refusal.path);
}

test "input_tree: the same inputs in any order, a path asked twice or below another, give the same bytes and key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a);
    var refusal: store_mod.Refusal = .{};
    const extras = [_]Extra{ extra("out/b", "b", null), extra("out/a", "a", .{ .key = "pack", .offset = 3 }) };
    const reversed = [_]Extra{ extras[1], extras[0] };
    const one = try f.make(a, &.{ "src/lib", "README" }, &extras, &refusal);
    const two = try f.make(a, &.{ "README", "src/lib/deep", "src/lib", "README", "src/lib/a.rs" }, &reversed, &refusal);
    try t.expectEqualSlices(u8, one.bytes, two.bytes);
    try t.expectEqualStrings(&one.key, &two.key);
}

test "input_tree: no paths and no extras give the list of an empty tree, and read nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var refusal: store_mod.Refusal = .{};
    // The root names nothing in the store: it is never read.
    const tree = try inputTree(a, m.store(), kit.fill(0), &.{}, &.{}, &refusal);
    try t.expectEqual(@as(usize, 0), m.gets.items.len);
    // The header: entries at 64 (one), digests at 96 (one), key offsets at 128 (no key: one offset), keys, names and ranges at 136 (none).
    var want = [_]u8{0} ** 136;
    @memcpy(want[0..8], "TSTREE\x00\x00");
    want[8] = 1;
    for ([_][2]u32{ .{ 64, 1 }, .{ 96, 1 }, .{ 128, 0 }, .{ 136, 0 }, .{ 136, 0 }, .{ 136, 0 } }, 0..) |p, i| {
        std.mem.writeInt(u32, want[16 + 8 * i ..][0..4], p[0], .little);
        std.mem.writeInt(u32, want[20 + 8 * i ..][0..4], p[1], .little);
    }
    // The root: parent 0, name 0, first child 1, a directory of mode 0755, no children; its digest and the one key offset are zero.
    std.mem.writeInt(u32, want[72..76], 1, .little);
    std.mem.writeInt(u16, want[76..78], 0x11ed, .little);
    try t.expectEqualSlices(u8, &want, tree.bytes);
    try t.expectEqualStrings("cas/l/" ++ std.fmt.bytesToHex(tstr.digestOf(&want), .lower), &tree.key);
}

test "input_tree: every allocation that fails, the store's read among them, is reported as out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: Fixture = undefined;
    try f.init(arena.allocator());
    const Run = struct {
        f: *Fixture,
        paths: []const []const u8,
        pub fn run(r: @This(), a: Allocator) !void {
            var refusal: store_mod.Refusal = .{};
            _ = try r.f.make(a, r.paths, &.{ extra("out/a", "a", null), extra("out/b/c", "c", .{ .key = "k", .offset = 1 }) }, &refusal);
        }
    };
    try kit.everyAllocationFails(Run{ .f = &f, .paths = &.{ "src/lib", "README" } });
    // A file first: the first entry is then the directory above it.
    try kit.everyAllocationFails(Run{ .f = &f, .paths = &.{"src/main.rs"} });
}
