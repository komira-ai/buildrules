//! The bytes against the golden files of the formats' upstream: its version 2 list (`vectors/tree_list_v2.bin`) and two folder records
//! (`vectors/tree_record_v1_root.bin`, `vectors/tree_record_v1_child.bin`), copied unchanged into third_party/tree_vectors (its README says
//! from where), read here from the tests' directory (BUILDRULES_TEST_WORK). Each file must hash to the digest its upstream's own test pins.
//! The writer makes the golden list from its entries; five trees, each with paths and extra files that together are those entries, make it
//! as their input tree; the records read to the values upstream states and are written back to the same bytes. The counts are printed as
//! `vectors: golden files N/N, input trees N/N, records N/N equal`.
const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const input_tree = @import("input_tree.zig");
const tstr = @import("tstr.zig");
const tstree = @import("tstree.zig");
const kit = @import("kit_test.zig");

const Digest = tstr.Digest;
const Extra = input_tree.Extra;

const Golden = struct { name: []const u8, sha256: []const u8 };

/// The golden files and the digests their upstream's tests pin.
const golden = [_]Golden{
    .{ .name = "tree_list_v2.bin", .sha256 = "fec08016bb468cc39dc5155cada5ebfe6806cdb10b5d0cb58b7df724f6ac72dc" },
    .{ .name = "tree_record_v1_root.bin", .sha256 = "704da45d28e77b0205d40810455f478caa92ca0b7d31271b49c0794ae901d899" },
    .{ .name = "tree_record_v1_child.bin", .sha256 = "2713448e8faaa0c012486a0b2546a74aabff7052a8d1b2cc71e423e574c0100a" },
};

fn read(a: Allocator, name: []const u8) ![]u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const path = try std.fs.path.join(a, &.{ work, "vectors", name });
    return std.fs.cwd().readFileAlloc(a, path, 1 << 20);
}

fn hexDigest(text: []const u8) !Digest {
    var d: Digest = undefined;
    _ = try std.fmt.hexToBytes(&d, text);
    return d;
}

const share_key = "cas/l/" ++ "3" ** 64;

/// The SHA-256 of no bytes, the digest of every file of size 0.
const empty_sha256 = hex: {
    var d: Digest = undefined;
    _ = std.fmt.hexToBytes(&d, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") catch unreachable;
    break :hex d;
};

/// The extra files of the golden list: a file in a pack at an offset, a file of size 0, and a file at the start of another object.
const cc = Extra{ .path = "bin/cc", .sha256 = kit.fill(0x22), .size = 1_048_576, .mode = 0o755, .from = .{ .key = "out/a1/0", .offset = 524_288 } };
const empty_h = Extra{ .path = "include/empty.h", .sha256 = empty_sha256, .size = 0, .mode = 0o644 };
const doc = Extra{ .path = "share/doc.txt", .sha256 = kit.fill(0x44), .size = 12, .mode = 0o644, .from = .{ .key = share_key, .offset = 0 } };

/// The entries of the golden list, as its upstream's test writes them.
fn goldenEntries() [5]tstree.Entry {
    return .{
        .{ .path = "bin/cc", .kind = .{ .file = .{ .mode = 0o755, .size = 1_048_576, .source = .{ .key = "out/a1/0", .offset = 524_288 }, .sha256 = kit.fill(0x22) } } },
        .{ .path = "include/empty.h", .kind = .{ .file = .{ .mode = 0o644, .size = 0, .source = null, .sha256 = empty_sha256 } } },
        .{ .path = "lib", .kind = .{ .symlink = "bin" } },
        .{ .path = "share/doc.txt", .kind = .{ .file = .{ .mode = 0o644, .size = 12, .source = .{ .key = share_key, .offset = 0 }, .sha256 = kit.fill(0x44) } } },
        .{ .path = "tmp", .kind = .{ .dir = 0o1777 } },
    };
}

/// A tree, the paths asked of it and the extra files given, whose input tree is the golden list.
const Case = struct {
    what: []const u8,
    paths: []const []const u8,
    extras: []const Extra,
    /// The records of the tree, children before their parents; the last is the root's.
    build: *const fn (a: Allocator, m: *kit.MemStore) anyerror!Digest,
};

fn rootOnly(a: Allocator, m: *kit.MemStore) anyerror!Digest {
    const tmp = try m.putRecord(try kit.record(a, 0o1777, &.{}));
    return m.putRecord(try kit.record(a, 0o755, &.{ kit.link("lib", "bin"), kit.dir("tmp", tmp) }));
}

fn withSiblings(a: Allocator, m: *kit.MemStore) anyerror!Digest {
    const tmp = try m.putRecord(try kit.record(a, 0o1777, &.{}));
    const docs = try m.putRecord(try kit.record(a, 0o700, &.{kit.file("guide.md", 0o644, "guide")}));
    const src = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("main.rs", 0o644, "main")}));
    return m.putRecord(try kit.record(a, 0o755, &.{ kit.file("README", 0o644, "readme"), kit.dir("docs", docs), kit.link("lib", "bin"), kit.dir("src", src), kit.dir("tmp", tmp) }));
}

