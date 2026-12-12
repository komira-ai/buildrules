// SPDX-License-Identifier: Apache-2.0
//! The site written into dist: every page of docs.toml as its HTML document and its raw twin, 404.html, the style sheets, a copy of each
//! example file a page links to, the skill, llms.txt and llms-full.txt, robots.txt and sitemap.xml. Nothing is written until every page
//! is rendered and checked, so a refused site leaves no page behind.
//!
//! 1. Each page (site.zig, in its order) is read from the tree, or is a reference page the build wrote (site.zig, `withReference`), and
//!    is rendered (render.zig), its links resolved on the site (links.zig).
//!    A page that refuses (a diagram, `link-escape`) or has no H1, the title it is listed by (`page-h1`), refuses the site.
//! 2. The example files the pages link to are each read, once: one that is not there, is not a file, or is larger than a page may be, is
//!    exit 2 before anything is written. A page that links to one is rendered again with those of at most `max_view_bytes`, so a link to a
//!    short one shows it (render.zig, `max_view_lines`). Then the skill, when docs.toml has `[skill]`: the bundle `skillbundle assemble`
//!    wrote for it, read from the directory given (`--skill`, the assembler's `--out`): the tree `<name>/` (every file of it, through
//!    skillbundle validate's reader of a tree, which takes files and directories only) and its tarball `<name>.tar.gz`. A docs.toml with
//!    `[skill]` and no bundle, a bundle and no `[skill]`, and a tree or tarball that is not there or cannot be read are exit 2, before
//!    anything is written: a site with a skill is never published without it.
//! 3. The navigation is the sections of docs.toml, then a section Reference of the command reference and the API pages directly under
//!    `reference/api/` when the site has reference pages, each page by its title (layout.zig); each page is laid out in its document, and a
//!    document holding what the Content-Security-Policy would block (csp.zig) refuses the site, `csp-inline`.
//! 4. Written, each under `out`: the page at `/` to `index.html`, the page at `/docs/x/` to `docs/x/index.html` (site.zig, `fileOf`);
//!    `404.html`, the page of an address the site does not have, with the same navigation and the body and title of
//!    assets/404.html (assets/assets.zig); the raw twin of each page (twin.zig) to the path of its raw URL, `index.md` and `docs/x.md`;
//!    assets/theme.css and assets/site.css to `assets/<hash>/`; each example file linked, once, copied byte for byte to
//!    `examples/<its path from the tree's root>`, the path of its URL (links.zig), in the order of the paths; the skill's tree, each file
//!    byte for byte, to `skills/<name>/` and its tarball, byte for byte, to `skills/<name>.tar.gz`; llms.txt and llms-full.txt
//!    (llms.zig); and `robots.txt` and `sitemap.xml` (sitemap.zig), which list the pages by their URL at `domain` of docs.toml.
//!
//! llms.txt lists the sections of docs.toml with each page's title, the URL of its raw twin and its note (the section's `note`, else the
//! first sentence of the page's first paragraph, render.zig); every reference page goes under `## Reference`, with no note; the pages
//! of the optional sections go under one `## Optional`. A home
//! page no section lists is the first page of the first section that is not optional, or of a section `Docs` before the optional ones
//! when there is none. The skill is the line of `## Skills`: its name, the URL of `skills/<name>/SKILL.md` and its `use_when`.
//! llms-full.txt holds each page's twin and the example files it links to that are text, and no skill (llms.zig says why).
//!
//! What is written depends on the bytes of docs.toml, of the pages and of the example files alone: no clock, no path of the tree or of
//! `out`, no order but docs.toml's and the paths'.

const std = @import("std");
const assets = @import("assets");
const bundle_reader = @import("skill_tarball");
const csp = @import("csp.zig");
const layout = @import("layout.zig");
const links = @import("links.zig");
const llms = @import("llms.zig");
const render = @import("render.zig");
const site = @import("site.zig");
const sitemap = @import("sitemap.zig");
const twin = @import("twin.zig");
const Allocator = std.mem.Allocator;

