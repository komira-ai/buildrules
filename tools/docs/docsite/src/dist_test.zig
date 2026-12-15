//! dist.zig, on the fixture site of twelve pages (testdata/site/README.md): the files written, the navigation, title and raw-twin link of
//! every page, links and example files (published byte for byte, a short one shown under its link), 404.html, robots.txt and
//! sitemap.xml, the note of a block the build does not run, the Content-Security-Policy check; each refusal of the site, which writes
//! nothing; each file that cannot be read or written; the skill (its tree and tarball copied into skills/ byte for byte, its line of
//! llms.txt, and each way its bundle is refused before anything is written or cannot be written); and every allocation failing. What the
//! raw twins, llms.txt and llms-full.txt hold is llms_dist_test.zig's.

const std = @import("std");
const assets = @import("assets");
const csp = @import("csp.zig");
const dist = @import("dist.zig");
const fixture = @import("fixture_test.zig");
const site = @import("site.zig");
const tgz = @import("skill_tgz_test.zig");
const t = std.testing;

/// A scratch directory holding the fixture site under `tree/` and the site written under `out/`, and the bundle of its skill under
/// `bundle/` when it is given one (`withSkill`).
const Run = struct {
    tmp: t.TmpDir,
    arena: std.heap.ArenaAllocator,
    tree: std.fs.Dir,
    out: std.fs.Dir,
    bundle: ?std.fs.Dir = null,

    fn init() !Run {
        var tmp = t.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        var tree = try tmp.dir.makeOpenPath("tree", .{});
        errdefer tree.close();
        try fixture.write(tree);
        return .{ .tmp = tmp, .arena = .init(t.allocator), .tree = tree, .out = try tmp.dir.makeOpenPath("out", .{ .iterate = true }) };
    }

    fn deinit(r: *Run) void {
        if (r.bundle) |*b| b.close();
        r.out.close();
        r.tree.close();
        r.arena.deinit();
        r.tmp.cleanup();
    }

    /// Renders the tree into `out/`, with the bundle when there is one.
    fn render(r: *Run) !dist.Outcome {
        const a = r.arena.allocator();
        const src = try r.tree.readFileAlloc(a, "docs.toml", 1 << 20);
        return dist.write(a, (try site.load(a, "docs.toml", src)).site, r.tree, r.bundle, r.out, "out");
    }

    fn read(r: *Run, path: []const u8) ![]u8 {
        return r.out.readFileAlloc(r.arena.allocator(), path, 1 << 20);
    }

    /// Every file under `out/`, by path, in order.
    fn files(r: *Run) ![]const []const u8 {
        const a = r.arena.allocator();
        var walker = try r.out.walk(a);
        defer walker.deinit();
        var out = std.ArrayList([]const u8).empty;
        while (try walker.next()) |e| {
            if (e.kind == .file) try out.append(a, try a.dupe(u8, e.path));
        }
        std.mem.sort([]const u8, out.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        return out.items;
    }
};

/// Each page of the fixture: its file in dist, its title, its raw twin.
const pages = [_][3][]const u8{
    .{ "index.html", "Fixture docs", "/index.md" },
    .{ "docs/quickstart/index.html", "Quickstart", "/docs/quickstart.md" },
    .{ "docs/install/index.html", "Install", "/docs/install.md" },
    .{ "docs/guide/index.html", "Guides", "/docs/guide.md" },
    .{ "docs/guide/links/index.html", "Links", "/docs/guide/links.md" },
    .{ "docs/guide/examples/index.html", "Examples", "/docs/guide/examples.md" },
    .{ "docs/guide/blocks/index.html", "Blocks", "/docs/guide/blocks.md" },
    .{ "docs/guide/diagrams/index.html", "Diagrams", "/docs/guide/diagrams.md" },
    .{ "docs/reference/flags/index.html", "Flags", "/docs/reference/flags.md" },
    .{ "docs/reference/codes/index.html", "Codes", "/docs/reference/codes.md" },
    .{ "docs/reference/output/index.html", "Output", "/docs/reference/output.md" },
    .{ "docs/faq/index.html", "FAQ", "/docs/faq.md" },
};

/// The navigation of every page, written by hand from the fixture's docs.toml: its sections and pages in the order listed there (not
/// the order of their names), each page by its H1. A page's own link is marked `aria-current="page"`.
const nav =
    \\<nav class="docs-nav" aria-label="Documentation">
    \\<p class="nav-section">Start here</p>
    \\<ul>
    \\<li><a href="/">Fixture docs</a></li>
    \\<li><a href="/docs/quickstart/">Quickstart</a></li>
    \\<li><a href="/docs/install/">Install</a></li>
    \\</ul>
    \\<p class="nav-section">Guides</p>
    \\<ul>
    \\<li><a href="/docs/guide/">Guides</a></li>
    \\<li><a href="/docs/guide/links/">Links</a></li>
    \\<li><a href="/docs/guide/examples/">Examples</a></li>
    \\<li><a href="/docs/guide/blocks/">Blocks</a></li>
    \\<li><a href="/docs/guide/diagrams/">Diagrams</a></li>
    \\</ul>
    \\<p class="nav-section">Look up</p>
    \\<ul>
    \\<li><a href="/docs/reference/flags/">Flags</a></li>
    \\<li><a href="/docs/reference/codes/">Codes</a></li>
    \\<li><a href="/docs/reference/output/">Output</a></li>
    \\<li><a href="/docs/faq/">FAQ</a></li>
    \\</ul>
    \\</nav>
    \\
;

fn expectContains(html: []const u8, part: []const u8) !void {
    if (std.mem.indexOf(u8, html, part) == null) {
        std.debug.print("missing: {s}\n", .{part});
        return error.Missing;
    }
}

test "the site is every page and its raw twin, 404.html, the style sheets under their hash, each example file linked, once, the llms files, robots.txt and sitemap.xml" {
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const hash = assets.hashOf(&assets.files);
    const a = r.arena.allocator();
    const want = [_][]const u8{
        "404.html",
        try std.mem.concat(a, u8, &.{ "assets/", &hash, "/site.css" }),
        try std.mem.concat(a, u8, &.{ "assets/", &hash, "/theme.css" }),
        "docs/faq.md",
        "docs/faq/index.html",
        "docs/guide.md",
        "docs/guide/blocks.md",
        "docs/guide/blocks/index.html",
        "docs/guide/diagrams.md",
        "docs/guide/diagrams/index.html",
        "docs/guide/examples.md",
        "docs/guide/examples/index.html",
        "docs/guide/index.html",
        "docs/guide/links.md",
        "docs/guide/links/index.html",
        "docs/install.md",
        "docs/install/index.html",
        "docs/quickstart.md",
        "docs/quickstart/index.html",
        "docs/reference/codes.md",
        "docs/reference/codes/index.html",
        "docs/reference/flags.md",
        "docs/reference/flags/index.html",
        "docs/reference/output.md",
        "docs/reference/output/index.html",
        "examples/examples/logo.svg",
        "examples/examples/site.toml",
        "index.html",
        "index.md",
        "llms-full.txt",
        "llms.txt",
        "robots.txt",
        "sitemap.xml",
    };
    const got = try r.files();
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
    for (assets.files) |f| try t.expectEqualStrings(f.bytes, try r.read(try std.mem.concat(a, u8, &.{ "assets/", &hash, "/", f.name })));
    for (pages) |p| {
        const html = try r.read(p[0]);
        for ([_][]const u8{ "theme.css", "site.css" }) |sheet| {
            try expectContains(html, try std.mem.concat(a, u8, &.{ "<link rel=\"stylesheet\" href=\"/assets/", &hash, "/", sheet, "\">\n" }));
        }
    }
}

test "nav_order_is_manifest_order" {
    // Every page carries the same navigation, sections and pages in the order of docs.toml, and marks its own link.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const a = r.arena.allocator();
    for (pages, fixture.pages) |p, path| {
        const url = try site.urlOf(a, "docs/index.md", path);
        const mine = try std.mem.concat(a, u8, &.{ "<a href=\"", url, "\">" });
        const marked = try std.mem.concat(a, u8, &.{ "<a href=\"", url, "\" aria-current=\"page\">" });
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, nav, mine));
        const want = try std.mem.replaceOwned(u8, a, nav, mine, marked);
        const html = try r.read(p[0]);
        const start = std.mem.indexOf(u8, html, "<nav ") orelse return error.NoNav;
        const end = (std.mem.indexOf(u8, html, "</nav>\n") orelse return error.NoNav) + "</nav>\n".len;
        try t.expectEqualStrings(want, html[start..end]);
    }
}

