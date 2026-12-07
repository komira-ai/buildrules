//! scan.zig: the headings and the links of a page, outside code, and the line of each.
//!
//! An expectation is written one line per finding: `h <line> <text>` per heading (a setext heading's line endings written `\n`), then
//! `l <line> <kind> <dest>` per link, in the order the reader found them. Every page is read as CommonMark reads it, except where a
//! comment says what the reader does instead. Every case is also held to the page offsets of its links (`expectAt`).

const std = @import("std");
const scan = @import("scan.zig");
const md = @import("inline.zig");
const t = std.testing;

/// `p` in the expectation format.
fn render(a: std.mem.Allocator, p: scan.Page) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (p.headings) |h| {
        try out.print(a, "h {d} ", .{h.line});
        for (h.text) |c| {
            if (c == '\n') try out.appendSlice(a, "\\n") else try out.append(a, c);
        }
        try out.append(a, '\n');
    }
    for (p.links) |l| try out.print(a, "l {d} {s} {s}\n", .{ l.line, @tagName(l.kind), l.dest });
    return out.items;
}

fn expectPage(page: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try scan.read(a, page);
    try t.expectEqualStrings(want, try render(a, got));
    try expectAt(a, page, got);
}

/// Each link's `at` and `end` are the bytes of `page` its destination is written in: they give its `dest`, escapes taken off as the
/// reader takes them off. Every case of this file is held to it.
fn expectAt(a: std.mem.Allocator, page: []const u8, got: scan.Page) !void {
    for (got.links) |l| {
        const raw = page[l.at..l.end];
        const want = if (l.kind == .bare or l.kind == .autolink) raw else try md.unescape(a, raw);
        try t.expectEqualStrings(want, l.dest);
    }
}

const Case = struct { page: []const u8, want: []const u8 };

fn expectCases(cases: []const Case) !void {
    for (cases) |c| try expectPage(c.page, c.want);
}

test "line endings: LF, CRLF, a lone CR, and no final line ending" {
    try expectCases(&.{
        .{ .page = "# a\n# b\n", .want = "h 1 a\nh 2 b\n" },
        .{ .page = "# a\r\n# b\r\n# c", .want = "h 1 a\nh 2 b\nh 3 c\n" },
        .{ .page = "# a\r# b\r", .want = "h 1 a\nh 2 b\n" },
        .{ .page = "# a\r\r# b", .want = "h 1 a\nh 3 b\n" }, // a CR then a CR is an empty line
        .{ .page = "\n\n# a", .want = "h 3 a\n" },
        .{ .page = "", .want = "" },
    });
}

test "fenced code is not read, in the page, in a block quote and in a list item" {
    try expectCases(&.{
        .{ .page = "```\n# no\n[a](b)\n```\n[c](d)\n", .want = "l 5 inline_link d\n" },
        .{ .page = "```\n# no\n[a](b)\n", .want = "" }, // open to the end of the page
        .{ .page = "[a](b)\n```\n", .want = "l 1 inline_link b\n" }, // an opening fence with no line after it
        .{ .page = "```\n```\n[a](b)\n", .want = "l 3 inline_link b\n" }, // a closed fence with no line in it
        .{ .page = "> ```\n> # x\n> [a](b)\n> ```\n> [c](d)\n", .want = "l 5 inline_link d\n" },
        .{ .page = "> ```\n> x\ny [a](b)\n", .want = "l 3 inline_link b\n" }, // the quote ends, and its fence
        .{ .page = "- ```\n  # x\n  ```\n- [a](b)\n", .want = "l 4 inline_link b\n" },
        .{ .page = "```\n<!--\n```\n[a](b)\n", .want = "l 4 inline_link b\n" }, // a comment opener in code opens none
    });
}