fn withInclude(a: Allocator, m: *kit.MemStore) anyerror!Digest {
    const tmp = try m.putRecord(try kit.record(a, 0o1777, &.{}));
    const include = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("empty.h", 0o644, "")}));
    return m.putRecord(try kit.record(a, 0o755, &.{ kit.dir("include", include), kit.link("lib", "bin"), kit.dir("tmp", tmp) }));
}

fn withIncludeSibling(a: Allocator, m: *kit.MemStore) anyerror!Digest {
    const tmp = try m.putRecord(try kit.record(a, 0o1777, &.{}));
    const include = try m.putRecord(try kit.record(a, 0o755, &.{ kit.file("empty.h", 0o644, ""), kit.file("other.h", 0o600, "other") }));
    return m.putRecord(try kit.record(a, 0o755, &.{ kit.dir("include", include), kit.link("lib", "bin"), kit.dir("tmp", tmp) }));
}

fn withUnreadFolders(a: Allocator, m: *kit.MemStore) anyerror!Digest {
    const tmp = try m.putRecord(try kit.record(a, 0o1777, &.{}));
    const bin = try m.putRecord(try kit.record(a, 0o700, &.{kit.file("cc", 0o700, "old")}));
    const share = try m.putRecord(try kit.record(a, 0o711, &.{}));
    return m.putRecord(try kit.record(a, 0o755, &.{ kit.dir("bin", bin), kit.link("lib", "bin"), kit.dir("share", share), kit.dir("tmp", tmp) }));
}

const cases = [_]Case{
    .{ .what = "the link and the directory of a root that holds only them, every file extra", .paths = &.{ "lib", "tmp" }, .extras = &.{ cc, empty_h, doc }, .build = &rootOnly },
    .{ .what = "siblings that are left out, the paths and the extra files in another order", .paths = &.{ "tmp", "lib" }, .extras = &.{ doc, empty_h, cc }, .build = &withSiblings },
    .{ .what = "the file of size 0 from the tree", .paths = &.{ "include/empty.h", "lib", "tmp" }, .extras = &.{ cc, doc }, .build = &withInclude },
    .{ .what = "paths asked twice, beside a sibling that is left out", .paths = &.{ "tmp", "include/empty.h", "lib", "tmp", "include/empty.h" }, .extras = &.{ doc, cc }, .build = &withIncludeSibling },
    .{ .what = "extra files below folders of the tree no path goes through, made 0755", .paths = &.{ "lib", "tmp" }, .extras = &.{ cc, empty_h, doc }, .build = &withUnreadFolders },
};

