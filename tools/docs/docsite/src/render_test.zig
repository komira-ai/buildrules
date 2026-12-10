//! render.zig: the HTML of a page is cmark-gfm's, with GFM's extensions and footnotes on, raw HTML passed through, an id on each
//! heading by GitHub's rule, and each diagram block its figure; its title is its first H1; given the site, each link goes to its URL
//! there or refuses the page; and a block the build does not run says why.
//!
//! The expected HTML of each page of testdata/pages is written by hand (testdata/pages/README.md says how each was checked); no tool
//! writes or updates it.

const std = @import("std");
const cmark = @import("cmark");
const links = @import("links.zig");
const render = @import("render.zig");
const t = std.testing;

fn expectHtml(page: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try render.html(arena.allocator(), "p.md", page, null)) {
        .page => |got| try t.expectEqualStrings(want, got.html),
        .refused => |why| {
            for (why) |w| std.debug.print("refused: {s}\n", .{w});
            return error.Refused;
        },
    }
}

const pages = [_][]const u8{
    "01_quickstart",
    "02_tables",
    "03_task_lists",
    "04_strikethrough",
    "05_autolinks",
    "06_nested_lists",
    "07_footnotes",
    "08_alerts_and_quotes",
    "09_raw_html",
    "10_headings",
    "11_inline",
    "12_blocks",
};

test "html_equals_cmark_gfm_for_12_pages" {
    // Tables, task lists, strikethrough, autolinks, nested lists and footnotes, GitHub alerts, raw HTML, headings of every kind, inlines
    // and the leaf blocks: a page whose HTML differs from cmark-gfm's (an extension or an option off, an id on the wrong heading, a heading
    // that moved) fails here, by page.
    inline for (pages) |name| {
        expectHtml(@embedFile("testdata/pages/" ++ name ++ ".md"), @embedFile("testdata/pages/" ++ name ++ ".html")) catch |e| {
            std.debug.print("page {s}\n", .{name});
            return e;
        };
    }
}

test "heading_ids_repeat_suffix" {
    // The second heading of an id gets -1, the third -2, counted per id before the suffix: a heading whose own text gives `a-1` gets
    // `a-1` too, as on GitHub.
    try expectHtml("# A\n\n## A\n\n## A-1\n\n### a\n", "<h1 id=\"a\">A</h1>\n<h2 id=\"a-1\">A</h2>\n<h2 id=\"a-1\">A-1</h2>\n<h3 id=\"a-2\">a</h3>\n");
}

test "raw_html_comment_passthrough" {
    // Without CMARK_OPT_UNSAFE cmark-gfm writes `<!-- raw HTML omitted -->` for each.
    try expectHtml(
        "<!-- a block comment -->\n\nText <!-- an inline one --> here.\n",
        "<!-- a block comment -->\n<p>Text <!-- an inline one --> here.</p>\n",
    );
}

test "an email address and a mailto: autolink" {
    // The address is joined from two strings so that the tree holds none (tools/scrub refuses one).
    const at = "docs" ++ "@" ++ "example.com";
    try expectHtml("Write to " ++ at ++ ", or to <mailto:" ++ at ++ ">.\n", "<p>Write to <a href=\"mailto:" ++ at ++ "\">" ++ at ++
        "</a>, or to <a href=\"mailto:" ++ at ++ "\">mailto:" ++ at ++ "</a>.</p>\n");
}

test "the empty page, and a page with no heading" {
    try expectHtml("", "");
    try expectHtml("text\n", "<p>text</p>\n");
}

test "the text of a heading: tags, line breaks and images add none, and the heading renders as it would alone" {
    try expectHtml("# a <kbd>b</kbd> c\n", "<h1 id=\"a-b-c\">a <kbd>b</kbd> c</h1>\n");
    try expectHtml("Two\nlines\n===\n", "<h1 id=\"twolines\">Two\nlines</h1>\n");
    try expectHtml("# ![x](y.png)\n", "<h1 id=\"\"><img src=\"y.png\" alt=\"x\" /></h1>\n");
    // A heading in a list item and one in a quote: the raw block takes the heading's place in its container.
    try expectHtml("- # In a list\n\n> # In a quote\n", "<ul>\n<li>\n<h1 id=\"in-a-list\">In a list</h1>\n</li>\n</ul>\n" ++
        "<blockquote>\n<h1 id=\"in-a-quote\">In a quote</h1>\n</blockquote>\n");
    // A footnote reference in a heading keeps its number and label: they are set by the parse, not by the walk that writes the HTML.
    try expectHtml("# Note[^1]\n\n[^1]: x\n", "<h1 id=\"note\">Note<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\" " ++
        "data-footnote-ref>1</a></sup></h1>\n<section class=\"footnotes\" data-footnotes>\n<ol>\n<li id=\"fn-1\">\n<p>x " ++
        "<a href=\"#fnref-1\" class=\"footnote-backref\" data-footnote-backref data-footnote-backref-idx=\"1\" " ++
        "aria-label=\"Back to reference 1\">↩</a></p>\n</li>\n</ol>\n</section>\n");
}