test "title_is_h1" {
    // The <title> of every page is the text of its H1, and the H1 is the first thing in <main>.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const a = r.arena.allocator();
    for (pages) |p| {
        const html = try r.read(p[0]);
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, html, "<title>"));
        try expectContains(html, try std.mem.concat(a, u8, &.{ "<title>", p[1], "</title>\n" }));
        try expectContains(html, "<main>\n<h1 id=\"");
        try expectContains(html, try std.mem.concat(a, u8, &.{ "\">", p[1], "</h1>\n" }));
    }
}

test "alternate_link_present_for_each_page" {
    // Each page names its raw twin, once: its URL without the trailing `/` and with `.md`, `/index.md` for the home page.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const a = r.arena.allocator();
    for (pages) |p| {
        const html = try r.read(p[0]);
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, html, "rel=\"alternate\""));
        try expectContains(html, try std.mem.concat(a, u8, &.{ "<link rel=\"alternate\" type=\"text/markdown\" href=\"", p[2], "\">\n" }));
    }
}

test "a link to a page is its URL, in every form a page writes one" {
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const home = try r.read("index.html");
    for ([_][]const u8{ "/docs/quickstart/#first-page", "/docs/install/", "/docs/guide/", "/docs/reference/flags/" }) |u| {
        try expectContains(home, try std.mem.concat(r.arena.allocator(), u8, &.{ "href=\"", u, "\"" }));
    }
    try expectContains(try r.read("docs/install/index.html"), "<a href=\"/\">the home page</a>");
    try expectContains(try r.read("docs/guide/index.html"), "<a href=\"/docs/guide/blocks/\">blocks</a>");
    try expectContains(try r.read("docs/guide/index.html"), "<a href=\"/docs/guide/diagrams/#a-diagram\">diagrams</a>");
    const links = try r.read("docs/guide/links/index.html");
    for ([_][]const u8{
        "<a href=\"/docs/faq/\">the FAQ</a>",
        "<a href=\"/docs/faq/#why\">a heading of the FAQ</a>",
        "<a href=\"#links\">this page</a>",
        "<a href=\"/docs/guide/links/\">itself</a>",
        "<a href=\"/docs/guide/links/#links\">with a query</a>",
        "<a href=\"https://spec.commonmark.org/\">the spec</a>",
        "<a href=\"https://example.com/a\">https://example.com/a</a>",
        "<a href=\"/docs/reference/codes/\">codes</a>",
    }) |part| try expectContains(links, part);
}