test "indented code is not read, unless it continues a paragraph" {
    try expectCases(&.{
        .{ .page = "    [a](b)\n", .want = "" },
        .{ .page = "\t[a](b)\n", .want = "" },
        .{ .page = "  \t[a](b)\n", .want = "" }, // two spaces and a tab to the next stop are four columns
        .{ .page = "para\n    [a](b)\n", .want = "l 2 inline_link b\n" },
        .{ .page = "- a\n\n      [x](y)\n", .want = "" }, // four columns past the item's text
        .{ .page = "- a\n\n     [x](y)\n", .want = "l 3 inline_link y\n" }, // three columns past it: a paragraph of the item
        .{ .page = "- a\n\nb\n\n    [c](d)\n", .want = "" }, // the item ended at `b`: four columns from the margin
        .{ .page = "-     [a](b)\n\n      [c](d)\n", .want = "l 1 inline_link b\n" }, // five spaces after the marker count as one
        .{ .page = "-    [a](b)\n\n      [c](d)\n", .want = "l 1 inline_link b\nl 3 inline_link d\n" }, // four count as four
    });
}

test "HTML comments are not read, over as many lines as they run" {
    try expectCases(&.{
        .{ .page = "<!-- [a](b) -->\n[c](d)\n", .want = "l 2 inline_link d\n" },
        .{ .page = "a <!-- x --> [b](c)\n", .want = "l 1 inline_link c\n" }, // what follows the comment on its line is read
        .{ .page = "<!--\n[a](b)\n# h\n-->\n[c](d)\n", .want = "l 5 inline_link d\n" },
        .{ .page = "`<!--` [a](b)\n[c](d)\n", .want = "l 1 inline_link b\nl 2 inline_link d\n" }, // a code span opens none
        .{ .page = "a ` <!-- x\n[a](b)\n-->\n[c](d)\n", .want = "l 4 inline_link d\n" }, // a backtick run with no closer is text
        .{ .page = "[a](b)\n<!-- x\n[c](d)\n", .want = "l 1 inline_link b\n" }, // never closed
        .{ .page = "<!-- c --> [a](b)\n", .want = "" }, // the comment is made spaces: the line is four columns in, so it is indented code
        .{ .page = "<!--\nx --> [a](b)\n", .want = "" }, // the same, on the line that ends the comment
    });
}

test "block quotes: markers, nesting, and the quote depth" {
    try expectCases(&.{
        .{ .page = ">[a](b)\n", .want = "l 1 inline_link b\n" },
        .{ .page = "   > [a](b)\n", .want = "l 1 inline_link b\n" },
        .{ .page = "    > [a](b)\n", .want = "" }, // four columns: indented code
        .{ .page = "> > [a](b)\n", .want = "l 1 inline_link b\n" },
        .{ .page = "> [a](b)\n>\n[c](d)\n", .want = "l 1 inline_link b\nl 3 inline_link d\n" }, // a marker alone is a blank line
        .{ .page = "> # h\n", .want = "h 1 h\n" },
        .{ .page = "> a\n---\n", .want = "" }, // the underline is outside the quote: a thematic break
        .{ .page = "> a\n> ---\n", .want = "h 1 a\n" },
    });
}

test "ATX headings: levels, closing marks, and what is no heading" {
    try expectCases(&.{
        .{ .page = "# a\n## b\n###### f\n", .want = "h 1 a\nh 2 b\nh 3 f\n" },
        .{ .page = "## b ##\n", .want = "h 1 b\n" },
        .{ .page = "# b#\n", .want = "h 1 b#\n" }, // a closing run needs a space before it
        .{ .page = "# a ### \n", .want = "h 1 a\n" },
        .{ .page = "# a\t##\n", .want = "h 1 a\n" },
        .{ .page = "# ##\n", .want = "h 1 \n" },
        .{ .page = "#\n", .want = "h 1 \n" },
        .{ .page = "#\ta\n", .want = "h 1 a\n" },
        .{ .page = "   # a\n", .want = "h 1 a\n" },
        .{ .page = "    # a\n", .want = "" },
        .{ .page = "x\n    # a\n", .want = "" },
        .{ .page = "####### [a](b)\n", .want = "l 1 inline_link b\n" }, // seven marks
        .{ .page = "#[a](b)\n", .want = "l 1 inline_link b\n" }, // no space after them
        .{ .page = "# [a](b)\n", .want = "h 1 [a](b)\nl 1 inline_link b\n" },
        .{ .page = "x [a](b)\n# h\n", .want = "h 2 h\nl 1 inline_link b\n" }, // it ends the paragraph before it
        .{ .page = "- # h [a](b)\n", .want = "l 1 inline_link b\n" }, // a heading in a list item is not modelled
    });
}

