// SPDX-License-Identifier: Apache-2.0
//! Where the links of the pages of a dist go, for check-dist (check_dist.zig). Pure: no I/O.
//!
//! A link is the `href` or `src` of a tag of a page, decoded (check_html.zig), that names no other origin. It is read as the site's
//! server reads it: the path, cut at `#` and then at `?`, percent-decoded, from the page's directory unless it starts with `/` (the
//! directory of `docs/a/index.html` is `docs/a/`, the URL `/docs/a/`), `.` and `..` taken out; a path that ends with `/`, `.` or `..`
//! names the `index.html` of its directory, any other the file of that path (`/docs/a` without its `/` names no file). An empty path is
//! the page itself.
//!
//! - `link-dead`: a link whose path climbs above the dist root or names no file of dist.
//! - `anchor-dead`: a link with a `#fragment` to a page that has no `id` (nor `<a name>`) equal to it, as written or percent-decoded.
//! - `orphan`: a page no chain of links from `index.html` reaches, but `404.html` at the root, which the server shows for an address the
//!   site does not have.
//! - `twin`: a page other than `404.html` without its raw twin (`index.html`'s is `index.md`, `x/index.html`'s `x.md`, `x.html`'s
//!   `x.md`); a page without one `<link rel="alternate" type="text/markdown">` naming that twin; and a raw page (a `.md` file outside
//!   `examples/` and `skills/`) with no page. The raw-twin links are this check's: `link-dead` leaves them out.

const std = @import("std");
const html = @import("check_html.zig");
const js = @import("check_js.zig");
const out = @import("check_out.zig");
const Allocator = std.mem.Allocator;
const quote = html.quote;

/// A page of dist: its path from the dist root (an `.html` file) and its tags.
pub const Page = struct { path: []const u8, tags: []const html.Tag };

/// Where a link goes: the file of dist it names (whether or not dist holds it) and its fragment, or why it names none.
pub const Target = union(enum) {
    /// The link names another origin, or cannot be read: not a link of the site.
    away,
    /// The path climbs above the dist root.
    above,
    file: struct { path: []const u8, fragment: []const u8 },
};

/// Where the attribute value `raw` of a tag of the page `page` goes.
pub fn resolve(alloc: Allocator, page: []const u8, raw: []const u8) Allocator.Error!Target {
    const v = try html.urlOf(alloc, raw) orelse return .away;
    if (html.isExternal(v)) return .away;
    const hash = std.mem.indexOfScalar(u8, v, '#') orelse v.len;
    const fragment = v[@min(hash + 1, v.len)..];
    const path = try percentDecode(alloc, std.mem.sliceTo(v[0..hash], '?'));
    if (path.len == 0) return .{ .file = .{ .path = page, .fragment = fragment } };
    const dir = if (path[0] == '/') "" else std.fs.path.dirnamePosix(page) orelse "";
    const joined = try js.join(alloc, dir, path);
    if (std.mem.eql(u8, joined, "..") or std.mem.startsWith(u8, joined, "../")) return .above;
    const last = path[if (std.mem.lastIndexOfScalar(u8, path, '/')) |k| k + 1 else 0..];
    const index = joined.len == 0 or last.len == 0 or std.mem.eql(u8, last, ".") or std.mem.eql(u8, last, "..");
    const file = if (!index) joined else if (joined.len == 0) "index.html" else try std.mem.concat(alloc, u8, &.{ joined, "/index.html" });
    return .{ .file = .{ .path = file, .fragment = fragment } };
}

/// `s` with each `%XX` (hex of either case) replaced by its byte; a `%` that does not start one stays as it is.
pub fn percentDecode(alloc: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const buf = try alloc.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        const b = percent(s[i..]);
        buf[n] = b orelse s[i];
        i += if (b != null) 3 else 1;
    }
    return buf[0..n];
}

fn percent(s: []const u8) ?u8 {
    if (s.len < 3 or s[0] != '%') return null;
    const hi = std.fmt.charToDigit(s[1], 16) catch return null;
    const lo = std.fmt.charToDigit(s[2], 16) catch return null;
    return hi * 16 + lo;
}