test "example_link_rewritten" {
    // A link or an image of a file under the example root is /examples/<its path>, and the file is copied there, byte for byte, once.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const examples = try r.read("docs/guide/examples/index.html");
    try expectContains(examples, "<a href=\"/examples/examples/site.toml#L2\">configuration</a>");
    try expectContains(examples, "<a href=\"/examples/examples/logo.svg\">logo</a>");
    try expectContains(examples, "<img src=\"/examples/examples/logo.svg\" alt=\"The logo\" />");
    try expectContains(try r.read("docs/quickstart/index.html"), "<a href=\"/examples/examples/site.toml\">site.toml</a>");
    try t.expectEqualStrings(try r.tree.readFileAlloc(r.arena.allocator(), "examples/site.toml", 1 << 20), try r.read("examples/examples/site.toml"));
    try t.expectEqualStrings(try r.tree.readFileAlloc(r.arena.allocator(), "examples/logo.svg", 1 << 20), try r.read("examples/examples/logo.svg"));
}

/// The fixture's pages by URL, in the order of docs.toml: what sitemap.xml lists.
const urls = [_][]const u8{
    "/",                     "/docs/quickstart/",       "/docs/install/",          "/docs/guide/",
    "/docs/guide/links/",    "/docs/guide/examples/",   "/docs/guide/blocks/",     "/docs/guide/diagrams/",
    "/docs/reference/flags/", "/docs/reference/codes/", "/docs/reference/output/", "/docs/faq/",
};

