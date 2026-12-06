// SPDX-License-Identifier: Apache-2.0
//! `skillbundle assemble`: the skill of docs.toml's `[skill]` as the tree an agent installs, `<name>/`, made from the hand-written text
//! page, the files it links and the reference pages the build made. The tree is an output only: nothing here writes into the repository.
//!
//!  1. Read docs.toml (docblocks' toml.zig) and decode it (schema.zig). A docs.toml either refuses, or one with no `[skill]`, is not this
//!     verb's to report (`docblocks manifest` reports it): the run stops (`Result.failed`). The `--example-root` directories are the
//!     `[examples] roots` of docs.toml, both ways.
//!  2. Each link of the text page (scan.zig), by its destination, as `docblocks links` reads it:
//!     - `https:`, `mailto:` or any other scheme, a bare link or an autolink: left as it is (`docblocks links` holds them);
//!     - `#anchor`: left as it is; the text is SKILL.md's body, so its anchors are SKILL.md's;
//!     - a path from `/`, or one that climbs above the repository: `skill-link-outside`;
//!     - the text page itself: its `#anchor`, or `#` when it has none (the text is SKILL.md's body; `skillbundle validate` takes no link
//!       to SKILL.md);
//!     - a page given (`--page`): copied to `references/<basename>`;
//!     - a path under an example root: a file there is copied to `examples/<basename>` with its mode (0755 when anyone may run it, else
//!       0644); a path that is no file there is `link-dead` (a directory too: a skill copies files); a file there that cannot be read
//!       stops the run;
//!     - a Markdown path, or a path under a `[pages]` root, that is no page given: `link-dead`;
//!     - any other path is under neither a page root nor an example root: `skill-link-outside`.
//!     Each link copied is rewritten to its place in the bundle (`../../examples/x/tierstore.toml` becomes `examples/tierstore.toml`, its
//!     `#...` kept); nothing else of the page changes. Two example files of one basename are `skill-example-twice`.
//!  3. `include`: a page given is copied to `references/<basename>`; `cli` copies the command reference (`--cli`) to
//!     `references/cli.md` and needs `[api] cli`; `api` copies each file of the API pages (`--api`) to `references/api/<path>`, writes
//!     `references/api/index.md`, a list of them, and needs `[api] protos`. Anything else, `cli` with no `[api] cli` and `api` with no
//!     `[api] protos`, is `skill-include-bad`. `--cli` is given exactly when `cli` is included and allowed, `--api` exactly when `api` is:
//!     else the run stops.
//!  4. SKILL.md: front matter of `name`, `description` (`use_when`), `license`, `compatibility` when there is one and `metadata.source`
//!     (`repo`) when there is one, each as text.zig's `scalar` writes it; a blank line; the body; then `## Reference`, a bullet for each
//!     file directly in `references/` and for `references/api/index.md`, in path order: the page's H1, linked, and the first sentence of
//!     its first paragraph.
//!  5. The tree is held to what this tool writes and the tarball can take: two sources at one path in `references/`, a value of the front
//!     matter holding a control character no escape writes, a body of more lines than `skillbundle validate` takes
//!     (validate.max_body_lines) and a path the tarball cannot hold are `skill-invalid`. What else validate refuses (a name or
//!     description it does not take, the description written in a page) is the text's, and validate reports it.
//!
//! A refusal names the file and line it stands at: the text page and the link's line, or docs.toml and the `include` entry's line. Any
//! refusal means no bundle. Everything is in path order, so equal inputs give an equal bundle.

const std = @import("std");
const lib = @import("docblocks_lib");
const text = @import("text.zig");
const tar = @import("tar.zig");
const validate = @import("validate.zig");
const schema = lib.schema;
const scan = lib.scan;
const md = lib.markdown;
const report = lib.report;
const Allocator = std.mem.Allocator;

