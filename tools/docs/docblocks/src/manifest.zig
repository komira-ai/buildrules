// SPDX-License-Identifier: Apache-2.0
//! `docblocks manifest`: holds a docs.toml to the pages the build gives it (`--page`), the protos it names, the bindings the build
//! gives it (`--bind`) and the program whose command reference the build writes (`--cli-reference`), in the steps below. `run` returns the refusals and the sha256 of the inputs; cli.zig writes the report and, only
//! when it holds no refusal, the marker.
//!
//!  1. Read docs.toml (toml.zig); a file TOML refuses stops here, with the refusals of toml.zig. Decode it (schema.zig).
//!  2. Every path docs.toml names is there: `home` (home-missing), each root holds a page (root-missing), each exclude holds one
//!     (exclude-unused), each page of a section (page-missing), `skill.text` (skill-text-missing), each of `api.protos`
//!     (api-proto-missing), `api.mcp.instructions` (page-missing).
//!  3. Every Markdown page under a root is listed by a section, is the skill text or the MCP instructions, is the repository's README.md,
//!     or is excluded (page-unlisted).
//!  4. No page is listed twice (page-twice; every listing of it is refused, so the report does not depend on which came first).
//!  5. Each page that is not excluded has its one H1 on line 1, no front matter and no raw HTML (pages.zig), and each page of a section of
//!     `blocks = "run"` holds a block to run (blocks-none).
//!  6. Bindings both ways: each `[[binding]]` is given as `--bind NAME=KIND` (binding-missing) and each `--bind` is a `[[binding]]`
//!     (binding-unused); each runner and `api.cli` names a `[[binding]]` (runner-unbound, binding-missing). The command reference the
//!     build writes is of `api.cli`: `--cli-reference NAME` is given exactly when `api.cli` is, with its name (cli-reference-missing), so
//!     docs.toml and the build never disagree on it unsaid.
//!  7. No page holds `summary` or `skill.use_when` whole, anywhere in its text and with white space compared as one space (summary-copy,
//!     use-when-copy): docs.toml is their one home.
//!  8. The skill and the API: skill-text-long, skill-include-bad, mcp-needs-api, mcp-instructions-long, excluded-unused (not judged when
//!     a proto is missing, as what it declares is not known).
//!
//! The pages on disk are the `--page` files: the build passes every Markdown file under the roots (the excluded ones too, so that
//! exclude-unused means what it says), the README and the skill text; a file the run is given and cannot read is not a refusal but a
//! fault of the build (`Result.unreadable`). A refusal names docs.toml at the line of the key, or the page at its line. The digest covers
//! the bindings sorted by name, so their order on the command line does not change it.

const std = @import("std");
const docs = @import("toml.zig");
const schema = @import("schema.zig");
const pages = @import("pages.zig");
const proto = @import("proto.zig");
const report = @import("report.zig");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Found = schema.Found;
const Manifest = schema.Manifest;
const Text = schema.Text;

/// A `--bind NAME=KIND`.
pub const Bind = struct { name: []const u8, kind: []const u8 };

pub const Input = struct {
    /// The docs.toml, relative to the repository.
    docs: []const u8,
    /// The pages on disk, relative to the repository.
    pages: []const []const u8,
    binds: []const Bind,
    /// The program whose command reference the build writes (`--cli-reference`), or null when it writes none.
    cli_reference: ?[]const u8 = null,
};

pub const Checked = struct {
    refusals: []report.Refusal,
    /// The sha256 of the inputs: docs.toml, each page and each proto (path and bytes), each binding and the command reference's
    /// program. The marker holds it.
    digest: [32]u8,
};

pub const Result = union(enum) {
    checked: Checked,
    /// A file the run was given that cannot be read, said for a person: the run stops (exit 2).
    unreadable: []const u8,
};

/// The longest file the check reads.
pub const max_file = 16 * 1024 * 1024;

const Page = struct { path: []const u8, text: []const u8 };

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether `path` is `dir` or lies under it.
pub fn under(path: []const u8, dir: []const u8) bool {
    return eql(path, dir) or (std.mem.startsWith(u8, path, dir) and path.len > dir.len and path[dir.len] == '/');
}

