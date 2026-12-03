//! pages.zig: page-h1, page-front-matter and page-raw-html line by line (fences, indented code, code spans, comments, escapes), the
//! exact message of each, findCopy over wrapped lines, runnable, lineCount, and every allocation failing.

const std = @import("std");
const pages = @import("pages.zig");
const schema = @import("schema.zig");
const t = std.testing;

/// The refusals of the page `text`, a line `<line> <code>` each, in the order found.
fn expectChecked(text: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: schema.Found = .{ .arena = a };
    try pages.check(&f, "docs/p.md", text);
    var out: std.ArrayList(u8) = .empty;
    for (f.list.items) |r| {
        try t.expectEqualStrings("docs/p.md", r.file);
        try out.print(a, "{d} {s}\n", .{ r.line, r.code });
    }
    try t.expectEqualStrings(want, out.items);
}

/// The one refusal of `text`, by its exact message.
fn expectMessage(text: []const u8, line: u32, code: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: schema.Found = .{ .arena = arena.allocator() };
    try pages.check(&f, "docs/p.md", text);
    try t.expectEqual(@as(usize, 1), f.list.items.len);
    const r = f.list.items[0];
    try t.expectEqual(line, r.line);
    try t.expectEqualStrings(code, r.code);
    try t.expectEqualStrings(message, r.message);
}

test "a clean page: one H1 on line 1, Markdown, and only the HTML a page may hold" {
    try expectChecked(
        \\# Title
        \\
        \\Text with `<div>` in a span, <br>, <BR/>, <kbd>Ctrl</kbd> and <details><summary>More</summary></details>.
        \\A link <https://example.org/a> and an address <a@host> are no tags; nor are < div>, <1a>, </> and a lone <
        \\An escaped \<div> is text. ``a ` <div> b`` is a span of two backticks, and a backtick that opens none is text: `
        \\<!-- a <div> inside a comment -->
        \\## A heading of level 2
        \\#Not a heading
        \\
    , "");
    // A run of two backticks closed by none: text; the run of one after it opens a span that the last backtick closes.
    try expectChecked("# T\n``a` <div>`\n", "");
    // A heading `#` with nothing after it, three spaces in, and a page with CR LF line ends.
    try expectChecked("   #\r\nText\r\n", "");
    // A tab after the `#`.
    try expectChecked("#\tTitle\n", "");
}

test "page-h1: line 1 not an H1, an H1 after it, an H1 underlined with =" {
    try expectChecked("", "1 page-h1\n");
    try expectChecked("Text\n# Late\n", "2 page-h1\n1 page-h1\n");
    try expectChecked("## Two\n", "1 page-h1\n");
    try expectChecked("#Title\n", "1 page-h1\n");
    // Four spaces in, line 1 is an indented code block, not a heading.
    try expectChecked("    # Code\n", "1 page-h1\n");
    try expectChecked("# T\n\nPara\n===\n", "3 page-h1\n");
    // The underline names the first line of its paragraph.
    try expectChecked("# T\n\nA\nB\n  ==  \n", "3 page-h1\n");
    // A line of `=` after a blank line, a heading or code underlines nothing.
    try expectChecked("# T\n===\n\n===\n```\nx\n```\n===\n", "");
    // A title underlined on line 1 is refused once; `=` under a heading of another level, or under seven `#`, which are text.
    try expectChecked("Title\n===\n", "1 page-h1\n");
    try expectChecked("## Two\n===\n", "1 page-h1\n");
    try expectChecked("# T\n####### x\n===\n", "2 page-h1\n");
    // `=` with text after it is a paragraph line, not an underline.
    try expectChecked("# T\n\nA\n== b\n", "");
}

test "page-front-matter: refused once, and the first H1 after it taken as the page's" {
    try expectChecked("---\ntitle: x\n---\n# T\n", "1 page-front-matter\n");
    try expectChecked("+++\na = 1\n+++\n# T\n# U\n", "1 page-front-matter\n5 page-h1\n");
    try expectChecked("---\nx\n---\nText\n", "1 page-front-matter\n");
    try expectChecked("---\nx: <div>\n", "1 page-front-matter\n");
    // Not on line 1, `---` is Markdown.
    try expectChecked("# T\n\n---\n", "");
}

