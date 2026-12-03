//! linkcheck.zig: a fixture per case of the report (dead_link, dead_anchor, escape_via_dotdot, http_scheme_refused,
//! anchor_to_repeated_heading_gets_suffix, external_links_listed_not_fetched, link_into_example_file_ok) and the check that every code has
//! one, every branch of a link's destination and of an anchor, the paths `resolve` makes, the runs that stop, and every allocation failing.
//!
//! The fixtures are in testdata/links (tools/docs/docblocks/BUCK copies the directory to `links/` of BUILDRULES_TEST_WORK, the directory
//! the build rule hands a test; docblocks itself reads no environment variable). Each is a directory that stands for the root of a
//! repository: its `docs.toml`, its pages under `docs/`, its example files under `examples/` when docs.toml names that root, and
//! `expect.json`, the exact bytes of the report (`report.renderListed`) written by hand. The input a fixture is run with is what the build
//! passes: every `.md` file under `docs/` and the README.md of the root as the pages, and `examples` as the only example root when the
//! directory is there.

const std = @import("std");
const linkcheck = @import("linkcheck.zig");
const report = @import("report.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn root(a: Allocator) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, "links" });
}

fn work(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.path.join(a, &.{ try root(a), sub });
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The input of a fixture directory (opened to iterate): its pages, sorted, and its example root.
fn inputOf(a: Allocator, dir: std.fs.Dir) !linkcheck.Input {
    var pages: std.ArrayList([]const u8) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        const page = e.kind == .file and std.mem.endsWith(u8, e.path, ".md") and
            (std.mem.startsWith(u8, e.path, "docs/") or std.mem.eql(u8, e.path, "README.md"));
        if (page) try pages.append(a, try a.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, pages.items, {}, lessThan);
    const has_examples = if (dir.access("examples", .{})) |_| true else |e| switch (e) {
        error.FileNotFound => false,
        else => return e,
    };
    var roots: std.ArrayList([]const u8) = .empty;
    if (has_examples) try roots.append(a, "examples");
    return .{ .docs = "docs.toml", .pages = pages.items, .example_roots = roots.items };
}

/// `linkcheck.run` of `input` in `dir`, after every allocation of the run has failed in turn (each must come back as OutOfMemory); the
/// result is the run that allocates as it likes, in `a`.
fn runAll(a: Allocator, dir: std.fs.Dir, input: linkcheck.Input) !linkcheck.Result {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (linkcheck.run(failing.allocator(), dir, input)) |_| {
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
    return linkcheck.run(a, dir, input);
}

/// The report bytes of a result that checked.
fn render(a: Allocator, r: linkcheck.Result) ![]u8 {
    const ok = switch (r) {
        .checked => |x| x,
        .failed => |why| {
            std.debug.print("failed: {s}\n", .{why});
            return error.Failed;
        },
    };
    return report.renderListed(a, ok.refusals, ok.listed);
}

fn expectFixture(name: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try work(a, name), .{ .iterate = true });
    defer dir.close();
    const got = try render(a, try runAll(a, dir, try inputOf(a, dir)));
    const want = try dir.readFileAlloc(a, "expect.json", 1 << 16);
    try t.expectEqualStrings(want, got);
}

test "dead_link: a page, a file under the pages root and an example file that are not there" {
    try expectFixture("dead_link");
}

test "dead_anchor: a heading the page or another page does not have" {
    try expectFixture("dead_anchor");
}

test "escape_via_dotdot: a path that climbs above the repository, from a page at depth one and at depth two" {
    try expectFixture("escape_via_dotdot");
}

test "http_scheme_refused: an http: link, a bare http: link and a bare www. link" {
    try expectFixture("http_scheme_refused");
}

test "anchor_to_repeated_heading_gets_suffix: the second and third heading of a name are -1 and -2, and -3 is dead" {
    try expectFixture("anchor_to_repeated_heading_gets_suffix");
}

test "external_links_listed_not_fetched: https:, mailto:, autolinks, a bare link and an image are listed, none refused, none fetched" {
    try expectFixture("external_links_listed_not_fetched");
    // The check reads files and nothing else: no source of it names the standard library's HTTP client or sockets.
    inline for (.{ "linkcheck.zig", "scan.zig", "inline.zig", "slug.zig" }) |name| {
        const source: []const u8 = @embedFile(name);
        try t.expect(std.mem.indexOf(u8, source, "std.http") == null);
        try t.expect(std.mem.indexOf(u8, source, "std.net") == null);
    }
}

test "link_into_example_file_ok: a file, a directory, line anchors and a heading anchor of an example .md" {
    try expectFixture("link_into_example_file_ok");
}

test "links_every_code_has_a_fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dir = try std.fs.cwd().openDir(try root(a), .{ .iterate = true });
    defer dir.close();
    var all: std.ArrayList(u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |entry| {
        if (entry.kind != .directory) continue;
        const path = try std.fmt.allocPrint(a, "{s}/expect.json", .{entry.name});
        try all.appendSlice(a, try dir.readFileAlloc(a, path, 1 << 16));
    }
    var gaps: std.ArrayList(u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (std.enums.values(linkcheck.Code)) |code| try names.append(a, @tagName(code));
    try names.append(a, linkcheck.listed_code);
    for (names.items) |name| {
        const needle = try std.fmt.allocPrint(a, "\"code\":\"{s}\"", .{name});
        if (std.mem.indexOf(u8, all.items, needle) == null) try gaps.print(a, "{s}: no fixture\n", .{name});
    }
    try t.expectEqualStrings("", gaps.items);
}

// Repositories written in code.

const File = [2][]const u8;

fn repo(files: []const File) !std.testing.TmpDir {
    var tmp = t.tmpDir(.{});
    errdefer tmp.cleanup();
    for (files) |f| {
        if (std.fs.path.dirname(f[0])) |parent| try tmp.dir.makePath(parent);
        try tmp.dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
    }
    return tmp;
}

/// The rows of a result (refusals and listed together) sorted as a report sorts them, a line each: `<file>:<line> <code>: <message>`; or
/// `failed: <why>` for a run that stopped.
fn lines(a: Allocator, r: linkcheck.Result) ![]const u8 {
    switch (r) {
        .failed => |why| return std.fmt.allocPrint(a, "failed: {s}\n", .{why}),
        .checked => |c| {
            var all: std.ArrayList(report.Refusal) = .empty;
            try all.appendSlice(a, c.refusals);
            try all.appendSlice(a, c.listed);
            std.mem.sort(report.Refusal, all.items, {}, report.before);
            var out: std.ArrayList(u8) = .empty;
            for (all.items) |x| try out.print(a, "{s}:{d} {s}: {s}\n", .{ x.file, x.line, x.code, x.message });
            return out.items;
        },
    }
}

fn check(a: Allocator, tmp: *std.testing.TmpDir, pages: []const []const u8, roots: []const []const u8) ![]const u8 {
    return lines(a, try runAll(a, tmp.dir, .{ .docs = "docs.toml", .pages = pages, .example_roots = roots }));
}

const toml_plain =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo tool that shows one thing."
    \\license = "Apache-2.0"
    \\lang = "en"
    \\home = "docs/index.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\
    \\[[section]]
    \\name = "Start"
    \\pages = ["docs/index.md"]
    \\
;

const toml_examples = toml_plain ++ "\n[examples]\nroots = [\"examples\", \"samples\"]\n";

fn expectResolved(a: Allocator, page: []const u8, rel: []const u8, want: ?[]const u8) !void {
    const got = try linkcheck.resolve(a, page, rel);
    if (want) |w| {
        try t.expectEqualStrings(w, got.?);
    } else {
        try t.expect(got == null);
    }
}

test "resolve: against the page's directory, with `.`, empty parts and `..`, null above the repository" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectResolved(a, "docs/a.md", "b.md", "docs/b.md");
    // A page at the root of the repository.
    try expectResolved(a, "index.md", "a.md", "a.md");
    try expectResolved(a, "docs/a.md", "./x//y.md", "docs/x/y.md");
    try expectResolved(a, "docs/a.md", "../b.md", "b.md");
    try expectResolved(a, "docs/sub/a.md", "../../b.md", "b.md");
    // The repository itself is the empty path.
    try expectResolved(a, "docs/a.md", "..", "");
    try expectResolved(a, "docs/a.md", "../../b.md", null);
    try expectResolved(a, "index.md", "..", null);
    // A page named with a leading `/` has an empty first part, which is left out.
    try expectResolved(a, "/docs/a.md", "b.md", "docs/b.md");
}

const Row = struct { md: []const u8, want: []const u8 };

// Each link is a line of one page, from line 3 (`want` is empty for a link that passes).
const rows = [_]Row{
    .{ .md = "[a](https://example.com/x)", .want = "link-external-listed: https://example.com/x" },
    .{ .md = "[a](HTTPS://example.com/y)", .want = "link-external-listed: HTTPS://example.com/y" },
    .{ .md = "[a](mailto:docs-team)", .want = "link-external-listed: mailto:docs-team" },
    .{ .md = "https://example.com/bare", .want = "link-external-listed: https://example.com/bare" },
    .{ .md = "[a](http://example.com/p)", .want = "link-http: the link `http://example.com/p` is plain http:; an external link is https:" },
    .{
        .md = "www.example.com/q",
        .want = "link-http: the bare link `www.example.com/q` is an http: link on GitHub; write it https://www.example.com/q",
    },
    .{
        .md = "[a](ftp://example.com/f)",
        .want = "link-escape: the link `ftp://example.com/f` has the scheme `ftp:`; a link is relative to its page, https: or mailto:",
    },
    .{
        .md = "[a](/abs/path.md)",
        .want = "link-escape: the link `/abs/path.md` is absolute; a link is relative to its page, as GitHub resolves it",
    },
    .{
        .md = "[a](//example.com/x)",
        .want = "link-escape: the link `//example.com/x` is absolute; a link is relative to its page, as GitHub resolves it",
    },
    .{ .md = "[a](#index)", .want = "" },
    .{ .md = "[a](#nope)", .want = "anchor-dead: the link `#nope`: `docs/index.md` has no heading whose anchor is `#nope`" },
    .{ .md = "[a](#)", .want = "" },
    .{ .md = "[a](guide.md)", .want = "" },
    .{ .md = "[a](guide.md?x=1)", .want = "" },
    .{ .md = "[a](guide.md?x=1#setup)", .want = "" },
    .{ .md = "[a](gu%69de.md#set%75p)", .want = "" },
    .{
        .md = "[a](guide.md#set%2Fup)",
        .want = "anchor-dead: the link `guide.md#set%2Fup`: `docs/guide.md` has no heading whose anchor is `#set/up`",
    },
    .{ .md = "[a](guide.md#gone)", .want = "anchor-dead: the link `guide.md#gone`: `docs/guide.md` has no heading whose anchor is `#gone`" },
    .{ .md = "[a](../examples)", .want = "" },
    .{
        .md = "[a](../examples/none.txt)",
        .want = "link-dead: the link `../examples/none.txt` names `examples/none.txt`, which is not in the example root `examples`",
    },
    .{ .md = "[a](../examples/sub)", .want = "" },
    .{
        .md = "[a](../examples/sub#L1)",
        .want = "anchor-dead: the link `../examples/sub#L1`: `examples/sub` is a directory, which has no anchor",
    },
    .{ .md = "[a](../examples/notes.md)", .want = "" },
    .{ .md = "[a](../examples/notes.md#set-up)", .want = "" },
    .{
        .md = "[a](../examples/notes.md#nope)",
        .want = "anchor-dead: the link `../examples/notes.md#nope`: `examples/notes.md` has no heading whose anchor is `#nope`",
    },
    .{ .md = "[a](../examples/demo.txt#L3)", .want = "" },
    .{
        .md = "[a](../examples/demo.txt#top)",
        .want = "anchor-dead: the link `../examples/demo.txt#top`: `examples/demo.txt` is not Markdown, and its only anchors are lines, " ++
            "`#L<n>` or `#L<n>-L<m>`",
    },
    .{ .md = "[a](../samples/s.txt)", .want = "" },
    .{ .md = "[a](ghost.md)", .want = "link-dead: the link `ghost.md` names `docs/ghost.md`, which is not a page" },
    .{ .md = "[a](pic.png)", .want = "link-dead: the link `pic.png` names `docs/pic.png`, which is not a page" },
    .{
        .md = "[a](../tools/a.txt)",
        .want = "link-escape: the link `../tools/a.txt` names `tools/a.txt`, which is neither a page nor under an example root: it is not on the site",
    },
    .{ .md = "[a](../../up.md)", .want = "link-escape: the link `../../up.md` climbs above the repository" },
};

test "destinations: each kind of link, relative, absolute, scheme, query, percent-encoded, to a page, an example or neither" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var page: std.ArrayList(u8) = .empty;
    var want: std.ArrayList(u8) = .empty;
    try page.appendSlice(a, "# Index\n\n");
    for (rows, 0..) |row, i| {
        try page.print(a, "{s}\n", .{row.md});
        if (row.want.len > 0) try want.print(a, "docs/index.md:{d} {s}\n", .{ 3 + i, row.want });
    }
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{ "README.md", "# Readme\n\n[g](docs/guide.md#setup)\n[i](docs/index.md#index)\n" },
        .{ "docs/index.md", page.items },
        .{ "docs/guide.md", "# Guide\n\n## Setup\n" },
        .{ "docs/ghost.md", "# Ghost\n" },
        .{ "examples/demo.txt", "one\ntwo\nthree\n" },
        .{ "examples/sub/f.txt", "in a directory\n" },
        .{ "examples/notes.md", "# Notes\n\n## Set up\n" },
        .{ "samples/s.txt", "a second root\n" },
    });
    defer tmp.cleanup();
    // The roots are given in another order than docs.toml names them.
    try t.expectEqualStrings(want.items, try check(a, &tmp, &.{ "docs/index.md", "docs/guide.md", "README.md" }, &.{ "samples", "examples" }));
}

