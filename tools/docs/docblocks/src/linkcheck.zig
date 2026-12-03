// SPDX-License-Identifier: Apache-2.0
//! `docblocks links`: every link of every page given (`--page`), held to the pages and the example files, and every anchor to the
//! headings GitHub anchors (slug.zig). Nothing is fetched: an external link is listed in the report, not checked.
//!
//!  1. Read docs.toml (toml.zig) and decode it (schema.zig). A docs.toml either refuses is not this verb's to report (`docblocks manifest`
//!     reports it): the run stops (`Result.failed`). The `--example-root` directories are the `[examples] roots` of docs.toml, both ways.
//!  2. Read each page and find its headings and links (scan.zig). The anchors of a page are the slugs of its headings, a repeat numbered.
//!  3. Each link, by its destination:
//!     - `https:` or `mailto:`: listed (`link-external-listed`), not fetched and not a refusal;
//!     - `http:`, and a GFM bare `www.` link (GitHub makes it http:): `link-http`;
//!     - any other scheme, `//host`, or a path from `/`: `link-escape`, as a page's link is relative to the page, as GitHub resolves it;
//!     - `#anchor`: an anchor of the page itself;
//!     - a relative path (percent-decoded, its `?query` dropped) resolved against the page's directory: one that climbs above the
//!       repository is `link-escape`; a page given is the target; a path under an example root must be a file or directory there
//!       (`link-dead` when it is not); a Markdown path, or a path under a `[pages]` root, that is no page given is `link-dead`; any other
//!       path leaves the site (`link-escape`): the site carries the pages and the example files, nothing else.
//!  4. An anchor (`#...`, percent-decoded) on a page, or on a Markdown file under an example root, is one of its headings' anchors; on any
//!     other file it is a line anchor of GitHub's, `#L<n>` or `#L<n>-L<m>`; a directory has none. Else `anchor-dead`.
//!
//! A refusal names the page and the line of the link's destination. A file given (or an example `.md` file an anchor needs) that cannot
//! be read stops the run (`Result.failed`), as a fault of the build, not of the page.

const std = @import("std");
const docs = @import("toml.zig");
const schema = @import("schema.zig");
const scan = @import("scan.zig");
const slug = @import("slug.zig");
const md = @import("inline.zig");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;

/// The codes of the refusals of `docblocks links`, as the report writes them (its tag). tools/docs/README.md has the table.
pub const Code = enum {
    @"anchor-dead",
    @"link-dead",
    @"link-escape",
    @"link-http",
};

/// The code of a row of the report's `listed` array: an external link, not fetched.
pub const listed_code = "link-external-listed";

pub const Input = struct {
    /// The docs.toml, relative to the repository.
    docs: []const u8,
    /// The pages, relative to the repository.
    pages: []const []const u8,
    /// The example roots, relative to the repository.
    example_roots: []const []const u8,
};

pub const Checked = struct {
    refusals: []report.Refusal,
    /// The external links, a row each (code `link-external-listed`, the URL as the message).
    listed: []report.Refusal,
};

pub const Result = union(enum) {
    checked: Checked,
    /// Why the run stops, said for a person (exit 2).
    failed: []const u8,
};