test "code is not checked: fences of either kind and any length, and indented blocks" {
    try expectChecked(
        \\# T
        \\```sh
        \\# not a heading
        \\
        \\    ``` four spaces in closes nothing
        \\<div>
        \\```
        \\~~~~
        \\```
        \\<div>
        \\~~~
        \\~~~~
        \\   ```
        \\<div>
        \\``` x
        \\```
        \\
    , "");
    // An info string with a backtick opens no fence: the line is text, and its unclosed backticks are text too.
    try expectChecked("# T\n``` a`b <div>\n", "2 page-raw-html\n");
    // Four spaces in after a blank line: an indented block, across blank lines, also with a tab.
    try expectChecked("# T\n\n    <div>\n\n    <p>\n\t<span>\nText\n", "");
    try expectChecked("# T\n\n    ```\n    <div>\n", "");
    // Four spaces in right after a heading or a fenced block is an indented block too.
    try expectChecked("# T\n    <b>\n```\n```\n    <i>\n", "");
    // Four spaces in right after a paragraph line continues the paragraph.
    try expectChecked("# T\nPara\n    <div>\n", "3 page-raw-html\n");
}

test "page-raw-html: each tag outside spans and comments, closing tags too, a tag running past the line" {
    try expectChecked("# T <b>x</b>\n", "1 page-raw-html\n1 page-raw-html\n");
    try expectChecked("# T\n<div class=\"x\">a</div> <img src=x/> <a\n", "2 page-raw-html\n2 page-raw-html\n2 page-raw-html\n2 page-raw-html\n");
    try expectChecked("# T\n`<div>\n", "2 page-raw-html\n");
    try expectChecked("# T\n<!-- start\n# not an H1\n<div>\nend --> <span>\n", "5 page-raw-html\n");
    try expectChecked("# T\n<!-- x --> <b> <!-- y\n", "2 page-raw-html\n");
}

test "the message of each refusal" {
    try expectMessage("Text\n", 1, "page-h1", "line 1 is not an H1 (`# ` and the title); a page starts with its one H1");
    try expectMessage("# T\n# U\n", 2, "page-h1", "an H1 after line 1; a page has one H1, on line 1");
    try expectMessage("# T\n\nU\n=\n", 3, "page-h1", "an H1 underlined with `=`; a page has one H1, `# ` on line 1");
    try expectMessage("---\n---\n# T\n", 1, "page-front-matter", "the page starts with front matter (`---`); what a page says about " ++
        "itself is in docs.toml");
    try expectMessage("# T <div>\n", 1, "page-raw-html", "raw HTML `<div>`; a page is Markdown, with no HTML but comments, `details`, " ++
        "`summary`, `br` and `kbd`");
}

test "runnable: a fenced block of a language that runs" {
    try t.expect(!pages.runnable(""));
    try t.expect(pages.runnable("# T\n```sh\necho\n```\n"));
    try t.expect(pages.runnable("~~~ toml {file=x}\na = 1\n~~~\n"));
    try t.expect(!pages.runnable("```\nx\n```\n"));
    try t.expect(!pages.runnable("```text\n```\n```output\n```\n```message\n```\n```diagram\n```\n"));
    // A fence inside a block is the block's text.
    try t.expect(!pages.runnable("````text\n```sh\n````\n"));
    // An indented fence is code, not a fence.
    try t.expect(!pages.runnable("# T\n\n    ```sh\n"));
}

test "lineCount" {
    try t.expectEqual(@as(usize, 0), pages.lineCount(""));
    try t.expectEqual(@as(usize, 1), pages.lineCount("a"));
    try t.expectEqual(@as(usize, 1), pages.lineCount("a\n"));
    try t.expectEqual(@as(usize, 2), pages.lineCount("a\nb"));
    try t.expectEqual(@as(usize, 2), pages.lineCount("a\r\n\r\n"));
}

test "findCopy: the line a copy starts on, white space compared as one space" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(?u32, 2), try pages.findCopy(a, "a\nb c\n", "b c"));
    try t.expectEqual(@as(?u32, 3), try pages.findCopy(a, "# T\n\n  An object\n  store with  an API.\n", "An object store with an API."));
    try t.expectEqual(@as(?u32, 1), try pages.findCopy(a, "x  An\tobject\r\n", "An  object"));
    try t.expectEqual(@as(?u32, null), try pages.findCopy(a, "# T\nAn object store.\n", "An object store with an API."));
    try t.expectEqual(@as(?u32, null), try pages.findCopy(a, "", "x"));
}

test "every allocation that fails is returned as OutOfMemory" {
    const page = "Text <div>\n# Late\n<!-- a\n--> <b>\n\nA\n=\n";
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var f: schema.Found = .{ .arena = failing.allocator() };
        const checked = pages.check(&f, "docs/p.md", page);
        const copy = if (checked) |_| pages.findCopy(failing.allocator(), page, "# Late") else |e| e;
        if (copy) |line| {
            try t.expectEqual(@as(?u32, 2), line);
            try t.expectEqual(@as(usize, 5), f.list.items.len);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