test "line anchors: L<n> and L<n>-L<m> pass on a file that is not Markdown, any other fragment is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frags = [_]struct { frag: []const u8, ok: bool }{
        .{ .frag = "L1", .ok = true },
        .{ .frag = "L1-L2", .ok = true },
        .{ .frag = "L1-L2-L3", .ok = false },
        .{ .frag = "l1", .ok = false },
        .{ .frag = "Lx", .ok = false },
        .{ .frag = "L", .ok = false },
        .{ .frag = "L1-", .ok = false },
        .{ .frag = "-L1", .ok = false },
    };
    var page: std.ArrayList(u8) = .empty;
    var want: std.ArrayList(u8) = .empty;
    try page.appendSlice(a, "# Index\n\n");
    for (frags, 0..) |f, i| {
        try page.print(a, "[a](../examples/x.txt#{s})\n", .{f.frag});
        if (!f.ok) {
            try want.print(a, "docs/index.md:{d} anchor-dead: the link `../examples/x.txt#{s}`: `examples/x.txt` is not Markdown, and its only " ++
                "anchors are lines, `#L<n>` or `#L<n>-L<m>`\n", .{ 3 + i, f.frag });
        }
    }
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{ "docs/index.md", page.items },
        .{ "examples/x.txt", "x\n" },
        .{ "samples/y.txt", "y\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(want.items, try check(a, &tmp, &.{"docs/index.md"}, &.{ "examples", "samples" }));
}