/// The longest file the check reads.
pub const max_file = 16 * 1024 * 1024;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether `path` is `dir` or lies under it.
fn under(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    return path.len == dir.len or path[dir.len] == '/';
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A Markdown file and the anchors of its headings.
const Anchored = struct { path: []const u8, scanned: scan.Page, anchors: []const []const u8 };

const Read = union(enum) { bytes: []const u8, failed: anyerror };

fn readFile(arena: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!Read {
    const bytes = dir.readFileAlloc(arena, path, max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = e },
    };
    return .{ .bytes = bytes };
}

/// The headings, links and anchors of the Markdown file `path`, whose bytes are `text`.
fn anchored(arena: Allocator, path: []const u8, text: []const u8) Allocator.Error!Anchored {
    const scanned = try scan.read(arena, text);
    var g: slug.Slugger = .{};
    const anchors = try arena.alloc([]const u8, scanned.headings.len);
    for (scanned.headings, anchors) |h, *a| a.* = try g.next(arena, h.text);
    return .{ .path = path, .scanned = scanned, .anchors = anchors };
}

/// `rel` resolved against the directory of `page` (both relative to the repository, parts split on `/`), or null when it climbs above
/// the repository. The repository itself is "".
pub fn resolve(arena: Allocator, page: []const u8, rel: []const u8) Allocator.Error!?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, std.fs.path.dirnamePosix(page) orelse "", '/');
    while (it.next()) |p| {
        if (p.len > 0) try parts.append(arena, p);
    }
    var rest = std.mem.splitScalar(u8, rel, '/');
    while (rest.next()) |p| {
        if (p.len == 0 or eql(p, ".")) continue;
        if (eql(p, "..")) {
            if (parts.pop() == null) return null;
            continue;
        }
        try parts.append(arena, p);
    }
    return try std.mem.join(arena, "/", parts.items);
}

/// Whether `frag` is one of GitHub's line anchors: `L<n>` or `L<n>-L<m>`.
fn lineAnchor(frag: []const u8) bool {
    var halves = std.mem.splitScalar(u8, frag, '-');
    var n: usize = 0;
    while (halves.next()) |h| : (n += 1) {
        if (h.len < 2 or h[0] != 'L') return false;
        for (h[1..]) |c| {
            if (!std.ascii.isDigit(c)) return false;
        }
    }
    return n <= 2;
}

/// What a file of an example root is.
const Kind = enum { missing, file, directory };

fn kindOf(dir: std.fs.Dir, path: []const u8) Kind {
    var d = dir.openDir(path, .{}) catch {
        const f = dir.openFile(path, .{}) catch return .missing;
        f.close();
        return .file;
    };
    d.close();
    return .directory;
}

