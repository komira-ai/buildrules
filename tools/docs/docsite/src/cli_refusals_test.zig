//! cli.zig: check-dist and llms-lint on a site `render` wrote and a file of it then changed: a page with a frame (csp), a dist without
//! llms-full.txt (required), an llms.txt item whose link is never closed (llms-item), a skill whose SKILL.md links every way a link can
//! fail to reach a file and a file no link reaches (skill-tree), and every allocation failing while check-dist reads that skill. Each
//! refusal by its whole stdout.

const std = @import("std");
const cli = @import("cli.zig");
const fixture = @import("fixture_test.zig");
const tgz = @import("skill_tgz_test.zig");
const t = std.testing;

/// `docsite <args>` in `dir`; the outcome's bytes live in `arena`.
fn run(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const a = arena.allocator();
    return cli.run(a, dir, try std.mem.concat(a, []const u8, &.{ &.{"docsite"}, args }));
}

/// The fixture site, rendered into `out` of `dir`.
fn renderFixture(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, out: []const u8) !void {
    try dir.makePath("site");
    var root = try dir.openDir("site", .{});
    defer root.close();
    try fixture.write(root);
    try t.expectEqual(@as(u8, 0), (try run(arena, dir, &.{ "render", "--docs", "site/docs.toml", "--out", out })).code);
}

// Catches a frame in a page that the policy blocks (frame-src 'none') being let through by check-dist.
test "check-dist: an iframe in a page is refused, csp, at its line, for the policy allows no frame" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderFixture(&arena, tmp.dir, "out");
    const home = try tmp.dir.readFileAlloc(a, "out/index.html", 1 << 20);
    try tmp.dir.writeFile(.{ .sub_path = "out/index.html", .data = try std.mem.concat(a, u8, &.{ home, "<iframe></iframe>\n" }) });
    const got = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "docsite: csp: index.html:{d}: a <iframe>, governed by frame-src 'none', which does not allow the site itself\n", .{1 + std.mem.count(u8, home, "\n")}), got.stdout);
}

// Catches a dist without llms-full.txt passing, or the lookup of a file the dist does not hold failing instead of refusing.
test "check-dist: a dist with no llms-full.txt is refused, required" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderFixture(&arena, tmp.dir, "out");
    try tmp.dir.deleteFile("out/llms-full.txt");
    const got = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("docsite: required: llms-full.txt: dist has no llms-full.txt, which every site holds\n", got.stdout);
}

// Catches an item line whose link is never closed being read as an item, or crashing the reader of the line.
test "llms-lint: an item whose link has no closing parenthesis is refused, llms-item, at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderFixture(&arena, tmp.dir, "out");
    const llms = try tmp.dir.readFileAlloc(a, "out/llms.txt", 1 << 20);
    const item = "- [Ab](https://other.example/a.md";
    try tmp.dir.writeFile(.{ .sub_path = "out/llms.txt", .data = try std.mem.concat(a, u8, &.{ llms, item, "\n" }) });
    const got = try run(&arena, tmp.dir, &.{ "llms-lint", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "docsite: llms-item: llms.txt:{d}: the line `{s}` is not blank, an H2 or an item `- [title](https://url)` with an optional `: note`\n", .{ 1 + std.mem.count(u8, llms, "\n"), item }), got.stdout);
}

const head = "schema = 1\nname = \"demo\"\nsummary = \"A demo.\"\ndomain = \"docs.example.org\"\nlicense = \"MIT\"\nlang = \"en\"\n";
const docs_toml = head ++ "home = \"docs/a.md\"\n[pages]\nroots = [\"docs\"]\n[[section]]\nname = \"S\"\npages = [\"docs/a.md\"]\n" ++
    "[skill]\nname = \"demo\"\nuse_when = \"Use it for the demo.\"\ntext = \"docs/skill.md\"\n";
const skill_md = "---\nname: demo\ndescription: Use it for the demo.\n---\n\n# Demo\n\n[x](examples/x.toml)\n";

/// The SKILL.md of the skill, with links that name no file of its tree: a scheme that starts with a colon or a digit or holds a `_` (none,
/// so each is a path), a URL, a mailto:, an escape, an anchor and query, a climb out of the tree, and a `%` that is no escape.
const linked_skill_md = skill_md ++ "\n[b](:x) [c](1a:b) [d](a_b:c) [e](https://e.example/y) [f](mailto:someone) [g](a%2Fb.md) [h](none.md#k?q) [i](../up.md) [j](%zz)\n";

/// A site with a skill rendered into `out` of `dir`, then its SKILL.md made `linked_skill_md`, a file no link reaches added, and its
/// tarball written again from that tree, so the tree and the tarball agree.
fn renderLinkedSkill(arena: *std.heap.ArenaAllocator, dir: std.fs.Dir, out: []const u8) !void {
    const a = arena.allocator();
    try dir.makePath("skill/docs");
    try dir.makePath("skill/bundle/demo/examples");
    var src = try dir.openDir("skill", .{});
    defer src.close();
    try src.writeFile(.{ .sub_path = "docs.toml", .data = docs_toml });
    try src.writeFile(.{ .sub_path = "docs/a.md", .data = "# A\n" });
    try src.writeFile(.{ .sub_path = "bundle/demo/SKILL.md", .data = skill_md });
    try src.writeFile(.{ .sub_path = "bundle/demo/examples/x.toml", .data = "x = 1\n" });
    try src.writeFile(.{ .sub_path = "bundle/demo.tar.gz", .data = "the tarball's bytes\n" });
    try t.expectEqual(@as(u8, 0), (try run(arena, dir, &.{ "render", "--docs", "skill/docs.toml", "--out", out, "--skill", "skill/bundle" })).code);
    var root = try dir.openDir(out, .{});
    defer root.close();
    const files = [_]tgz.File{
        .{ .path = "SKILL.md", .bytes = linked_skill_md },
        .{ .path = "examples/x.toml", .bytes = "x = 1\n" },
        .{ .path = "lonely.md", .bytes = "# Lonely\n" },
    };
    for (files) |f| try root.writeFile(.{ .sub_path = try std.fmt.allocPrint(a, "skills/demo/{s}", .{f.path}), .data = f.bytes });
    try root.writeFile(.{ .sub_path = "skills/demo.tar.gz", .data = try tgz.of(a, "demo", &files) });
}

// Catches a link that is no scheme (a colon first, a digit first, a character no scheme holds) being taken for a URL and its file counted
// as reached, or the file no link reaches passing.
test "check-dist: of the links of a SKILL.md, only a URL with a scheme leaves the tree; a file nothing reaches is refused, skill-tree" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try renderLinkedSkill(&arena, tmp.dir, "out");
    const got = try run(&arena, tmp.dir, &.{ "check-dist", "--dist", "out" });
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectEqualStrings("docsite: skill-tree: skills/demo/lonely.md: no chain of links from skills/demo/SKILL.md reaches the file: each file of a skill is linked from SKILL.md or from a page it links\n", got.stdout);
}

// Catches an allocation that fails while check-dist reads a skill and refuses its file being swallowed, or turned into a refusal.
test "check-dist: every allocation that fails while a skill is checked is returned as OutOfMemory" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        try renderLinkedSkill(&arena, tmp.dir, "out");
    }
    for ([_]?usize{ null, 0 }) |resize_fail| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = resize_fail orelse std.math.maxInt(usize) });
            if (cli.run(failing.allocator(), tmp.dir, &.{ "docsite", "check-dist", "--dist", "out" })) |got| {
                try t.expect(!failing.has_induced_failure);
                try t.expectEqual(@as(u8, 1), got.code);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