test "sitemap_lists_each_page_once" {
    // The home page is listed by a section too, and is in sitemap.xml once; each page's URL at the domain of docs.toml, in the order of
    // docs.toml, and nothing else: no raw twin, no example file, no 404.html.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const a = r.arena.allocator();
    var want = std.ArrayList(u8).empty;
    try want.appendSlice(a, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    for (urls) |u| try want.appendSlice(a, try std.mem.concat(a, u8, &.{ "<url><loc>https://docs.example.org", u, "</loc></url>\n" }));
    try want.appendSlice(a, "</urlset>\n");
    const got = try r.read("sitemap.xml");
    try t.expectEqualStrings(want.items, got);
    for (urls) |u| try t.expectEqual(@as(usize, 1), std.mem.count(u8, got, try std.mem.concat(a, u8, &.{ "org", u, "</loc>" })));
    try t.expectEqual(urls.len, std.mem.count(u8, got, "<loc>"));
}

test "sitemap_has_no_date" {
    // No lastmod, and no digit but those of the XML version, the encoding's name and the protocol's version: nothing in it depends on
    // when the site is built.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const got = try r.read("sitemap.xml");
    try t.expect(std.mem.indexOf(u8, got, "lastmod") == null);
    const a = r.arena.allocator();
    var bare: []const u8 = got;
    for ([_][]const u8{ "sitemap/0.9", "UTF-8", "version=\"1.0\"" }) |allowed| bare = try std.mem.replaceOwned(u8, a, bare, allowed, "");
    for (bare) |c| try t.expect(!std.ascii.isDigit(c));
}

test "robots_names_sitemap" {
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    try t.expectEqualStrings("User-agent: *\nAllow: /\nSitemap: https://docs.example.org/sitemap.xml\n# llms.txt: https://docs.example.org/llms.txt\n",
        try r.read("robots.txt"));
}

test "404.html is laid out as a page, with the navigation, the body of assets/404.html, no raw twin and not indexed" {
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const html = try r.read("404.html");
    const a = r.arena.allocator();
    try expectContains(html, "<title>Page not found</title>\n");
    try expectContains(html, "<meta name=\"robots\" content=\"noindex\">\n</head>\n");
    try t.expect(std.mem.indexOf(u8, html, "rel=\"alternate\"") == null);
    try expectContains(html, nav);
    try t.expect(std.mem.indexOf(u8, html, "aria-current") == null);
    try expectContains(html, try std.mem.concat(a, u8, &.{ "<main>\n", assets.not_found, "</main>\n" }));
    const hash = assets.hashOf(&assets.files);
    try expectContains(html, try std.mem.concat(a, u8, &.{ "<link rel=\"stylesheet\" href=\"/assets/", &hash, "/site.css\">\n" }));
}

test "example_file_published_raw_byte_equal" {
    // Bytes that are not text, CR LF line ends, no newline at the end, and a file over the size whose view is read: each copied to
    // /examples/<its path> as it is in the tree.
    var r = try Run.init();
    defer r.deinit();
    const a = r.arena.allocator();
    const big = try a.alloc(u8, dist.max_view_bytes + 1);
    for (big, 0..) |*c, i| c.* = @truncate(i *% 31);
    const odd = [_][2][]const u8{
        .{ "examples/bin.dat", "\x00\x01\xff\xfe\r\n\x7f" },
        .{ "examples/crlf.txt", "a\r\nb\r\n" },
        .{ "examples/no newline.txt", "last line" },
        .{ "examples/big.txt", big },
    };
    for (odd) |f| try r.tree.writeFile(.{ .sub_path = f[0], .data = f[1] });
    try r.tree.writeFile(.{ .sub_path = "docs/faq.md", .data = "# FAQ\n\n[bin](../examples/bin.dat), [crlf](../examples/crlf.txt), " ++
        "[no newline](../examples/no%20newline.txt) and [big](../examples/big.txt).\n" });
    try t.expectEqual(dist.Outcome.written, try r.render());
    for (odd) |f| {
        const got = try r.out.readFileAlloc(a, try std.mem.concat(a, u8, &.{ "examples/", f[0] }), 2 << 20);
        try t.expectEqualSlices(u8, f[1], got);
    }
    // Of the four, the two short text files are shown under the link; the file not text and the one too large to read are not.
    const faq = try r.read("docs/faq/index.html");
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, faq, "<details class=\"example-file\">"));
    try expectContains(faq, "<summary>examples/crlf.txt (2 lines)</summary>\n<pre><code>a\r\nb\r\n</code></pre>");
    try expectContains(faq, "<summary>examples/no newline.txt (1 line)</summary>\n<pre><code>last line</code></pre>");
}