const Check = struct {
    arena: Allocator,
    dir: std.fs.Dir,
    m: schema.Manifest,
    example_roots: []const []const u8,
    pages: []const Anchored,
    /// The Markdown files of the example roots read so far, for their anchors.
    examples: std.ArrayList(Anchored) = .empty,
    refusals: std.ArrayList(report.Refusal) = .empty,
    listed: std.ArrayList(report.Refusal) = .empty,
    /// A file an anchor needs that could not be read: the run stops.
    failed: ?[]const u8 = null,

    fn refuse(c: *Check, file: []const u8, line: u32, code: Code, message: Allocator.Error![]u8) Allocator.Error!void {
        try c.refusals.append(c.arena, .{ .file = file, .line = line, .code = @tagName(code), .message = try message });
    }

    fn page(c: *const Check, path: []const u8) ?*const Anchored {
        for (c.pages) |*p| {
            if (eql(p.path, path)) return p;
        }
        return null;
    }

    fn exampleRoot(c: *const Check, path: []const u8) ?[]const u8 {
        for (c.example_roots) |r| {
            if (under(path, r)) return r;
        }
        return null;
    }

    fn pagesRoot(c: *const Check, path: []const u8) bool {
        for (c.m.roots) |r| {
            if (under(path, r.text)) return true;
        }
        return false;
    }

    /// The anchors of the example file `path`, read the first time one is asked for; null when it cannot be read (`failed` says why).
    fn exampleAnchors(c: *Check, path: []const u8) Allocator.Error!?*const Anchored {
        for (c.examples.items) |*e| {
            if (eql(e.path, path)) return e;
        }
        const text = switch (try readFile(c.arena, c.dir, path)) {
            .bytes => |b| b,
            .failed => |e| {
                c.failed = try std.fmt.allocPrint(c.arena, "cannot read the example file {s}: {s}", .{ path, @errorName(e) });
                return null;
            },
        };
        try c.examples.append(c.arena, try anchored(c.arena, path, text));
        return &c.examples.items[c.examples.items.len - 1];
    }

    fn all(c: *Check) Allocator.Error!void {
        for (c.pages) |*p| {
            for (p.scanned.links) |l| {
                try c.link(p, l);
                if (c.failed != null) return;
            }
        }
    }

    /// The anchor `frag` of the Markdown file `target`: one of its anchors, or a refusal.
    fn anchor(c: *Check, from: *const Anchored, l: scan.Link, target: *const Anchored, frag: []const u8) Allocator.Error!void {
        for (target.anchors) |a| {
            if (eql(a, frag)) return;
        }
        try c.refuse(from.path, l.line, .@"anchor-dead", std.fmt.allocPrint(c.arena, "the link `{s}`: `{s}` has no heading whose anchor is `#{s}`", .{
            try md.shown(c.arena, l.dest), target.path, try md.shown(c.arena, frag),
        }));
    }

    fn link(c: *Check, p: *const Anchored, l: scan.Link) Allocator.Error!void {
        const a = c.arena;
        const dest = l.dest;
        const show = try md.shown(a, dest);
        if (l.kind == .bare and std.ascii.startsWithIgnoreCase(dest, "www.")) {
            return c.refuse(p.path, l.line, .@"link-http", std.fmt.allocPrint(a, "the bare link `{s}` is an http: link on GitHub; write it https://{s}", .{ show, show }));
        }
        if (md.scheme(dest)) |name| {
            if (std.ascii.eqlIgnoreCase(name, "https") or std.ascii.eqlIgnoreCase(name, "mailto")) {
                return c.listed.append(a, .{ .file = p.path, .line = l.line, .code = listed_code, .message = show });
            }
            if (std.ascii.eqlIgnoreCase(name, "http")) {
                return c.refuse(p.path, l.line, .@"link-http", std.fmt.allocPrint(a, "the link `{s}` is plain http:; an external link is https:", .{show}));
            }
            return c.refuse(p.path, l.line, .@"link-escape", std.fmt.allocPrint(a, "the link `{s}` has the scheme `{s}:`; a link is relative to its page, https: or mailto:", .{
                show, name,
            }));
        }
        if (std.mem.startsWith(u8, dest, "/")) {
            return c.refuse(p.path, l.line, .@"link-escape", std.fmt.allocPrint(a, "the link `{s}` is absolute; a link is relative to its page, as GitHub resolves it", .{show}));
        }
        const hash = std.mem.indexOfScalar(u8, dest, '#');
        const before = dest[0 .. hash orelse dest.len];
        const frag = try md.percentDecode(a, if (hash) |h| dest[h + 1 ..] else "");
        const path = try md.percentDecode(a, before[0 .. std.mem.indexOfScalar(u8, before, '?') orelse before.len]);
        if (path.len == 0) {
            if (frag.len > 0) try c.anchor(p, l, p, frag);
            return;
        }
        const target = (try resolve(a, p.path, path)) orelse {
            return c.refuse(p.path, l.line, .@"link-escape", std.fmt.allocPrint(a, "the link `{s}` climbs above the repository", .{show}));
        };
        if (c.page(target)) |t| {
            if (frag.len > 0) try c.anchor(p, l, t, frag);
            return;
        }
        if (c.exampleRoot(target)) |root| {
            switch (kindOf(c.dir, target)) {
                .missing => return c.refuse(p.path, l.line, .@"link-dead", std.fmt.allocPrint(a, "the link `{s}` names `{s}`, which is not in the example root `{s}`", .{
                    show, try md.shown(a, target), root,
                })),
                .directory => if (frag.len > 0) return c.refuse(p.path, l.line, .@"anchor-dead", std.fmt.allocPrint(a, "the link `{s}`: `{s}` is a directory, which has no " ++
                    "anchor", .{ show, try md.shown(a, target) })),
                .file => if (frag.len > 0) {
                    if (std.mem.endsWith(u8, target, ".md")) {
                        const t = (try c.exampleAnchors(target)) orelse return;
                        return c.anchor(p, l, t, frag);
                    }
                    if (!lineAnchor(frag)) return c.refuse(p.path, l.line, .@"anchor-dead", std.fmt.allocPrint(a, "the link `{s}`: `{s}` is not Markdown, and its " ++
                        "only anchors are lines, `#L<n>` or `#L<n>-L<m>`", .{ show, try md.shown(a, target) }));
                },
            }
            return;
        }
        if (std.mem.endsWith(u8, target, ".md") or c.pagesRoot(target)) {
            return c.refuse(p.path, l.line, .@"link-dead", std.fmt.allocPrint(a, "the link `{s}` names `{s}`, which is not a page", .{ show, try md.shown(a, target) }));
        }
        return c.refuse(p.path, l.line, .@"link-escape", std.fmt.allocPrint(a, "the link `{s}` names `{s}`, which is neither a page nor under an example root: it is " ++
            "not on the site", .{ show, try md.shown(a, target) }));
    }
};

