// SPDX-License-Identifier: Apache-2.0
//! The site written into dist: every page of docs.toml as its HTML document, 404.html, the style sheets, a copy of each example file a
//! page links to, robots.txt and sitemap.xml. Nothing is written until every page is rendered and checked, so a refused site leaves no
//! page behind.
//!
//! 1. Each page (site.zig, in its order) is read from the tree and rendered (render.zig), its links resolved on the site (links.zig).
//!    A page that refuses (a diagram, `link-escape`) or has no H1, the title it is listed by (`page-h1`), refuses the site.
//! 2. The example files the pages link to are each looked at, once: one that is not there, or is not a file, is exit 2 before anything
//!    is written. Each of at most `max_view_bytes` is read, and a page that links to one is rendered again with them, so a link to a
//!    short one shows it (render.zig, `max_view_lines`).
//! 3. The navigation is the sections of docs.toml, each page by its title (layout.zig); each page is laid out in its document, and a
//!    document holding what the Content-Security-Policy would block (csp.zig) refuses the site, `csp-inline`.
//! 4. Written, each under `out`: the page at `/` to `index.html`, the page at `/docs/x/` to `docs/x/index.html` (site.zig, `fileOf`);
//!    `404.html`, the page of an address the site does not have, with the same navigation and the body and title of
//!    assets/404.html (assets/assets.zig); assets/theme.css and assets/site.css to `assets/<hash>/`; each example file linked, once,
//!    copied byte for byte to `examples/<its path from the tree's root>`, the path of its URL (links.zig), in the order of the paths; and
//!    `robots.txt` and `sitemap.xml` (sitemap.zig), which list the pages by their URL at `domain` of docs.toml.
//!
//! What is written depends on the bytes of docs.toml, of the pages and of the example files alone: no clock, no path of the tree or of
//! `out`, no order but docs.toml's and the paths'.

const std = @import("std");
const assets = @import("assets");
const csp = @import("csp.zig");
const layout = @import("layout.zig");
const render = @import("render.zig");
const site = @import("site.zig");
const sitemap = @import("sitemap.zig");
const Allocator = std.mem.Allocator;

/// A page larger than this is not read (exit 2).
pub const max_page_bytes = 16 << 20;

/// An example file larger than this is copied but not read, and gets no view: 80 lines of it would be lines no page shows well.
pub const max_view_bytes = 1 << 20;

/// The URL of 404.html: on no page's navigation, so no link is marked as the page itself.
const not_found_url = "/404.html";

pub const Outcome = union(enum) {
    written,
    /// The site is refused, one line per refusal (exit 1); nothing is written.
    refused: []const []const u8,
    /// A file cannot be read or written (exit 2). Every page and example file is read or looked at before anything is written; what
    /// was written before a file that cannot be written stays.
    failed: []const u8,
};