test "parse: the tree the HTML is written from, with every extension attached" {
    const doc = render.parse("| a |\n| - |\n| b |\n");
    defer doc.deinit();
    var n: usize = 0;
    var cell = doc.all;
    while (cell) |c| : (cell = c.next) n += 1;
    // table, strikethrough, autolink, tagfilter and tasklist.
    try t.expectEqual(@as(usize, 5), n);
}

test "every allocation that fails is returned as OutOfMemory" {
    // Pages with headings (each heading allocates its text, its id and its HTML) and with none. Allocation n fails, for each n until the
    // page renders with no failure; the failing allocator sits over a fresh arena, so every allocation reaches it.
    for ([_][]const u8{
        @embedFile("testdata/pages/10_headings.md"),
        @embedFile("testdata/pages/07_footnotes.md"),
        "text\n",
        diagram_page,
        "```diagram\nnode c 0 0 \"C\" \"c\"\n```\n",
        link_page,
        "[x](/abs) and [y](../../out)\n",
        "```py ignore (a reason)\nx\n```\n",
        first_page,
    }) |page| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (render.html(failing.allocator(), "docs/a.md", page, site)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

/// A page with a heading and a diagram: the block of the tierstore site's example directory-as-bucket.
const diagram_block = @embedFile("testdata/diagrams/directory-as-bucket.diagram");
const diagram_page = "# Example\n\n```diagram\n" ++ diagram_block ++ "```\n\nAfter.\n";

test "a diagram block is its figure, where the block was" {
    // The figure is a raw HTML block of diagram.zig's picture: the heading before it keeps its id, the paragraph after it is a paragraph.
    try expectHtml(diagram_page, "<h1 id=\"example\">Example</h1>\n" ++ @embedFile("testdata/diagrams/directory-as-bucket.html") ++
        "\n<p>After.</p>\n");
    // The language is the first word of the info string, up to a space, a tab or `{`; `diagrams`, an indented block and a block of
    // another language stay code.
    const small = "alt: A.\nnode a 0 0 \"A\" \"a\"\n";
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "diagram title", "diagram\tx", "diagram{x}" }) |info| {
        const page = try std.mem.concat(arena.allocator(), u8, &.{ "```", info, "\n", small, "```\n" });
        const got = (try render.html(arena.allocator(), "p.md", page, null)).page.html;
        try t.expect(std.mem.startsWith(u8, got, "<figure class=\"diagram\">\n"));
    }
    try expectHtml("```diagrams\n" ++ small ++ "```\n", "<pre><code class=\"language-diagrams\">alt: A.\nnode a 0 0 &quot;A&quot; &quot;a&quot;\n" ++
        "</code></pre>\n");
    try expectHtml("```sh title\nmake\n```\n\n    diagram\n", "<pre><code class=\"language-sh\">make\n</code></pre>\n" ++
        "<pre><code>diagram\n</code></pre>\n");
}

test "diagram_text_for_raw_twin" {
    // The raw copy of a page is its Markdown, which docsite does not change: GitHub's view of it (cmark-gfm on the same bytes, with no
    // diagram step) shows the block as its text, word for word, in a code block of language diagram, while docsite's HTML has the figure.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const doc = render.parse(diagram_page);
    defer doc.deinit();
    const github = cmark.cmark_render_html(doc.root, render.options, cmark.cmark_parser_get_syntax_extensions(doc.parser));
    defer doc.mem.free(@ptrCast(github));
    const shown = try std.mem.replaceOwned(u8, arena.allocator(), diagram_block, "\"", "&quot;");
    try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{
        "<h1>Example</h1>\n<pre><code class=\"language-diagram\">", shown, "</code></pre>\n<p>After.</p>\n",
    }), std.mem.span(github));
    const html = (try render.html(arena.allocator(), "p.md", diagram_page, null)).page.html;
    try t.expect(std.mem.indexOf(u8, html, "language-diagram") == null);
    try t.expect(std.mem.indexOf(u8, html, "<figcaption>Clients send S3 requests to tierstore.") != null);
}

