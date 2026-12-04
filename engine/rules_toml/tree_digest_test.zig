//! `treeDigest` and `verifyTree` on trees written here: the digest against the one `sha256sum` gives for the same files, the order of the
//! files, and every refusal with its exact message. The digests in hex below were computed with coreutils, apart from this code:
//! `find . -type f | sed 's|^\./||' | LC_ALL=C sort | xargs sha256sum | sha256sum` in a directory holding the files.

const std = @import("std");
const rt = @import("rules_toml.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// A file of a tree written here: its path and its bytes.
const Src = struct { []const u8, []const u8 };

/// The fixture tree: three files whose order by path (`cxx.bzl` before `cxx/cxx.bzl`, as `.` is below `/`) is not the order of a walk
/// that lists `cxx` and goes into it first.
const fixture = [_]Src{
    .{ "rules.bzl", "def f():\n    pass\n" },
    .{ "cxx/cxx.bzl", "x = 1\n" },
    .{ "cxx.bzl", "y = 2\n" },
};

/// The digest of the fixture, and of the fixture with one byte of rules.bzl changed (`pass` to `pasS`).
const fixture_digest = "8aac53efda42e21a6c4c1c4dfb01b617673afd585bbc74677d330b8529b0bb0d";
const edited_digest = "57a015481059b9d2c69328a75985cda3e7c929b98eb718c6bc3c160eba964e77";
/// The digest of a tree with no file: the SHA-256 of nothing.
const empty_digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn files(a: Allocator, tree: []const Src) ![]rt.TreeFile {
    const out = try a.alloc(rt.TreeFile, tree.len);
    for (tree, out) |f, *o| {
        o.* = .{ .path = f[0], .sha256 = undefined };
        Sha256.hash(f[1], &o.sha256, .{});
    }
    return out;
}

fn hex(d: [32]u8) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// A RULES.toml whose one external cell, `prelude`, pins `sha256`; `subdir` is its `subdir` line, or empty.
fn rulesWith(a: Allocator, sha256: []const u8, subdir: []const u8) !rt.Rules {
    const src = try std.mem.concat(a, u8, &.{
        "[external_cells.prelude]\n",
        "git = \"https://github.com/facebook/buck2.git\"\n",
        "commit = \"6507dd157a6f81a810c48583edf1758dd0c337c5\"\n",
        "sha256 = \"", sha256, "\"\n",
        subdir,
    });
    var refusal: rt.Refusal = .{};
    return rt.load(a, "RULES.toml", src, &refusal);
}

test "tree digest: the digest of a tree is the SHA-256 of the sha256sum lines of its files, in byte order of the paths" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try files(a, &fixture);
    try t.expectEqualStrings(fixture_digest, &hex(rt.treeDigest(fs)));
    // Sorted in place: the order the lines were hashed in.
    try t.expectEqualStrings("cxx.bzl", fs[0].path);
    try t.expectEqualStrings("cxx/cxx.bzl", fs[1].path);
    try t.expectEqualStrings("rules.bzl", fs[2].path);
    try t.expectEqualStrings(empty_digest, &hex(rt.treeDigest(&.{})));
}

test "tree digest: the order the files are handed in does not change it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const orders = [_][3]usize{ .{ 0, 1, 2 }, .{ 2, 1, 0 }, .{ 1, 0, 2 }, .{ 1, 2, 0 } };
    for (orders) |order| {
        var tree: [3]Src = undefined;
        for (order, &tree) |i, *f| f.* = fixture[i];
        try t.expectEqualStrings(fixture_digest, &hex(rt.treeDigest(try files(a, &tree))));
    }
}

test "tree digest: one byte changed, a file renamed, added or removed changes the digest" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const edited = [_]Src{ .{ "rules.bzl", "def f():\n    pasS\n" }, fixture[1], fixture[2] };
    try t.expectEqualStrings(edited_digest, &hex(rt.treeDigest(try files(a, &edited))));
    const renamed = [_]Src{ .{ "rule.bzl", fixture[0][1] }, fixture[1], fixture[2] };
    const added = fixture ++ [_]Src{.{ "new.bzl", "" }};
    const removed = [_]Src{ fixture[0], fixture[1] };
    for ([_][]const Src{ &renamed, &added, &removed }) |tree| {
        const d = hex(rt.treeDigest(try files(a, tree)));
        try t.expect(!std.mem.eql(u8, fixture_digest, &d));
        try t.expect(!std.mem.eql(u8, edited_digest, &d));
    }
}