/// Whether the sorted list `paths` holds `path`.
pub fn has(paths: []const []const u8, path: []const u8) bool {
    return indexOf(paths, path) != null;
}

/// The index of `path` in the sorted list `paths`, or null.
pub fn indexOf(paths: []const []const u8, path: []const u8) ?usize {
    return std.sort.binarySearch([]const u8, paths, path, order);
}

fn order(key: []const u8, item: []const u8) std.math.Order {
    return std.mem.order(u8, key, item);
}

/// Whether `tag` is a page's link to its raw twin: a `<link>` whose `rel` holds `alternate` and whose `type` is `text/markdown`.
pub fn isTwinLink(tag: html.Tag) bool {
    if (!std.mem.eql(u8, tag.name, "link")) return false;
    var rel = std.mem.tokenizeAny(u8, html.attr(tag, "rel") orelse "", " \t\n\r\x0c");
    const alternate = while (rel.next()) |w| {
        if (std.ascii.eqlIgnoreCase(w, "alternate")) break true;
    } else false;
    return alternate and std.ascii.eqlIgnoreCase(html.attr(tag, "type") orelse "", "text/markdown");
}

/// Adds the refusals of `pages` (in the order of their paths) in a dist holding `files` (the sorted paths of every file) to `o`.
pub fn check(o: *out.Out, pages: []const Page, files: []const []const u8) Allocator.Error!void {
    const a = o.alloc;
    const paths = try a.alloc([]const u8, pages.len);
    const ids = try a.alloc([]const []const u8, pages.len);
    for (pages, paths, ids) |p, *path, *list| {
        path.* = p.path;
        list.* = try idsOf(a, p);
    }
    // The pages each page links to, by index, for `orphan`.
    const edges = try a.alloc(std.ArrayList(usize), pages.len);
    for (pages, edges) |p, *e| {
        e.* = .empty;
        for (p.tags) |tag| {
            if (isTwinLink(tag)) continue;
            for (tag.attrs) |at| {
                if (!std.mem.eql(u8, at.name, "href") and !std.mem.eql(u8, at.name, "src")) continue;
                const to = switch (try resolve(a, p.path, at.value)) {
                    .away => continue,
                    .above => {
                        try o.add(.@"link-dead", p.path, tag.line, std.fmt.allocPrint(o.alloc, "<{s} {s}=\"{s}\"> climbs above the root of dist", .{ tag.name, at.name, at.value }));
                        continue;
                    },
                    .file => |f| f,
                };
                if (!has(files, to.path)) {
                    try o.add(.@"link-dead", p.path, tag.line, std.fmt.allocPrint(o.alloc, "<{s} {s}=\"{s}\"> names {f}, which dist does not hold", .{ tag.name, at.name, at.value, quote(to.path) }));
                    continue;
                }
                const k = indexOf(paths, to.path) orelse continue;
                try e.append(a, k);
                if (to.fragment.len == 0 or has(ids[k], to.fragment) or has(ids[k], try percentDecode(a, to.fragment))) continue;
                try o.add(.@"anchor-dead", p.path, tag.line, std.fmt.allocPrint(o.alloc, "<{s} {s}=\"{s}\"> names #{s}, which {f} has no id for", .{ tag.name, at.name, at.value, to.fragment, quote(to.path) }));
            }
        }
    }
    try orphans(o, pages, paths, edges);
    try twins(o, pages, files);
}