test "collapsible_only_up_to_80_lines" {
    // The fixture's links to its example files show each, folded, under the paragraph of the link; a file of 81 lines is not shown.
    var r = try Run.init();
    defer r.deinit();
    const a = r.arena.allocator();
    const site_toml = "<details class=\"example-file\">\n<summary>examples/site.toml (2 lines)</summary>\n<pre><code># An example configuration " ++
        "the pages link to.\nname = &quot;demo&quot;\n</code></pre>\n</details>\n";
    var eighty = std.ArrayList(u8).empty;
    for (0..80) |_| try eighty.appendSlice(a, "x\n");
    try r.tree.writeFile(.{ .sub_path = "examples/80.txt", .data = eighty.items });
    try r.tree.writeFile(.{ .sub_path = "examples/81.txt", .data = try std.mem.concat(a, u8, &.{ eighty.items, "x\n" }) });
    try r.tree.writeFile(.{ .sub_path = "docs/faq.md", .data = "# FAQ\n\n[80](../examples/80.txt)\n\n[81](../examples/81.txt)\n" });
    try t.expectEqual(dist.Outcome.written, try r.render());
    try expectContains(try r.read("docs/quickstart/index.html"), "<a href=\"/examples/examples/site.toml\">site.toml</a>.</p>\n" ++ site_toml);
    const examples = try r.read("docs/guide/examples/index.html");
    try expectContains(examples, "<a href=\"/examples/examples/logo.svg\">logo</a>, shown here:</p>\n" ++ site_toml ++
        "<details class=\"example-file\">\n<summary>examples/logo.svg (1 line)</summary>\n");
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, examples, "<details"));
    const faq = try r.read("docs/faq/index.html");
    try expectContains(faq, "<p><a href=\"/examples/examples/80.txt\">80</a></p>\n<details class=\"example-file\">\n<summary>examples/80.txt (80 lines)</summary>\n");
    try expectContains(faq, "<p><a href=\"/examples/examples/81.txt\">81</a></p>\n</main>\n");
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, faq, "<details"));
}

test "a block the build does not run says why, its reason escaped; a block it runs says nothing" {
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    const blocks = try r.read("docs/guide/blocks/index.html");
    try expectContains(blocks, "<p class=\"not-run\">Not run by the build: needs a &lt;host&gt; &amp; a &quot;network&quot;</p>\n" ++
        "<pre><code class=\"language-sh\">curl https://example.com/\n</code></pre>\n");
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, blocks, "not-run"));
    try expectContains(try r.read("docs/quickstart/index.html"), "<p class=\"not-run\">Not run by the build: shows a file the build does not read</p>\n");
}

test "no_inline_script_or_style_in_output" {
    // No page of the site holds a script, a style element, a style attribute or an event attribute, and its policy allows only 'self'.
    var r = try Run.init();
    defer r.deinit();
    try t.expectEqual(dist.Outcome.written, try r.render());
    for (try r.files()) |f| {
        if (!std.mem.endsWith(u8, f, ".html")) continue;
        const html = try r.read(f);
        try t.expect(csp.check(html) == null);
        const lower = try std.ascii.allocLowerString(r.arena.allocator(), html);
        for ([_][]const u8{ "<script", "<style", " style=", " onclick", " onload", " onerror", "javascript:" }) |bad| {
            try t.expect(std.mem.indexOf(u8, lower, bad) == null);
        }
        try expectContains(html, "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'self'; base-uri 'self'; form-action 'self'\">\n");
    }
    // The diagram is drawn inline, with classes and no style.
    try expectContains(try r.read("docs/guide/diagrams/index.html"), "<figure class=\"diagram\">");
}

/// The fixture with `page` replaced by `bytes`, rendered: its refusals. Nothing is written.
fn refusedWith(page: []const u8, bytes: []const u8) ![]const []const u8 {
    var r = try Run.init();
    defer r.deinit();
    try r.tree.writeFile(.{ .sub_path = page, .data = bytes });
    const got = (try r.render()).refused;
    try t.expectEqual(@as(usize, 0), (try r.files()).len);
    const out = try t.allocator.alloc([]const u8, got.len);
    for (got, out) |g, *o| o.* = try t.allocator.dupe(u8, g);
    return out;
}