test "a diagram that cannot be drawn refuses the page, named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // The first block draws; the second has no alt line.
    const page = "```diagram\n" ++ diagram_block ++ "```\n\n```diagram\nnode c 0 0 \"C\" \"c\"\n```\n";
    const why = (try render.html(arena.allocator(), "docs/a.md", page, null)).refused;
    try t.expectEqual(@as(usize, 1), why.len);
    try t.expectEqualStrings("diagram: docs/a.md: no alt line", why[0]);
}

/// A site of three pages and an example root, for the pages below.
const site: links.Site = .{
    .pages = &.{
        .{ .path = "docs/index.md", .url = "/" },
        .{ .path = "docs/a.md", .url = "/docs/a/" },
        .{ .path = "docs/b.md", .url = "/docs/b/" },
    },
    .examples = &.{"examples"},
};

/// A page linking to a page, an anchor of a page, itself, an example file twice, an image under the example root, an external
/// page and an anchor of its own, one in a heading.
const link_page =
    \\# Links [to b](b.md)
    \\
    \\[home](index.md), [b's anchor](b.md#x), [self](#links-to-b), [twice](../examples/c.toml#L2) and
    \\[again](../examples/c.toml), ![pic](../examples/p.svg), [out](https://example.com/b.md).
    \\
    \\[ref]: index.md
    \\A [reference][ref].
    \\
;

fn renderSite(arena: *std.heap.ArenaAllocator, page: []const u8) !render.Html {
    return render.html(arena.allocator(), "docs/a.md", page, site);
}

test "given the site, each link goes to its URL there, in a heading too, and each example file reached is listed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = (try renderSite(&arena, link_page)).page;
    try t.expectEqualStrings("<h1 id=\"links-to-b\">Links <a href=\"/docs/b/\">to b</a></h1>\n" ++
        "<p><a href=\"/\">home</a>, <a href=\"/docs/b/#x\">b's anchor</a>, <a href=\"#links-to-b\">self</a>, " ++
        "<a href=\"/examples/examples/c.toml#L2\">twice</a> and\n<a href=\"/examples/examples/c.toml\">again</a>, " ++
        "<img src=\"/examples/examples/p.svg\" alt=\"pic\" />, <a href=\"https://example.com/b.md\">out</a>.</p>\n" ++
        "<p>A <a href=\"/\">reference</a>.</p>\n", got.html);
    try t.expectEqual(@as(usize, 3), got.examples.len);
    try t.expectEqualStrings("examples/c.toml", got.examples[0]);
    try t.expectEqualStrings("examples/c.toml", got.examples[1]);
    try t.expectEqualStrings("examples/p.svg", got.examples[2]);
    try t.expectEqualStrings("Links to b", got.title.?);
}

test "a link that leaves dist refuses the page, link-escape, at the link's line, each one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const why = (try renderSite(&arena, "# A\n\nSee\n[x](/abs) and\n[y](../../out) and [ok](b.md).\n\n```diagram\nnode c 0 0 \"C\" \"c\"\n```\n")).refused;
    try t.expectEqual(@as(usize, 3), why.len);
    try t.expectEqualStrings("link-escape: docs/a.md:4: `/abs` starts with `/`; a link of a page is relative to the page", why[0]);
    try t.expectEqualStrings("link-escape: docs/a.md:5: `../../out` climbs above the tree of docs.toml", why[1]);
    try t.expectEqualStrings("diagram: docs/a.md: no alt line", why[2]);
}

test "the title is the text of the first H1" {
    // The title is the text of the first H1, as its id is made from: not an H2 before it, not a second H1, not the markup.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("The `x` tool", (try render.html(a, "p.md", "## Before\n\n# The \\`x\\` tool\n\n# Second\n", null)).page.title.?);
    try t.expectEqualStrings("The x *tool*", (try render.html(a, "p.md", "The `x` \\*tool\\*\n===\n", null)).page.title.?);
    try t.expectEqualStrings("Install the cli", (try render.html(a, "p.md", "# Install *the* `cli`\n", null)).page.title.?);
    try t.expect((try render.html(a, "p.md", "## No H1\n\ntext\n", null)).page.title == null);
    try t.expect((try render.html(a, "p.md", "", null)).page.title == null);
}