/// A page larger than this is not read (exit 2).
pub const max_page_bytes = 16 << 20;

/// An example file larger than this gets no view: 80 lines of it would be lines no page shows well.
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
/// message. `bundle` is the directory `skillbundle assemble` wrote the skill of `s` into (`--skill`); given exactly when `s` has a skill.
pub fn write(alloc: Allocator, s: site.Site, tree: std.fs.Dir, bundle: ?std.fs.Dir, out: std.fs.Dir, out_name: []const u8) Allocator.Error!Outcome {
    const pages = s.links.pages;
    const rendered = try alloc.alloc(render.Page, pages.len);
    const sources = try alloc.alloc([]const u8, pages.len);
    var refused = std.ArrayList([]const u8).empty;
    for (pages, rendered, sources) |p, *r, *bytes| {
        bytes.* = generatedOf(s, p.path) orelse (tree.readFileAlloc(alloc, p.path, max_page_bytes) catch |e| return cannotRead(alloc, p.path, e));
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

    // Each example file linked, once, in the order of the paths, read before anything is written; the ones small enough, given a view.
    var examples = std.ArrayList([]const u8).empty;
    for (rendered) |r| {
        for (r.examples) |e| {
            if (!contains(examples.items, e)) try examples.append(alloc, e);
        }
    }
    std.mem.sort([]const u8, examples.items, {}, lessThan);
    const example_bytes = try alloc.alloc([]const u8, examples.items.len);
    var files = std.ArrayList(render.File).empty;
    for (examples.items, example_bytes) |e, *b| {
        const st = tree.statFile(e) catch |err| return cannotRead(alloc, e, err);
        if (st.kind != .file) return .{ .failed = try std.fmt.allocPrint(alloc, "cannot read {s}: not a file", .{e}) };
        b.* = tree.readFileAlloc(alloc, e, max_page_bytes) catch |err| return cannotRead(alloc, e, err);
        if (b.len <= max_view_bytes) try files.append(alloc, .{ .path = e, .bytes = b.* });
    }
    const skill = switch (try skillOf(alloc, s.skill, bundle)) {
        .skill => |k| k,
        .failed => |why| return .{ .failed = why },
    };
    // A page that links to an example file, rendered again with the files: the same page (it rendered once), with their views.
    for (pages, rendered, sources) |p, *r, bytes| {
        if (r.examples.len == 0) continue;
        r.* = (try render.html(alloc, p.path, bytes, s.links, files.items)).page;
    }

    const hash = assets.hashOf(&assets.files);
    const nav = try alloc.alloc(layout.NavSection, s.sections.len + @intFromBool(s.reference_nav.len > 0));
    for (s.sections, nav[0..s.sections.len]) |section, *n| n.* = .{ .name = section.name, .items = try navItems(alloc, pages, rendered, section.pages) };
    if (s.reference_nav.len > 0) nav[s.sections.len] = .{ .name = reference_section, .items = try navItems(alloc, pages, rendered, s.reference_nav) };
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

    const twins = try alloc.alloc([]u8, pages.len);
    for (pages, sources, twins) |p, bytes, *t| t.* = try twin.write(alloc, p.path, bytes, s.links, s.domain);
    var in = try llmsInput(alloc, s, rendered, twins, .{ .paths = examples.items, .bytes = example_bytes });
    if (skill) |k| in.skills = try alloc.dupe(llms.Item, &.{.{
        .title = k.name,
        .path = try std.mem.concat(alloc, u8, &.{ "/skills/", k.name, "/SKILL.md" }),
        .note = k.use_when,
        .text = "",
    }});
    const index = try llms.index(alloc, in);
    const full = try llms.full(alloc, in);

    for (pages, documents) |p, d| {
        if (try put(alloc, out, out_name, try site.fileOf(alloc, p.url), d)) |why| return .{ .failed = why };
    }
    if (try put(alloc, out, out_name, not_found_url[1..], not_found)) |why| return .{ .failed = why };
    for (pages, twins) |p, t| {
        if (try put(alloc, out, out_name, (try site.rawUrlOf(alloc, p.url))[1..], t)) |why| return .{ .failed = why };
    }
    for (assets.files) |f| {
        if (try put(alloc, out, out_name, try std.mem.concat(alloc, u8, &.{ "assets/", &hash, "/", f.name }), f.bytes)) |why| return .{ .failed = why };
    }
    for (examples.items) |e| {
        const to = try std.mem.concat(alloc, u8, &.{ "examples/", e });
        out.makePath(std.fs.path.dirname(to).?) catch |err| return .{ .failed = try cannotWrite(alloc, out_name, to, err) };
        tree.copyFile(e, out, to, .{}) catch |err| return .{ .failed = try std.fmt.allocPrint(alloc, "cannot copy {s} to {s}/{s}: {s}", .{ e, out_name, to, @errorName(err) }) };
    }
    if (skill) |k| {
        for (k.tree.files) |f| {
            if (try put(alloc, out, out_name, try std.mem.concat(alloc, u8, &.{ "skills/", k.name, "/", f.path }), f.bytes)) |why| return .{ .failed = why };
        }
        if (try put(alloc, out, out_name, try std.mem.concat(alloc, u8, &.{ "skills/", k.name, ".tar.gz" }), k.tarball)) |why| return .{ .failed = why };
    }
    if (try put(alloc, out, out_name, "llms.txt", index)) |why| return .{ .failed = why };
    if (try put(alloc, out, out_name, "llms-full.txt", full)) |why| return .{ .failed = why };
    const urls = try alloc.alloc([]const u8, pages.len);
    for (pages, urls) |p, *u| u.* = p.url;
    if (try put(alloc, out, out_name, "robots.txt", try sitemap.robots(alloc, s.domain))) |why| return .{ .failed = why };
    if (try put(alloc, out, out_name, "sitemap.xml", try sitemap.sitemap(alloc, s.domain, urls))) |why| return .{ .failed = why };
    return .written;
}

/// The name of the section of the reference pages, in the navigation and in llms.txt (docs.toml may not name a section so).
const reference_section = "Reference";

/// The navigation's items of the pages `at` (indices into `pages`), each by its title.
fn navItems(alloc: Allocator, pages: []const links.Page, rendered: []const render.Page, at: []const usize) Allocator.Error![]layout.NavItem {
    const items = try alloc.alloc(layout.NavItem, at.len);
    for (at, items) |i, *item| item.* = .{ .title = rendered[i].title.?, .url = pages[i].url };
    return items;
}

/// The bytes of the page `path` when it is no file of the tree (a reference page), or null.
fn generatedOf(s: site.Site, path: []const u8) ?[]const u8 {
    for (s.generated) |g| {
        if (std.mem.eql(u8, g.path, path)) return g.bytes;
    }
    return null;
}

/// The skill of the site, as dist publishes it: its name and `use_when` (docs.toml), and its tree and tarball as the assembler wrote them.
const Skill = struct { name: []const u8, use_when: []const u8, tree: bundle_reader.Tree, tarball: []const u8 };

const SkillOf = union(enum) { skill: ?Skill, failed: []const u8 };

/// The skill `wanted` (docs.toml's `[skill]`) read from `bundle`, or null when there is neither; why not, for exit 2, when only one of
/// them is there or the bundle cannot be read.
fn skillOf(alloc: Allocator, wanted: ?site.Skill, bundle: ?std.fs.Dir) Allocator.Error!SkillOf {
    const k = wanted orelse {
        if (bundle == null) return .{ .skill = null };
        return .{ .failed = "a skill bundle is given (--skill), but docs.toml has no [skill]" };
    };
    const b = bundle orelse return .{ .failed = try std.fmt.allocPrint(alloc, "docs.toml has the skill {s}: render needs its bundle, the directory " ++
        "`skillbundle assemble` wrote it into (--skill)", .{k.name}) };
    var dir = b.openDir(k.name, .{ .iterate = true }) catch |e| return .{ .failed = try std.fmt.allocPrint(alloc, "cannot read the skill bundle {s}/: {s}", .{ k.name, @errorName(e) }) };
    defer dir.close();
    const tree = switch (try bundle_reader.readTree(alloc, dir, k.name)) {
        .tree => |x| x,
        .unreadable => |why| return .{ .failed = try std.fmt.allocPrint(alloc, "the skill bundle: {s}", .{why}) },
    };
    const name = try std.mem.concat(alloc, u8, &.{ k.name, ".tar.gz" });
    const tarball = b.readFileAlloc(alloc, name, bundle_reader.max_tar) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return .{ .failed = try std.fmt.allocPrint(alloc, "cannot read the skill bundle's {s}: {s}", .{ name, @errorName(e) }) };
    };
    return .{ .skill = .{ .name = k.name, .use_when = k.use_when, .tree = tree, .tarball = tarball } };
}