/// The sorted `--example-root` values that are not `[examples] roots` of docs.toml, and the roots that are not given, as a message; null
/// when the two agree.
fn rootsDiffer(arena: Allocator, given: []const []const u8, m: schema.Manifest) Allocator.Error!?[]const u8 {
    const want = try arena.alloc([]const u8, m.examples.len);
    for (m.examples, want) |e, *w| w.* = e.text;
    std.mem.sort([]const u8, want, {}, lessThan);
    const got = try arena.dupe([]const u8, given);
    std.mem.sort([]const u8, got, {}, lessThan);
    for (got) |g| {
        for (want) |w| {
            if (eql(g, w)) break;
        } else return try std.fmt.allocPrint(arena, "--example-root {s} is not one of the `[examples] roots` of docs.toml", .{g});
    }
    for (want) |w| {
        for (got) |g| {
            if (eql(g, w)) break;
        } else return try std.fmt.allocPrint(arena, "the `[examples] roots` of docs.toml name {s}, which is not given as --example-root", .{w});
    }
    return null;
}

/// Checks the links of the pages of `input`, each file read from `dir`.
pub fn run(arena: Allocator, dir: std.fs.Dir, input: Input) Allocator.Error!Result {
    const src = switch (try readFile(arena, dir, input.docs)) {
        .bytes => |b| b,
        .failed => |e| return .{ .failed = try std.fmt.allocPrint(arena, "cannot read --docs {s}: {s}", .{ input.docs, @errorName(e) }) },
    };
    const refused = try std.fmt.allocPrint(arena, "{s} does not pass its schema; `docblocks manifest` reports why", .{input.docs});
    const root = switch (try docs.read(arena, input.docs, src, .{})) {
        .refused => return .{ .failed = refused },
        .doc => |d| d,
    };
    var f: schema.Found = .{ .arena = arena };
    const m = try schema.decode(&f, input.docs, root);
    if (f.list.items.len > 0) return .{ .failed = refused };
    if (try rootsDiffer(arena, input.example_roots, m)) |why| return .{ .failed = why };
    const pages = try arena.alloc(Anchored, input.pages.len);
    for (input.pages, pages) |path, *p| {
        const text = switch (try readFile(arena, dir, path)) {
            .bytes => |b| b,
            .failed => |e| return .{ .failed = try std.fmt.allocPrint(arena, "cannot read --page {s}: {s}", .{ path, @errorName(e) }) },
        };
        p.* = try anchored(arena, path, text);
    }
    var c: Check = .{ .arena = arena, .dir = dir, .m = m, .example_roots = input.example_roots, .pages = pages };
    try c.all();
    if (c.failed) |why| return .{ .failed = why };
    return .{ .checked = .{ .refusals = c.refusals.items, .listed = c.listed.items } };
}