/// Adds `bytes`, the file `path` of `kind`, to the digest: the kind, the path and the length frame each file, so that no two inputs
/// give the same stream.
pub fn feed(hash: *Sha256, kind: []const u8, path: []const u8, bytes: []const u8) void {
    var len: [8]u8 = undefined;
    std.mem.writeInt(u64, &len, bytes.len, .little);
    hash.update(kind);
    hash.update(" ");
    hash.update(path);
    hash.update("\n");
    hash.update(&len);
    hash.update(bytes);
}

/// A file read whole (at most `max_file` bytes), or the error that stopped the read.
pub const Read = union(enum) { bytes: []const u8, failed: anyerror };

/// Reads `path` from `dir`; only a failed allocation is an error, any other failure is returned as `.failed`.
pub fn readFile(arena: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!Read {
    const bytes = dir.readFileAlloc(arena, path, max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = e },
    };
    return .{ .bytes = bytes };
}

fn bindBefore(_: void, a: Bind, b: Bind) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// Checks the docs.toml and pages of `input`, each read from `dir`.
pub fn run(arena: Allocator, dir: std.fs.Dir, input: Input) Allocator.Error!Result {
    var hash = Sha256.init(.{});
    const src = switch (try readFile(arena, dir, input.docs)) {
        .bytes => |b| b,
        .failed => |e| return .{ .unreadable = try std.fmt.allocPrint(arena, "cannot read --docs {s}: {s}", .{ input.docs, @errorName(e) }) },
    };
    feed(&hash, "docs", input.docs, src);
    const all = try arena.alloc(Page, input.pages.len);
    for (input.pages, all) |path, *p| {
        const text = switch (try readFile(arena, dir, path)) {
            .bytes => |b| b,
            .failed => |e| return .{ .unreadable = try std.fmt.allocPrint(arena, "cannot read --page {s}: {s}", .{ path, @errorName(e) }) },
        };
        feed(&hash, "page", path, text);
        p.* = .{ .path = path, .text = text };
    }
    const binds = try arena.dupe(Bind, input.binds);
    std.mem.sort(Bind, binds, {}, bindBefore);
    for (binds) |b| feed(&hash, "bind", b.name, b.kind);
    if (input.cli_reference) |name| feed(&hash, "cli-reference", name, "");
    var f: Found = .{ .arena = arena };
    switch (try docs.read(arena, input.docs, src, .{})) {
        .refused => |r| try f.list.appendSlice(arena, r),
        .doc => |root| {
            var c: Check = .{
                .arena = arena,
                .dir = dir,
                .f = &f,
                .file = input.docs,
                .pages = all,
                .binds = input.binds,
                .cli_reference = input.cli_reference,
                .hash = &hash,
                .m = try schema.decode(&f, input.docs, root),
            };
            try c.all();
        },
    }
    return .{ .checked = .{ .refusals = f.list.items, .digest = hash.finalResult() } };
}

