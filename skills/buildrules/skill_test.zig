// SPDX-License-Identifier: Apache-2.0
//! The skill of this repository (docs/docs.toml `[skill]`, the text skills/buildrules/skill.md) as the build writes it, read back after
//! buck2 built it (//:skill_output, the root BUCK):
//!
//! - bundle_equals_dist_skill_md: the bundle `:docs_skill` wrote is the tree and tarball written here by hand, and the site `:docs` serves
//!   that tree and tarball under `skills/` byte for byte;
//! - skill_links_resolve: every link of SKILL.md names a file of the tree, each anchor a heading of that file, and every file of the tree
//!   is linked from SKILL.md;
//! - cli_reference_holds_the_help_of_check: references/cli.md is the command reference of `buildrules`, a section for each command the
//!   root BUCK names, in that order, and the section of `check` holds its help exactly as README.md shows it;
//! - skill_example_renders_to_expected_llms_txt: the example site (skills/buildrules/examples) rendered by docsite gives the llms.txt
//!   written by hand beside it, byte for byte;
//! - skill_example_one_byte_edit_fails: one byte changed in the example's docs.toml, in one of its pages, or in the expected file, and the
//!   render and the expected file differ, at the line of that byte.
//!
//! The outputs and the example are given as `dist/`, `skill/`, `example/` and `expected-llms.txt` of the directory BUILDRULES_TEST_WORK,
//! and docsite as the absolute path in DOCSITE: that is how the build rule hands a test its data and tools (rules/zig/zig.bzl), not a
//! setting of any tool.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// `[skill] name` of docs/docs.toml.
const skill = "buildrules";

/// The directory the build rule put the data in, as an absolute path.
fn work(a: Allocator) ![]const u8 {
    return std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
}

/// The directory `name` of the test's data.
fn openData(a: Allocator, name: []const u8) !std.fs.Dir {
    return std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), name }), .{ .iterate = true });
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The paths of the regular files under `dir`, sorted.
fn files(a: Allocator, dir: std.fs.Dir) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try list.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

fn expectFiles(want: []const []const u8, got: []const []const u8) !void {
    for (want, 0..) |w, i| {
        if (i >= got.len) return error.FileMissing;
        try t.expectEqualStrings(w, got[i]);
    }
    try t.expectEqual(want.len, got.len);
}

/// The files of the skill's tree, below `<skill>/` of the bundle and `skills/<skill>/` of dist, written by hand from skill.md: the
/// example files and the pages it links, and the command reference `include = ["cli"]` adds.
const tree = [_][]const u8{
    "SKILL.md",
    "examples/README.md",
    "examples/docs.toml",
    "examples/expected-llms.txt",
    "examples/start.md",
    "references/cli.md",
    "references/contract.md",
    "references/how.md",
};

test "bundle_equals_dist_skill_md: the bundle is the tree and the tarball, and dist serves both byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bundle = try openData(a, "skill");
    defer bundle.close();
    var dist = try openData(a, "dist");
    defer dist.close();

    var want: std.ArrayList([]const u8) = .empty;
    try want.append(a, skill ++ ".tar.gz");
    for (tree) |f| try want.append(a, try std.mem.concat(a, u8, &.{ skill, "/", f }));
    try expectFiles(want.items, try files(a, bundle));

    for (tree) |f| {
        const got = try bundle.readFileAlloc(a, try std.mem.concat(a, u8, &.{ skill, "/", f }), 1 << 22);
        try t.expectEqualStrings(got, try dist.readFileAlloc(a, try std.mem.concat(a, u8, &.{ "skills/", skill, "/", f }), 1 << 22));
    }
    const tgz = try bundle.readFileAlloc(a, skill ++ ".tar.gz", 1 << 24);
    try t.expect(std.mem.eql(u8, tgz, try dist.readFileAlloc(a, "skills/" ++ skill ++ ".tar.gz", 1 << 24)));

    // SKILL.md: the front matter docs.toml gives, then the text page.
    const md = try bundle.readFileAlloc(a, skill ++ "/SKILL.md", 1 << 20);
    try t.expect(std.mem.startsWith(u8, md, "---\nname: buildrules\ndescription: "));
    try t.expect(std.mem.indexOf(u8, md, "\nlicense: Apache-2.0\n") != null);
    try t.expect(std.mem.indexOf(u8, md, "\n---\n\n# buildrules\n") != null);
    // The example files are the files of the tree byte for byte.
    try t.expectEqualStrings(
        try (try openData(a, "example")).readFileAlloc(a, "docs.toml", 1 << 16),
        try bundle.readFileAlloc(a, skill ++ "/examples/docs.toml", 1 << 16),
    );
}

