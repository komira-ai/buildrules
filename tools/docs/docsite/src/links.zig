// SPDX-License-Identifier: Apache-2.0
//! Where a link of a page goes on the site. A page links as GitHub resolves its links, relative to the page in the tree of docs.toml
//! (`docblocks links` holds every link to that); on the site the same link must reach the HTML of the page, or the copy of the example
//! file, that dist holds. Pure: no I/O.
//!
//! The destination of a link or an image, as cmark-gfm gives it (entities and backslash escapes decoded):
//!
//! | destination | on the site |
//! |---|---|
//! | `#anchor` | as written: an anchor of the page |
//! | `https:`, `http:`, `mailto:` (any case) | as written: an external link (`docblocks links` refuses http:, not render) |
//! | any other scheme, `//host`, a path from `/` | refused, `link-escape`: a link of a page is relative to the page |
//! | a relative path that climbs above the tree | refused, `link-escape` |
//! | a page of the site | its URL (site.zig), then the `#anchor` as written |
//! | a path under an example root (not the root, a directory) | `/examples/<path>`, `<path>` from the tree's root, then the `#anchor` |
//! | any other path | refused, `link-escape`: dist does not hold it |
//!
//! Before it is resolved against the directory of the page, a path is cut at `?` (the query is dropped, as dist serves files) and
//! percent-decoded (`%20` is a space; a `%` not followed by two hex digits is itself), and its `.` segments, empty segments and a trailing
//! `/` are dropped. An empty path (`?q`, or nothing) is the page itself.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A page of the site: its path from the tree's root and its URL.
pub const Page = struct { path: []const u8, url: []const u8 };

/// What a link may reach: the pages of the site and the example roots of docs.toml (paths from the tree's root).
pub const Site = struct { pages: []const Page, examples: []const []const u8 };

/// Where a link goes.
pub const Target = union(enum) {
    /// As the page wrote it.
    keep,
    /// The URL of a page of the site, with the link's anchor.
    page: []const u8,
    /// A file under an example root: its path from the tree's root, and its URL in dist.
    example: struct { path: []const u8, url: []const u8 },
    /// Refused: why the link leaves dist.
    escape: []const u8,
};

/// The URL prefix of the copies of example files in dist.
pub const examples_url = "/examples/";

/// Where the link `dest` of the page `page` (its path from the tree's root) goes on `site`.
pub fn resolve(alloc: Allocator, site: Site, page: []const u8, dest: []const u8) Allocator.Error!Target {
    if (std.mem.startsWith(u8, dest, "#")) return .keep;
    if (scheme(dest)) |s| {
        for ([_][]const u8{ "https", "http", "mailto" }) |external| {
            if (std.ascii.eqlIgnoreCase(s, external)) return .keep;
        }
        return .{ .escape = try std.fmt.allocPrint(alloc, "has the scheme `{s}:`; a link of a page is https:, mailto: or relative to the page", .{s}) };
    }
    if (std.mem.startsWith(u8, dest, "/")) return .{ .escape = "starts with `/`; a link of a page is relative to the page" };
    const hash = std.mem.indexOfScalar(u8, dest, '#') orelse dest.len;
    const anchor = dest[hash..];
    const before = dest[0..hash];
    const raw = before[0 .. std.mem.indexOfScalar(u8, before, '?') orelse before.len];
    const path = if (raw.len == 0) page else (try join(alloc, std.fs.path.dirname(page) orelse "", try percentDecode(alloc, raw))) orelse
        return .{ .escape = "climbs above the tree of docs.toml" };
    for (site.pages) |p| {
        if (std.mem.eql(u8, p.path, path)) return .{ .page = try std.mem.concat(alloc, u8, &.{ p.url, anchor }) };
    }
    for (site.examples) |root| {
        if (under(path, root)) return .{ .example = .{ .path = path, .url = try std.mem.concat(alloc, u8, &.{ examples_url, path, anchor }) } };
    }
    return .{ .escape = try std.fmt.allocPrint(alloc, "names `{s}`, which is not a page of the site nor under an example root of docs.toml", .{path}) };
}

/// The scheme of `dest` (RFC 3986: a letter, then letters, digits, `+`, `-` and `.`, then `:`), or null when it has none.
fn scheme(dest: []const u8) ?[]const u8 {
    for (dest, 0..) |c, i| {
        if (c == ':') return if (i == 0) null else dest[0..i];
        const ok = std.ascii.isAlphabetic(c) or (i > 0 and (std.ascii.isDigit(c) or c == '+' or c == '-' or c == '.'));
        if (!ok) return null;
    }
    return null;
}

/// `path` is a path under `root`.
fn under(path: []const u8, root: []const u8) bool {
    return path.len > root.len and std.mem.startsWith(u8, path, root) and path[root.len] == '/';
}

/// `s` with each `%` and two hex digits made the byte they name.
fn percentDecode(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out = try std.ArrayList(u8).initCapacity(alloc, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 2 < s.len) {
            if (hex(s[i + 1])) |hi| if (hex(s[i + 2])) |lo| {
                out.appendAssumeCapacity(hi * 16 + lo);
                i += 2;
                continue;
            };
        }
        out.appendAssumeCapacity(s[i]);
    }
    return out.items;
}

fn hex(c: u8) ?u8 {
    return std.fmt.charToDigit(c, 16) catch null;
}

/// `rel` resolved against the directory `dir` (both from the tree's root, `/`-separated): the segments joined with `/`, `.` and empty
/// ones dropped, each `..` taking the one before it; null when a `..` has none to take.
fn join(alloc: Allocator, dir: []const u8, rel: []const u8) Allocator.Error!?[]const u8 {
    var segments = std.ArrayList([]const u8).empty;
    for ([_][]const u8{ dir, rel }) |part| {
        var it = std.mem.splitScalar(u8, part, '/');
        while (it.next()) |s| {
            if (s.len == 0 or std.mem.eql(u8, s, ".")) continue;
            if (std.mem.eql(u8, s, "..")) {
                if (segments.pop() == null) return null;
                continue;
            }
            try segments.append(alloc, s);
        }
    }
    return try std.mem.join(alloc, "/", segments.items);
}
