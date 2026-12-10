// SPDX-License-Identifier: Apache-2.0
//! The raw twin of a page: the Markdown an agent reads, written to dist at the page's URL without its trailing `/` and with `.md`
//! (site.zig, `rawUrlOf`). It is the page's own text, byte for byte, except the destination of each link to a page or an example file of
//! the site, which is made absolute: `https://<domain>`, then the raw twin of the page linked (an agent that reads Markdown follows a link
//! to Markdown) or the copy of the example file (links.zig), then the link's `#anchor` as the page writes it. Everything else stays as
//! written: fence lines and their attributes (`ignore (reason)` among them), a diagram block as its text, an anchor of the page, an
//! external link, and a link the site cannot hold (render.zig refuses such a page, so its twin is never written). Pure: no I/O.
//!
//! The links are the ones docblocks' reader of a page finds (tools/docs/docblocks/src/scan.zig: inline links and images, reference
//! definitions, autolinks and bare links, outside code and HTML comments), each with the bytes its destination is written in; where each
//! goes is links.zig's, as for the HTML of the page.
//!
//! A URL is written with each byte of its path that is not a letter, a digit or one of `-._~/!$&'*+,;=:@` as `%XX` (upper-case hex), so
//! that a space or a parenthesis in a file name cannot end the destination; the anchor is kept as the page writes it.

const std = @import("std");
const scan = @import("page_scan");
const links = @import("links.zig");
const site = @import("site.zig");
const Allocator = std.mem.Allocator;

/// The raw twin of `page`, the bytes of the page at `name` (its path from the tree's root), on the site `s` served at `domain`.
pub fn write(alloc: Allocator, name: []const u8, page: []const u8, s: links.Site, domain: []const u8) Allocator.Error![]u8 {
    const found = try scan.read(alloc, page);
    var out = std.ArrayList(u8).empty;
    var from: usize = 0;
    for (found.links) |l| {
        const target: []const u8 = switch (try links.resolve(alloc, s, name, l.dest)) {
            .page => |u| try site.rawUrlOf(alloc, withoutAnchor(u, l.dest)),
            .example => |e| withoutAnchor(e.url, l.dest),
            .keep, .escape => continue,
        };
        const written = page[l.at..l.end];
        try out.appendSlice(alloc, page[from..l.at]);
        try out.appendSlice(alloc, try url(alloc, domain, target));
        try out.appendSlice(alloc, written[std.mem.indexOfScalar(u8, written, '#') orelse written.len ..]);
        from = l.end;
    }
    try out.appendSlice(alloc, page[from..]);
    return out.items;
}

/// `resolved`, what links.zig made of the destination `dest`, less the `#anchor` of `dest` it ends with.
fn withoutAnchor(resolved: []const u8, dest: []const u8) []const u8 {
    const anchor = dest.len - (std.mem.indexOfScalar(u8, dest, '#') orelse dest.len);
    return resolved[0 .. resolved.len - anchor];
}

/// `https://<domain><path>`, `path` a URL path from `/`, each byte of it that a URL or a Markdown destination cannot hold as it is written
/// as `%XX`.
pub fn url(alloc: Allocator, domain: []const u8, path: []const u8) Allocator.Error![]const u8 {
    var out = try std.ArrayList(u8).initCapacity(alloc, "https://".len + domain.len + 3 * path.len);
    out.appendSliceAssumeCapacity("https://");
    out.appendSliceAssumeCapacity(domain);
    for (path) |c| {
        if (std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "-._~/!$&'*+,;=:@", c) != null) {
            out.appendAssumeCapacity(c);
        } else {
            out.appendSliceAssumeCapacity(&.{ '%', hex[c >> 4], hex[c & 15] });
        }
    }
    return out.items;
}

const hex = "0123456789ABCDEF";