/// The codes of the refusals of `skillbundle assemble`, as the report writes them (its tag). tools/docs/README.md has the table.
pub const Code = enum {
    @"skill-link-outside",
    @"link-dead",
    @"skill-invalid",
    @"skill-include-bad",
    @"skill-example-twice",
};

pub const Input = struct {
    /// The docs.toml, relative to the repository.
    docs: []const u8,
    /// The pages a link of the skill may name and the skill may copy, relative to the repository.
    pages: []const []const u8 = &.{},
    /// The example roots, relative to the repository.
    example_roots: []const []const u8 = &.{},
    /// The command reference page (cli_reference's output), when the skill includes `cli`.
    cli: ?[]const u8 = null,
    /// The directory of the API reference pages (protodoc's `pages` output), when the skill includes `api`.
    api: ?[]const u8 = null,
};

pub const File = struct {
    /// Relative to the bundle's directory.
    path: []const u8,
    data: []const u8,
    exec: bool = false,
};

pub const Bundle = struct {
    /// The skill's name: the bundle's directory.
    name: []const u8,
    /// In path order.
    files: []const File,
};

pub const Result = union(enum) {
    bundle: Bundle,
    /// One refusal or more, in the order found (report.render sorts them).
    refused: []report.Refusal,
    /// Why the run stops, said for a person (exit 2).
    failed: []const u8,
};

/// The longest file read.
pub const max_file = 16 * 1024 * 1024;

/// The path of the list of the API pages in the bundle.
pub const api_index = "references/api/index.md";

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether `path` is `dir` or lies under it.
fn under(path: []const u8, dir: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    return path.len == dir.len or path[dir.len] == '/';
}

fn basename(path: []const u8) []const u8 {
    return path[if (std.mem.lastIndexOfScalar(u8, path, '/')) |k| k + 1 else 0..];
}

fn fileBefore(_: void, a: File, b: File) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

fn pathBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A source copied into the bundle, and where.
const Placed = struct { from: []const u8, to: []const u8 };

/// The bytes `page[at..end]` of the text page are to be `with`.
const Edit = struct { at: usize, end: usize, with: []const u8 };

fn editBefore(_: void, a: Edit, b: Edit) bool {
    return a.at < b.at;
}

/// Where a refusal stands.
const Where = struct { file: []const u8, line: u32 };

const Slot = enum { free, same, refused };

const Read = union(enum) { bytes: []const u8, failed: anyerror };

fn readFile(arena: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!Read {
    const bytes = dir.readFileAlloc(arena, path, max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = e },
    };
    return .{ .bytes = bytes };
}

/// What an example root holds at a path: a file, a directory, nothing, or a file that cannot be read (the error).
const Example = union(enum) { file: struct { bytes: []const u8, exec: bool }, directory, missing, unreadable: anyerror };