test "setext headings: lines, underlines, and what is no heading" {
    try expectCases(&.{
        .{ .page = "a\n=\n", .want = "h 1 a\n" },
        .{ .page = "a\n---\n", .want = "h 1 a\n" },
        .{ .page = "a\n b\n===\n", .want = "h 1 a\\nb\n" },
        .{ .page = "[a](b)\n===\n", .want = "h 1 [a](b)\nl 1 inline_link b\n" },
        .{ .page = "a\n[b](c)\n---\n", .want = "h 1 a\\n[b](c)\nl 2 inline_link c\n" },
        .{ .page = "a\n   ==  \n", .want = "h 1 a\n" },
        .{ .page = "[a](b)\n    ==\n", .want = "l 1 inline_link b\n" }, // four spaces in
        .{ .page = "[a](b)\n== x\n", .want = "l 1 inline_link b\n" }, // text after the run
        .{ .page = "- [a](b)\n---\n", .want = "l 1 inline_link b\n" }, // a list item's paragraph: a thematic break
        .{ .page = "- a\n===\n", .want = "" },
        .{ .page = "a\n=\nb\n=\n", .want = "h 1 a\nh 3 b\n" },
    });
}

test "thematic breaks end a paragraph: each character, spaces, tabs, and what is too short" {
    try expectCases(&.{
        .{ .page = "a\n***\n===\n", .want = "" },
        .{ .page = "a\n___\n===\n", .want = "" },
        .{ .page = "a\n- - -\n===\n", .want = "" },
        .{ .page = "a\n * * *\n===\n", .want = "" },
        .{ .page = "a\n*\t*\t*\n===\n", .want = "" },
        .{ .page = "a\n**\n===\n", .want = "h 1 a\\n**\n" }, // two are no break
        .{ .page = "a\n***x\n===\n", .want = "h 1 a\\n***x\n" }, // nor with text
        .{ .page = "a\n    ***\n===\n", .want = "h 1 a\\n***\n" }, // nor four columns in
    });
}

test "list items: markers, widths and empty items" {
    try expectCases(&.{
        .{ .page = "+ [a](b)\n* [c](d)\n- [e](f)\n", .want = "l 1 inline_link b\nl 2 inline_link d\nl 3 inline_link f\n" },
        .{ .page = "1. [a](b)\n2) [c](d)\n", .want = "l 1 inline_link b\nl 2 inline_link d\n" },
        .{ .page = "x [a](b)\n- y [c](d)\n", .want = "l 1 inline_link b\nl 2 inline_link d\n" },
        .{ .page = "- a\n  [b](c)\n", .want = "l 2 inline_link c\n" },
        .{ .page = "123456789. a\n===\n", .want = "" }, // nine digits are a marker
        .{ .page = "1234567890. a\n===\n", .want = "h 1 1234567890. a\n" }, // ten are not
        .{ .page = "-a\n===\n", .want = "h 1 -a\n" }, // no space after the marker
        .{ .page = "-\t[a](b)\n===\n", .want = "l 1 inline_link b\n" }, // a tab after the marker: an item, so no heading
        .{ .page = "1.a\n===\n", .want = "h 1 1.a\n" },
        .{ .page = "12\n===\n", .want = "h 1 12\n" },
        .{ .page = "12x\n===\n", .want = "h 1 12x\n" },
        .{ .page = "1.\n   [a](b)\n", .want = "l 2 inline_link b\n" }, // an empty item
        .{ .page = "- \n  [a](b)\n", .want = "l 2 inline_link b\n" },
        .{ .page = "-\n\n      [a](b)\n", .want = "" },
    });
}

