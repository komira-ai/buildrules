//! check_links.zig: where a link goes, read as the site's server reads it; link-dead, anchor-dead, orphan and twin on a small dist of
//! pages written by hand, with their messages; and every allocation failing.

const std = @import("std");
const html = @import("check_html.zig");
const links = @import("check_links.zig");
const out = @import("check_out.zig");
const t = std.testing;

/// Where `raw` on `page` goes, as `file#fragment`, `away` or `above`.
fn target(a: std.mem.Allocator, page: []const u8, raw: []const u8) ![]const u8 {
    return switch (try links.resolve(a, page, raw)) {
        .away => "away",
        .above => "above",
        .file => |f| std.fmt.allocPrint(a, "{s}#{s}", .{ f.path, f.fragment }),
    };
}

test "where a link goes: from the page's directory or the root, cut at # and ?, percent-decoded, an index for a directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][3][]const u8{
        .{ "docs/a/index.html", "https://e.example/", "away" },
        .{ "docs/a/index.html", "//e.example/", "away" },
        .{ "docs/a/index.html", "javascript:x", "away" },
        .{ "docs/a/index.html", "&nbsp;", "away" },
        .{ "docs/a/index.html", "", "docs/a/index.html#" },
        .{ "docs/a/index.html", "#x", "docs/a/index.html#x" },
        .{ "docs/a/index.html", "?q=1#x", "docs/a/index.html#x" },
        .{ "docs/a/index.html", "../b/", "docs/b/index.html#" },
        .{ "docs/a/index.html", "../b/?q", "docs/b/index.html#" },
        .{ "docs/a/index.html", "/", "index.html#" },
        .{ "docs/a/index.html", "/docs/", "docs/index.html#" },
        .{ "docs/a/index.html", "/docs/a", "docs/a#" },
        .{ "docs/a/index.html", "x.md#L3", "docs/a/x.md#L3" },
        .{ "docs/a/index.html", "../../../x", "above" },
        .{ "docs/a/index.html", "/..", "above" },
        .{ "docs/a/index.html", "/x/.", "x/index.html#" },
        .{ "docs/a/index.html", "/x/y/..", "x/index.html#" },
        .{ "docs/a/index.html", "../..", "index.html#" },
        .{ "index.html", "a%20b.md", "a b.md#" },
        .{ "index.html", "a&amp;b", "a&b#" },
        .{ "docs/x.html", "y.html", "docs/y.html#" },
    };
    for (rows) |row| try t.expectEqualStrings(row[2], try target(a, row[0], row[1]));
}

test "percentDecode: %XX of either case; a % that starts none stays" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a b/c", try links.percentDecode(a, "a%20b%2Fc"));
    try t.expectEqualStrings("%zz%2%", try links.percentDecode(a, "%zz%2%"));
    try t.expectEqualStrings("%2g", try links.percentDecode(a, "%2g"));
    try t.expectEqualStrings("", try links.percentDecode(a, ""));
}

test "isTwinLink: a <link> whose rel holds alternate and whose type is text/markdown, in any case" {
    const yes = html.Tag{ .name = "link", .attrs = &.{ .{ .name = "rel", .value = "Alternate" }, .{ .name = "type", .value = "Text/Markdown" } }, .line = 1, .text = "" };
    try t.expect(links.isTwinLink(yes));
    for ([_]html.Tag{
        .{ .name = "link", .attrs = &.{.{ .name = "rel", .value = "alternate" }}, .line = 1, .text = "" },
        .{ .name = "link", .attrs = &.{ .{ .name = "rel", .value = "stylesheet" }, .{ .name = "type", .value = "text/markdown" } }, .line = 1, .text = "" },
        .{ .name = "link", .attrs = &.{.{ .name = "type", .value = "text/markdown" }}, .line = 1, .text = "" },
        .{ .name = "a", .attrs = yes.attrs, .line = 1, .text = "" },
    }) |no| try t.expect(!links.isTwinLink(no));
}

test "twinOf and isRawPage" {
    try t.expectEqualStrings("index.md", try links.twinOf(t.allocator, "index.html"));
    const x = try links.twinOf(t.allocator, "docs/x/index.html");
    defer t.allocator.free(x);
    try t.expectEqualStrings("docs/x.md", x);
    const y = try links.twinOf(t.allocator, "docs/y.html");
    defer t.allocator.free(y);
    try t.expectEqualStrings("docs/y.md", y);
    try t.expect(links.isRawPage("docs/a.md"));
    try t.expect(links.isRawPage("index.md"));
    for ([_][]const u8{ "examples/a.md", "skills/s/SKILL.md", "docs/a.html", "a.mdx" }) |p| try t.expect(!links.isRawPage(p));
}

const index_html =
    \\<link rel="alternate" type="text/markdown" href="/index.md">
    \\<a href="/docs/a/">a</a>
    \\<a href="/docs/gone/">g</a>
    \\<a href="/docs/a/#nowhere">n</a>
    \\<a href="/../x">up</a>
    \\<a href="https://e.example/">x</a>
    \\<a href="/style.css">css</a>
    \\<a href="/docs/a/#use%20it">ok</a>
    \\<a href="#top" id="top">top</a>
    \\<a href="/docs/a/#named">named</a>
    \\<img src="/docs/c.html" class="x">
;

const a_html =
    \\<link rel="alternate" type="text/markdown" href="/docs/a.md">
    \\<h2 id="use it">U</h2><a name="named"></a><p name="pname"></p>
    \\<a href="../../index.html#gone">back</a>
    \\<a href="/docs/a/#pname">p</a>