fn readExample(arena: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!Example {
    const st = dir.statFile(path) catch return .missing;
    if (st.kind == .directory) return .directory;
    return switch (try readFile(arena, dir, path)) {
        .bytes => |b| .{ .file = .{ .bytes = b, .exec = (st.mode & 0o111) != 0 } },
        .failed => |e| .{ .unreadable = e },
    };
}

/// The paths of the files under the directory `path` of `dir`, relative to it, sorted.
fn listFiles(a: Allocator, dir: std.fs.Dir, path: []const u8) anyerror![]const []const u8 {
    var d = try dir.openDir(path, .{ .iterate = true });
    defer d.close();
    var names: std.ArrayList([]const u8) = .empty;
    var walker = try d.walk(a);
    defer walker.deinit();
    while (try walker.next()) |entry| {
        if (entry.kind != .directory) try names.append(a, try a.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, names.items, {}, pathBefore);
    return names.items;
}

/// The directories of the bundle `name` holding `files`, each ending in `/`: `<name>/` and each directory a file is in, in the order
/// first met.
fn dirsOf(a: Allocator, name: []const u8, files: []const File) Allocator.Error![]const []const u8 {
    var dirs: std.ArrayList([]const u8) = .empty;
    try dirs.append(a, try std.mem.concat(a, u8, &.{ name, "/" }));
    for (files) |f| {
        var k: usize = 0;
        while (std.mem.indexOfScalarPos(u8, f.path, k, '/')) |slash| : (k = slash + 1) {
            const d = try std.mem.concat(a, u8, &.{ name, "/", f.path[0 .. slash + 1] });
            for (dirs.items) |x| {
                if (eql(x, d)) break;
            } else try dirs.append(a, d);
        }
    }
    return dirs.items;
}

const Asm = struct {
    arena: Allocator,
    dir: std.fs.Dir,
    m: schema.Manifest,
    input: Input,
    docs: []const u8,
    text_path: []const u8,
    page: []const u8,
    placed: std.ArrayList(Placed) = .empty,
    files: std.ArrayList(File) = .empty,
    edits: std.ArrayList(Edit) = .empty,
    refusals: std.ArrayList(report.Refusal) = .empty,
    /// A file given that could not be read: the run stops.
    failed: ?[]const u8 = null,

    fn refuse(c: *Asm, at: Where, code: Code, message: Allocator.Error![]u8) Allocator.Error!void {
        try c.refusals.append(c.arena, .{ .file = at.file, .line = at.line, .code = @tagName(code), .message = try message });
    }

    fn fail(c: *Asm, message: Allocator.Error![]u8) Allocator.Error!void {
        // The message is taken before the first-wins test: an allocation that failed making a later message is returned, not dropped.
        const m = try message;
        if (c.failed == null) c.failed = m;
    }

    fn isPage(c: *const Asm, path: []const u8) bool {
        for (c.input.pages) |p| {
            if (eql(p, path)) return true;
        }
        return false;
    }

    fn exampleRoot(c: *const Asm, path: []const u8) bool {
        for (c.input.example_roots) |r| {
            if (under(path, r)) return true;
        }
        return false;
    }

    fn pagesRoot(c: *const Asm, path: []const u8) bool {
        for (c.m.roots) |r| {
            if (under(path, r.text)) return true;
        }
        return false;
    }

    /// Whether `to` is free, holds `from` already, or holds another source (refused with `code` at `at`).
    fn slot(c: *Asm, from: []const u8, to: []const u8, at: Where, code: Code) Allocator.Error!Slot {
        for (c.placed.items) |p| {
            if (!eql(p.to, to)) continue;
            if (eql(p.from, from)) return .same;
            try c.refuse(at, code, std.fmt.allocPrint(c.arena, "`{s}` and `{s}` would both be `{s}` in the bundle", .{ try md.shown(c.arena, p.from), try md.shown(c.arena, from), try md.shown(c.arena, to) }));
            return .refused;
        }
        return .free;
    }

    fn add(c: *Asm, from: []const u8, to: []const u8, data: []const u8, exec: bool) Allocator.Error!void {
        try c.placed.append(c.arena, .{ .from = from, .to = to });
        try c.files.append(c.arena, .{ .path = to, .data = data, .exec = exec });
    }

    /// Copies the page `path` (a page given) to `references/<basename>`; its bundle path, or null when it is not copied.
    fn reference(c: *Asm, path: []const u8, at: Where) Allocator.Error!?[]const u8 {
        const to = try std.mem.concat(c.arena, u8, &.{ "references/", basename(path) });
        switch (try c.slot(path, to, at, .@"skill-invalid")) {
            .same => return to,
            .refused => return null,
            .free => {},
        }
        const bytes = switch (try readFile(c.arena, c.dir, path)) {
            .bytes => |b| b,
            .failed => |e| {
                try c.fail(std.fmt.allocPrint(c.arena, "cannot read --page {s}: {s}", .{ path, @errorName(e) }));
                return null;
            },
        };
        try c.add(path, to, bytes, false);
        return to;
    }

    /// Copies the example file `path` to `examples/<basename>`; its bundle path, or null when it is not copied (refused).
    fn example(c: *Asm, path: []const u8, show: []const u8, at: Where) Allocator.Error!?[]const u8 {
        const to = try std.mem.concat(c.arena, u8, &.{ "examples/", basename(path) });
        switch (try c.slot(path, to, at, .@"skill-example-twice")) {
            .same => return to,
            .refused => return null,
            .free => {},
        }
        switch (try readExample(c.arena, c.dir, path)) {
            .missing => try c.refuse(at, .@"link-dead", std.fmt.allocPrint(c.arena, "the link `{s}` names `{s}`, which is not a file of the example root", .{ show, try md.shown(c.arena, path) })),
            .directory => try c.refuse(at, .@"link-dead", std.fmt.allocPrint(c.arena, "the link `{s}` names the directory `{s}`; a skill copies files, so link each " ++
                "file it needs", .{ show, try md.shown(c.arena, path) })),
            .file => |f| {
                try c.add(path, to, f.bytes, f.exec);
                return to;
            },
            .unreadable => |e| try c.fail(std.fmt.allocPrint(c.arena, "cannot read the example file {s}: {s}", .{ path, @errorName(e) })),
        }
        return null;
    }

    /// The destination of `l` made `to` with its `#...` kept; with `to` null (a link to the text page itself), the `#...` alone, or `#`.
    fn rewrite(c: *Asm, l: scan.Link, to: ?[]const u8) Allocator.Error!void {
        const raw = c.page[l.at..l.end];
        const suffix = if (std.mem.indexOfScalar(u8, raw, '#')) |h| raw[h..] else "";
        const path = if (to) |p| try text.encodePath(c.arena, p) else "";
        const with = if (path.len == 0 and suffix.len == 0) "#" else try std.mem.concat(c.arena, u8, &.{ path, suffix });
        try c.edits.append(c.arena, .{ .at = l.at, .end = l.end, .with = with });
    }

    fn link(c: *Asm, l: scan.Link) Allocator.Error!void {
        const a = c.arena;
        const dest = l.dest;
        if (l.kind == .bare or l.kind == .autolink or md.scheme(dest) != null) return;
        const at: Where = .{ .file = c.text_path, .line = l.line };
        const show = try md.shown(a, dest);
        if (std.mem.startsWith(u8, dest, "/")) {
            return c.refuse(at, .@"skill-link-outside", std.fmt.allocPrint(a, "the link `{s}` is absolute; a link of the skill is relative to its text page", .{show}));
        }
        const hash = std.mem.indexOfScalar(u8, dest, '#');
        const before = dest[0 .. hash orelse dest.len];
        const path = try md.percentDecode(a, before[0 .. std.mem.indexOfScalar(u8, before, '?') orelse before.len]);
        if (path.len == 0) return;
        const target = (try lib.linkcheck.resolve(a, c.text_path, path)) orelse {
            return c.refuse(at, .@"skill-link-outside", std.fmt.allocPrint(a, "the link `{s}` climbs above the repository", .{show}));
        };
        if (eql(target, c.text_path)) return c.rewrite(l, null);
        if (c.isPage(target)) {
            if (try c.reference(target, at)) |to| try c.rewrite(l, to);
            return;
        }
        if (c.exampleRoot(target)) {
            if (try c.example(target, show, at)) |to| try c.rewrite(l, to);
            return;
        }
        if (std.mem.endsWith(u8, target, ".md") or c.pagesRoot(target)) {
            return c.refuse(at, .@"link-dead", std.fmt.allocPrint(a, "the link `{s}` names `{s}`, which is not a page", .{ show, try md.shown(a, target) }));
        }
        return c.refuse(at, .@"skill-link-outside", std.fmt.allocPrint(a, "the link `{s}` names `{s}`, which is under neither a page root nor an example root, so the " ++
            "bundle cannot carry it", .{ show, try md.shown(a, target) }));
    }

    /// Step 3: what `include` names, and whether `cli` and `api` are in.
    fn include(c: *Asm, skill: schema.Skill) Allocator.Error!struct { cli: ?u32, api: ?u32 } {
        const a = c.arena;
        var cli: ?u32 = null;
        var api: ?u32 = null;
        for (skill.include) |e| {
            const at: Where = .{ .file = c.docs, .line = e.line };
            if (eql(e.text, "cli")) {
                const has = if (c.m.api) |x| x.cli != null else false;
                if (has) {
                    cli = e.line;
                } else {
                    try c.refuse(at, .@"skill-include-bad", std.fmt.allocPrint(a, "`skill.include` names `cli`, and `[api]` has no `cli`: there is no command reference to include", .{}));
                }
            } else if (eql(e.text, "api")) {
                const has = if (c.m.api) |x| x.protos.len > 0 else false;
                if (has) {
                    api = e.line;
                } else {
                    try c.refuse(at, .@"skill-include-bad", std.fmt.allocPrint(a, "`skill.include` names `api`, and `[api]` has no `protos`: there are no API pages to include", .{}));
                }
            } else if (c.isPage(e.text)) {
                _ = try c.reference(e.text, at);
            } else {
                try c.refuse(at, .@"skill-include-bad", std.fmt.allocPrint(a, "`skill.include` names `{s}`, which is not `cli`, `api` or a page given", .{e.text}));
            }
        }
        return .{ .cli = cli, .api = api };
    }

    /// Copies the command reference `path` to `references/cli.md`.
    fn cliPage(c: *Asm, path: []const u8, line: u32) Allocator.Error!void {
        if ((try c.slot(path, "references/cli.md", .{ .file = c.docs, .line = line }, .@"skill-invalid")) != .free) return;
        switch (try readFile(c.arena, c.dir, path)) {
            .bytes => |b| try c.add(path, "references/cli.md", b, false),
            .failed => |e| try c.fail(std.fmt.allocPrint(c.arena, "cannot read --cli {s}: {s}", .{ path, @errorName(e) })),
        }
    }

    /// Copies each file under the directory `path` to `references/api/`, and writes the index of them.
    fn apiPages(c: *Asm, path: []const u8, line: u32) Allocator.Error!void {
        const a = c.arena;
        const at: Where = .{ .file = c.docs, .line = line };
        const names = listFiles(a, c.dir, path) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return c.fail(std.fmt.allocPrint(a, "cannot read --api {s}: {s}", .{ path, @errorName(e) })),
        };
        var index: std.ArrayList(u8) = .empty;
        try index.appendSlice(a, "# API reference\n\nThe pages of the API, one for each service and method.\n\n");
        for (names) |name| {
            const from = try std.mem.concat(a, u8, &.{ path, "/", name });
            const bytes = switch (try readFile(a, c.dir, from)) {
                .bytes => |b| b,
                .failed => |e| return c.fail(std.fmt.allocPrint(a, "cannot read --api {s}: {s}", .{ from, @errorName(e) })),
            };
            // No other source is placed under references/api/, and the names of one directory differ: only the index can collide.
            try c.add(from, try std.mem.concat(a, u8, &.{ "references/api/", name }), bytes, false);
            try index.print(a, "- [{s}]({s})\n", .{ try text.linkText(a, text.title(bytes) orelse name), try text.encodePath(a, name) });
        }
        if ((try c.slot("the index of the API pages", api_index, at, .@"skill-invalid")) != .free) return;
        try c.add("the index of the API pages", api_index, index.items, false);
    }

    /// Step 4: the text page with each edit made, its last line ended, and the `## Reference` list.
    fn body(c: *Asm) Allocator.Error![]const u8 {
        const a = c.arena;
        std.mem.sort(Edit, c.edits.items, {}, editBefore);
        // The page with its edits made and a closing newline is held by one allocation, its size known first. The edits do not
        // overlap, so what they take out is at most the page and the sum never goes below zero.
        var size = c.page.len + 1;
        for (c.edits.items) |e| size = size + e.with.len - (e.end - e.at);
        var out = try std.ArrayList(u8).initCapacity(a, size);
        var k: usize = 0;
        for (c.edits.items) |e| {
            out.appendSliceAssumeCapacity(c.page[k..e.at]);
            out.appendSliceAssumeCapacity(e.with);
            k = e.end;
        }
        out.appendSliceAssumeCapacity(c.page[k..]);
        if (out.items.len > 0 and out.items[out.items.len - 1] != '\n') out.appendAssumeCapacity('\n');
        var refs: std.ArrayList(File) = .empty;
        for (c.files.items) |f| {
            if (!std.mem.startsWith(u8, f.path, "references/")) continue;
            if (std.mem.indexOfScalar(u8, f.path["references/".len..], '/') == null or eql(f.path, api_index)) try refs.append(a, f);
        }
        if (refs.items.len == 0) return out.items;
        std.mem.sort(File, refs.items, {}, fileBefore);
        try out.appendSlice(a, "\n## Reference\n\n");
        for (refs.items) |f| {
            const name = text.title(f.data) orelse basename(f.path);
            try out.print(a, "- [{s}]({s})", .{ try text.linkText(a, name), try text.encodePath(a, f.path) });
            if (try text.firstSentence(a, f.data)) |s| try out.print(a, ": {s}", .{s});
            try out.append(a, '\n');
        }
        return out.items;
    }
};

const Front = union(enum) {
    /// The front matter, its closing `---` line and the blank line after it.
    text: []const u8,
    /// The docs.toml key of a value text.zig's `scalar` cannot write, and its line.
    bad: struct { key: []const u8, line: u32 },
};

/// The front matter of SKILL.md.
fn frontMatter(a: Allocator, m: schema.Manifest, skill: schema.Skill) Allocator.Error!Front {
    const fields = [_]struct { key: []const u8, toml: []const u8, value: ?schema.Text }{
        .{ .key = "name", .toml = "skill.name", .value = skill.name.? },
        .{ .key = "description", .toml = "skill.use_when", .value = skill.use_when.? },
        .{ .key = "license", .toml = "license", .value = m.license.? },
        .{ .key = "compatibility", .toml = "skill.compatibility", .value = skill.compatibility },
        .{ .key = "metadata:\n  source", .toml = "repo", .value = m.repo },
    };
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "---\n");
    for (fields) |f| {
        const v = f.value orelse continue;
        const yaml = (try text.scalar(a, v.text)) orelse return .{ .bad = .{ .key = f.toml, .line = v.line } };
        try out.print(a, "{s}: {s}\n", .{ f.key, yaml });
    }
    try out.appendSlice(a, "---\n\n");
    return .{ .text = out.items };
}