test "a list item in the middle of a paragraph: a bullet or an item numbered 1 that holds text starts a list, any other is text" {
    try expectCases(&.{
        .{ .page = "a\n1. b\n===\n", .want = "" }, // the item's paragraph is no heading's
        .{ .page = "a\n01. b\n===\n", .want = "" }, // numbered 1 with a leading zero
        .{ .page = "a\n2. [b](c)\n===\n", .want = "h 1 a\\n2. [b](c)\nl 2 inline_link c\n" },
        .{ .page = "a\n10. b\n===\n", .want = "h 1 a\\n10. b\n" },
        .{ .page = "a\n*\n===\n", .want = "h 1 a\\n*\n" }, // an empty item does not interrupt
    });
}

test "link reference definitions" {
    try expectCases(&.{
        .{ .page = "[a]: https://example.com/x\n", .want = "l 1 reference https://example.com/x\n" },
        .{ .page = "[a]: b\n[c]: d\n", .want = "l 1 reference b\nl 2 reference d\n" },
        .{ .page = "[a]: <b c>\n", .want = "l 1 reference b c\n" },
        .{ .page = "[a]: <b> 'title'\n", .want = "l 1 reference b\n" },
        .{ .page = "[a]: b \"t\"\n[c]: d 't'\n[e]: f (t)\n", .want = "l 1 reference b\nl 2 reference d\nl 3 reference f\n" },
        .{ .page = "[a\\]b]: c\n", .want = "l 1 reference c\n" }, // an escaped `]` is in the label
        .{ .page = "[a]: b\\(c\n", .want = "l 1 reference b(c\n" },
        .{ .page = "x\n\n[a]: b\n", .want = "l 3 reference b\n" },
        .{ .page = "   [a]: b\n", .want = "l 1 reference b\n" },
        .{ .page = "> [a]: b\n", .want = "l 1 reference b\n" },
        .{ .page = "[a]: b\ntext [c](d)\n", .want = "l 1 reference b\nl 2 inline_link d\n" },
        // Not definitions.
        .{ .page = "    [a]: b\n", .want = "" },
        .{ .page = "x\n[a]: b\n", .want = "" }, // a definition cannot interrupt a paragraph
        .{ .page = "[a]: <b\n", .want = "" },
        .{ .page = "[a]: <b>x\n", .want = "" },
        .{ .page = "[a]: b c\n", .want = "" },
        .{ .page = "[a]: b \"t\n", .want = "" },
        .{ .page = "[a]: b \"\n", .want = "" },
        .{ .page = "[a]: b (t\n", .want = "" },
        .{ .page = "[^a]: b\n", .want = "" }, // a footnote
        .{ .page = "[]: b\n", .want = "" },
        .{ .page = "[a[b]: c\n", .want = "" },
        .{ .page = "[a\\\n", .want = "" },
        .{ .page = "[a\n", .want = "" },
        .{ .page = "[a]\n", .want = "" },
        .{ .page = "[\n", .want = "" }, // a bracket and nothing else
        .{ .page = "[a] b\n", .want = "" },
        .{ .page = "[a]:\n b\n", .want = "" }, // the destination on the next line
    });
}

test "inline links and images" {
    try expectCases(&.{
        .{ .page = "[a](b\\)c)\n", .want = "l 1 inline_link b)c\n" }, // the escape is taken off
        .{ .page = "[a]()\n[b](<>)\n[c](d)\n", .want = "l 3 inline_link d\n" }, // an empty destination is no link to check
        .{ .page = "[a [b] c](d)\n", .want = "l 1 inline_link d\n" },
        .{ .page = "[a [b](c) d](e)\n", .want = "l 1 inline_link c\n" }, // links do not nest
        .{ .page = "![a](b)\n", .want = "l 1 image b\n" },
        .{ .page = "[![a](b)](c)\n", .want = "l 1 image b\nl 1 inline_link c\n" }, // an image in a link
        .{ .page = "[a](\nb)\n", .want = "l 2 inline_link b\n" }, // the line the destination starts on
        .{ .page = "[a\nb](c)\n", .want = "l 2 inline_link c\n" },
        .{ .page = "[a](b \"t\")\n", .want = "l 1 inline_link b\n" },
        .{ .page = "[a](b\n", .want = "" },
        .{ .page = "a]b\n", .want = "" },
        .{ .page = "x [a]\n", .want = "" },
        .{ .page = "[a]b\n", .want = "" },
        .{ .page = "\\[a](b)\n", .want = "" },
        .{ .page = "a\\\n", .want = "" },
        .{ .page = "`[a](b)` [c](d)\n", .want = "l 1 inline_link d\n" },
        .{ .page = "` [a](b)\n", .want = "l 1 inline_link b\n" }, // a backtick with no closer is text
    });
}