fn expectRefused(page: []const u8, bytes: []const u8, want: []const []const u8) !void {
    const got = try refusedWith(page, bytes);
    defer {
        for (got) |g| t.allocator.free(g);
        t.allocator.free(got);
    }
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "link_escape_refused" {
    // A link that leaves dist refuses the site, with the page, line and link; nothing is written.
    try expectRefused("docs/faq.md", "# FAQ\n\nSee [the readme](../README.md)\nand [the root](/x/).\n", &.{
        "link-escape: docs/faq.md:3: `../README.md` names `README.md`, which is not a page of the site nor under an example root of docs.toml",
        "link-escape: docs/faq.md:4: `/x/` starts with `/`; a link of a page is relative to the page",
    });
}

test "a page with no H1, a diagram that cannot be drawn, and a page the policy blocks are refused, each" {
    try expectRefused("docs/faq.md", "## FAQ\n", &.{"page-h1: docs/faq.md: has no H1, the title the page is listed by"});
    try expectRefused("docs/faq.md", "# FAQ\n\n```diagram\nnode c 0 0 \"C\" \"c\"\n```\n", &.{"diagram: docs/faq.md: no alt line"});
    try expectRefused("docs/faq.md", "# FAQ\n\nPress <kbd style=\"x\">C</kbd>.\n\n<details onclick=\"y\">\n<summary>s</summary>\n</details>\n", &.{
        "csp-inline: docs/faq.md: line 41 of its HTML holds a style attribute (`style`), which the Content-Security-Policy of the site blocks",
    });
    try expectRefused("docs/faq.md", "# FAQ\n\n<a href=\"javascript:x()\">x</a>\n", &.{
        "csp-inline: docs/faq.md: line 41 of its HTML holds a javascript: URL (`href`), which the Content-Security-Policy of the site blocks",
    });
}

// Catches a comment or a processing instruction left open at the end of a page, which runs to the end of the document, being refused, or the scan
// of it failing, instead of the page being written as it is.
test "a page whose comment or processing instruction is never closed is written, and the policy finds nothing blocked in it" {
    for ([_][]const u8{ "<!-- left open\n", "<?left open\n" }) |open| {
        var r = try Run.init();
        defer r.deinit();
        try r.tree.writeFile(.{ .sub_path = "docs/faq.md", .data = try std.mem.concat(r.arena.allocator(), u8, &.{ "# FAQ\n\n", open }) });
        try t.expectEqual(dist.Outcome.written, try r.render());
        try expectContains(try r.read("docs/faq/index.html"), open);
    }
}

test "the refusals of several pages are listed together, in the order of the pages, and nothing is written" {
    var r = try Run.init();
    defer r.deinit();
    try r.tree.writeFile(.{ .sub_path = "docs/install.md", .data = "# Install\n\nSee [x](/x/).\n" });
    try r.tree.writeFile(.{ .sub_path = "docs/faq.md", .data = "## FAQ\n" });
    const got = (try r.render()).refused;
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("link-escape: docs/install.md:3: `/x/` starts with `/`; a link of a page is relative to the page", got[0]);
    try t.expectEqualStrings("page-h1: docs/faq.md: has no H1, the title the page is listed by", got[1]);
    try t.expectEqual(@as(usize, 0), (try r.files()).len);
}

/// A way the fixture's files cannot be read or written, and the message it fails with ("" for the asset directory, named by the hash).
const Failure = struct { setup: *const fn (*Run) anyerror!void, want: []const u8, wrote: bool };

/// `[skill]` of the fixture once `withSkill` gives it one, and the tree of its bundle, as `skillbundle assemble` would write them.
const skill_table = "\n[skill]\nname = \"demo\"\nuse_when = \"Use it to try the fixture.\"\ntext = \"docs/faq.md\"\n";
const bundle_tree = [_]tgz.File{
    .{ .path = "SKILL.md", .bytes = "---\nname: demo\ndescription: Use it to try the fixture.\n---\n\n# Demo\n\n" ++
        "Read [the guide](references/guide.md) and follow [the steps](examples/run.txt).\n" },
    .{ .path = "examples/run.txt", .bytes = "Run the demo.\n" },
    .{ .path = "references/guide.md", .bytes = "# Guide\n\nHow to try the fixture.\n" },
};

/// Gives the fixture site of `r` `[skill]` in its docs.toml.
fn addSkillTable(r: *Run) !void {
    const a = r.arena.allocator();
    const toml = try r.tree.readFileAlloc(a, "docs.toml", 1 << 20);
    try r.tree.writeFile(.{ .sub_path = "docs.toml", .data = try std.mem.concat(a, u8, &.{ toml, skill_table }) });
}

/// The bundle of the skill demo under `bundle/`, its tree and its tarball, as `r`'s bundle.
fn addBundle(r: *Run) !void {
    const b = try r.tmp.dir.makeOpenPath("bundle", .{});
    r.bundle = b;
    for (bundle_tree) |f| {
        const path = try std.mem.concat(r.arena.allocator(), u8, &.{ "demo/", f.path });
        try b.makePath(std.fs.path.dirname(path).?);
        try b.writeFile(.{ .sub_path = path, .data = f.bytes });
    }
    try b.writeFile(.{ .sub_path = "demo.tar.gz", .data = try tgz.of(r.arena.allocator(), "demo", &bundle_tree) });
}

/// Gives the fixture site of `r` the skill demo: `[skill]` in its docs.toml and its bundle.
fn withSkill(r: *Run) !void {
    try addSkillTable(r);
    try addBundle(r);
}

const failures = [_]Failure{
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.tree.deleteFile("docs/faq.md");
        }
    }.f, .want = "cannot read docs/faq.md: FileNotFound", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.tree.deleteFile("examples/logo.svg");
        }
    }.f, .want = "cannot read examples/logo.svg: FileNotFound", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.tree.makePath("examples/deep");
            try r.tree.writeFile(.{ .sub_path = "docs/faq.md", .data = "# FAQ\n\nThe [directory](../examples/deep).\n" });
        }
    }.f, .want = "cannot read examples/deep: not a file", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.tree.writeFile(.{ .sub_path = "examples/site.toml", .data = "x" ** (dist.max_page_bytes + 1) });
        }
    }.f, .want = "cannot read examples/site.toml: FileTooBig", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("index.html");
        }
    }.f, .want = "cannot write out/index.html: IsDir", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("index.md");
        }
    }.f, .want = "cannot write out/index.md: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("llms.txt");
        }
    }.f, .want = "cannot write out/llms.txt: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("llms-full.txt");
        }
    }.f, .want = "cannot write out/llms-full.txt: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.writeFile(.{ .sub_path = "docs", .data = "" });
        }
    }.f, .want = "cannot write out/docs/quickstart/index.html: NotDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.writeFile(.{ .sub_path = "assets", .data = "" });
        }
    }.f, .want = "", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.writeFile(.{ .sub_path = "examples", .data = "" });
        }
    }.f, .want = "cannot write out/examples/examples/logo.svg: NotDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("examples/examples/logo.svg");
        }
    }.f, .want = "cannot copy examples/logo.svg to out/examples/examples/logo.svg: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("404.html");
        }
    }.f, .want = "cannot write out/404.html: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("robots.txt");
        }
    }.f, .want = "cannot write out/robots.txt: IsDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try r.out.makePath("sitemap.xml");
        }
    }.f, .want = "cannot write out/sitemap.xml: IsDir", .wrote = true },
    .{ .setup = addSkillTable, .want = "docs.toml has the skill demo: render needs its bundle, the directory `skillbundle assemble` wrote it into (--skill)", .wrote = false },
    .{ .setup = addBundle, .want = "a skill bundle is given (--skill), but docs.toml has no [skill]", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try withSkill(r);
            try r.bundle.?.deleteTree("demo");
        }
    }.f, .want = "cannot read the skill bundle demo/: FileNotFound", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try withSkill(r);
            try r.bundle.?.symLink("SKILL.md", "demo/link.md", .{});
        }
    }.f, .want = "the skill bundle: demo/link.md is a sym_link; a bundle holds files and directories", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try withSkill(r);
            try r.bundle.?.deleteFile("demo.tar.gz");
        }
    }.f, .want = "cannot read the skill bundle's demo.tar.gz: FileNotFound", .wrote = false },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try withSkill(r);
            try r.out.writeFile(.{ .sub_path = "skills", .data = "" });
        }
    }.f, .want = "cannot write out/skills/demo/SKILL.md: NotDir", .wrote = true },
    .{ .setup = struct {
        fn f(r: *Run) !void {
            try withSkill(r);
            try r.out.makePath("skills/demo.tar.gz");
        }
    }.f, .want = "cannot write out/skills/demo.tar.gz: IsDir", .wrote = true },
};