test "vectors: the golden files hash to their pins; the writer and five input trees give the golden list; the records read and write back through both writers" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var files: [golden.len][]u8 = undefined;
    for (golden, &files) |g, *bytes| {
        bytes.* = try read(a, g.name);
        try t.expectEqualStrings(g.sha256, &std.fmt.bytesToHex(tstr.digestOf(bytes.*), .lower));
    }
    const list = files[0];

    var fault: tstree.Fault = .{};
    const entries = goldenEntries();
    try t.expectEqualSlices(u8, list, try tstree.encode(a, &entries, &fault));

    var trees_equal: usize = 0;
    for (cases) |c| {
        var m: kit.MemStore = .{ .a = a };
        const root = try c.build(a, &m);
        var refusal: input_tree.Refusal = .{};
        const tree = try input_tree.inputTree(a, m.store(), root, c.paths, c.extras, &refusal);
        if (!std.mem.eql(u8, list, tree.bytes)) std.debug.print("input tree differs from the golden list: {s}\n", .{c.what});
        try t.expectEqualSlices(u8, list, tree.bytes);
        try t.expectEqualStrings(golden[0].sha256, tree.key["cas/l/".len..]);
        trees_equal += 1;
    }

    const child_digest = try hexDigest(golden[2].sha256);
    const child = try tstr.parse(a, files[2]);
    try t.expectEqual(@as(tstr.Mode, 0o1777), child.mode);
    try t.expectEqual(@as(usize, 1), child.children.len);
    try t.expectEqualDeep(tstr.Child{ .file = .{ .name = "a.txt", .mode = 0o644, .size = 3, .sha256 = tstr.digestOf("abc") } }, child.children[0]);
    try t.expectEqualSlices(u8, files[2], try kit.record(a, 0o1777, &.{kit.file("a.txt", 0o644, "abc")}));
    var record_fault: tstr.Fault = .{};
    try t.expectEqualSlices(u8, files[2], try tstr.encode(a, child, &record_fault));

    const root = try tstr.parse(a, files[1]);
    const root_kids = [_]kit.Kid{
        kit.dir("bin", child_digest),
        .{ .file = .{ .name = "cc", .mode = 0o755, .size = 1_048_576, .sha256 = kit.fill(0x22) } },
        kit.file("empty.h", 0o644, ""),
        kit.link("lib", "bin"),
        .{ .file = .{ .name = "su", .mode = 0o4755, .size = 16, .sha256 = kit.fill(0x33) } },
    };
    try t.expectEqual(@as(tstr.Mode, 0o755), root.mode);
    try t.expectEqual(root_kids.len, root.children.len);
    try t.expectEqual(child_digest, root.child("bin").?.dir.digest);
    try t.expectEqual(@as(tstr.Mode, 0o4755), root.child("su").?.file.mode);
    try t.expectEqualStrings("bin", root.child("lib").?.symlink.target);
    try t.expectEqualSlices(u8, files[1], try kit.record(a, 0o755, &root_kids));
    try t.expectEqualSlices(u8, files[1], try tstr.encode(a, root, &record_fault));

    // The two records as a tree in a store: a path through the root to the child's file reads both, and holds the child's mode.
    var m: kit.MemStore = .{ .a = a };
    const root_digest = try m.putRecord(files[1]);
    try t.expectEqual(child_digest, try m.putRecord(files[2]));
    var refusal: input_tree.Refusal = .{};
    const tree = try input_tree.inputTree(a, m.store(), root_digest, &.{ "bin/a.txt", "su" }, &.{}, &refusal);
    const rows = try kit.rows(a, tree.bytes);
    try t.expectEqualDeep(&[_][]const u8{ "bin", "bin/a.txt", "su" }, try kit.paths(a, rows));
    try t.expectEqual(@as(u12, 0o1777), kit.row(rows, "bin").?.mode);
    try t.expectEqual(@as(u12, 0o4755), kit.row(rows, "su").?.mode);
    try t.expectEqual(@as(usize, 2), m.gets.items.len);

    std.debug.print("vectors: golden files {d}/{d}, input trees {d}/{d}, records 2/2 equal\n", .{ golden.len, golden.len, trees_equal, cases.len });
}