/// Renders every page of `s`, each read from `tree` (the directory of docs.toml), and writes the site into `out`, named `out_name` in a
/// message.
pub fn write(alloc: Allocator, s: site.Site, tree: std.fs.Dir, out: std.fs.Dir, out_name: []const u8) Allocator.Error!Outcome {
    const pages = s.links.pages;
    const rendered = try alloc.alloc(render.Page, pages.len);
    const sources = try alloc.alloc([]const u8, pages.len);
    var refused = std.ArrayList([]const u8).empty;
    for (pages, rendered, sources) |p, *r, *bytes| {
        bytes.* = tree.readFileAlloc(alloc, p.path, max_page_bytes) catch |e| return cannotRead(alloc, p.path, e);
        r.* = switch (try render.html(alloc, p.path, bytes.*, s.links, &.{})) {
            .page => |ok| ok,
            .refused => |why| {
                try refused.appendSlice(alloc, why);
                continue;
            },
        };
        if (r.title == null) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-h1: {s}: has no H1, the title the page is listed by", .{p.path}));
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };

    // Each example file linked, once, in the order of the paths, looked at before anything is written; the ones small enough, read.
    var examples = std.ArrayList([]const u8).empty;
    for (rendered) |r| {
        for (r.examples) |e| {
            if (!contains(examples.items, e)) try examples.append(alloc, e);
        }
    }
    std.mem.sort([]const u8, examples.items, {}, lessThan);
    var files = std.ArrayList(render.File).empty;
    for (examples.items) |e| {
        const st = tree.statFile(e) catch |err| return cannotRead(alloc, e, err);
        if (st.kind != .file) return .{ .failed = try std.fmt.allocPrint(alloc, "cannot read {s}: not a file", .{e}) };
        if (st.size > max_view_bytes) continue;
        const bytes = tree.readFileAlloc(alloc, e, max_view_bytes) catch |err| return cannotRead(alloc, e, err);
        try files.append(alloc, .{ .path = e, .bytes = bytes });
    }
    // A page that links to an example file, rendered again with the files: the same page (it rendered once), with their views.
    for (pages, rendered, sources) |p, *r, bytes| {
        if (r.examples.len == 0) continue;
        r.* = (try render.html(alloc, p.path, bytes, s.links, files.items)).page;
    }

    const hash = assets.hashOf(&assets.files);
    const nav = try alloc.alloc(layout.NavSection, s.sections.len);
    for (s.sections, nav) |section, *n| {
        const items = try alloc.alloc(layout.NavItem, section.pages.len);
        for (section.pages, items) |i, *item| item.* = .{ .title = rendered[i].title.?, .url = pages[i].url };
        n.* = .{ .name = section.name, .items = items };
    }
    const documents = try alloc.alloc([]u8, pages.len);
    for (pages, rendered, documents) |p, r, *d| {
        d.* = try layout.write(alloc, .{
            .lang = s.lang,
            .site = s.name,
            .title = r.title.?,
            .url = p.url,
            .raw_url = try site.rawUrlOf(alloc, p.url),
            .assets = &hash,
            .nav = nav,
            .body = r.html,
        });
        if (csp.check(d.*)) |f| try refused.append(alloc, try std.fmt.allocPrint(alloc, "csp-inline: {s}: line {d} of its HTML holds a {s} (`{s}`), " ++
            "which the Content-Security-Policy of the site blocks", .{ p.path, f.line, @tagName(f.kind), f.name }));
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };
    const not_found = try layout.write(alloc, .{
        .lang = s.lang,
        .site = s.name,
        .title = assets.not_found_title,
        .url = not_found_url,
        .raw_url = null,
        .assets = &hash,
        .nav = nav,
        .body = assets.not_found,
    });

    for (pages, documents) |p, d| {
        if (try put(alloc, out, out_name, try site.fileOf(alloc, p.url), d)) |why| return .{ .failed = why };
    }
    if (try put(alloc, out, out_name, not_found_url[1..], not_found)) |why| return .{ .failed = why };
    for (assets.files) |f| {
        if (try put(alloc, out, out_name, try std.mem.concat(alloc, u8, &.{ "assets/", &hash, "/", f.name }), f.bytes)) |why| return .{ .failed = why };
    }
    for (examples.items) |e| {
        const to = try std.mem.concat(alloc, u8, &.{ "examples/", e });
        out.makePath(std.fs.path.dirname(to).?) catch |err| return .{ .failed = try cannotWrite(alloc, out_name, to, err) };
        tree.copyFile(e, out, to, .{}) catch |err| return .{ .failed = try std.fmt.allocPrint(alloc, "cannot copy {s} to {s}/{s}: {s}", .{ e, out_name, to, @errorName(err) }) };
    }
    const urls = try alloc.alloc([]const u8, pages.len);
    for (pages, urls) |p, *u| u.* = p.url;
    if (try put(alloc, out, out_name, "robots.txt", try sitemap.robots(alloc, s.domain))) |why| return .{ .failed = why };
    if (try put(alloc, out, out_name, "sitemap.xml", try sitemap.sitemap(alloc, s.domain, urls))) |why| return .{ .failed = why };
    return .written;
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Writes `bytes` to `file` under `out`, making its directory; why it could not, or null.
fn put(alloc: Allocator, out: std.fs.Dir, out_name: []const u8, file: []const u8, bytes: []const u8) Allocator.Error!?[]const u8 {
    const dir = std.fs.path.dirname(file) orelse ".";
    out.makePath(dir) catch |e| return try cannotWrite(alloc, out_name, file, e);
    out.writeFile(.{ .sub_path = file, .data = bytes }) catch |e| return try cannotWrite(alloc, out_name, file, e);
    return null;
}

/// The outcome of `path` that cannot be read for `e`: OutOfMemory returned as itself.
fn cannotRead(alloc: Allocator, path: []const u8, e: anyerror) Allocator.Error!Outcome {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return .{ .failed = try std.fmt.allocPrint(alloc, "cannot read {s}: {s}", .{ path, @errorName(e) }) };
}

fn cannotWrite(alloc: Allocator, out_name: []const u8, file: []const u8, e: anyerror) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, "cannot write {s}/{s}: {s}", .{ out_name, file, @errorName(e) });
}
