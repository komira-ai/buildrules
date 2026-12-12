// SPDX-License-Identifier: Apache-2.0
//! check-dist: a built site (dist) read as a reader's browser and the site's server would read it, before anything publishes it, and
//! each way it breaks refused with its code, its file, its line and one plain sentence. The port of the checks of the TypeScript site
//! generators (`check-dist.ts`, `csp.ts` and `links.ts` of the tierstore site), in the codes of the docs design, with the llms codes of
//! llms-lint (llms_lint.zig) run on the same files. It is written from the rules and not from the writer (dist.zig): it imports
//! nothing of it, so a bug the two shared would still show.
//!
//! A page is an `.html` file outside `examples/` and `skills/`. Each is read by check_html.zig, which reads tags as a browser does and
//! fails closed:
//!
//! - `html-scan`: a `<` the reader does not take for what a browser would (check_html.zig).
//! - `script-inline`: a `<script>` with text, or without one `src` that starts with `/assets/`.
//! - `style-inline`: a `<style>` element or a `style` attribute.
//! - `handler-attr`: an attribute named `on...` (an event handler).
//! - `url-scheme`: a URL attribute (check_html.isUrlAttr) whose URL is `javascript:`, `data:` or `vbscript:`, or cannot be decoded.
//! - `origin`: a URL attribute of any tag but `<a>` that names another origin (only a link may leave the site); a `url()` of a style
//!   sheet that does (check_css.zig).
//! - `csp`: a tag that loads what the policy (check_csp.zig) does not allow from the site itself (a frame, a form, a video, ...).
//! - `title`: a page without exactly one `<title>`, or with an empty one.
//! - `link-dead`, `anchor-dead`, `orphan`, `twin`: where the links go (check_links.zig); `link-dead` too for a module a script imports
//!   that dist does not hold.
//! - `css-import`, `contrast`: the style sheets (check_css.zig).
//! - `script-api`: what no script may use (check_js.zig).
//! - `file-kind`: a file outside `examples/` and `skills/` that is not `.html`, `.md`, `.css` or `.js`, nor `llms.txt`, `llms-full.txt`,
//!   `robots.txt` or `sitemap.xml` at the root; a style sheet or a script outside `assets/`; an `.html` file under `examples/` or
//!   `skills/`, which would be served as a page no check reads.
//! - `required`: no `index.html`, `llms.txt` or `llms-full.txt`.
//! - `budget`: a file, or what one page loads, larger than `budgets` allows.
//! - `skill-tree`, `skill-tarball`: a skill under `skills/` whose tree is not all linked from its SKILL.md, or whose tarball is not
//!   there or does not unpack to its tree (check_skills.zig).
//! - the llms codes: llms-lint's refusals of `llms.txt` and `llms-full.txt`, when dist holds both.
//!
//! Pure but for `lint`, which reads dist.

const std = @import("std");
const css = @import("check_css.zig");
const csp = @import("check_csp.zig");
const html = @import("check_html.zig");
const js = @import("check_js.zig");
const links = @import("check_links.zig");
const out = @import("check_out.zig");
const llms_lint = @import("llms_lint.zig");
const skills = @import("check_skills.zig");
const Allocator = std.mem.Allocator;
const quote = html.quote;

pub const Code = out.Code;
pub const Refusal = out.Refusal;
pub const File = llms_lint.File;

comptime {
    for (@typeInfo(llms_lint.Code).@"enum".fields) |f| {
        if (!@hasField(Code, f.name)) @compileError("check_out.Code lacks the llms-lint code " ++ f.name);
    }
}

/// The largest a file, or what one page loads, may be, in bytes. A page: the largest page of the repositories' docs is 181694 bytes of
/// Markdown, and its HTML about a third more; a script: the largest module of the TypeScript sites is about 45 KiB.
pub const budgets = struct {
    /// One HTML page.
    pub const page: usize = 512 << 10;
    /// One script.
    pub const script: usize = 64 << 10;
    /// The scripts one page loads, with every module they import.
    pub const page_scripts: usize = 128 << 10;
    /// One style sheet.
    pub const sheet: usize = 24 << 10;
    /// The style sheets one page links.
    pub const page_sheets: usize = 40 << 10;
};

/// The files a site holds.
pub const required = [_][]const u8{ "index.html", "llms-full.txt", "llms.txt" };