const Check = struct {
    arena: Allocator,
    dir: std.fs.Dir,
    f: *Found,
    file: []const u8,
    pages: []const Page,
    binds: []const Bind,
    cli_reference: ?[]const u8,
    hash: *Sha256,
    m: Manifest,
    /// The methods of every proto read, `<Service>/<Method>`.
    methods: std.ArrayList([]const u8) = .empty,
    /// A proto of `api.protos` could not be read, so `methods` is not all the API declares.
    proto_missing: bool = false,

    fn refuse(c: *Check, line: u32, code: schema.Code, message: Allocator.Error![]u8) Allocator.Error!void {
        return c.f.add(c.file, line, code, message);
    }

    fn page(c: *const Check, path: []const u8) ?Page {
        for (c.pages) |p| {
            if (eql(p.path, path)) return p;
        }
        return null;
    }

    fn holds(c: *const Check, dir: []const u8) bool {
        for (c.pages) |p| {
            if (under(p.path, dir)) return true;
        }
        return false;
    }

    fn excluded(c: *const Check, path: []const u8) bool {
        for (c.m.exclude) |e| {
            if (under(path, e.text)) return true;
        }
        return false;
    }

    fn listed(c: *const Check, path: []const u8) bool {
        for (c.m.sections) |s| {
            for (s.pages) |p| {
                if (eql(p.text, path)) return true;
            }
        }
        return false;
    }

    fn bound(c: *const Check, name: []const u8) bool {
        for (c.m.bindings) |b| {
            if (eql(b.name.text, name)) return true;
        }
        return false;
    }

    fn skillText(c: *const Check) ?Text {
        const skill = c.m.skill orelse return null;
        return skill.text;
    }

    fn instructions(c: *const Check) ?Text {
        const api = c.m.api orelse return null;
        const mcp = api.mcp orelse return null;
        return mcp.instructions;
    }

    fn all(c: *Check) Allocator.Error!void {
        try c.exist();
        try c.unlisted();
        try c.twice();
        try c.content();
        try c.bindings();
        try c.copies();
        try c.skillChecks();
        try c.apiChecks();
    }

    /// Step 2.
    fn exist(c: *Check) Allocator.Error!void {
        if (c.m.home) |h| {
            if (c.page(h.text) == null) try c.refuse(h.line, .@"home-missing", std.fmt.allocPrint(c.arena, "`home` names `{s}`, which is not a page of the tree", .{h.text}));
        }
        for (c.m.roots) |r| {
            if (!c.holds(r.text)) try c.refuse(r.line, .@"root-missing", std.fmt.allocPrint(c.arena, "the root `{s}` holds no page", .{r.text}));
        }
        for (c.m.exclude) |e| {
            if (!c.holds(e.text)) try c.refuse(e.line, .@"exclude-unused", std.fmt.allocPrint(c.arena, "`pages.exclude` names `{s}`, which holds no page", .{e.text}));
        }
        for (c.m.sections) |s| {
            for (s.pages) |p| {
                if (c.page(p.text) == null) try c.refuse(p.line, .@"page-missing", std.fmt.allocPrint(c.arena, "the section `{s}` lists `{s}`, which is not a page of " ++
                    "the tree", .{ s.name.text, p.text }));
            }
        }
        if (c.skillText()) |t| {
            if (c.page(t.text) == null) try c.refuse(t.line, .@"skill-text-missing", std.fmt.allocPrint(c.arena, "`skill.text` names `{s}`, which is not a page of " ++
                "the tree", .{t.text}));
        }
        if (c.instructions()) |t| {
            if (c.page(t.text) == null) try c.refuse(t.line, .@"page-missing", std.fmt.allocPrint(c.arena, "`api.mcp.instructions` names `{s}`, which is not a page " ++
                "of the tree", .{t.text}));
        }
        const api = c.m.api orelse return;
        for (api.protos) |p| {
            switch (try readFile(c.arena, c.dir, p.text)) {
                .bytes => |b| {
                    feed(c.hash, "proto", p.text, b);
                    try c.methods.appendSlice(c.arena, try proto.methods(c.arena, b));
                },
                .failed => {
                    c.proto_missing = true;
                    try c.refuse(p.line, .@"api-proto-missing", std.fmt.allocPrint(c.arena, "`api.protos` names `{s}`, which is not a file of the tree", .{p.text}));
                },
            }
        }
    }

    /// Step 3.
    fn unlisted(c: *Check) Allocator.Error!void {
        for (c.pages) |p| {
            if (!std.mem.endsWith(u8, p.path, ".md") or eql(p.path, "README.md") or c.excluded(p.path) or c.listed(p.path)) continue;
            if (c.skillText()) |t| {
                if (eql(t.text, p.path)) continue;
            }
            if (c.instructions()) |t| {
                if (eql(t.text, p.path)) continue;
            }
            for (c.m.roots) |r| {
                if (under(p.path, r.text)) {
                    try c.f.add(p.path, 1, .@"page-unlisted", std.fmt.allocPrint(c.arena, "the page is under the root `{s}` and no section of {s} lists it: list it, " ++
                        "exclude it, or make it the skill text", .{ r.text, c.file }));
                    break;
                }
            }
        }
    }

    fn sectionBefore(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.lessThan(u8, a, b);
    }

    /// Step 4.
    fn twice(c: *Check) Allocator.Error!void {
        for (c.m.sections) |s| {
            for (s.pages) |p| {
                var names: std.ArrayList([]const u8) = .empty;
                for (c.m.sections) |o| {
                    for (o.pages) |q| {
                        if (eql(p.text, q.text)) try names.append(c.arena, o.name.text);
                    }
                }
                try c.listedTwice(p, names.items);
            }
        }
    }

    /// The page-twice refusal of the listing `p` when its page is listed more than once: `names` holds the section of each listing.
    fn listedTwice(c: *Check, p: Text, names: [][]const u8) Allocator.Error!void {
        if (names.len < 2) return;
        std.mem.sort([]const u8, names, {}, sectionBefore);
        // Each name once: `names` is sorted, so a name repeated is next to itself.
        var kept: usize = 1;
        for (names[1..]) |n| {
            if (eql(n, names[kept - 1])) continue;
            names[kept] = n;
            kept += 1;
        }
        const list = try std.mem.join(c.arena, "`, `", names[0..kept]);
        try c.refuse(p.line, .@"page-twice", std.fmt.allocPrint(c.arena, "`{s}` is listed more than once (sections `{s}`); a page is in one section", .{ p.text, list }));
    }

    /// Step 5.
    fn content(c: *Check) Allocator.Error!void {
        for (c.pages) |p| {
            if (!c.excluded(p.path)) try pages.check(c.f, p.path, p.text);
        }
        for (c.m.sections) |s| {
            if (!s.run) continue;
            for (s.pages) |listing| {
                const p = c.page(listing.text) orelse continue;
                if (!pages.runnable(p.text)) {
                    try c.f.add(p.path, 1, .@"blocks-none", std.fmt.allocPrint(c.arena, "the section `{s}` runs its blocks (`blocks = \"run\"`) and this page holds " ++
                        "none to run", .{s.name.text}));
                }
            }
        }
    }

    /// Step 6.
    fn bindings(c: *Check) Allocator.Error!void {
        for (c.m.bindings) |b| {
            const given: ?Bind = for (c.binds) |x| {
                if (eql(x.name, b.name.text)) break x;
            } else null;
            if (given) |x| {
                if (!eql(x.kind, b.kind.text)) try c.refuse(b.name.line, .@"binding-missing", std.fmt.allocPrint(c.arena, "the binding `{s}` is of kind `{s}` here and " ++
                    "is given as `--bind {s}={s}`", .{ b.name.text, b.kind.text, x.name, x.kind }));
            } else {
                try c.refuse(b.name.line, .@"binding-missing", std.fmt.allocPrint(c.arena, "the binding `{s}` is not given to docblocks (`--bind {s}={s}`)", .{
                    b.name.text, b.name.text, b.kind.text,
                }));
            }
        }
        for (c.binds) |x| {
            if (!c.bound(x.name)) try c.refuse(1, .@"binding-unused", std.fmt.allocPrint(c.arena, "`--bind {s}={s}` names no [[binding]] of {s}", .{ x.name, x.kind, c.file }));
        }
        for (c.m.runners) |r| {
            if (!c.bound(r.value.text)) try c.refuse(r.value.line, .@"runner-unbound", std.fmt.allocPrint(c.arena, "the runner of `{s}` is `{s}`, which no [[binding]] " ++
                "declares", .{ r.key, r.value.text }));
        }
        const cli: ?Text = if (c.m.api) |api| api.cli else null;
        if (cli) |x| {
            if (!c.bound(x.text)) try c.refuse(x.line, .@"binding-missing", std.fmt.allocPrint(c.arena, "`api.cli` names `{s}`, which no [[binding]] declares", .{x.text}));
        }
        try c.cliReference(cli);
    }

    /// Step 6, the command reference: of `api.cli` exactly, or none when docs.toml names no `api.cli`.
    fn cliReference(c: *Check, cli: ?Text) Allocator.Error!void {
        const given = c.cli_reference;
        if (cli) |x| {
            const name = given orelse return c.refuse(x.line, .@"cli-reference-missing", std.fmt.allocPrint(c.arena, "`api.cli` names `{s}`, and the build " ++
                "writes no command reference of it (`--cli-reference {s}`; docs_site's `cli`)", .{ x.text, x.text }));
            if (!eql(name, x.text)) try c.refuse(x.line, .@"cli-reference-missing", std.fmt.allocPrint(c.arena, "`api.cli` names `{s}`, and the build " ++
                "writes the command reference of `{s}` (`--cli-reference {s}`)", .{ x.text, name, name }));
        } else if (given) |name| {
            try c.refuse(1, .@"cli-reference-missing", std.fmt.allocPrint(c.arena, "the build writes the command reference of `{s}` " ++
                "(`--cli-reference {s}`), and {s} has no `api.cli`", .{ name, name, c.file }));
        }
    }

    /// Step 7.
    fn copies(c: *Check) Allocator.Error!void {
        const use_when: ?Text = if (c.m.skill) |s| s.use_when else null;
        for (c.pages) |p| {
            if (c.excluded(p.path)) continue;
            if (c.m.summary) |s| {
                if (try pages.findCopy(c.arena, p.text, s.text)) |line| {
                    try c.f.add(p.path, line, .@"summary-copy", std.fmt.allocPrint(c.arena, "the page holds the `summary` of {s} whole; it has one home, {s}", .{ c.file, c.file }));
                }
            }
            if (use_when) |u| {
                if (try pages.findCopy(c.arena, p.text, u.text)) |line| {
                    try c.f.add(p.path, line, .@"use-when-copy", std.fmt.allocPrint(c.arena, "the page holds the `skill.use_when` of {s} whole; it has one home, {s}", .{
                        c.file, c.file,
                    }));
                }
            }
        }
    }

    /// Step 8, the skill.
    fn skillChecks(c: *Check) Allocator.Error!void {
        const s = c.m.skill orelse return;
        if (s.text) |t| {
            if (c.page(t.text)) |p| {
                const n = pages.lineCount(p.text);
                if (n > 400) try c.refuse(t.line, .@"skill-text-long", std.fmt.allocPrint(c.arena, "`skill.text` `{s}` has {d} lines; a skill's text has at most 400", .{ t.text, n }));
            }
        }
        const api = c.m.api;
        for (s.include, 0..) |e, i| {
            const dup = for (s.include, 0..) |o, j| {
                if (i != j and eql(o.text, e.text)) break true;
            } else false;
            if (dup) {
                try c.refuse(e.line, .@"skill-include-bad", std.fmt.allocPrint(c.arena, "`skill.include` names `{s}` twice", .{e.text}));
            } else if (eql(e.text, "cli")) {
                if (api == null or api.?.cli == null) try c.refuse(e.line, .@"skill-include-bad", std.fmt.allocPrint(c.arena, "`skill.include` names `cli`, and `[api]` " ++
                    "has no `cli`", .{}));
            } else if (eql(e.text, "api")) {
                if (api == null or api.?.protos.len == 0) try c.refuse(e.line, .@"skill-include-bad", std.fmt.allocPrint(c.arena, "`skill.include` names `api`, and " ++
                    "`[api]` has no `protos`", .{}));
            } else if (s.text != null and eql(e.text, s.text.?.text)) {
                try c.refuse(e.line, .@"skill-include-bad", std.fmt.allocPrint(c.arena, "`skill.include` names the skill text `{s}`, which the skill is already", .{e.text}));
            } else if (!c.listed(e.text)) {
                try c.refuse(e.line, .@"skill-include-bad", std.fmt.allocPrint(c.arena, "`skill.include` names `{s}`, which is not `cli`, `api` or a page a section " ++
                    "lists", .{e.text}));
            }
        }
    }

    /// Step 8, the API.
    fn apiChecks(c: *Check) Allocator.Error!void {
        const api_ = c.m.api;
        const complete = if (api_) |x| x.protos.len > 0 and x.cli != null else false;
        if (!complete) {
            const why = "an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both";
            if (c.m.skill) |s| {
                if (s.mcp) |line| try c.refuse(line, .@"mcp-needs-api", std.fmt.allocPrint(c.arena, "`skill.mcp` is true; " ++ why, .{}));
            }
            if (api_) |x| {
                if (x.mcp) |m| try c.refuse(m.line, .@"mcp-needs-api", std.fmt.allocPrint(c.arena, "`[api.mcp]` is there; " ++ why, .{}));
            }
        }
        const a = api_ orelse return;
        if (c.instructions()) |t| {
            if (c.page(t.text)) |p| {
                if (p.text.len > 4096) try c.refuse(t.line, .@"mcp-instructions-long", std.fmt.allocPrint(c.arena, "`api.mcp.instructions` `{s}` is {d} bytes; an MCP " ++
                    "server's instructions are at most 4096", .{ t.text, p.text.len }));
            }
        }
        // With a proto missing, what it declares is not known: api-proto-missing is the one refusal.
        if (c.proto_missing) return;
        for (a.excluded) |e| {
            const declared = for (c.methods.items) |m| {
                if (eql(m, e.key)) break true;
            } else false;
            if (!declared) try c.refuse(e.value.line, .@"excluded-unused", std.fmt.allocPrint(c.arena, "`api.excluded` names `{s}`, which no proto of `api.protos` " ++
                "declares as `<Service>/<Method>`", .{e.key}));
        }
    }
};