/// The ids of a page, sorted: every `id`, and the `name` of every `<a>`.
fn idsOf(a: Allocator, p: Page) Allocator.Error![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    for (p.tags) |tag| {
        for (tag.attrs) |at| {
            if (std.mem.eql(u8, at.name, "id") or (std.mem.eql(u8, at.name, "name") and std.mem.eql(u8, tag.name, "a"))) try list.append(a, at.value);
        }
    }
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn orphans(o: *out.Out, pages: []const Page, paths: []const []const u8, edges: []const std.ArrayList(usize)) Allocator.Error!void {
    const root = indexOf(paths, "index.html") orelse return;
    const seen = try o.alloc.alloc(bool, pages.len);
    @memset(seen, false);
    // A page is marked when it is taken from the queue; a page reached twice is in it twice, and taken once. Each page is taken once,
    // so the queue never holds more than the root and every edge.
    var room: usize = 1;
    for (edges) |e| room += e.items.len;
    var queue = try std.ArrayList(usize).initCapacity(o.alloc, room);
    queue.appendAssumeCapacity(root);
    while (queue.pop()) |k| {
        if (seen[k]) continue;
        seen[k] = true;
        queue.appendSliceAssumeCapacity(edges[k].items);
    }
    for (pages, seen) |p, reached| {
        if (!reached and !std.mem.eql(u8, p.path, not_found)) try o.add(.orphan, p.path, 0, std.fmt.allocPrint(o.alloc, "no chain of links from index.html reaches the page {f}", .{quote(p.path)}));
    }
}

/// The page the server answers an address the site does not have with: no link need reach it, and it has no raw twin (render gives it
/// `<meta name="robots" content="noindex">` in place of the link to one).
pub const not_found = "404.html";

/// The raw twin of the page at `path`.
pub fn twinOf(alloc: Allocator, path: []const u8) Allocator.Error![]const u8 {
    if (std.mem.eql(u8, path, "index.html")) return "index.md";
    const stem = if (std.mem.endsWith(u8, path, "/index.html")) path[0 .. path.len - "/index.html".len] else path[0 .. path.len - ".html".len];
    return std.mem.concat(alloc, u8, &.{ stem, ".md" });
}

/// Whether `path` is a raw page: a `.md` file outside `examples/` and `skills/`.
pub fn isRawPage(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".md") and !std.mem.startsWith(u8, path, "examples/") and !std.mem.startsWith(u8, path, "skills/");
}

fn twins(o: *out.Out, pages: []const Page, files: []const []const u8) Allocator.Error!void {
    const a = o.alloc;
    for (pages) |p| {
        if (std.mem.eql(u8, p.path, not_found)) continue;
        const want = try twinOf(a, p.path);
        if (!has(files, want)) {
            try o.add(.twin, p.path, 0, std.fmt.allocPrint(o.alloc, "the page has no raw twin {f}", .{quote(want)}));
            continue;
        }
        var n: usize = 0;
        var line: usize = 0;
        var named: []const u8 = "";
        for (p.tags) |tag| {
            if (!isTwinLink(tag)) continue;
            n += 1;
            line = tag.line;
            named = switch (try resolve(a, p.path, html.attr(tag, "href") orelse "")) {
                .file => |f| f.path,
                else => "",
            };
        }
        if (n != 1) {
            try o.add(.twin, p.path, line, std.fmt.allocPrint(o.alloc, "the page has {d} links to a raw twin (<link rel=\"alternate\" type=\"text/markdown\">); it has one, to {f}", .{ n, quote(want) }));
        } else if (!std.mem.eql(u8, named, want)) {
            try o.add(.twin, p.path, line, std.fmt.allocPrint(o.alloc, "the page's link to its raw twin names {f}, not its raw twin {f}", .{ quote(named), quote(want) }));
        }
    }
    for (files) |f| {
        if (!isRawPage(f)) continue;
        if (std.mem.eql(u8, f, "index.md")) {
            if (!has(files, "index.html")) try o.add(.twin, f, 0, std.fmt.allocPrint(o.alloc, "the raw page has no HTML page `index.html`", .{}));
            continue;
        }
        const stem = f[0 .. f.len - ".md".len];
        const dir_page = try std.mem.concat(a, u8, &.{ stem, "/index.html" });
        const file_page = try std.mem.concat(a, u8, &.{ stem, ".html" });
        if (has(files, dir_page) or has(files, file_page)) continue;
        try o.add(.twin, f, 0, std.fmt.allocPrint(o.alloc, "the raw page has no HTML page, {f} or {f}", .{ quote(dir_page), quote(file_page) }));
    }
}