test "verify tree: the pinned tree is accepted and its digest answered" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try rulesWith(a, fixture_digest, "subdir = \"prelude\"\n");
    var refusal: rt.Refusal = .{};
    const d = try rt.verifyTree(a, &rules, &rules.external_cells[0], try files(a, &fixture), &refusal);
    try t.expectEqualStrings(fixture_digest, &hex(d));
}

test "verify tree: a tree whose digest is not the pin is refused at the line of its sha256, naming both digests" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const edited = [_]Src{ .{ "rules.bzl", "def f():\n    pasS\n" }, fixture[1], fixture[2] };
    const cases = [_]Src{
        .{ "subdir = \"prelude\"\n", ", directory `prelude`" },
        .{ "", "" },
    };
    for (cases) |c| {
        const rules = try rulesWith(a, fixture_digest, c[0]);
        var refusal: rt.Refusal = .{};
        try t.expectError(error.InvalidRules, rt.verifyTree(a, &rules, &rules.external_cells[0], try files(a, &edited), &refusal));
        try t.expectEqual(rt.Class.tree_digest_mismatch, refusal.class);
        try t.expectEqualStrings("RULES.toml", refusal.file);
        try t.expectEqual(@as(u32, 4), refusal.line);
        try t.expectEqualStrings("external_cells.prelude.sha256", refusal.key);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
            "RULES.toml:4: external_cells.prelude.sha256: the tree of the external cell `prelude` (https://github.com/facebook/buck2.git at ",
            "6507dd157a6f81a810c48583edf1758dd0c337c5", c[1], ") has the SHA-256 ", edited_digest, ", not the pinned ", fixture_digest,
            ": a tree that is not the pinned one is refused",
        }), refusal.message);
    }
}

test "verify tree: a tree with no file is refused unless the pin is the digest of no file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refusal: rt.Refusal = .{};
    const pinned = try rulesWith(a, fixture_digest, "");
    try t.expectError(error.InvalidRules, rt.verifyTree(a, &pinned, &pinned.external_cells[0], &.{}, &refusal));
    try t.expectEqual(rt.Class.tree_digest_mismatch, refusal.class);
    const empty = try rulesWith(a, empty_digest, "");
    try t.expectEqualStrings(empty_digest, &hex(try rt.verifyTree(a, &empty, &empty.external_cells[0], &.{}, &refusal)));
}

test "verify tree: a path holding a newline or a backslash is refused, naming it, whatever the pin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const paths = [_][]const u8{ "a\nb.bzl", "dir\\b.bzl", "\n" };
    for (paths) |p| {
        const tree = [_]Src{ fixture[0], .{ p, "x" } };
        const fs = try files(a, &tree);
        // Even the digest of this very tree as the pin: no line of the manifest can name the path.
        const rules = try rulesWith(a, &hex(rt.treeDigest(fs)), "");
        var refusal: rt.Refusal = .{};
        try t.expectError(error.InvalidRules, rt.verifyTree(a, &rules, &rules.external_cells[0], fs, &refusal));
        try t.expectEqual(rt.Class.tree_path, refusal.class);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
            "RULES.toml:4: external_cells.prelude.sha256: the tree of the external cell `prelude` holds the path `", p,
            "`, which has a newline or a backslash: no line of the digest can name it",
        }), refusal.message);
    }
}

fn verifyRun(edited: bool, a: Allocator) !void {
    const rules = try rulesWith(a, fixture_digest, "subdir = \"prelude\"\n");
    const tree = [_]Src{ .{ "rules.bzl", if (edited) "def f():\n    pasS\n" else fixture[0][1] }, fixture[1], fixture[2] };
    const bad = [_]Src{ fixture[0], .{ "a\\b", "" } };
    var refusal: rt.Refusal = .{};
    _ = rt.verifyTree(a, &rules, &rules.external_cells[0], try files(a, &tree), &refusal) catch |e| {
        if (e == error.OutOfMemory) return e;
        try t.expect(edited);
        _ = rt.verifyTree(a, &rules, &rules.external_cells[0], try files(a, &bad), &refusal) catch |f| {
            if (f == error.OutOfMemory) return f;
            return;
        };
        return error.TestUnexpectedSuccess;
    };
    try t.expect(!edited);
}

test "verify tree: each allocation failing in turn gives error.OutOfMemory, and then the same result as with no failure" {
    for ([_]bool{ false, true }) |edited| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
            verifyRun(edited, failing.allocator()) catch |e| {
                if (e == error.OutOfMemory and failing.has_induced_failure) continue;
                return e;
            };
            try t.expect(!failing.has_induced_failure);
            break;
        }
        try t.expect(i > 0);
    }
}