;

/// The pages of the dist the tests below check, in the order of their paths as `check` takes them, and its files.
const dist_pages = [_][2][]const u8{
    // The page of an address the site does not have: no page links to it, and it has no raw twin.
    .{ "404.html", "<meta name=\"robots\" content=\"noindex\">\n<a href=\"/\">home</a>" },
    .{ "docs/a/index.html", a_html },
    // No raw-twin link, and no page links here.
    .{ "docs/b/index.html", "<p>b</p>" },
    // No raw twin.
    .{ "docs/c.html", "<p>c</p>" },
    // Two raw-twin links.
    .{ "docs/d/index.html", "<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/d.md\">\n<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/d.md\">" },
    // A raw-twin link to another page's twin, and one to another origin.
    .{ "docs/e/index.html", "<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/a.md\">" },
    .{ "docs/f/index.html", "<link rel=\"alternate\" type=\"text/markdown\" href=\"https://e.example/f.md\">" },
    // A raw-twin link with no href, which names the page itself, as an empty URL does.
    .{ "docs/g.html", "<link rel=\"alternate\" type=\"text/markdown\">" },
    .{ "index.html", index_html },
};

const dist_files = [_][]const u8{
    "404.html",
    "docs/a.md",
    "docs/a/index.html",
    "docs/b.md",
    "docs/b/index.html",
    "docs/c.html",
    "docs/d.md",
    "docs/d/index.html",
    "docs/e.md",
    "docs/e/index.html",
    "docs/f.md",
    "docs/f/index.html",
    "docs/g.html",
    "docs/g.md",
    "docs/orphan.md",
    "examples/x.md",
    "index.html",
    "index.md",
    "skills/s/SKILL.md",
    "style.css",
};

fn pagesOf(a: std.mem.Allocator, given: []const [2][]const u8) ![]const links.Page {
    const pages = try a.alloc(links.Page, given.len);
    for (given, pages) |g, *p| p.* = .{ .path = g[0], .tags = (try html.scan(a, g[1])).tags };
    return pages;
}

fn expectRefusals(given: []const [2][]const u8, files: []const []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pages = try pagesOf(a, given);
    var o: out.Out = .{ .alloc = a };
    try links.check(&o, pages, files);
    for (want, 0..) |w, k| {
        if (k >= o.list.items.len) break;
        const r = o.list.items[k];
        try t.expectEqualStrings(w, try std.fmt.allocPrint(a, "{s} {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message }));
    }
    try t.expectEqual(want.len, o.list.items.len);
    var n: usize = 0;
    while (true) : (n += 1) {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = n });
        var f: out.Out = .{ .alloc = failing.allocator() };
        if (links.check(&f, pages, files)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "link-dead, anchor-dead, orphan and twin, each with its file, line and message; 404.html neither an orphan nor without its twin" {
    try expectRefusals(&dist_pages, &dist_files, &.{
        "anchor-dead docs/a/index.html:3: <a href=\"../../index.html#gone\"> names #gone, which `index.html` has no id for",
        "anchor-dead docs/a/index.html:4: <a href=\"/docs/a/#pname\"> names #pname, which `docs/a/index.html` has no id for",
        "link-dead index.html:3: <a href=\"/docs/gone/\"> names `docs/gone/index.html`, which dist does not hold",
        "anchor-dead index.html:4: <a href=\"/docs/a/#nowhere\"> names #nowhere, which `docs/a/index.html` has no id for",
        "link-dead index.html:5: <a href=\"/../x\"> climbs above the root of dist",
        "orphan docs/b/index.html:0: no chain of links from index.html reaches the page `docs/b/index.html`",
        "orphan docs/d/index.html:0: no chain of links from index.html reaches the page `docs/d/index.html`",
        "orphan docs/e/index.html:0: no chain of links from index.html reaches the page `docs/e/index.html`",
        "orphan docs/f/index.html:0: no chain of links from index.html reaches the page `docs/f/index.html`",
        "orphan docs/g.html:0: no chain of links from index.html reaches the page `docs/g.html`",
        "twin docs/b/index.html:0: the page has 0 links to a raw twin (<link rel=\"alternate\" type=\"text/markdown\">); it has one, to `docs/b.md`",
        "twin docs/c.html:0: the page has no raw twin `docs/c.md`",
        "twin docs/d/index.html:2: the page has 2 links to a raw twin (<link rel=\"alternate\" type=\"text/markdown\">); it has one, to `docs/d.md`",
        "twin docs/e/index.html:1: the page's link to its raw twin names `docs/a.md`, not its raw twin `docs/e.md`",
        "twin docs/f/index.html:1: the page's link to its raw twin names ``, not its raw twin `docs/f.md`",
        "twin docs/g.html:1: the page's link to its raw twin names `docs/g.html`, not its raw twin `docs/g.md`",
        "twin docs/orphan.md:0: the raw page has no HTML page, `docs/orphan/index.html` or `docs/orphan.html`",
    });
}

test "with no index.html no page is an orphan, and index.md has no page" {
    try expectRefusals(&.{.{ "docs/a/index.html", "<link rel=\"alternate\" type=\"text/markdown\" href=\"/docs/a.md\">" }}, &.{ "docs/a.md", "docs/a/index.html", "index.md" }, &.{
        "twin index.md:0: the raw page has no HTML page `index.html`",
    });
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
