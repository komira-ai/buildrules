// SPDX-License-Identifier: Apache-2.0
//! What the Content-Security-Policy of the site (layout.zig) would block, found in a page before it is written: inline script, inline
//! style and event attributes. A page passes raw HTML through (render.zig), so `<details onclick="...">` or `<kbd style="...">` of a page
//! would reach dist and fail in the reader's browser, silently; here it refuses the page instead. Pure: no I/O.
//!
//! The document is read as a browser tokenizes tags: a comment (`<!-- ... -->`), a declaration (`<!...>`) and a processing instruction
//! (`<?...>`) are skipped, an end tag is skipped, and a start tag is its name and its attributes, each value unquoted, `"`-quoted or
//! `'`-quoted. Text is not read: what cmark-gfm writes as text has its `<` escaped. Found, by the first in the document:
//!
//! - a `<script>` or `<style>` element (names compared in any case);
//! - a `style` attribute, or an attribute whose name starts with `on` (an event handler: `onclick`, `onload`, ...);
//! - an `href`, `src`, `action`, `formaction` or `xlink:href` whose value starts, after white space, with `javascript:` (any case).

const std = @import("std");

pub const Kind = enum {
    @"script element",
    @"style element",
    @"style attribute",
    @"event attribute",
    @"javascript: URL",
};

/// What the policy would block: what it is, its name as written (the tag or the attribute), and the line of the document it is on.
pub const Found = struct { kind: Kind, name: []const u8, line: usize };

/// The first thing in the HTML document `html` the policy would block, or null when there is none.
pub fn check(html: []const u8) ?Found {
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, html, i, '<')) |lt| {
        i = lt + 1;
        if (std.mem.startsWith(u8, html[lt..], "<!--")) {
            i = skipPast(html, lt + 4, "-->");
            continue;
        }
        if (i < html.len and (html[i] == '!' or html[i] == '?' or html[i] == '/')) {
            i = skipPast(html, i, ">");
            continue;
        }
        const name = word(html, i);
        if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) continue;
        if (std.ascii.eqlIgnoreCase(name, "script")) return at(html, lt, .@"script element", name);
        if (std.ascii.eqlIgnoreCase(name, "style")) return at(html, lt, .@"style element", name);
        i += name.len;
        // The attributes, to the end of the tag.
        while (true) {
            while (i < html.len and (std.ascii.isWhitespace(html[i]) or html[i] == '/')) i += 1;
            if (i >= html.len or html[i] == '>') break;
            const attr = word(html, i);
            const attr_at = i;
            i += @max(attr.len, 1);
            var value: []const u8 = "";
            var j = i;
            while (j < html.len and std.ascii.isWhitespace(html[j])) j += 1;
            if (j < html.len and html[j] == '=') {
                j += 1;
                while (j < html.len and std.ascii.isWhitespace(html[j])) j += 1;
                if (j < html.len and (html[j] == '"' or html[j] == '\'')) {
                    const end = std.mem.indexOfScalarPos(u8, html, j + 1, html[j]) orelse html.len;
                    value = html[j + 1 .. end];
                    j = @min(end + 1, html.len);
                } else {
                    const end = j + (std.mem.indexOfAny(u8, html[j..], " \t\r\n\x0c>") orelse html.len - j);
                    value = html[j..end];
                    j = end;
                }
                i = j;
            }
            if (std.ascii.eqlIgnoreCase(attr, "style")) return at(html, attr_at, .@"style attribute", attr);
            if (attr.len > 2 and std.ascii.startsWithIgnoreCase(attr, "on")) return at(html, attr_at, .@"event attribute", attr);
            if (urlAttribute(attr) and std.ascii.startsWithIgnoreCase(std.mem.trimLeft(u8, value, " \t\r\n\x0c"), "javascript:")) {
                return at(html, attr_at, .@"javascript: URL", attr);
            }
        }
    }
    return null;
}

fn urlAttribute(name: []const u8) bool {
    for ([_][]const u8{ "href", "src", "action", "formaction", "xlink:href" }) |n| {
        if (std.ascii.eqlIgnoreCase(name, n)) return true;
    }
    return false;
}

/// The name of a tag or an attribute at `i`: up to white space, `/`, `>` or `=`.
fn word(html: []const u8, i: usize) []const u8 {
    var j = i;
    while (j < html.len and !std.ascii.isWhitespace(html[j]) and html[j] != '/' and html[j] != '>' and html[j] != '=') j += 1;
    return html[i..j];
}

/// The index after the first `end` at or after `from`, or the end of `html`.
fn skipPast(html: []const u8, from: usize, end: []const u8) usize {
    const found = std.mem.indexOfPos(u8, html, from, end) orelse return html.len;
    return found + end.len;
}

fn at(html: []const u8, offset: usize, kind: Kind, name: []const u8) Found {
    return .{ .kind = kind, .name = name, .line = 1 + std.mem.count(u8, html[0..offset], "\n") };
}
