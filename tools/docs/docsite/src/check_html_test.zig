//! check_html.zig: html_scan_reads_tags_as_a_browser_does (a table of odd tags, each written by hand with what a browser's tokenizer
//! makes of it), each problem with its line, the text of the elements whose text is not markup, svg and math, attribute values decoded
//! as a browser decodes them, URLs read as its URL parser reads them, the quoting of a message, and every allocation failing.

const std = @import("std");
const html = @import("check_html.zig");
const t = std.testing;

/// The scan of `page` written as one line: each tag `<name a=v ...>`, then `"text"` when it has text, and each problem `!<line>`, tags
/// first, each part apart by a space.
fn summary(a: std.mem.Allocator, page: []const u8) ![]const u8 {
    const s = try html.scan(a, page);
    var w = std.Io.Writer.Allocating.init(a);
    for (s.tags) |tag| {
        try w.writer.print(" <{s}", .{tag.name});
        for (tag.attrs) |at| try w.writer.print(" {s}={s}", .{ at.name, at.value });
        try w.writer.writeByte('>');
        if (tag.text.len > 0) try w.writer.print("\"{s}\"", .{tag.text});
    }
    for (s.problems) |p| try w.writer.print(" !{d}", .{p.line});
    return std.mem.trimLeft(u8, w.written(), " ");
}

fn expectSummary(page: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try summary(arena.allocator(), page));
    try everyAllocationFails(page);
}