test "autolinks" {
    try expectCases(&.{
        .{ .page = "<https://example.com/x>\n", .want = "l 1 autolink https://example.com/x\n" },
        .{ .page = "x\n<mailto:a@b.c>\n", .want = "l 2 autolink mailto:a@b.c\n" },
        .{ .page = "[<https://example.com/x>](d)\n", .want = "l 1 autolink https://example.com/x\nl 1 inline_link d\n" },
        .{ .page = "a < b <c> <ab:c d> <ab:c<d> <ab:cd\n", .want = "" },
    });
}

test "bare links: starts, ends and what is no link" {
    try expectCases(&.{
        .{ .page = "https://example.com\n", .want = "l 1 bare https://example.com\n" },
        .{ .page = "see http://example.org/a and www.example.com/b\n", .want = "l 1 bare http://example.org/a\nl 1 bare www.example.com/b\n" },
        .{ .page = "HTTPS://EXAMPLE.COM/X WwW.Example.com\n", .want = "l 1 bare HTTPS://EXAMPLE.COM/X\nl 1 bare WwW.Example.com\n" },
        .{
            .page = "*https://a.example.com* _https://b.example.com_ ~https://c.example.com~ (https://d.example.com)\n",
            .want = "l 1 bare https://a.example.com\nl 1 bare https://b.example.com\nl 1 bare https://c.example.com\n" ++
                "l 1 bare https://d.example.com\n",
        },
        .{
            .page = "x\nhttps://example.com/n\ty\thttps://example.com/t\n",
            .want = "l 2 bare https://example.com/n\nl 2 bare https://example.com/t\n",
        },
        .{ .page = "xhttps://example.com a/https://example.com\n", .want = "" }, // not after a letter or a slash
        .{ .page = "x htt www\n", .want = "" },
        .{ .page = "https://example.com/a?!.,:*_~'\"\n", .want = "l 1 bare https://example.com/a\n" },
        .{ .page = "https://example.com/a(b)\n", .want = "l 1 bare https://example.com/a(b)\n" },
        .{ .page = "(https://example.com/a(b))\n", .want = "l 1 bare https://example.com/a(b)\n" }, // the unbalanced `)` is not part of it
        .{ .page = "https://example.com/a))\n", .want = "l 1 bare https://example.com/a\n" },
        .{ .page = "https://example.com/a&amp;\n", .want = "l 1 bare https://example.com/a\n" }, // a trailing reference is not
        .{ .page = "https://example.com/a&amp;.\n", .want = "l 1 bare https://example.com/a\n" },
        .{ .page = "https://example.com/a&;\n", .want = "l 1 bare https://example.com/a&;\n" },
        .{ .page = "https://example.com/a&x-y;\n", .want = "l 1 bare https://example.com/a&x-y;\n" },
        .{ .page = "https://example.com/a;\n", .want = "l 1 bare https://example.com/a;\n" },
        .{ .page = "https://localhost/x.y https://localhost?a.b https://localhost#a.b\n", .want = "" }, // a domain needs a `.`
        .{ .page = "www. https://.\n", .want = "" },
        .{ .page = "https://exa!mple.com/x\n", .want = "" },
        .{ .page = "https://my-site_1.example.com/p\n", .want = "l 1 bare https://my-site_1.example.com/p\n" },
        .{ .page = "https://ex\u{e4}mple.com/x\n", .want = "l 1 bare https://ex\u{e4}mple.com/x\n" },
        .{ .page = "[https://example.com/a](d) [e] https://example.com/f\n", .want = "l 1 inline_link d\nl 1 bare https://example.com/f\n" },
        .{ .page = "https://example.com/a<b>\n", .want = "l 1 bare https://example.com/a\n" },
        .{ .page = "# see https://example.com/h\n", .want = "h 1 see https://example.com/h\nl 1 bare https://example.com/h\n" },
        .{ .page = "[a](https://example.com/b)\n", .want = "l 1 inline_link https://example.com/b\n" }, // read once, as a link
        .{ .page = "<https://example.com/a>\n", .want = "l 1 autolink https://example.com/a\n" },
        .{ .page = "[a](b) https://example.com/c\n", .want = "l 1 inline_link b\nl 1 bare https://example.com/c\n" },
        .{ .page = "[a] https://example.com/c\n", .want = "l 1 bare https://example.com/c\n" },
    });
}