/// A page whose first paragraph comes after blocks of other kinds, and holds every kind of inline content.
const first_page =
    \\# Title
    \\
    \\> A quote, not the first paragraph.
    \\
    \\- A list item, nor this.
    \\
    \\| a table |
    \\|---|
    \\| nor this |
    \\
    \\```sh
    \\echo nor this
    \\```
    \\
    \\The *first* `paragraph`, with [a link](x.md),
    \\a soft break, a hard one\
    \\![an image](i.png) <b>raw</b> and a note[^1]. A second sentence.
    \\
    \\The second paragraph.
    \\
    \\[^1]: The footnote.
    \\
;

test "the first paragraph: the first not inside another block, its text and code, each line break one space, no image or HTML" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("The first paragraph, with a link, a soft break, a hard one  raw and a note. A second sentence.", (try render.html(a, "p.md", first_page, null)).page.first);
    try t.expectEqualStrings("", (try render.html(a, "p.md", "# Only a title\n\n- and a list\n", null)).page.first);
    try t.expectEqualStrings("", (try render.html(a, "p.md", "", null)).page.first);
    try t.expectEqualStrings("Text before the title.", (try render.html(a, "p.md", "Text before the title.\n\n# Title\n", null)).page.first);
}

test "ignore_reason_shown" {
    // A block with `ignore (reason)` gets the note before it, its reason escaped; a block without, or with a malformed one, does not.
    try expectHtml("```py ignore (needs a <host> & a \"network\")\ncurl x\n```\n", "<p class=\"not-run\">Not run by the build: " ++
        "needs a &lt;host&gt; &amp; a &quot;network&quot;</p>\n<pre><code class=\"language-py\">curl x\n</code></pre>\n");
    try expectHtml("- item\n\n  ```py exit=1\tignore\t(in a list)\n  x\n  ```\n", "<ul>\n<li>\n<p>item</p>\n<p class=\"not-run\">" ++
        "Not run by the build: in a list</p>\n<pre><code class=\"language-py\">x\n</code></pre>\n</li>\n</ul>\n");
    try expectHtml("```py\nx\n```\n", "<pre><code class=\"language-py\">x\n</code></pre>\n");
}

test "ignoreReason: the attribute after the language, and each way it is not there" {
    try t.expectEqualStrings("a reason", render.ignoreReason("py ignore (a reason)").?);
    try t.expectEqualStrings("x", render.ignoreReason("py no_run ignore  (x) exit=1").?);
    try t.expectEqualStrings("", render.ignoreReason("py ignore ()").?);
    for ([_][]const u8{ "", "py", "ignore (x)", "py ignore", "py ignore x", "py ignore (x", "py ignored (x)", "py ignore(x)" }) |info| {
        try t.expect(render.ignoreReason(info) == null);
    }
}

test "every allocation that fails while the note of a not-run block grows is returned as OutOfMemory, for reasons of each length" {
    // The note is written into a buffer that grows as it fills: with a reason of each length from 0 to 160 (a mix of plain and escaped
    // characters) the buffer is full at the reason's text, at each escape and at the end of the note in turn, so the allocation that
    // fails is each of those writes in turn.
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    const mix = "x&<>\"y";
    var len: usize = 0;
    while (len <= 160) : (len += 1) {
        const reason = try scratch.allocator().alloc(u8, len);
        for (reason, 0..) |*c, i| c.* = mix[i % mix.len];
        const page = try std.mem.concat(scratch.allocator(), u8, &.{ "```py ignore (", reason, ")\nx\n```\n" });
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (render.html(failing.allocator(), "p.md", page, null)) |got| {
                try t.expect(!failing.has_induced_failure);
                try t.expect(std.mem.startsWith(u8, got.page.html, "<p class=\"not-run\">Not run by the build: "));
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "an allocation that fails as the first paragraph grows by a line break is returned as OutOfMemory" {
    // 128 bytes of text fill the first buffer of the paragraph's text (std.ArrayList's first capacity on a target whose cache line is
    // 128 bytes); the line break after them makes it grow, and with no in-place growth that is a new allocation, failed in turn.
    const page = "a" ** 128 ++ "\nb\n";
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (render.html(failing.allocator(), "p.md", page, null)) |got| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqualStrings("a" ** 128 ++ " b", got.page.first);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}
