// SPDX-License-Identifier: Apache-2.0
//! The site docs.toml describes: its name and language, its pages and the URL of each, the sections the navigation lists them in, and
//! the example roots a page may link into. docs.toml is read with the TOML parser of engine/toml and decoded by docblocks' schema
//! (tools/docs/docblocks/src/schema.zig), the same reading `docblocks manifest` holds it to; a docs.toml the schema refuses is not
//! rendered, and `docblocks manifest` names every refusal. Pure: no I/O.
//!
//! The pages are the home page, then every page each `[[section]]` lists, in the order of docs.toml, each once (the home page is usually
//! in a section too). The URL of a page:
//!
//! | page | URL | written to |
//! |---|---|---|
//! | `home` | `/` | `index.html` |
//! | `<dir>/index.md` or `<dir>/README.md` | `/<dir>/` (a directory's page, as GitHub shows a directory's README) | `<dir>/index.html` |
//! | `<path>.md` | `/<path>/` | `<path>/index.html` |
//!
//! and its raw twin, the Markdown an agent reads, is at the URL without its trailing `/` and with `.md` (`/index.md` for the home page);
//! each page links to it. Two pages at one URL (`docs/x.md` and `docs/x/index.md`, or `index.md` beside a home page elsewhere) are
//! refused, `page-url-twice`: one would overwrite the other in dist. So is a page at `/404.html/`, `/robots.txt/` or `/sitemap.xml/`,
//! `page-url-reserved`: dist writes a file of that name where the page's directory would be.
//!
//! The site is served at `domain` of docs.toml, over https: sitemap.xml and robots.txt name its pages by their full URL (sitemap.zig).
//! A docs.toml without one, which docblocks' schema allows, is refused here, `site-domain`.

const std = @import("std");
const toml = @import("toml");
const schema = @import("docs_schema");
const links = @import("links.zig");
const Allocator = std.mem.Allocator;

/// A section of the navigation: its name and its pages, as indices into `Site.pages`.
pub const Section = struct { name: []const u8, pages: []const usize };

pub const Site = struct {
    /// `name` of docs.toml.
    name: []const u8,
    /// `lang` of docs.toml.
    lang: []const u8,
    /// `domain` of docs.toml: the host the site is served at.
    domain: []const u8,
    /// The pages, home first (see the file comment), and the example roots.
    links: links.Site,
    sections: []const Section,
};

/// What `load` makes of a docs.toml.
pub const Loaded = union(enum) {
    site: Site,
    /// It is not TOML, or its schema refuses it: the first fault, for exit 2.
    unusable: []const u8,
    /// Its pages cannot all be written: one line per refusal, for exit 1.
    refused: []const []const u8,
};

/// The site of the docs.toml `docs` (its name, for messages), whose bytes are `src`.
pub fn load(alloc: Allocator, docs: []const u8, src: []const u8) Allocator.Error!Loaded {
    var parsed: toml.Report = .{};
    const root = toml.parse(alloc, src, .{}, &parsed) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.InvalidToml => {
            const f = parsed.failure.?;
            return .{ .unusable = try std.fmt.allocPrint(alloc, "{s}:{d}: not TOML: {s}", .{ docs, f.line, f.class.message() }) };
        },
    };
    var found: schema.Found = .{ .arena = alloc };
    const m = try schema.decode(&found, docs, root);
    if (found.list.items.len > 0) {
        const r = found.list.items[0];
        return .{ .unusable = try std.fmt.allocPrint(alloc, "{s}:{d}: {s}: {s} (docblocks manifest names every refusal)", .{ r.file, r.line, r.code, r.message }) };
    }
    const home = m.home.?.text;
    var pages = std.ArrayList(links.Page).empty;
    var refused = std.ArrayList([]const u8).empty;
    const domain = root.get("domain");
    if (domain == null) try refused.append(alloc, "site-domain: docs.toml has no `domain`, the host the site is served at, " ++
        "which sitemap.xml and robots.txt name its pages by");
    _ = try add(alloc, &pages, &refused, home, home);
    const sections = try alloc.alloc(Section, m.sections.len);
    for (m.sections, sections) |s, *out| {
        const at = try alloc.alloc(usize, s.pages.len);
        for (s.pages, at) |p, *i| i.* = try add(alloc, &pages, &refused, home, p.text);
        out.* = .{ .name = s.name.text, .pages = at };
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };
    const examples = try alloc.alloc([]const u8, m.examples.len);
    for (m.examples, examples) |e, *out| out.* = e.text;
    return .{ .site = .{
        .name = root.get("name").?.string,
        .lang = root.get("lang").?.string,
        .domain = domain.?.string,
        .links = .{ .pages = pages.items, .examples = examples },
        .sections = sections,
    } };
}

/// The URLs no page may be at: a file dist writes at the root of the site has the name of each (see the file comment).
const reserved = [_][]const u8{ "/404.html/", "/robots.txt/", "/sitemap.xml/" };

/// The index of `path` in `pages`, added with its URL when it is not there yet; a refusal in `refused` when another page has its URL.
fn add(alloc: Allocator, pages: *std.ArrayList(links.Page), refused: *std.ArrayList([]const u8), home: []const u8, path: []const u8) Allocator.Error!usize {
    for (pages.items, 0..) |p, i| {
        if (std.mem.eql(u8, p.path, path)) return i;
    }
    const url = try urlOf(alloc, home, path);
    for (reserved) |r| {
        if (std.mem.eql(u8, url, r)) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-url-reserved: {s} would be at {s}, " ++
            "where dist writes the file {s}", .{ path, url, r[1 .. r.len - 1] }));
    }
    for (pages.items) |p| {
        if (std.mem.eql(u8, p.url, url)) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-url-twice: {s} and {s} are both at {s}", .{ p.path, path, url }));
    }
    try pages.append(alloc, .{ .path = path, .url = url });
    return pages.items.len - 1;
}

/// The URL of the page `path` of a site whose home page is `home` (see the file comment).
pub fn urlOf(alloc: Allocator, home: []const u8, path: []const u8) Allocator.Error![]const u8 {
    if (std.mem.eql(u8, path, home)) return "/";
    const base = std.fs.path.basename(path);
    if (std.mem.eql(u8, base, "index.md") or std.mem.eql(u8, base, "README.md")) {
        const dir = path[0 .. path.len - base.len];
        return std.mem.concat(alloc, u8, &.{ "/", dir });
    }
    const stem = if (std.mem.endsWith(u8, path, ".md")) path[0 .. path.len - 3] else path;
    return std.mem.concat(alloc, u8, &.{ "/", stem, "/" });
}

/// The URL of the raw twin of the page at `url`: `/index.md` for `/`, else `url` without its trailing `/` and with `.md`.
pub fn rawUrlOf(alloc: Allocator, url: []const u8) Allocator.Error![]const u8 {
    if (url.len == 1) return "/index.md";
    return std.mem.concat(alloc, u8, &.{ url[0 .. url.len - 1], ".md" });
}

/// The file of dist the page at `url` is written to: `index.html` under the URL's directory.
pub fn fileOf(alloc: Allocator, url: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(alloc, u8, &.{ url[1..], "index.html" });
}
