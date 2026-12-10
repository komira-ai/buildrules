//! fence.zig: where the fences of a page are, their lines, info strings and text, held to hand-written lists of what cmark-gfm finds
//! (cmark-gfm itself is the differential of tools/docs/docsite/src/fences_cmark_test.zig).
//!
//! An expectation is written in the corpus format (testdata/corpus/README.md): `fence <line> <info>` per block (`fence <line>` when
//! the info string is empty), then each line of its text after `|`.

const std = @import("std");
const fence = @import("fence.zig");
const t = std.testing;

/// `fs` in the corpus format.
fn render(a: std.mem.Allocator, fs: []const fence.Fence) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (fs) |f| {
        try out.print(a, "fence {d}", .{f.line});
        if (f.info.len > 0) try out.print(a, " {s}", .{f.info});
        try out.append(a, '\n');
        for (f.body) |l| try out.print(a, "|{s}\n", .{l.text});
    }
    return out.items;
}

fn expectFences(page: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(want, try render(a, try fence.find(a, page)));
}

const Case = struct { page: []const u8, want: []const u8 };

// Each page's expectation is what CommonMark (cmark-gfm) makes of it, written by hand; the comment says why.
const cases = [_]Case{
    // Fences and info strings.
    .{ .page = "```sh\nx\n```\n", .want = "fence 1 sh\n|x\n" },
    .{ .page = "```   sh  \t\nx\n```\n", .want = "fence 1 sh\n|x\n" }, // whitespace around the info string is not part of it
    .{ .page = "```   \nx\n```\n", .want = "fence 1\n|x\n" },
    .{ .page = "``x\n", .want = "" }, // two backticks are no fence
    .{ .page = "``` a`b\nx\n```\n", .want = "fence 3\n" }, // a backtick in a backtick info string: text, and the bare ``` opens a fence
    .{ .page = "~~~ a`b\nx\n~~~\n", .want = "fence 1 a`b\n|x\n" }, // a tilde fence's info string may hold one
    .{ .page = "````\n```\n````\n", .want = "fence 1\n|```\n" }, // a shorter run does not close
    .{ .page = "```\n``` x\n```\n", .want = "fence 1\n|``` x\n" }, // nor a run with text after it
    .{ .page = "```\nx\n```\t \n", .want = "fence 1\n|x\n" }, // spaces and tabs after the closing run are allowed
    .{ .page = "~~~\nx\n```\n~~~~\n", .want = "fence 1\n|x\n|```\n" }, // only the same character closes
    .{ .page = "```\n    ```\n```\n", .want = "fence 1\n|    ```\n" }, // a run indented four columns does not close
    .{ .page = "```\n\nx\n```\n", .want = "fence 1\n|\n|x\n" },
    .{ .page = " ```\n  x\ny\n ```\n", .want = "fence 1\n| x\n|y\n" }, // each line loses the opening fence's indentation, at most
    .{ .page = "```\nx\n", .want = "fence 1\n|x\n" }, // open to the end of the page
    .{ .page = "```", .want = "fence 1\n" }, // the last line has no line ending
    // Tabs: four columns to a tab stop; a tab a prefix takes in part leaves its other columns as spaces.
    .{ .page = "-\t```\n\tx\n\t```\n", .want = "fence 1\n|x\n" },
    .{ .page = "- ```\n\tx\n  ```\n", .want = "fence 1\n|  x\n" },
    .{ .page = "> ```\n>\tx\n> ```\n", .want = "fence 1\n|  x\n" },
    .{ .page = "\t```\n", .want = "" }, // a tab is four columns: indented code
    // A fence after a tab its container took part of is indented one byte (cmark-gfm's count), so its lines lose one column only.
    .{ .page = "- a\n\n\t```\n\tx\n\t```\n", .want = "fence 3\n| x\n" },
    .{ .page = ">\t```\n>\t  x\n>\t```\n", .want = "fence 1\n|   x\n" },
    // Block quotes.
    .{ .page = "> ```sh\n> x\n> ```\n", .want = "fence 1 sh\n|x\n" },
    .{ .page = " > ```\n>x\n>```\n", .want = "fence 1\n|x\n" },
    .{ .page = "> ```\n>\n> ```\n", .want = "fence 1\n|\n" },
    .{ .page = "> > ```\n> > x\n> > ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "> ```\n> x\ny\n```\n", .want = "fence 1\n|x\nfence 4\n" }, // the quote ends, and its fence with it
    .{ .page = "> ```\n    > x\n", .want = "fence 1\n" }, // a `>` indented four columns is no quote marker
    // List items: bullets, ordered markers, widths.
    .{ .page = "- ```\n  x\n  ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "+ ```\n  x\n  ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "* ```\n  x\n  ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "1. ```\n   x\n   ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "10) ```\n    x\n    ```\n", .want = "fence 1\n|x\n" },
    .{ .page = "1234567890. ```\n", .want = "" }, // ten digits are no marker
    .{ .page = "-\x00\n    ```\n    x\n    ```\n", .want = "" }, // a NUL byte after a marker is text: no item, so the fence is a lazy line
    .{ .page = "- \x00\n    ```\n    x\n    ```\n", .want = "fence 2\n|x\n" },
    .{ .page = "12\n```\n", .want = "fence 2\n" },
    .{ .page = "12x ```\n", .want = "" },
    .{ .page = "-x\n```\n", .want = "fence 2\n" },
    .{ .page = "-     ```\n", .want = "" }, // five spaces after the marker: the text starts after one, indented code
    .{ .page = "- ```\n x\n```\n", .want = "fence 1\nfence 3\n" }, // a line indented less than the item's text ends it
    .{ .page = "-\n  ```\n  x\n  ```\n", .want = "fence 2\n|x\n" }, // an item whose first line is its marker alone
    .{ .page = "-\n\n  ```\n", .want = "fence 3\n" }, // ends at a blank line
    .{ .page = "-\n  - ```\n\n    x\n    ```\n", .want = "fence 2\n|\n|x\n" }, // unless something opened in it
    .{ .page = "- a\n\n  ```\n  x\n\n    y\n  ```\n", .want = "fence 3\n|x\n|\n|  y\n" },
    .{ .page = "- ```\n    \n  ```\n", .want = "fence 1\n|  \n" }, // a blank line keeps the columns past the item's width
    // What may interrupt a paragraph.
    .{ .page = "a\n2. ```\n", .want = "" }, // an ordered item that does not start at 1 may not
    .{ .page = "a\n1. ```\n   x\n   ```\n", .want = "fence 2\n|x\n" },
    .{ .page = "a\n- ```\n  x\n  ```\n", .want = "fence 2\n|x\n" },
    .{ .page = "a\n*\n```\nx\n```\n", .want = "fence 3\n|x\n" }, // an empty item may not
    .{ .page = "a\n```\n```\n", .want = "fence 2\n" }, // a fence may
    // Lazy lines: a paragraph continues past its containers; a fence does not.
    .{ .page = "> a\nb\n```\nx\n```\n", .want = "fence 3\n|x\n" },
    .{ .page = "- a\nb\n  ```\n  x\n  ```\n", .want = "fence 3\n|x\n" },
    .{ .page = "> a\n    ```\n", .want = "" },
    .{ .page = "> a\n---\n```\n```\n", .want = "fence 3\n" }, // no setext underline on a lazy line: a break, which ends the quote
    // HTML blocks: a fence line inside one is HTML.
    .{ .page = "<pre>\n```\nx\n</pre>\n```\ny\n```\n", .want = "fence 5\n|y\n" },
    .{ .page = "<script>\n```\n</script>\n```\n```\n", .want = "fence 4\n" },
    .{ .page = "<STYLE type=x>\n```\n</style>\n```\n```\n", .want = "fence 4\n" },
    .{ .page = "<pre>x</pre>\n```\n```\n", .want = "fence 2\n" }, // ends on its first line
    .{ .page = "<pre\n```\n", .want = "" },
    .{ .page = "<pre\t\n```\n", .want = "" },
    .{ .page = "<!-- a\n```\n-->\n```\nx\n```\n", .want = "fence 4\n|x\n" },
    .{ .page = "<!-- a -->\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<!--\n\n```\n-->\n```\n```\n", .want = "fence 5\n" }, // a blank line does not end kinds 1 to 5
    .{ .page = "<?php\n```\n?>\n```\n```\n", .want = "fence 4\n" },
    .{ .page = "<!DOCTYPE html\n```\n>\n```\n```\n", .want = "fence 4\n" },
    .{ .page = "<![CDATA[\n```\n]]>\n```\n```\n", .want = "fence 4\n" },
    .{ .page = "<!x\n```\n```\n", .want = "fence 2\n" }, // `<!` then a lower-case letter: no HTML block (CommonMark 0.29)
    .{ .page = "<\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<div>\n```\nx\n```\n\n```\ny\n```\n", .want = "fence 6\n|y\n" }, // kind 6 ends at a blank line
    .{ .page = "</div>\n```\n", .want = "" },
    .{ .page = "<div/>\n```\n", .want = "" },
    .{ .page = "<DIV class=x>\n```\n", .want = "" },
    .{ .page = "<div\n```\n", .want = "" },
    .{ .page = "> <div>\n> ```\n```\nx\n```\n", .want = "fence 3\n|x\n" }, // ends with its container
    .{ .page = "<span>\n```\n```\n", .want = "" }, // kind 7: a whole tag alone on its line
    .{ .page = "<divx>\n```\n```\n", .want = "" },
    .{ .page = "<prex>\n```\n```\n", .want = "" },
    .{ .page = "a\n<span>\n```\nx\n```\n", .want = "fence 3\n|x\n" }, // kind 7 cannot interrupt a paragraph
    .{ .page = "> a\n<span>\n```\nx\n```\n", .want = "fence 3\n|x\n" }, // nor start on a lazy line
    .{ .page = "<a href=\"x\" title='y' data-x=z checked _u :v>\n```\n", .want = "" },
    .{ .page = "<a b = c/>\n```\n", .want = "" },
    .{ .page = "</a >  \n```\n", .want = "" },
    .{ .page = "<a b='x>\n```\n```\n", .want = "fence 2\n" }, // not a tag: a quote never closed
    .{ .page = "<a b=>\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<a b=\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<a b=c\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<a =x>\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "</a x>\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<a> x\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<1>\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "</>\n```\n```\n", .want = "fence 2\n" },
    .{ .page = "<my-el a_b.c:d-e=\"1\" :f _g>\n```\nx\n```\n\n```\ny\n```\n", .want = "fence 6\n|y\n" }, // `-` in a tag name; `_ . : -` in attribute names
    .{ .page = "</\n```\nx\n```\n", .want = "fence 2\n|x\n" }, // the line ends where a tag name would start
    .{ .page = "<\n```\nx\n```\n", .want = "fence 2\n|x\n" },
    .{ .page = "<a \n```\nx\n```\n", .want = "fence 2\n|x\n" }, // or where an attribute name would
    .{ .page = "<a b \n```\nx\n```\n", .want = "fence 2\n|x\n" },
    .{ .page = "<ab\n```\nx\n```\n", .want = "fence 2\n|x\n" }, // a tag name, an attribute name, each up to the end of the line
    .{ .page = "<a-\n```\nx\n```\n", .want = "fence 2\n|x\n" },
    .{ .page = "<a bc\n```\nx\n```\n", .want = "fence 2\n|x\n" },
    .{ .page = "<a b-\n```\nx\n```\n", .want = "fence 2\n|x\n" },
    .{ .page = "<h1x a1 b2-c>\n```\nx\n```\n\n```\ny\n```\n", .want = "fence 6\n|y\n" }, // digits after the first byte of a name
    // Headings and thematic breaks end a paragraph.
    .{ .page = "a\n---\n```\n```\n", .want = "fence 3\n" },
    .{ .page = "a\n---\t\n```sh\nx\n```\n", .want = "fence 3 sh\n|x\n" }, // spaces and tabs may follow an underline
    .{ .page = "a\n===\t\n\n***\t\n```sh\nx\n```\n", .want = "fence 5 sh\n|x\n" }, // and a thematic break
    .{ .page = "a\n===\n<span>\n```\n```\n", .want = "" }, // the heading ended the paragraph, so kind 7 may start
    .{ .page = "a\n= =\n<span>\n```\n```\n", .want = "fence 4\n" }, // no underline: still the paragraph
    .{ .page = "---\n<span>\n```\n```\n", .want = "" },
    .{ .page = "___\n<span>\n```\n", .want = "" },
    .{ .page = "* * *\n<span>\n```\n", .want = "" },
    .{ .page = "-\t-\t-\n<span>\n```\n", .want = "" },
    .{ .page = "**\n<span>\n```\n```\n", .want = "fence 3\n" },
    .{ .page = "- - x\n```\n", .want = "fence 2\n" },
    .{ .page = "# h\n<span>\n```\n", .want = "" },
    .{ .page = "#\th\n<span>\n```\n", .want = "" },
    .{ .page = "#\n<span>\n```\n", .want = "" },
    .{ .page = "####### h\n<span>\n```\n```\n", .want = "fence 3\n" },
    .{ .page = "#h\n<span>\n```\n```\n", .want = "fence 3\n" },
    // Indented code holds no fence.
    .{ .page = "    ```\n    x\n", .want = "" },
    .{ .page = "a\n    ```\n", .want = "" },
    .{ .page = "    x\n\n    ```\n```\ny\n```\n", .want = "fence 4\n|y\n" },
    .{ .page = "- a\n\n      code\n```\n```\n", .want = "fence 4\n" },
};

test "every case reads as CommonMark reads it" {
    for (cases) |c| try expectFences(c.page, c.want);
}

test "fence_in_list_and_quote_found" {
    // Each fence sits in a container: a bullet, an ordered item, a quote, a quote in an item, an item in a quote. A reader that knows
    // no container finds the one in `> - ```` nowhere and gives the others their prefixes as text.
    try expectFences(
        "- ```sh\n  in a bullet\n  ```\n" ++
            "1. step\n\n   ```sh\n   in an ordered item\n   ```\n" ++
            "\n> ```sh\n> in a quote\n> ```\n" ++
            "\n- > ```sh\n  > in a quote in an item\n  > ```\n" ++
            "\n> - ```sh\n>   in an item in a quote\n>   ```\n",
        "fence 1 sh\n|in a bullet\n" ++
            "fence 6 sh\n|in an ordered item\n" ++
            "fence 10 sh\n|in a quote\n" ++
            "fence 14 sh\n|in a quote in an item\n" ++
            "fence 18 sh\n|in an item in a quote\n",
    );
}

test "line_of_fence_is_page_line" {
    // Lines end in "\n", "\r\n" or a lone "\r", and a final line ending starts no line: each fence's line is the line an editor shows.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try fence.find(a, "# t\r\n\r\n```sh\r\nx\r\n```\r\ntext\r> ```\r> y\r> ```\n\n- ```\n  z\n  ```\r\n```");
    try t.expectEqual(@as(usize, 4), fs.len);
    const want = [_]struct { line: usize, close: ?usize, body: usize }{
        .{ .line = 3, .close = 5, .body = 4 },
        .{ .line = 7, .close = 9, .body = 8 },
        .{ .line = 11, .close = 13, .body = 12 },
        .{ .line = 14, .close = null, .body = 0 },
    };
    for (fs, want) |f, w| {
        try t.expectEqual(w.line, f.line);
        try t.expectEqual(w.close, f.close_line);
        if (w.body == 0) {
            try t.expectEqual(@as(usize, 0), f.body.len);
        } else {
            try t.expectEqual(w.body, f.body[0].number);
        }
    }
}

test "after names the block whose closing fence is the last line that is not blank" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = try fence.find(arena.allocator(), "```\n```\n\n```\n```\nx\n```\n```\n> ```\n> ```\n>\n> ```\n> ```\n");
    // A blank line between is no line between; `x` is one; a quote's prefix alone (`>`) is a blank line in it.
    const want = [_]?usize{ null, 0, null, 2, 3 };
    try t.expectEqual(want.len, fs.len);
    for (fs, want) |f, w| try t.expectEqual(w, f.after);
}

