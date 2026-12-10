// SPDX-License-Identifier: Apache-2.0
//! The HTML document of a page of the site: its head, the header, the navigation of the sections of docs.toml, and the page's own HTML
//! (render.zig) in `<main>`. Pure: no I/O.
//!
//! - The title is the page's H1, as text (render.zig gives it).
//! - The style sheets are assets/theme.css and assets/site.css under `/assets/<hash>/` (assets/assets.zig); there is no script, no
//!   inline style and no event attribute (csp.zig checks the whole document), and the Content-Security-Policy (`csp`) allows only
//!   'self': a page loads nothing from another site and runs nothing written into it.
//! - `<link rel="alternate" type="text/markdown">` names the page's raw twin (site.zig, `rawUrlOf`), the Markdown an agent reads. A
//!   page with no twin, 404.html (the page of an address the site does not have), has no such link and carries
//!   `<meta name="robots" content="noindex">` instead, so a search engine does not list it.
//! - The navigation lists each section of docs.toml by its name and its pages by their titles, in the order of docs.toml; the link to
//!   the page itself carries `aria-current="page"`.
//!
//! Every text is escaped (`&`, `<`, `>`, `"`), and every URL written here is percent-encoded but for letters, digits, `-`, `.`, `_`, `~`
//! and `/`, so a path of the tree cannot end an attribute or start a tag.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The Content-Security-Policy of every page: only 'self'.
pub const csp = "default-src 'self'; base-uri 'self'; form-action 'self'";

pub const NavItem = struct { title: []const u8, url: []const u8 };
pub const NavSection = struct { name: []const u8, items: []const NavItem };

pub const Page = struct {
    /// `lang` and `name` of docs.toml.
    lang: []const u8,
    site: []const u8,
    /// The page's H1, as text.
    title: []const u8,
    url: []const u8,
    /// The URL of its raw twin; null for 404.html (see the file comment).
    raw_url: ?[]const u8,
    /// The directory of the style sheets: assets/assets.zig's hash.
    assets: []const u8,
    nav: []const NavSection,
    /// The page's own HTML.
    body: []const u8,
};

/// The HTML document of `p`.
pub fn write(alloc: Allocator, p: Page) Allocator.Error![]u8 {
    var out = Writer.Allocating.init(alloc);
    document(&out.writer, p) catch return error.OutOfMemory;
    return out.written();
}

fn document(w: *Writer, p: Page) Writer.Error!void {
    try w.writeAll("<!DOCTYPE html>\n<html lang=\"");
    try text(w, p.lang);
    try w.writeAll("\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" ++
        "<meta http-equiv=\"Content-Security-Policy\" content=\"" ++ csp ++ "\">\n<meta name=\"color-scheme\" content=\"light dark\">\n<title>");
    try text(w, p.title);
    try w.writeAll("</title>\n");
    for ([_][]const u8{ "theme.css", "site.css" }) |sheet| {
        try w.writeAll("<link rel=\"stylesheet\" href=\"/assets/");
        try url(w, p.assets);
        try w.print("/{s}\">\n", .{sheet});
    }
    if (p.raw_url) |raw| {
        try w.writeAll("<link rel=\"alternate\" type=\"text/markdown\" href=\"");
        try url(w, raw);
        try w.writeAll("\">\n");
    } else try w.writeAll("<meta name=\"robots\" content=\"noindex\">\n");
    try w.writeAll("</head>\n<body>\n<header class=\"site-header\"><a class=\"brand\" href=\"/\">");
    try text(w, p.site);
    try w.writeAll("</a></header>\n<div class=\"layout\">\n<nav class=\"docs-nav\" aria-label=\"Documentation\">\n");
    for (p.nav) |section| {
        try w.writeAll("<p class=\"nav-section\">");
        try text(w, section.name);
        try w.writeAll("</p>\n<ul>\n");
        for (section.items) |item| {
            try w.writeAll("<li><a href=\"");
            try url(w, item.url);
            try w.writeAll(if (std.mem.eql(u8, item.url, p.url)) "\" aria-current=\"page\">" else "\">");
            try text(w, item.title);
            try w.writeAll("</a></li>\n");
        }
        try w.writeAll("</ul>\n");
    }
    try w.writeAll("</nav>\n<main>\n");
    try w.writeAll(p.body);
    try w.writeAll("</main>\n</div>\n</body>\n</html>\n");
}

/// `s` escaped for text and for a double-quoted attribute.
pub fn text(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(c),
    };
}

/// `s` percent-encoded but for letters, digits, `-`, `.`, `_`, `~` and `/`.
pub fn url(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~/", c) != null) {
            try w.writeByte(c);
        } else {
            try w.print("%{X:0>2}", .{c});
        }
    }
}