/// A link of a Markdown file: its destination and the line it is on.
const Link = struct { dest: []const u8, line: usize };

/// The inline links of `md` outside fenced code and code spans: `[text](dest)`, the destination up to the first `)` or space.
fn links(a: Allocator, md: []const u8) ![]const Link {
    var out: std.ArrayList(Link) = .empty;
    var fenced = false;
    var lines = std.mem.splitScalar(u8, md, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (std.mem.startsWith(u8, std.mem.trimLeft(u8, line, " "), "```")) {
            fenced = !fenced;
            continue;
        }
        if (fenced) continue;
        var i: usize = 0;
        var in_code = false;
        while (i < line.len) : (i += 1) {
            if (line[i] == '`') in_code = !in_code;
            if (in_code or line[i] != ']' or i + 1 >= line.len or line[i + 1] != '(') continue;
            const start = i + 2;
            var end = start;
            while (end < line.len and line[end] != ')' and line[end] != ' ') end += 1;
            try out.append(a, .{ .dest = line[start..end], .line = n });
            i = end;
        }
    }
    return out.items;
}

/// The anchor GitHub gives a heading of ASCII text: its text with code spans' backticks dropped, in lower case, each character but a
/// letter, a digit, `_`, `-` and a space dropped, each space made `-`.
fn slug(a: Allocator, heading: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (heading) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') {
            try out.append(a, std.ascii.toLower(c));
        } else if (c == ' ') {
            try out.append(a, '-');
        }
    }
    return out.items;
}

/// Whether the Markdown file `md` has a heading whose anchor is `anchor`.
fn hasAnchor(a: Allocator, md: []const u8, anchor: []const u8) !bool {
    var fenced = false;
    var lines = std.mem.splitScalar(u8, md, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "```")) fenced = !fenced;
        if (fenced or !std.mem.startsWith(u8, line, "#")) continue;
        const text = std.mem.trimLeft(u8, line, "#");
        if (text.len == 0 or text[0] != ' ') continue;
        if (std.mem.eql(u8, try slug(a, text[1..]), anchor)) return true;
    }
    return false;
}

test "skill_links_resolve: each link of SKILL.md names a file of the tree and a heading of it, and each file is linked" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bundle = try openData(a, "skill");
    defer bundle.close();
    var root = try bundle.openDir(skill, .{});
    defer root.close();
    const md = try root.readFileAlloc(a, "SKILL.md", 1 << 20);

    var reached: std.StringHashMapUnmanaged(void) = .empty;
    var count: usize = 0;
    for (try links(a, md)) |l| {
        if (std.mem.indexOf(u8, l.dest, "://") != null) continue;
        const hash = std.mem.indexOfScalar(u8, l.dest, '#');
        const path = l.dest[0 .. hash orelse l.dest.len];
        // A link of SKILL.md stays in the tree: no link climbs out of it or starts at `/`.
        try t.expect(!std.mem.startsWith(u8, path, "/") and std.mem.indexOf(u8, path, "..") == null);
        const target = if (path.len == 0) "SKILL.md" else path;
        const bytes = root.readFileAlloc(a, target, 1 << 22) catch |e| {
            std.debug.print("SKILL.md:{d}: the link `{s}` names no file of the tree: {s}\n", .{ l.line, l.dest, @errorName(e) });
            return e;
        };
        if (hash) |h| {
            if (!try hasAnchor(a, bytes, l.dest[h + 1 ..])) {
                std.debug.print("SKILL.md:{d}: the link `{s}` names no heading of {s}\n", .{ l.line, l.dest, target });
                return error.AnchorDead;
            }
        }
        try reached.put(a, target, {});
        count += 1;
    }
    // Every file of the tree but SKILL.md is the target of a link of it.
    for (tree[1..]) |f| {
        if (!reached.contains(f)) {
            std.debug.print("no link of SKILL.md names {s}\n", .{f});
            return error.FileUnlinked;
        }
    }
    try t.expect(count >= tree.len - 1);
}