test "the info string and the text are the page's bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const page = "```shell  ignore (a reason here)\nx\n```\n";
    const fs = try fence.find(arena.allocator(), page);
    try t.expectEqualStrings("shell  ignore (a reason here)", fs[0].info);
    try t.expectEqual(@intFromPtr(page.ptr) + 3, @intFromPtr(fs[0].info.ptr));
    try t.expectEqual(@intFromPtr(page.ptr) + 33, @intFromPtr(fs[0].body[0].text.ptr));
}

test "isSpace and strip are CommonMark's whitespace" {
    for (" \t\n\x0b\x0c\r") |c| try t.expect(fence.isSpace(c));
    for ("a\x00\x08\x0e") |c| try t.expect(!fence.isSpace(c));
    try t.expectEqualStrings("a b", fence.strip(" \t a b \x0c\r"));
    try t.expectEqualStrings("", fence.strip("  \t "));
}

/// The comments of `page` as findAll gives them: `comment <line> <closing line, or - when none>`, then each of its lines after `|`.
fn renderComments(a: std.mem.Allocator, page: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for ((try fence.findAll(a, page)).comments) |c| {
        try out.print(a, "comment {d} ", .{c.line});
        if (c.close_line) |l| try out.print(a, "{d}\n", .{l}) else try out.appendSlice(a, "-\n");
        for (c.lines) |l| try out.print(a, "|{s}\n", .{l.text});
    }
    return out.items;
}