/// The example files of the site, in the order of their paths, and the bytes of each.
const Examples = struct { paths: []const []const u8, bytes: []const []const u8 };

/// What llms.txt and llms-full.txt are written from: the sections of `s`, each page with its title, its raw twin (`twins`) and its note,
/// and the example files it links to that are text (see the file comment).
fn llmsInput(alloc: Allocator, s: site.Site, rendered: []const render.Page, twins: []const []u8, examples: Examples) Allocator.Error!llms.Input {
    var sections = std.ArrayList(llms.Section).empty;
    var optional = std.ArrayList(llms.Item).empty;
    var home_listed = false;
    for (s.sections) |section| {
        const items = try alloc.alloc(llms.Item, section.pages.len);
        for (section.pages, items) |i, *item| {
            home_listed = home_listed or i == 0;
            item.* = try itemOf(alloc, s, rendered, twins, examples, i, section.note);
        }
        if (section.optional) {
            try optional.appendSlice(alloc, items);
        } else {
            try sections.append(alloc, .{ .name = section.name, .items = items });
        }
    }
    if (!home_listed) {
        const home = try itemOf(alloc, s, rendered, twins, examples, 0, null);
        if (sections.items.len > 0) {
            sections.items[0].items = try std.mem.concat(alloc, llms.Item, &.{ &.{home}, sections.items[0].items });
        } else {
            try sections.append(alloc, .{ .name = "Docs", .items = try alloc.dupe(llms.Item, &.{home}) });
        }
    }
    // The reference pages, each with no note: the first sentence of a generated page is its header line, not a summary of it.
    var reference = std.ArrayList(llms.Item).empty;
    for (s.reference) |i| try reference.append(alloc, try itemOf(alloc, s, rendered, twins, examples, i, ""));
    return .{ .name = s.name, .summary = s.summary, .domain = s.domain, .sections = sections.items, .reference = reference.items, .optional = optional.items };
}

/// The line and the part of llms-full.txt of the page `i` of `s`, its note `note` when its section has one.
fn itemOf(alloc: Allocator, s: site.Site, rendered: []const render.Page, twins: []const []u8, examples: Examples, i: usize, note: ?[]const u8) Allocator.Error!llms.Item {
    const r = rendered[i];
    var files = std.ArrayList(llms.File).empty;
    for (r.examples) |e| {
        for (examples.paths, examples.bytes) |path, bytes| {
            if (!std.mem.eql(u8, path, e) or !llms.isText(bytes) or linked(files.items, e)) continue;
            try files.append(alloc, .{ .path = e, .bytes = bytes });
        }
    }
    return .{
        .title = r.title.?,
        .path = try site.rawUrlOf(alloc, s.links.pages[i].url),
        .note = note orelse try llms.note(alloc, r.first),
        .text = twins[i],
        .files = files.items,
    };
}

fn linked(files: []const llms.File, path: []const u8) bool {
    for (files) |f| {
        if (std.mem.eql(u8, f.path, path)) return true;
    }
    return false;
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