/// Assembles the skill of `input`, each file read from `dir`.
pub fn run(arena: Allocator, dir: std.fs.Dir, input: Input) Allocator.Error!Result {
    const src = switch (try readFile(arena, dir, input.docs)) {
        .bytes => |b| b,
        .failed => |e| return .{ .failed = try std.fmt.allocPrint(arena, "cannot read --docs {s}: {s}", .{ input.docs, @errorName(e) }) },
    };
    const refused = try std.fmt.allocPrint(arena, "{s} does not pass its schema; `docblocks manifest` reports why", .{input.docs});
    const root = switch (try lib.toml.read(arena, input.docs, src, .{})) {
        .refused => return .{ .failed = refused },
        .doc => |d| d,
    };
    var f: schema.Found = .{ .arena = arena };
    const m = try schema.decode(&f, input.docs, root);
    if (f.list.items.len > 0) return .{ .failed = refused };
    const skill = m.skill orelse return .{ .failed = try std.fmt.allocPrint(arena, "{s} has no `[skill]`: there is no skill to assemble", .{input.docs}) };
    if (try lib.linkcheck.rootsDiffer(arena, input.example_roots, m)) |why| return .{ .failed = why };
    const text_path = skill.text.?.text;
    const page = switch (try readFile(arena, dir, text_path)) {
        .bytes => |b| b,
        .failed => |e| return .{ .failed = try std.fmt.allocPrint(arena, "cannot read the skill text {s}: {s}", .{ text_path, @errorName(e) }) },
    };
    var c: Asm = .{ .arena = arena, .dir = dir, .m = m, .input = input, .docs = input.docs, .text_path = text_path, .page = page };
    for ((try scan.read(arena, page)).links) |l| try c.link(l);
    const in = try c.include(skill);
    if ((in.cli != null) != (input.cli != null)) return .{ .failed = if (in.cli != null)
        "the skill includes `cli`; give the command reference as --cli"
    else
        "--cli is given, and the skill does not include `cli` (or `[api]` has no `cli`)" };
    if ((in.api != null) != (input.api != null)) return .{ .failed = if (in.api != null)
        "the skill includes `api`; give the directory of the API pages as --api"
    else
        "--api is given, and the skill does not include `api` (or `[api]` has no `protos`)" };
    if (input.cli) |p| try c.cliPage(p, in.cli.?);
    if (input.api) |p| try c.apiPages(p, in.api.?);
    if (c.failed) |why| return .{ .failed = why };
    const name = skill.name.?.text;
    const front = switch (try frontMatter(arena, m, skill)) {
        .text => |x| x,
        .bad => |b| blk: {
            try c.refuse(.{ .file = input.docs, .line = b.line }, .@"skill-invalid", std.fmt.allocPrint(arena, "`{s}` holds a control character other than a tab " ++
                "and a newline, which the front matter of SKILL.md has no escape for", .{b.key}));
            break :blk "";
        },
    };
    const body = try c.body();
    // The body as `skillbundle validate` counts it: the text after the closing `---` line, the blank line under it included.
    const lines = validate.lineCount(body) + 1;
    if (lines > validate.max_body_lines) try c.refuse(.{ .file = text_path, .line = 1 }, .@"skill-invalid", std.fmt.allocPrint(arena, "the body of SKILL.md would " ++
        "have {d} lines; a skill has at most {d}: shorten the text page or include fewer pages", .{ lines, validate.max_body_lines }));
    try c.files.append(arena, .{ .path = "SKILL.md", .data = try std.mem.concat(arena, u8, &.{ front, body }) });
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.appendSlice(arena, try dirsOf(arena, name, c.files.items));
    for (c.files.items) |file| try paths.append(arena, try std.mem.concat(arena, u8, &.{ name, "/", file.path }));
    for (paths.items) |full| {
        if (tar.split(full) == null) try c.refuse(.{ .file = input.docs, .line = skill.line }, .@"skill-invalid", std.fmt.allocPrint(arena, "the bundle path `{s}` is too " ++
            "long for the tarball: at most 100 bytes after its last `/` and 155 before it", .{try md.shown(arena, full)}));
    }
    if (c.refusals.items.len > 0) return .{ .refused = c.refusals.items };
    std.mem.sort(File, c.files.items, {}, fileBefore);
    return .{ .bundle = .{ .name = name, .files = c.files.items } };
}

/// The tarball of `bundle`: `<name>/`, each directory under it and each file, as tar.zig writes them, in a gzip member.
pub fn tarball(a: Allocator, bundle: Bundle) tar.Error![]u8 {
    var entries: std.ArrayList(tar.Entry) = .empty;
    for (bundle.files) |f| try entries.append(a, .{ .path = try std.mem.concat(a, u8, &.{ bundle.name, "/", f.path }), .data = f.data, .exec = f.exec });
    for (try dirsOf(a, bundle.name, bundle.files)) |d| try entries.append(a, .{ .path = d });
    return tar.gzip(a, try tar.archive(a, entries.items));
}