const alloc_page =
    "# Title [t](a.md)\n" ++
    "\n" ++
    "- ```\n" ++
    "\tx\n" ++
    "  ```\n" ++
    "\n" ++
    "<!-- c\n" ++
    "[x](y)\n" ++
    "-->\n" ++
    "[r]: d\\(e \"t\"\n" ++
    "Sub [u](v\\)w) https://example.com/z\n" ++
    "---\n" ++
    "> [q](w)\n" ++
    "<https://example.com/auto>\n" ++
    "\n" ++
    "- item [i](j)\n";

const alloc_want =
    "h 1 Title [t](a.md)\n" ++
    "h 11 Sub [u](v\\)w) https://example.com/z\n" ++
    "l 1 inline_link a.md\n" ++
    "l 10 reference d(e\n" ++
    "l 11 inline_link v)w\n" ++
    "l 11 bare https://example.com/z\n" ++
    "l 13 inline_link w\n" ++
    "l 14 autolink https://example.com/auto\n" ++
    "l 16 inline_link j\n";

test "a page that reaches every allocation reads the same whole" {
    try expectPage(alloc_page, alloc_want);
}

/// Reads `page` with the n-th allocation failing, for every n until the read succeeds: each failure is returned as OutOfMemory, and the
/// read that succeeds gives `want`. No allocation may grow in place (`resize_fail_index = 0`: the arena would extend its last allocation
/// without a new one), so each time a list grows it allocates, and that allocation is one the loop fails.
fn everyAllocationFails(page: []const u8, want: []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (scan.read(failing.allocator(), page)) |p| {
            try t.expectEqualStrings(want, try render(arena.allocator(), p));
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(alloc_page, alloc_want);
    // The first allocation of each list and of each paragraph, where the block that makes it is the page's first of its kind: a setext
    // heading, a paragraph ended by an ATX heading, a thematic break and a list item, and a list item that starts the first paragraph.
    try everyAllocationFails("T\n=\n", "h 1 T\n");
    try everyAllocationFails("x\n# h\n", "h 2 h\n");
    try everyAllocationFails("x\n***\n", "");
    try everyAllocationFails("x\n- y\n", "");
    try everyAllocationFails("- y\n", "");
    // A paragraph long enough that its list of lines grows past its first capacity, and a bare link and an autolink that are the page's
    // first link.
    try everyAllocationFails("a\nb\nc\nd\ne\nf\ng\nh\ni\n", "");
    try everyAllocationFails("https://example.com/x\n", "l 1 bare https://example.com/x\n");
    try everyAllocationFails("<https://example.com/x>\n", "l 1 autolink https://example.com/x\n");
}

test "the page offsets of a destination: in a heading, a quote, a list item, a later line, after a comment, past CRLF lines, bracketed" {
    const page = "# T [h](a.md)\r\n\r\n> x\n> y [q](b\\_c.md)\n\n- i\n  j <!-- c --> [l](<d e.md>)\n\n[r]: ../f.md \"t\"\n<https://x.org/y> www.z.org\n";
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try scan.read(a, page);
    const want = [_][]const u8{ "a.md", "b\\_c.md", "d e.md", "../f.md", "https://x.org/y", "www.z.org" };
    try t.expectEqual(want.len, got.links.len);
    for (got.links, want) |l, w| try t.expectEqualStrings(w, page[l.at..l.end]);
    try t.expectEqual(@as(usize, 8), got.links[0].at);
    try t.expectEqual(@as(u32, 4), got.links[1].line);
}