fn everyAllocationFails(page: []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (html.scan(failing.allocator(), page)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "html_scan_reads_tags_as_a_browser_does" {
    // Each row: the markup, and what a browser's tokenizer reads in it, written by hand from the HTML standard's tokenizer states.
    const rows = [_][2][]const u8{
        // Names in any case are read in lower case; an unquoted value runs to white space or `>`.
        .{ "<A HREF=x>", "<a href=x>" },
        // A `/` between a name and an attribute separates them.
        .{ "<a/href=x>", "<a href=x>" },
        // An unquoted value takes a `/`, so `onerror` is part of the value, not an attribute.
        .{ "<img src=x/onerror=y>", "<img src=x/onerror=y>" },
        // An attribute name may start with `=`.
        .{ "<a =x>", "<a =x=>" },
        // White space around `=`, and both quotes.
        .{ "<a href = 'q' title=\"t\">", "<a href=q title=t>" },
        // The text of a title is not markup: `<b>` in it is text.
        .{ "<title>a <b> c</title>", "<title>\"a <b> c\"" },
        // Nor is a textarea's: the image in it is text.
        .{ "<textarea><img onerror=x></textarea>", "<textarea>\"<img onerror=x>\"" },
        // A script runs to its end tag in any case, which may have white space before its `>`.
        .{ "<script>s</SCRIPT >", "<script>\"s\"" },
        // A comment hides the tags inside it.
        .{ "<!-- <script>x</script> --><p>", "<p>" },
        // `<!-->` and `<!--->` are empty comments; `--!>` closes one.
        .{ "<!--><p><!---><i><!-- a --!><b>", "<p> <i> <b>" },
        // A `<` that starts no tag, a `<!` that is not a comment and a `<?` are text or a comment to a browser: problems.
        .{ "1 < 2 <![CDATA[x]]> <?xml?>", "!1 !1 !1" },
        // A `<` inside a tag is part of a name to a browser: a problem, the tag kept as read.
        .{ "<a <b>", "<a <b=> !1" },
        // A self-closed `<svg/>` opens nothing, so the title after it is HTML's; inside an open `<svg>` a title is a problem.
        .{ "<svg/><title>t</title><svg><title>u</title></svg>", "<svg> <title>\"t\" <svg> <title> !1" },
        // `<noscript>` is markup or text by whether scripts run; `<plaintext>` makes the rest of the page text.
        .{ "<noscript><p></noscript><plaintext><q>", "<noscript> <p> <plaintext>\"<q>\" !1 !1" },
        // A script whose text holds `<!--` may run past its first end tag in a browser.
        .{ "<script><!--<script></script>--></script>", "<script>\"<!--<script>\" !1" },
    };
    for (rows) |row| try expectSummary(row[0], row[1]);
}

test "the doctype at the start is read; one elsewhere is a problem" {
    try expectSummary("<!DOCTYPE html>\n<p>", "<p>");
    try expectSummary("<!doctype html><p>", "<p>");
    try expectSummary("<p><!DOCTYPE html>", "<p> !1");
    try expectSummary("<!DOCTYPE html", "!1");
}

test "a problem names its line" {
    try expectSummary("<p>\n\n<a <b>\n1 < 2\n<!-- open", "<p> <a <b=> !3 !4 !5");
    try expectSummary("<p\nclass=x>\n<q>", "<p class=x> <q>");
}

test "a tag, a quoted value or a comment the page ends before closing, and a lone `<` at the end" {
    try expectSummary("<p>a <a href=\"x>", "<p> !1");
    try expectSummary("<a href='x", "!1");
    try expectSummary("<a href", "!1");
    try expectSummary("<a href=", "!1");
    try expectSummary("<a href=x", "!1");
    try expectSummary("<a ", "!1");
    try expectSummary("<a", "!1");
    try expectSummary("</a", "!1");
    try expectSummary("x <", "!1");
    try expectSummary("x </", "!1");
    try expectSummary("<!-- x -", "!1");
}

test "an end tag is read and not kept; one with attributes or white space is still an end tag" {
    try expectSummary("<p>x</p >y</P class=z><q>", "<p> <q>");
    try expectSummary("</ x><p>", "<p> !1");
}

test "each element whose text is not markup runs to its own end tag, and one not closed is a problem" {
    for ([_][]const u8{ "script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes" }) |name| {
        var buf: [200]u8 = undefined;
        var want: [200]u8 = undefined;
        try expectSummary(
            try std.fmt.bufPrint(&buf, "<{s}><p onclick=x></{s}x></{s}/><i>", .{ name, name, name }),
            try std.fmt.bufPrint(&want, "<{s}>\"<p onclick=x></{s}x>\" <i>", .{ name, name }),
        );
        try expectSummary(try std.fmt.bufPrint(&buf, "<{s}><p>\n", .{name}), try std.fmt.bufPrint(&want, "<{s}>\"<p>\n\" !1", .{name}));
    }
    // An end tag cut at the end of the page closes nothing.
    try expectSummary("<style>a</style", "<style>\"a</style\" !1");
    // An empty element.
    try expectSummary("<title></title>", "<title>");
}

test "inside svg or math every tag is markup, and each element whose text is not markup is a problem" {
    try expectSummary("<svg><style>a</style><path d=x></path></svg><style>b</style>", "<svg> <style> <path d=x> <style>\"b\" !1");
    try expectSummary("<math><mi>x</mi><noscript></math>", "<math> <mi> <noscript> !1");
    try expectSummary("<svg><plaintext></svg><p>", "<svg> <plaintext> <p> !1");
    // Nested svg: the outer is still open after the inner closes.
    try expectSummary("<svg><svg></svg><script></script></svg>", "<svg> <svg> <script> !1");
    // A stray end tag outside svg changes nothing.
    try expectSummary("</svg><title>t</title>", "<title>\"t\"");
    // A self-closed svg inside svg opens nothing more.
    try expectSummary("<svg><svg/></svg><title>t</title>", "<svg> <svg> <title>\"t\"");
}

test "a `/` before `>` with white space between does not close a tag itself" {
    try expectSummary("<svg / ><title>u</title></svg>", "<svg> <title> !1");
}

test "the messages of the problems" {
    const rows = [_][2][]const u8{
        .{ "1 < 2", "the `<` of `< 2` starts no tag, comment or doctype; a browser reads it as text or as a comment" },
        .{ "<a <b>", "a `<` inside the tag `<a <b>`; a browser reads it as part of a name or a value" },
        .{ "<!-- x", "a comment the page does not close" },
        .{ "<svg><title>", "a <title> inside <svg> or <math>, whose text a browser reads as markup or not by what came before it" },
        .{ "<noscript>", "a <noscript>, whose text a browser reads as markup or as text by whether scripts run" },
        .{ "<script><!--</script>", "a <script> whose text holds `<!--`, which a browser may read past its first end tag" },
        .{ "<plaintext>", "a <plaintext>: a browser reads the rest of the page as text" },
        .{ "<style>x", "the <style> is not closed; a browser reads the rest of the page as its text" },
        .{ "<a href='x\ny", "the tag `<a href='x y` is not closed before the page ends" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (rows) |row| {
        const s = try html.scan(arena.allocator(), row[0]);
        try t.expectEqual(@as(usize, 1), s.problems.len);
        try t.expectEqualStrings(row[1], s.problems[0].message);
    }
}

test "a quote is cut at a UTF-8 boundary, with each control byte shown as a space" {
    var buf: [200]u8 = undefined;
    const long = "<" ++ "\u{e9}" ** 40;
    try t.expectEqualStrings("`<" ++ "\u{e9}" ** 29 ++ "`...", try std.fmt.bufPrint(&buf, "{f}", .{html.quote(long)}));
    try t.expectEqualStrings("`a b`", try std.fmt.bufPrint(&buf, "{f}", .{html.quote("a\nb")}));
    try t.expectEqualStrings("`" ++ "x" ** 60 ++ "`", try std.fmt.bufPrint(&buf, "{f}", .{html.quote("x" ** 60)}));
    try t.expectEqualStrings("``", try std.fmt.bufPrint(&buf, "{f}", .{html.quote("")}));
    // Bytes that are all continuation bytes have no boundary to cut at but the start.
    try t.expectEqualStrings("``...", try std.fmt.bufPrint(&buf, "{f}", .{html.quote("\x80" ** 70)}));
    // A writer without room for the whole quote (65 bytes): its first backtick, a byte of its text, or its end fails.
    for ([_]usize{ 0, 1, 61, 64 }) |n| {
        var small: [64]u8 = undefined;
        var w = std.Io.Writer.fixed(small[0..n]);
        try t.expectError(error.WriteFailed, w.print("{f}", .{html.quote("abcdef" ** 11)}));
    }
}

test "tab, line feed, form feed, carriage return and space each part the name of a tag from its attributes, and attributes from each other" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const s = try html.scan(arena.allocator(), "<p\ta=1\nb=2\x0cc=3\rd=4 e=5>");
    try t.expectEqual(@as(usize, 0), s.problems.len);
    try t.expectEqualStrings("p", s.tags[0].name);
    try t.expectEqual(@as(usize, 5), s.tags[0].attrs.len);
    for (s.tags[0].attrs, [_][]const u8{ "a", "b", "c", "d", "e" }) |at, name| try t.expectEqualStrings(name, at.name);
}


test "decode: each character reference, with or without its `;`, in one pass" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][2][]const u8{
        .{ "plain", "plain" },
        .{ "&#106;avascript", "javascript" },
        .{ "&#x6A;&#X6a;", "jj" },
        .{ "&#106avascript", "javascript" },
        .{ "&amp;lt;", "&lt;" },
        .{ "&AMP;&Lt;&gt;&quot;&apos;&colon;&tab;&newline;", "&<>\"':\t\n" },
        .{ "&", "&" },
        .{ "&#", "&#" },
        .{ "&#x", "&#x" },
        .{ "&#xg", "&#xg" },
        .{ "&1", "&1" },
        .{ "&#0;", "\u{FFFD}" },
        .{ "&#x110000;", "\u{FFFD}" },
        .{ "&#99999999999;", "\u{FFFD}" },
        .{ "&#xD800;", "\u{FFFD}" },
        .{ "&#xe9;&#x1F600;", "\u{e9}\u{1F600}" },
    };
    for (rows) |row| try t.expectEqualStrings(row[1], (try html.decode(a, row[0])).?);
    try t.expectEqual(null, try html.decode(a, "&nbsp;"));
    try t.expectEqual(null, try html.decode(a, "x&unknown"));
    // A query written with a bare `&` names a reference no table holds: the value cannot be read.
    try t.expectEqual(null, try html.decode(a, "?a=1&b=2"));
}

test "isScriptUrl and isExternalUrl read a URL as a browser does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "javascript:x", "JavaScript:x", " \x01javascript:x", "java\tscr\nipt:x", "&#106;avascript:x", "data:text/html,x", "vbscript:x", "&nbsp;" }) |u| {
        try t.expect(try html.isScriptUrl(a, u));
    }
    for ([_][]const u8{ "/x", "x", "", "https://example.com/", "#a", "javascript", "1javascript:x", "java script:x", "mailto:a" }) |u| {
        try t.expect(!try html.isScriptUrl(a, u));
    }
    for ([_][]const u8{ "https://e.example/", "mailto:a", "//e.example/", "\\\\e.example", "/\\e.example", "\\/e.example", " //e", "&nbsp;", "a+b.c-d:x" }) |u| {
        try t.expect(try html.isExternalUrl(a, u));
    }
    for ([_][]const u8{ "/x", "x", "", "/", "#a", "./a:b", "a b:c", "1a:b", "x?y:z" }) |u| {
        try t.expect(!try html.isExternalUrl(a, u));
    }
    try t.expectEqualStrings("javascript:x", (try html.urlOf(a, " \x01java\tscr\nipt:x")).?);
    try t.expectEqual(null, try html.urlOf(a, "&nbsp;"));
}

test "isUrlAttr and attr" {
    for ([_][]const u8{ "href", "xlink:href", "src", "action", "formaction", "data" }) |n| try t.expect(html.isUrlAttr(n));
    for ([_][]const u8{ "class", "srcset", "data-x", "hreflang" }) |n| try t.expect(!html.isUrlAttr(n));
    const tag = html.Tag{ .name = "a", .attrs = &.{ .{ .name = "href", .value = "x" }, .{ .name = "href", .value = "y" } }, .line = 1, .text = "" };
    try t.expectEqualStrings("x", html.attr(tag, "href").?);
    try t.expectEqual(null, html.attr(tag, "id"));
}

test "every allocation of decode and of reading a URL failing is OutOfMemory" {
    for ([_][]const u8{ "&#106;a&amp;b", "&nbsp;", " java\tscript:x", "x&", "&amp;" }) |raw| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            betweenRuns();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            const a = failing.allocator();
            if (html.isScriptUrl(a, raw)) |_| {
                if (html.isExternalUrl(a, raw)) |_| {
                    try t.expect(!failing.has_induced_failure);
                    break;
                } else |err| try t.expectEqual(error.OutOfMemory, err);
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