test "skill_links_resolve: the link finder reads inline links, skips code, and the anchor follows GitHub's rule" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try links(a, "a [x](y.md) and `[no](code.md)`\n```text\n[no](fenced.md)\n```\n[z](w.md#an-anchor) [v](u.md \"title\")\n");
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("y.md", got[0].dest);
    try t.expectEqual(@as(usize, 1), got[0].line);
    try t.expectEqualStrings("w.md#an-anchor", got[1].dest);
    try t.expectEqual(@as(usize, 5), got[1].line);
    try t.expectEqualStrings("u.md", got[2].dest);
    try t.expectEqualStrings("22-buckconfig", try slug(a, "2.2 `.buckconfig`"));
    try t.expect(try hasAnchor(a, "# T\n\n### 2.2 `.buckconfig`\n", "22-buckconfig"));
    try t.expect(!try hasAnchor(a, "# T\n\n```\n# 2.2 buckconfig\n```\n", "22-buckconfig"));
}

/// The commands the root BUCK gives `cli_commands`, in its order: the H2s of the command reference.
const commands = [_][]const u8{
    "",
    "init",
    "cargo",
    "sync",
    "npm",
    "check",
    "graph",
    "deps",
    "rdeps",
    "owners",
    "targets",
    "uquery",
    "affected",
    "mojo",
    "autopin",
    "autopin compute",
    "autopin commit-check",
    "autopin commit-push",
    "autopin verify-pins",
    "rust-project",
};

test "cli_reference_holds_the_help_of_check: a section for each command in order, and the help of check as README.md shows it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bundle = try openData(a, "skill");
    defer bundle.close();
    const page = try bundle.readFileAlloc(a, skill ++ "/references/cli.md", 1 << 22);
    try t.expect(std.mem.startsWith(u8, page, "# buildrules command reference\n\nEach command of `buildrules` and the help it prints with `--help`.\n\n" ++
        "## buildrules\n\n```text\nusage: buildrules <command> [flags]\n"));

    var h2: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, page, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "## ")) try h2.append(a, line);
    }
    try t.expectEqual(commands.len, h2.items.len);
    for (commands, h2.items) |c, got| {
        const want = if (c.len == 0) "## buildrules" else try std.mem.concat(a, u8, &.{ "## buildrules ", c });
        try t.expectEqualStrings(want, got);
    }

    // The block README.md runs (`buildrules check --help`) and its output, written by hand there.
    try t.expect(std.mem.indexOf(u8, page,
        \\## buildrules check
        \\
        \\```text
        \\usage: buildrules check [--dir DIR]
        \\
        \\  --dir DIR   the repository root (default .)
        \\
        \\Exit codes: 0 in sync, 1 stale or refused (each problem is printed with the fix), 2 usage.
        \\
        \\```
        \\
    ) != null);

    // SKILL.md lists it under `## Reference`, by its H1 and its first sentence.
    const md = try bundle.readFileAlloc(a, skill ++ "/SKILL.md", 1 << 20);
    try t.expect(std.mem.indexOf(u8, md, "\n## Reference\n\n- [buildrules command reference](references/cli.md): Each command of `buildrules` and the help it prints with `--help`.\n") != null);
}

