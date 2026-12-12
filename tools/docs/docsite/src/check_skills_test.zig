//! check_skills.zig: a clean skill refused nothing; skill-tree for a file directly in skills/, a tree with no SKILL.md and each file no
//! chain of links reaches, with every way a link reaches a file or none; skill-tarball for a tree with no tarball, a tarball with no tree,
//! one that is not gzip, one that is not ustar, and one that does not unpack to its tree (a file it lacks, one it holds that the tree does
//! not, one whose bytes differ, a directory the tree lacks); two skills side by side; and every allocation failing. Each refusal by its
//! code, file, line and whole message.

const std = @import("std");
const cs = @import("check_skills.zig");
const out = @import("check_out.zig");
const tgz = @import("skill_tgz_test.zig");
const File = @import("llms_lint.zig").File;
const t = std.testing;
const Allocator = std.mem.Allocator;

fn fileBefore(_: void, x: File, y: File) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// Every refusal of check_skills on `given` (sorted by path first, as check-dist gives them), each `code file:line: message`, in the
/// order added.
fn lines(a: Allocator, given: []const File) ![]const []const u8 {
    const files = try a.dupe(File, given);
    std.mem.sort(File, files, {}, fileBefore);
    var o: out.Out = .{ .alloc = a };
    try cs.check(&o, files);
    var got: std.ArrayList([]const u8) = .empty;
    for (o.list.items) |r| try got.append(a, try std.fmt.allocPrint(a, "{s} {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message }));
    return got.items;
}

/// `check` on every allocation failing in turn: each failure is OutOfMemory, and the first run that fails none completes.
fn everyAllocationFails(files: []const File) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (lines(failing.allocator(), files)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// The refusals of `files` are exactly `want`, in order; and every allocation fails cleanly.
fn expectLines(files: []const File, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try lines(arena.allocator(), files);
    errdefer for (got) |g| std.debug.print("got: {s}\n", .{g});
    for (want, 0..) |w, k| {
        if (k < got.len) try t.expectEqualStrings(w, got[k]);
    }
    try t.expectEqual(want.len, got.len);
    try everyAllocationFails(files);
}

/// The files of a dist: the tree `tree` of the skill `name` under `skills/<name>/`, then its tarball written from `tarred` (the tree
/// itself, or another), then `extra`.
fn dist(a: Allocator, name: []const u8, tree: []const tgz.File, tarred: ?[]const tgz.File, extra: []const File) ![]const File {
    var files: std.ArrayList(File) = .empty;
    for (tree) |f| try files.append(a, .{ .path = try std.fmt.allocPrint(a, "skills/{s}/{s}", .{ name, f.path }), .bytes = f.bytes });
    if (tarred) |x| try files.append(a, .{ .path = try std.fmt.allocPrint(a, "skills/{s}.tar.gz", .{name}), .bytes = try tgz.of(a, name, x) });
    try files.appendSlice(a, extra);
    return files.items;
}

const unreached = "each file of a skill is linked from SKILL.md or from a page it links";

/// A skill whose SKILL.md and pages link every way the check reads.
const skill_md =
    \\---
    \\name: s
    \\description: A skill.
    \\---
    \\
    \\[guide](references/guide.md#top) [anchor](#here) [empty]() [site](https://x.example/a.md) [scheme](git+ssh.v-2:examples/f.toml)
    \\[query](examples/a.toml?raw) [escaped](examples/b%2Dc.toml) [dot](./examples/d.toml) [twice](examples//e.toml)
    \\[colon first](:examples/f.toml) [digit scheme](1x:examples/f.toml) [odd scheme](a_b:examples/f.toml)
    \\[absolute](/examples/f.toml) [only query](?x) [bad escape](examples/%zz.toml) [short escape](examples/f%2)
    \\[bad low](examples/f%2g.toml) [bad high](examples/f%g2.toml) [up and out](../s/examples/f.toml) [none](examples/none.toml)
    \\[api](references/api/index.md) [again](references/guide.md)
    \\```
    \\[in code](examples/f.toml)
    \\```
    \\
;

const linked_every_way = [_]tgz.File{
    .{ .path = "SKILL.md", .bytes = skill_md },
    .{ .path = "examples/a.toml", .bytes = "a = 1\n" },
    .{ .path = "examples/b-c.toml", .bytes = "b = 1\n" },
    .{ .path = "examples/d.toml", .bytes = "d = 1\n" },
    .{ .path = "examples/e.toml", .bytes = "e = 1\n" },
    // Reached by no link: each of the links that name it reaches nothing.
    .{ .path = "examples/f.toml", .bytes = "f = 1\n" },
    .{ .path = "references/api/index.md", .bytes = "# API\n\n[store](store.md) [up](../guide.md) [from the root](../../SKILL.md)\n" },
    .{ .path = "references/api/store.md", .bytes = "# Store\n" },
    .{ .path = "references/guide.md", .bytes = "# Guide\n\n[the API](api/index.md) and [a file](../examples/a.toml)\n" },
};

test "a file no link reaches is skill-tree; every other way a link names a file reaches it or nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectLines(try dist(a, "s", &linked_every_way, &linked_every_way, &.{}), &.{
        "skill-tree skills/s/examples/f.toml:0: no chain of links from skills/s/SKILL.md reaches the file: " ++ unreached,
    });
    // With f.toml linked plainly, the tree is clean.
    var linked = linked_every_way;
    linked[0] = .{ .path = "SKILL.md", .bytes = skill_md ++ "[f](examples/f.toml)\n" };
    try expectLines(try dist(a, "s", &linked, &linked, &.{}), &.{});
}

test "a tree with no SKILL.md is skill-tree once, for SKILL.md; files directly in skills/ that are no tarball are skill-tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const no_md = [_]tgz.File{ .{ .path = "a/b/c.md", .bytes = "x" }, .{ .path = "a/b/d.md", .bytes = "y" }, .{ .path = "skill.md", .bytes = "z" } };
    const direct = "a file directly in skills/ that is no skill's tarball: skills/ holds each skill's tree <name>/ and its tarball <name>.tar.gz";
    try expectLines(try dist(a, "n", &no_md, &no_md, &.{
        .{ .path = "skills/.tar.gz", .bytes = "" },
        .{ .path = "skills/notes.txt", .bytes = "" },
        .{ .path = "docs/skills/x.txt", .bytes = "" },
    }), &.{
        "skill-tree skills/.tar.gz:0: " ++ direct,
        "skill-tree skills/notes.txt:0: " ++ direct,
        "skill-tree skills/n/SKILL.md:0: the skill tree skills/n/ has no SKILL.md, the file an agent reads first",
    });
}

const small = [_]tgz.File{
    .{ .path = "SKILL.md", .bytes = "[a](examples/a.toml)\n" },
    .{ .path = "examples/a.toml", .bytes = "a = 1\n" },
};

test "skill-tarball: a tree with no tarball, and a tarball with no tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectLines(try dist(a, "s", &small, null, &.{.{ .path = "skills/gone.tar.gz", .bytes = try tgz.of(a, "gone", &small) }}), &.{
        "skill-tarball skills/s.tar.gz:0: dist holds the skill tree skills/s/ but not its tarball, which an agent downloads",
        "skill-tarball skills/gone.tar.gz:0: the tarball of no skill tree: dist holds no skills/gone/",
    });
}