test "an anchor of an example .md is read once: a second link to the file uses what the first read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{ "docs/index.md", "# Index\n\n[a](../examples/n.md#one)\n[b](../examples/n.md#two)\n[c](../examples/n.md#one-1)\n[d](../examples/m.md#one)\n" },
        .{ "docs/more.md", "# More\n\n[e](../examples/n.md#two)\n" },
        .{ "examples/n.md", "# One\n\n## One\n\n## Two\n" },
        .{ "examples/m.md", "No heading.\n" },
        .{ "samples/y.txt", "y\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(
        \\docs/index.md:6 anchor-dead: the link `../examples/m.md#one`: `examples/m.md` has no heading whose anchor is `#one`
        \\
    , try check(a, &tmp, &.{ "docs/index.md", "docs/more.md" }, &.{ "examples", "samples" }));
}

test "refusals name the bytes that are not UTF-8 as U+FFFD, in each message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{
            "docs/index.md",
            "# Index\n\n[a](#\xff)\n[a](../examples/\xff.txt)\n[a](../examples/d\xff#L1)\n[a](../examples/f\xff.txt#top)\n" ++
                "[a](g\xff.md)\n[a](../tools/\xff.txt)\n[a](ftp://\xff.example.com)\n",
        },
        .{ "examples/d\xff/x.txt", "x\n" },
        .{ "examples/f\xff.txt", "f\n" },
        .{ "samples/y.txt", "y\n" },
    });
    defer tmp.cleanup();
    try t.expectEqualStrings(
        "docs/index.md:3 anchor-dead: the link `#\u{FFFD}`: `docs/index.md` has no heading whose anchor is `#\u{FFFD}`\n" ++
            "docs/index.md:4 link-dead: the link `../examples/\u{FFFD}.txt` names `examples/\u{FFFD}.txt`, which is not in the example root " ++
            "`examples`\n" ++
            "docs/index.md:5 anchor-dead: the link `../examples/d\u{FFFD}#L1`: `examples/d\u{FFFD}` is a directory, which has no anchor\n" ++
            "docs/index.md:6 anchor-dead: the link `../examples/f\u{FFFD}.txt#top`: `examples/f\u{FFFD}.txt` is not Markdown, and its only " ++
            "anchors are lines, `#L<n>` or `#L<n>-L<m>`\n" ++
            "docs/index.md:7 link-dead: the link `g\u{FFFD}.md` names `docs/g\u{FFFD}.md`, which is not a page\n" ++
            "docs/index.md:8 link-escape: the link `../tools/\u{FFFD}.txt` names `tools/\u{FFFD}.txt`, which is neither a page nor under an " ++
            "example root: it is not on the site\n" ++
            "docs/index.md:9 link-escape: the link `ftp://\u{FFFD}.example.com` has the scheme `ftp:`; a link is relative to its page, https: " ++
            "or mailto:\n",
        try check(a, &tmp, &.{"docs/index.md"}, &.{ "examples", "samples" }),
    );
}

