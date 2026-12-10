// SPDX-License-Identifier: Apache-2.0
//! sitemap.xml and robots.txt of the site: what a crawler reads first. Pure: no I/O.
//!
//! - sitemap.xml (the sitemaps.org protocol 0.9) lists the URL of each HTML page of the site once, in the order of docs.toml, each as
//!   `https://<domain><url>`: no raw twin, no example file, no 404 page, and no date (no `<lastmod>`), so the file depends on docs.toml
//!   alone and a build on another day writes the same bytes.
//! - robots.txt allows every crawler everything, names the sitemap by its full URL (the protocol wants one), and names llms.txt, the
//!   index of the site for language models, in a comment (robots.txt has no field for it).
//!
//! A URL is percent-encoded as layout.zig writes one (letters, digits, `-`, `.`, `_`, `~` and `/` kept), so it holds nothing XML must
//! escape; the domain is a lower-case host name (docblocks' schema, `domain-bad`).

const std = @import("std");
const layout = @import("layout.zig");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// sitemap.xml of the site at `domain` whose pages are at `urls` (each starting with `/`, each once, in the order of docs.toml).
pub fn sitemap(alloc: Allocator, domain: []const u8, urls: []const []const u8) Allocator.Error![]u8 {
    var out = Writer.Allocating.init(alloc);
    sitemapTo(&out.writer, domain, urls) catch return error.OutOfMemory;
    return out.written();
}

fn sitemapTo(w: *Writer, domain: []const u8, urls: []const []const u8) Writer.Error!void {
    try w.writeAll("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
    for (urls) |u| {
        try w.print("<url><loc>https://{s}", .{domain});
        try layout.url(w, u);
        try w.writeAll("</loc></url>\n");
    }
    try w.writeAll("</urlset>\n");
}

/// robots.txt of the site at `domain`.
pub fn robots(alloc: Allocator, domain: []const u8) Allocator.Error![]u8 {
    return std.fmt.allocPrint(alloc, "User-agent: *\nAllow: /\nSitemap: https://{s}/sitemap.xml\n# llms.txt: https://{s}/llms.txt\n", .{ domain, domain });
}
