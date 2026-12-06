//! csp.zig: each thing the policy blocks is found, with its name and line; what only looks like it (text, a comment, an end tag, a
//! value that names it) is not; and the boundaries of a tag left open at the end of the document.

const std = @import("std");
const csp = @import("csp.zig");
const t = std.testing;

fn expectFound(html: []const u8, kind: csp.Kind, name: []const u8, line: usize) !void {
    const got = csp.check(html) orelse return error.NothingFound;
    try t.expectEqual(kind, got.kind);
    try t.expectEqualStrings(name, got.name);
    try t.expectEqual(line, got.line);
}

test "a script or style element, in any case" {
    try expectFound("<p>a</p>\n<script>x()</script>", .@"script element", "script", 2);
    try expectFound("<SCRIPT src=\"/a.js\"></SCRIPT>", .@"script element", "SCRIPT", 1);
    try expectFound("\n\n<Style>p{}</Style>", .@"style element", "Style", 3);
}

test "a style attribute and an event attribute, however the value is written" {
    try expectFound("<p style=\"color:red\">", .@"style attribute", "style", 1);
    try expectFound("<kbd\nSTYLE = 'x'>", .@"style attribute", "STYLE", 2);
    try expectFound("<details open onclick=go()>", .@"event attribute", "onclick", 1);
    try expectFound("<img src=\"a.png\" alt=x onerror='y'/>", .@"event attribute", "onerror", 1);
    try expectFound("<svg><rect onload></rect></svg>", .@"event attribute", "onload", 1);
}

test "a javascript: URL in an attribute that loads or follows one" {
    try expectFound("<a href=\"javascript:x()\">", .@"javascript: URL", "href", 1);
    try expectFound("<a href=\" \tJavaScript:x()\">", .@"javascript: URL", "href", 1);
    try expectFound("<iframe src='javascript:x'>", .@"javascript: URL", "src", 1);
    try expectFound("<form action=javascript:x>", .@"javascript: URL", "action", 1);
    try expectFound("<button formaction=\"javascript:\">", .@"javascript: URL", "formaction", 1);
    try expectFound("<use xlink:href=\"javascript:x\">", .@"javascript: URL", "xlink:href", 1);
}

test "what only looks like it is not found: text, a comment, an end tag, a value, a tag left open" {
    for ([_][]const u8{
        // Text: cmark-gfm escapes `<`, and the tag filter writes <script> of a page as text.
        "<p>&lt;script&gt;x()&lt;/script&gt; and style=\"x\" onclick=y</p>",
        "&lt;script>alert(1)&lt;/script>",
        // A comment, a declaration, a processing instruction, an end tag.
        "<!DOCTYPE html><!-- <script> --><?xml x?></script></style>",
        // A value that names it, an attribute named `on`, a URL that is not javascript:.
        "<a title=\"onclick style=x\" href=\"https://example.com/javascript:\" data-style=\"x\" on>",
        "<p class='onload'>",
        "<a href=\"/docs/\" rel=x>",
        // A `<` that starts no tag.
        "1 < 2 and <3 and < p",
        "a <",
        // A tag left open at the end, in each place.
        "<p",
        "<p ",
        "<p a",
        "<p a=",
        "<p a =  ",
        "<p a=\"x",
        "<p a='x' b",
        "<p/ >",
        "<p =x>",
        "<!-- open",
        "<!open",
        "",
    }) |html| {
        if (csp.check(html)) |f| {
            std.debug.print("found {s} `{s}` in {s}\n", .{ @tagName(f.kind), f.name, html });
            return error.Found;
        }
    }
}

test "the first is found, after a value left unquoted or quoted that holds `>`" {
    try expectFound("<a title='a>b' href=javascript:x style=y>", .@"javascript: URL", "href", 1);
    try expectFound("<a title=\"<style>\" x=1><b onmouseover=x>", .@"event attribute", "onmouseover", 1);
}