test "a path that merely starts with a root's name is not under it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{ "docs/index.md", "# Index\n\n[a](../examplesx/a.txt)\n[b](../docsy/a.txt)\n[c](../exam)\n" },
        .{ "examplesx/a.txt", "a\n" },
        .{ "examples/e.txt", "e\n" },
        .{ "samples/s.txt", "s\n" },
    });
    defer tmp.cleanup();
    const tail = "`, which is neither a page nor under an example root: it is not on the site\n";
    try t.expectEqualStrings(
        "docs/index.md:3 link-escape: the link `../examplesx/a.txt` names `examplesx/a.txt" ++ tail ++
            "docs/index.md:4 link-escape: the link `../docsy/a.txt` names `docsy/a.txt" ++ tail ++
            "docs/index.md:5 link-escape: the link `../exam` names `exam" ++ tail,
        try check(a, &tmp, &.{"docs/index.md"}, &.{ "examples", "samples" }),
    );
}

test "run stops, exit 2 in the verb: docs.toml unreadable, refused as TOML or by its schema, a page unreadable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var none = try repo(&.{});
    defer none.cleanup();
    try t.expectEqualStrings("failed: cannot read --docs docs.toml: FileNotFound\n", try check(a, &none, &.{}, &.{}));
    var bad_toml = try repo(&.{.{ "docs.toml", "name = = 1\n" }});
    defer bad_toml.cleanup();
    try t.expectEqualStrings(
        "failed: docs.toml does not pass its schema; `docblocks manifest` reports why\n",
        try check(a, &bad_toml, &.{}, &.{}),
    );
    var bad_schema = try repo(&.{.{ "docs.toml", "schema = 1\n" }});
    defer bad_schema.cleanup();
    try t.expectEqualStrings(
        "failed: docs.toml does not pass its schema; `docblocks manifest` reports why\n",
        try check(a, &bad_schema, &.{}, &.{}),
    );
    var no_page = try repo(&.{.{ "docs.toml", toml_plain }});
    defer no_page.cleanup();
    try t.expectEqualStrings("failed: cannot read --page docs/gone.md: FileNotFound\n", try check(a, &no_page, &.{"docs/gone.md"}, &.{}));
}