/// The bytes of `llms.txt` docsite renders from the site whose docs.toml is `docs` (a path under `cwd`), into `out` under `cwd`.
fn renderLlms(a: Allocator, cwd: []const u8, docs: []const u8, out: []const u8) ![]const u8 {
    const docsite = try std.process.getEnvVarOwned(a, "DOCSITE");
    const got = try std.process.Child.run(.{ .allocator = a, .argv = &.{ docsite, "render", "--docs", docs, "--out", out }, .cwd = cwd });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("", got.stderr);
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, got.term);
    var dir = try std.fs.cwd().openDir(cwd, .{});
    defer dir.close();
    return dir.readFileAlloc(a, try std.fs.path.join(a, &.{ out, "llms.txt" }), 1 << 20);
}

/// The line (from 1) of the first byte where `x` and `y` differ, or null when they are the same bytes.
fn firstDiffLine(x: []const u8, y: []const u8) ?usize {
    const at = std.mem.indexOfDiff(u8, x, y) orelse return null;
    return 1 + std.mem.count(u8, x[0..@min(at, x.len)], "\n");
}

/// The expected file, written by hand beside the example.
fn expected(a: Allocator) ![]const u8 {
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ try work(a), "expected-llms.txt" }), 1 << 16);
}

test "skill_example_renders_to_expected_llms_txt: the example site gives the llms.txt written by hand, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try renderLlms(a, try work(a), "example/docs.toml", "rendered");
    try t.expectEqualStrings(try expected(a), got);
}

/// A copy of the example under the directory `name` of the test's data, with the byte at `at` of the file `file` made `to`; its path.
fn editedCopy(a: Allocator, name: []const u8, file: []const u8, at: usize, to: u8) ![]const u8 {
    var src = try openData(a, "example");
    defer src.close();
    const root = try std.fs.path.join(a, &.{ try work(a), name });
    try std.fs.cwd().makePath(root);
    var dst = try std.fs.cwd().openDir(root, .{});
    defer dst.close();
    for ([_][]const u8{ "README.md", "docs.toml", "docs/start.md" }) |f| {
        const bytes = try src.readFileAlloc(a, f, 1 << 16);
        if (std.mem.eql(u8, f, file)) {
            try t.expect(bytes[at] != to);
            bytes[at] = to;
        }
        try dst.makePath(std.fs.path.dirname(f) orelse ".");
        try dst.writeFile(.{ .sub_path = f, .data = bytes });
    }
    return root;
}

test "skill_example_one_byte_edit_fails: one byte changed in docs.toml, a page or the expected file, and the two differ at its line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try expected(a);
    var example = try openData(a, "example");
    defer example.close();

    // Each edit: the file, the text whose first byte is changed, the byte it is changed to (a name is lower case), and the line of
    // llms.txt it shows on.
    const Edit = struct { file: []const u8, text: []const u8, to: u8, line: usize };
    const edits = [_]Edit{
        // The summary, line 3 of llms.txt; the name, line 1.
        .{ .file = "docs.toml", .text = "A small repository", .to = 'X', .line = 3 },
        .{ .file = "docs.toml", .text = "hello\"", .to = 'j', .line = 1 },
        // The title of the home page and the first sentence of the other page, the two lines of `## Start`.
        .{ .file = "README.md", .text = "Hello\n", .to = 'X', .line = 9 },
        .{ .file = "docs/start.md", .text = "Build the", .to = 'X', .line = 10 },
    };
    for (edits, 0..) |e, i| {
        const bytes = try example.readFileAlloc(a, e.file, 1 << 16);
        const at = std.mem.indexOf(u8, bytes, e.text) orelse return error.TextNotInExample;
        const name = try std.fmt.allocPrint(a, "edit{d}", .{i});
        const root = try editedCopy(a, name, e.file, at, e.to);
        const got = try renderLlms(a, root, "docs.toml", "rendered");
        try t.expectEqual(@as(?usize, e.line), firstDiffLine(got, want));
    }

    // The expected file with one byte changed no longer matches the render of the example as it is.
    const rendered = try renderLlms(a, try work(a), "example/docs.toml", "rendered_again");
    const edited = try a.dupe(u8, want);
    edited[edited.len - 2] = 'X';
    try t.expectEqual(@as(?usize, 10), firstDiffLine(rendered, edited));
    try t.expectEqual(@as(?usize, null), firstDiffLine(rendered, want));
}