test "skill-tarball: a tarball that is not gzip, and a gzip that is not ustar" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectLines(try dist(a, "s", &small, null, &.{.{ .path = "skills/s.tar.gz", .bytes = "PK\x03\x04 a zip" }}), &.{
        "skill-tarball skills/s.tar.gz:0: not a tarball an agent can unpack: not a gzip stream",
    });
    try expectLines(try dist(a, "s", &small, null, &.{.{ .path = "skills/s.tar.gz", .bytes = try tgz.gzipStored(a, "") }}), &.{
        "skill-tarball skills/s.tar.gz:0: not a tarball an agent can unpack: the archive ends without its two zero blocks",
    });
}

test "skill-tarball: each way a tarball does not unpack to its tree, one refusal each" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The tarball of another tree: a.toml with other bytes, b.toml the tree lacks in a directory it lacks, and no c.toml.
    const tree3 = small ++ [_]tgz.File{.{ .path = "examples/c.toml", .bytes = "c = 1\n" }};
    var tree3_linked = tree3;
    tree3_linked[0] = .{ .path = "SKILL.md", .bytes = "[a](examples/a.toml) [c](examples/c.toml)\n" };
    const tarred = [_]tgz.File{
        tree3_linked[0],
        .{ .path = "examples/a.toml", .bytes = "a = 2\n" },
        .{ .path = "more/b.toml", .bytes = "b = 1\n" },
    };
    const head = "skill-tarball skills/s.tar.gz:0: the tarball does not unpack to the tree skills/s/ byte for byte: ";
    try expectLines(try dist(a, "s", &tree3_linked, &tarred, &.{}), &.{
        head ++ "s/examples/a.toml differs from s/examples/a.toml of the tree",
        head ++ "directory s/more is not in the tree",
        head ++ "s/more/b.toml is not a file of the tree",
        head ++ "s/examples/c.toml of the tree is not in the tarball",
    });
}

test "two skills side by side are held each on its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try dist(a, "a", &small, &small, &.{});
    const two = try dist(a, "a-b", &small, &small, &.{});
    const three = try dist(a, "b", &small, null, &.{});
    try expectLines(try std.mem.concat(a, File, &.{ one, two, three }), &.{
        "skill-tarball skills/b.tar.gz:0: dist holds the skill tree skills/b/ but not its tarball, which an agent downloads",
    });
}

test "the directory skills/ holds the skills, and dist without one is refused nothing" {
    try t.expectEqualStrings("skills/", cs.dir);
    try expectLines(&.{ .{ .path = "index.html", .bytes = "" }, .{ .path = "examples/skills/x", .bytes = "" } }, &.{});
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