test "example roots must be those of docs.toml, both ways" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var with = try repo(&.{.{ "docs.toml", toml_examples }});
    defer with.cleanup();
    const not_given = "failed: the `[examples] roots` of docs.toml name {s}, which is not given as --example-root\n";
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, not_given, .{"examples"}),
        try check(a, &with, &.{}, &.{}),
    );
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, not_given, .{"samples"}),
        try check(a, &with, &.{}, &.{"examples"}),
    );
    try t.expectEqualStrings(
        "failed: --example-root other is not one of the `[examples] roots` of docs.toml\n",
        try check(a, &with, &.{}, &.{ "samples", "other", "examples" }),
    );
    var without = try repo(&.{.{ "docs.toml", toml_plain }});
    defer without.cleanup();
    try t.expectEqualStrings(
        "failed: --example-root examples is not one of the `[examples] roots` of docs.toml\n",
        try check(a, &without, &.{}, &.{"examples"}),
    );
    try t.expectEqualStrings("", try check(a, &without, &.{}, &.{}));
}

test "an example .md that cannot be read stops the run, and the links after it are not read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = try repo(&.{
        .{ "docs.toml", toml_examples },
        .{ "docs/index.md", "# Index\n\n[a](../examples/big.md#x)\n[b](../examples/none.txt)\n" },
        .{ "examples/x.txt", "x\n" },
        .{ "samples/y.txt", "y\n" },
    });
    defer tmp.cleanup();
    // A sparse file one byte past the longest file the check reads.
    const big = try tmp.dir.createFile("examples/big.md", .{});
    defer big.close();
    try big.setEndPos(linkcheck.max_file + 1);
    try t.expectEqualStrings(
        "failed: cannot read the example file examples/big.md: FileTooBig\n",
        try check(a, &tmp, &.{"docs/index.md"}, &.{ "examples", "samples" }),
    );
}

test "the first allocation failing is returned as OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = try repo(&.{
        .{ "docs.toml", toml_plain },
        .{ "docs/index.md", "# Index\n\n[a](#index)\n" },
    });
    defer tmp.cleanup();
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, linkcheck.run(failing.allocator(), tmp.dir, .{
        .docs = "docs.toml",
        .pages = &.{"docs/index.md"},
        .example_roots = &.{},
    }));
}