/// The files besides pages, raw pages, style sheets and scripts that dist holds at its root, and only there.
pub const root_files = [_][]const u8{ "llms-full.txt", "llms.txt", "robots.txt", "sitemap.xml" };

/// What `lint` found: the refusals (none when dist holds every rule), or why dist could not be read.
pub const Outcome = union(enum) { refusals: []const Refusal, failed: []const u8 };

/// Reads every regular file under `dist` (opened with `.iterate = true`) as llms-lint reads it (llms_lint.read) and checks them.
/// `failed` (the caller exits 2) with a one-line reason when dist cannot be walked or a file of it cannot be read. Allocates from
/// `alloc` and frees nothing: give it an arena.
pub fn lint(alloc: Allocator, dist: std.fs.Dir) Allocator.Error!Outcome {
    return switch (try llms_lint.read(alloc, dist)) {
        .files => |files| .{ .refusals = try check(alloc, files) },
        .failed => |why| .{ .failed = why },
    };
}

/// "<code>: <file>:<line>: <message>", or "<code>: <file>: <message>" when line is 0.
pub fn format(alloc: Allocator, r: Refusal) Allocator.Error![]const u8 {
    if (r.line == 0) return std.fmt.allocPrint(alloc, "{s}: {s}: {s}", .{ @tagName(r.code), r.file, r.message });
    return std.fmt.allocPrint(alloc, "{s}: {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message });
}

/// Every refusal of a dist holding `given` (every regular file of it, in any order), sorted by file, line, code, then message, each
/// once. Pure: no I/O. The slice, every message and every scratch value are allocated from `alloc` and none is freed: give it an arena.
pub fn check(alloc: Allocator, given: []const File) Allocator.Error![]const Refusal {
    var o: out.Out = .{ .alloc = alloc };
    const files = try alloc.dupe(File, given);
    std.mem.sort(File, files, {}, byPath);
    const paths = try alloc.alloc([]const u8, files.len);
    for (files, paths) |f, *p| p.* = f.path;
    const d = Dist{ .files = files, .paths = paths };

    for (required) |r| {
        if (!links.has(paths, r)) try o.add(.required, r, 0, std.fmt.allocPrint(o.alloc, "dist has no {s}, which every site holds", .{r}));
    }
    var pages: std.ArrayList(links.Page) = .empty;
    var sheets: std.ArrayList(css.Sheet) = .empty;
    for (files) |f| {
        switch (try kind(&o, f.path)) {
            .page => try pages.append(alloc, .{ .path = f.path, .tags = try d.page(&o, f) }),
            .sheet => {
                try sheets.append(alloc, .{ .path = f.path, .text = f.bytes });
                try over(&o, f.path, f.bytes.len, budgets.sheet, "a style sheet");
            },
            .script => try d.script(&o, f),
            .other => {},
        }
    }
    try css.check(&o, sheets.items);
    try links.check(&o, pages.items, paths);
    try skills.check(&o, files);
    if (d.bytesOf("llms.txt")) |llms| if (d.bytesOf("llms-full.txt")) |full| {
        for (try llms_lint.check(alloc, llms, full, files)) |r| {
            try o.list.append(alloc, .{ .code = codeOf(r.code), .file = r.file, .line = r.line, .message = r.message });
        }
    };
    std.mem.sort(Refusal, o.list.items, {}, lessThan);
    var n: usize = 0;
    for (o.list.items) |r| {
        if (n > 0 and same(o.list.items[n - 1], r)) continue;
        o.list.items[n] = r;
        n += 1;
    }
    return o.list.items[0..n];
}

fn codeOf(c: llms_lint.Code) Code {
    return switch (c) {
        inline else => |k| @field(Code, @tagName(k)),
    };
}

fn byPath(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

fn lessThan(_: void, a: Refusal, b: Refusal) bool {
    const by_file = std.mem.order(u8, a.file, b.file);
    if (by_file != .eq) return by_file == .lt;
    if (a.line != b.line) return a.line < b.line;
    if (a.code != b.code) return @intFromEnum(a.code) < @intFromEnum(b.code);
    return std.mem.lessThan(u8, a.message, b.message);
}

fn same(a: Refusal, b: Refusal) bool {
    return a.code == b.code and a.line == b.line and std.mem.eql(u8, a.file, b.file) and std.mem.eql(u8, a.message, b.message);
}

fn over(o: *out.Out, path: []const u8, bytes: usize, limit: usize, what: []const u8) Allocator.Error!void {
    if (bytes > limit) try o.add(.budget, path, 0, std.fmt.allocPrint(o.alloc, "{s} of {d} bytes; the budget is {d}", .{ what, bytes, limit }));
}

const Kind = enum { page, sheet, script, other };

/// What the file at `path` is; one that dist may not hold is refused, `file-kind`.
fn kind(o: *out.Out, path: []const u8) Allocator.Error!Kind {
    const ext = std.fs.path.extension(path);
    const html_file = std.mem.eql(u8, ext, ".html");
    // Copies of files a page or a skill links, of any kind; served as they are, so none may be a page.
    for ([_][]const u8{ "examples/", skills.dir }) |copies| {
        if (!std.mem.startsWith(u8, path, copies)) continue;
        if (html_file) try o.add(.@"file-kind", path, 0, std.fmt.allocPrint(o.alloc, "an HTML file under {s}, which would be served as a page no check reads", .{copies}));
        return .other;
    }
    if (html_file) return .page;
    const sheet = std.mem.eql(u8, ext, ".css");
    const script = std.mem.eql(u8, ext, ".js");
    if (sheet or script) {
        if (std.mem.startsWith(u8, path, "assets/")) return if (sheet) .sheet else .script;
        try o.add(.@"file-kind", path, 0, std.fmt.allocPrint(o.alloc, "a {s} outside assets/", .{if (sheet) "style sheet" else "script"}));
        return .other;
    }
    if (std.mem.eql(u8, ext, ".md")) return .other;
    for (root_files) |r| if (std.mem.eql(u8, path, r)) return .other;
    try o.add(.@"file-kind", path, 0, std.fmt.allocPrint(o.alloc, "a file dist does not publish: outside examples/ and skills/ it holds .html, .md, .css and .js files, and at its root llms.txt, llms-full.txt, robots.txt and sitemap.xml", .{}));
    return .other;
}

const Dist = struct {
    /// Sorted by path, and their paths.
    files: []const File,
    paths: []const []const u8,

    fn bytesOf(d: Dist, path: []const u8) ?[]const u8 {
        return d.files[links.indexOf(d.paths, path) orelse return null].bytes;
    }

    fn script(d: Dist, o: *out.Out, f: File) Allocator.Error!void {
        try over(o, f.path, f.bytes.len, budgets.script, "a script");
        for (try js.uses(o.alloc, f.bytes)) |u| {
            try o.add(.@"script-api", f.path, u.line, std.fmt.allocPrint(o.alloc, "the script uses {s}, which the policy or the rule of no markup from a string refuses", .{u.what}));
        }
        for (try js.imports(o.alloc, f.path, f.bytes)) |m| {
            if (!links.has(d.paths, m)) try o.add(.@"link-dead", f.path, 0, std.fmt.allocPrint(o.alloc, "the script imports {f}, which dist does not hold", .{quote(m)}));
        }
    }

    /// The tags of the page `f`, and the refusals of the page itself.
    fn page(d: Dist, o: *out.Out, f: File) Allocator.Error![]const html.Tag {
        const a = o.alloc;
        const s = try html.scan(a, f.bytes);
        for (s.problems) |p| try o.add(.@"html-scan", f.path, p.line, std.fmt.allocPrint(o.alloc, "{s}", .{p.message}));
        try over(o, f.path, f.bytes.len, budgets.page, "a page");
        var titles: usize = 0;
        var title_line: usize = 0;
        var sheets: usize = 0;
        var loaded: std.ArrayList([]const u8) = .empty;
        for (s.tags) |tag| {
            if (std.mem.eql(u8, tag.name, "title")) {
                titles += 1;
                title_line = tag.line;
                if (std.mem.trim(u8, tag.text, " \t\r\n\x0c").len == 0) try o.add(.title, f.path, tag.line, std.fmt.allocPrint(o.alloc, "an empty <title>", .{}));
            }
            if (std.mem.eql(u8, tag.name, "style")) try o.add(.@"style-inline", f.path, tag.line, std.fmt.allocPrint(o.alloc, "a <style> element", .{}));
            if (std.mem.eql(u8, tag.name, "script")) try scriptTag(o, f.path, tag, &loaded);
            if (csp.governs(tag)) |g| {
                if (!csp.allowsSelf(g.sources)) try o.add(.csp, f.path, tag.line, std.fmt.allocPrint(o.alloc, "a <{s}>, governed by {s} {s}, which does not allow the site itself", .{ tag.name, g.directive, g.sources }));
            }
            if (std.mem.eql(u8, tag.name, "link") and csp.hasWord(html.attr(tag, "rel") orelse "", "stylesheet")) {
                if (html.attr(tag, "href")) |href| sheets += d.sizeOf(try links.resolve(a, f.path, href));
            }
            for (tag.attrs) |at| try attribute(o, f.path, tag, at);
        }
        if (titles != 1) try o.add(.title, f.path, title_line, std.fmt.allocPrint(o.alloc, "{d} <title> elements; a page has one", .{titles}));
        if (sheets > budgets.page_sheets) try o.add(.budget, f.path, 0, std.fmt.allocPrint(o.alloc, "the page links {d} bytes of style sheets; the budget is {d}", .{ sheets, budgets.page_sheets }));
        const scripts = try d.scriptBytes(a, f.path, loaded.items);
        if (scripts > budgets.page_scripts) try o.add(.budget, f.path, 0, std.fmt.allocPrint(o.alloc, "the page loads {d} bytes of scripts; the budget is {d}", .{ scripts, budgets.page_scripts }));
        return s.tags;
    }

    /// The bytes of the file a link names, or 0 when dist does not hold it.
    fn sizeOf(d: Dist, t: links.Target) usize {
        const path = switch (t) {
            .file => |file| file.path,
            else => return 0,
        };
        return (d.bytesOf(path) orelse "").len;
    }

    /// The bytes of the scripts `srcs` and of every module they import, each once.
    fn scriptBytes(d: Dist, a: Allocator, page_path: []const u8, srcs: []const []const u8) Allocator.Error!usize {
        var seen: std.ArrayList([]const u8) = .empty;
        var queue: std.ArrayList([]const u8) = .empty;
        for (srcs) |src| {
            switch (try links.resolve(a, page_path, src)) {
                .file => |file| try queue.append(a, file.path),
                else => {},
            }
        }
        var total: usize = 0;
        while (queue.pop()) |m| {
            const bytes = d.bytesOf(m) orelse continue;
            if (contains(seen.items, m)) continue;
            try seen.append(a, m);
            total += bytes.len;
            try queue.appendSlice(a, try js.imports(a, m, bytes));
        }
        return total;
    }
};

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn scriptTag(o: *out.Out, path: []const u8, tag: html.Tag, loaded: *std.ArrayList([]const u8)) Allocator.Error!void {
    if (tag.text.len > 0) return o.add(.@"script-inline", path, tag.line, std.fmt.allocPrint(o.alloc, "an inline <script>: the policy runs no script written into a page", .{}));
    var srcs: usize = 0;
    for (tag.attrs) |at| srcs += @intFromBool(std.mem.eql(u8, at.name, "src"));
    const src = html.attr(tag, "src") orelse "";
    if (srcs != 1 or !std.mem.startsWith(u8, src, "/assets/")) {
        return o.add(.@"script-inline", path, tag.line, std.fmt.allocPrint(o.alloc, "a <script> without one src under /assets/", .{}));
    }
    try loaded.append(o.alloc, src);
}

fn attribute(o: *out.Out, path: []const u8, tag: html.Tag, at: html.Attr) Allocator.Error!void {
    if (std.mem.eql(u8, at.name, "style")) try o.add(.@"style-inline", path, tag.line, std.fmt.allocPrint(o.alloc, "a style attribute on <{s}>", .{tag.name}));
    if (at.name.len > 2 and std.mem.startsWith(u8, at.name, "on")) try o.add(.@"handler-attr", path, tag.line, std.fmt.allocPrint(o.alloc, "an event-handler attribute {s} on <{s}>", .{ at.name, tag.name }));
    if (!html.isUrlAttr(at.name)) return;
    if (try html.isScriptUrl(o.alloc, at.value)) {
        try o.add(.@"url-scheme", path, tag.line, std.fmt.allocPrint(o.alloc, "{s}={f} on <{s}> runs script or holds a document, or cannot be decoded", .{ at.name, quote(at.value), tag.name }));
    } else if (!std.mem.eql(u8, tag.name, "a") and try html.isExternalUrl(o.alloc, at.value)) {
        try o.add(.origin, path, tag.line, std.fmt.allocPrint(o.alloc, "{s}={f} on <{s}> names another origin; only a link may leave the site", .{ at.name, quote(at.value), tag.name }));
    }
}