test "findAll: each HTML comment block where CommonMark has one, its closing line, and its lines without their containers" {
    const comments = [_]Case{
        .{ .page = "<!-- a --> <!-- b -->\n", .want = "comment 1 1\n|<!-- a --> <!-- b -->\n" },
        .{ .page = "text\n<!-- a\nb\n-->\nafter\n", .want = "comment 2 4\n|<!-- a\n|b\n|-->\n" }, // a comment interrupts a paragraph
        .{ .page = "   <!-- x\n\n-->\n", .want = "comment 1 3\n|<!-- x\n|\n|-->\n" }, // three spaces in, and a blank line inside
        .{ .page = "    <!-- x -->\n", .want = "" }, // four spaces in: indented code
        .{ .page = "```\n<!-- x -->\n```\n", .want = "" }, // in a fence: code
        .{ .page = "<div>\n<!-- x -->\n</div>\n", .want = "" }, // inside another HTML block: part of it
        .{ .page = "> <!-- a\n> b -->\n", .want = "comment 1 2\n|<!-- a\n|b -->\n" }, // in a quote, its prefixes taken
        .{ .page = "> <!-- a\nb\n", .want = "comment 1 -\n|<!-- a\n" }, // the quote ends: no lazy line for HTML
        .{ .page = "- <!-- a\n\tb\n", .want = "comment 1 -\n|<!-- a\n|  b\n" }, // a tab the item takes in part; the page ends
        .{ .page = "<!-- a\nb", .want = "comment 1 -\n|<!-- a\n|b\n" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (comments) |c| {
        t.expectEqualStrings(c.want, try renderComments(arena.allocator(), c.page)) catch |e| {
            std.debug.print("page {s}\n", .{c.page});
            return e;
        };
    }
    // The fences findAll gives are find's.
    const page = "<!-- a -->\n```sh\nx\n```\n";
    try t.expectEqualStrings(try render(arena.allocator(), try fence.find(arena.allocator(), page)), try render(arena.allocator(), (try fence.findAll(arena.allocator(), page)).fences));
}

test "every allocation that fails is returned as OutOfMemory" {
    // Pages whose first container is a quote, then an item; a text line with a tab taken in part; a last line without a line ending.
    // Allocation n fails, for each n until the page is read with no failure; the failing allocator sits over a fresh arena, so every
    // allocation reaches it (under an arena most would be served from a block the arena already holds).
    for ([_][]const u8{
        "> ```\n>\tx\n> ```\n",
        "- ```\n\tx\n  ```\n",
        "a\n```",
        "- <!-- a\n\tb\n-->\n<!-- c\n",
        "<!-- a\nb\nc\nd\ne\nf\ng\nh\n-->\n",
    }) |page| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (fence.findAll(failing.allocator(), page)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

// ---- the differential --------------------------------------------------------------------------------------------------------------

const corpus = [_][]const u8{
    "01_quickstart",      "02_list_steps",        "03_quotes",          "04_html_comment",  "05_details",
    "06_indented_code",   "07_longer_fences",     "08_indent_dedent",   "09_info_strings",  "10_not_fences",
    "11_unclosed",        "12_closing_variants",  "13_nested_lists",    "14_list_in_quote", "15_lazy_lines",
    "16_blank_lines",     "17_breaks_and_headings", "18_tables",        "19_outputs",       "20_tabs",
};

test "fences_equal_cmark_gfm_code_blocks" {
    // The fenced code blocks of each corpus page, as cmark-gfm renders them, are written by hand beside it (testdata/corpus/*.blocks):
    // a block this reader misses would be shown on the site and never run; a block it finds that cmark-gfm does not would run and
    // never be shown. Either fails here, by page.
    inline for (corpus) |name| {
        const page = @embedFile("testdata/corpus/" ++ name ++ ".md");
        const want = @embedFile("testdata/corpus/" ++ name ++ ".blocks");
        expectFences(page, want) catch |e| {
            std.debug.print("corpus page {s}\n", .{name});
            return e;
        };
    }
}