test "the skill: its tree and tarball copied into skills/ byte for byte, its SKILL.md the one line of ## Skills, and nothing of it in llms-full.txt" {
    var r = try Run.init();
    defer r.deinit();
    try withSkill(&r);
    try t.expectEqual(dist.Outcome.written, try r.render());
    const a = r.arena.allocator();
    for (bundle_tree) |f| try t.expectEqualStrings(f.bytes, try r.read(try std.mem.concat(a, u8, &.{ "skills/demo/", f.path })));
    try t.expectEqualStrings(try r.bundle.?.readFileAlloc(a, "demo.tar.gz", 1 << 20), try r.read("skills/demo.tar.gz"));
    var skills: usize = 0;
    for (try r.files()) |f| skills += @intFromBool(std.mem.startsWith(u8, f, "skills/"));
    try t.expectEqual(@as(usize, bundle_tree.len + 1), skills);
    const llms = try r.read("llms.txt");
    try t.expect(std.mem.endsWith(u8, llms, "\n\n## Skills\n\n- [demo](https://docs.example.org/skills/demo/SKILL.md): Use it to try the fixture.\n"));
    try t.expect(std.mem.indexOf(u8, try r.read("llms-full.txt"), "skills/") == null);
    // Every allocation failing on the way to the same site.
    const s = (try site.load(a, "docs.toml", try r.tree.readFileAlloc(a, "docs.toml", 1 << 20))).site;
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (dist.write(failing.allocator(), s, r.tree, r.bundle, r.out, "out")) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(dist.Outcome.written, got);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "a page or example file that cannot be read is failed before anything is written; a file that cannot be written, named" {
    for (failures) |c| {
        var r = try Run.init();
        defer r.deinit();
        try c.setup(&r);
        const got = (try r.render()).failed;
        if (c.want.len == 0) {
            // The asset directory's name is the hash.
            try t.expect(std.mem.startsWith(u8, got, "cannot write out/assets/"));
            try t.expect(std.mem.endsWith(u8, got, "/site.css: NotDir"));
        } else try t.expectEqualStrings(c.want, got);
        // A file that cannot be read is found before any page is written.
        if (!c.wrote) try t.expectError(error.FileNotFound, r.out.access("docs", .{}));
    }
}

test "every allocation that fails on the way to a file that cannot be read or written is returned as OutOfMemory" {
    // One tree per failure; what an earlier, failed run wrote into `out` is what a later run writes again before the failure.
    for (failures) |c| {
        var r = try Run.init();
        defer r.deinit();
        try c.setup(&r);
        const src = try r.tree.readFileAlloc(r.arena.allocator(), "docs.toml", 1 << 20);
        const s = (try site.load(r.arena.allocator(), "docs.toml", src)).site;
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (dist.write(failing.allocator(), s, r.tree, r.bundle, r.out, "out")) |got| {
                try t.expect(!failing.has_induced_failure);
                _ = got.failed;
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    // A site of two pages, one of them linking to an example file, and one that refuses.
    for ([_][]const u8{
        "# Home\n\nSee [b](b.md) and [the file](../examples/site.toml).\n",
        "# Home\n\n[x](/x)\n",
        "Home\n",
        "# Home\n\n<b style=\"x\">x</b>\n",
    }) |home| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var tmp = t.tmpDir(.{});
            defer tmp.cleanup();
            try tmp.dir.makePath("docs");
            try tmp.dir.makePath("examples");
            try tmp.dir.writeFile(.{ .sub_path = "docs/index.md", .data = home });
            try tmp.dir.writeFile(.{ .sub_path = "docs/b.md", .data = "# B\n" });
            try tmp.dir.writeFile(.{ .sub_path = "examples/site.toml", .data = "x = 1\n" });
            var out = try tmp.dir.makeOpenPath("out", .{});
            defer out.close();
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            const s = (try site.load(arena.allocator(), "docs.toml", "schema = 1\nname = \"d\"\nsummary = \"D.\"\ndomain = \"d.org\"\nlicense = \"MIT\"\nlang = \"en\"\n" ++
                "home = \"docs/index.md\"\n[pages]\nroots = [\"docs\"]\n[examples]\nroots = [\"examples\"]\n[[section]]\nname = \"S\"\n" ++
                "pages = [\"docs/index.md\", \"docs/b.md\"]\n")).site;
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (dist.write(failing.allocator(), s, tmp.dir, null, out, "out")) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
