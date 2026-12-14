// SPDX-License-Identifier: Apache-2.0
//! The commands of docsite (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     docsite render --docs <docs.toml> --out <dir> [--api <dir>] [--cli <file>] [--skill <dir>]
//!         Writes the site docs.toml describes into --out (dist.zig): each page of its sections as an HTML document and its raw twin, the
//!         reference pages, the style sheets, the example files the pages link to, the skill, llms.txt and llms-full.txt, and prints
//!         nothing. --api is the directory protodoc's `pages` wrote, every file under it a page (`.md`), given exactly when docs.toml names
//!         `[api] protos`; --cli is the page cli_reference wrote, given exactly when docs.toml names `[api] cli`. They are the reference
//!         pages, at /reference/api/<path>/ and /reference/cli/ (site.zig, `withReference`). --skill is the directory `skillbundle
//!         assemble` wrote the skill of docs.toml's `[skill]` into (its `--out`, which holds `<name>/` and `<name>.tar.gz`), given exactly
//!         when docs.toml has `[skill]`. --docs is the docs.toml of the tree; its directory is the root the pages are named from. --out is
//!         made when it is not there. Each is a path from the working directory, relative or absolute. What is written depends on the
//!         bytes of the tree alone: not on where the tree or --out
//!         is, the order of the flags, the clock or the user. A site that refuses (no domain, a home page excluded, a diagram that cannot
//!         be drawn, a link that leaves dist, a page with no H1, two pages at one URL, a page the Content-Security-Policy would block)
//!         writes nothing and prints one line per refusal, `docsite: <code>: <page>...`.
//!
//!     docsite llms-lint --dist <dir>
//!         Holds the llms.txt and llms-full.txt of the site in --dist to their rules (llms_lint.zig, a parser of its own that shares no
//!         code with their writer), and prints one line per refusal, `docsite: <code>: <file>:<line>: <message>`, and nothing when there
//!         is none.
//!
//!     docsite check-dist --dist <dir>
//!         Holds the site in --dist to the rules of a published site (check_dist.zig: what a reader's browser and the site's server would
//!         make of each file, llms-lint's rules among them), and prints one line per refusal, `docsite: <code>: <file>:<line>: <message>`,
//!         and nothing when there is none.
//!
//!     docsite mcp-on --docs <docs.toml>
//!         Holds docs.toml to declaring the MCP server of the site, `[api.mcp]` (site.zig, `mcpOn`), and prints nothing when it does and
//!         one line, `docsite: mcp-off: <docs.toml> has no ...`, when it does not. No rule runs it: `:<name>_mcp` of docs_site runs
//!         `mcp-flags`, which refuses the same docs.toml with the same line.
//!
//!     docsite mcp-flags --docs <docs.toml> --out <file> [--descriptors <file>]
//!         Writes into --out the flags of `protodoc catalog` for the MCP server of the site (site.zig, `mcpFlags`), one `--name=value` a
//!         line: `--descriptors=` as given, `--server=` (`[api.mcp] server_name`, else the name of the site), `--instructions=` (the
//!         page `[api.mcp] instructions` names, from the directory of docs.toml) when there is one, and `--exclude=` for each method of
//!         `[api.excluded]`, in byte order. The directory of --out is made when it is not there. It prints nothing when it writes. A
//!         docs.toml without `[api.mcp]` is refused, `docsite: mcp-off: ...`, one with `[api.mcp]` and not both `[api]` `protos` and
//!         `cli`, `docsite: mcp-needs-api: ...`, and one given no --descriptors, `docsite: mcp-descriptors-missing: ...`, each with
//!         nothing written. The docs_site rule runs it as the first step of `:<name>_mcp`.
//!
//!     docsite publish-script --dist <dir> --name <name> --out <dir>
//!         Writes into --out the bundle that publishes the site in --dist (publish.zig): a copy of each of its files under site/,
//!         manifest.tsv (the path, size and sha256 of each) and the held script publish_<name>.sh (publish_script.zig), and prints
//!         nothing. --name is lowercase letters, digits, `_` and `-`. --out is made when it is not there. A site that refuses (a path
//!         the script would not read as S3 does, a path under `_publish/`, no file at all) writes nothing and prints one line per
//!         refusal, `docsite: <code>: <path>: ...`.
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required but `--api`, `--cli` and `--skill` of render and
//! `--descriptors` of mcp-flags, each is non-empty and given once, and any other is refused.
//! Everything goes to stdout. Exit status: 0 when the site, the bundle or the flags file was written, the llms files or the dist hold
//! no refusal, or docs.toml declares the MCP server; 1 when the site, a rule of the llms files or of the dist, or a site to publish is
//! refused, docs.toml declares no MCP server, or mcp-flags refuses it; 2 on bad usage, a docs.toml that cannot be read, is not TOML or
//! fails its schema (`docblocks manifest` names why), an --api or --cli given that docs.toml does not call for or missing where it does,
//! an --api directory that holds a file other than a `.md` page, a page or example file that cannot be read, an --out that cannot be
//! written, a --skill given for a docs.toml with no `[skill]` or none for one with it, a skill's tree or tarball that cannot be read, a
//! --dist, a file of it, its llms.txt or its llms-full.txt that cannot be read, or a flag of mcp-flags whose value holds a newline. Every setting is a flag; no
//! environment variable is read.
//!
//! `flags` is docblocks' flag parser (tools/docs/docblocks/src/cli.zig), the same grammar and the same messages.

const std = @import("std");
const check_dist = @import("check_dist.zig");
const dist = @import("dist.zig");
const llms_lint = @import("llms_lint.zig");
const publish = @import("publish.zig");
const site = @import("site.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: docsite render --docs FILE --out DIR [--api DIR] [--cli FILE] [--skill DIR]\n       docsite llms-lint --dist DIR\n       docsite check-dist --dist DIR\n       docsite publish-script --dist DIR --name NAME --out DIR\n       docsite mcp-on --docs FILE\n       docsite mcp-flags --docs FILE --out FILE [--descriptors FILE]\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docsite: ", why, "\n", USAGE }) };
}

fn failed(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docsite: " ++ fmt ++ "\n", args) };
}

fn Flags(comptime n: usize) type {
    return union(enum) { values: [n][]const u8, refused: Outcome };
}

/// The value of each flag in `names` (from argv[2]), the first `required` of them required, every one given non-empty, none twice (an
/// optional one not given is ""); or the usage outcome that refuses them.
fn flags(alloc: Allocator, argv: []const []const u8, comptime names: []const []const u8, comptime required: usize) Allocator.Error!Flags(names.len) {
    var values: [names.len][]const u8 = .{""} ** names.len;
    var seen: [names.len]bool = .{false} ** names.len;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        var name = a;
        var value: []const u8 = "";
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            value = a[eq + 1 ..];
        } else if (i + 1 < argv.len) {
            value = argv[i + 1];
            i += 1;
        } else {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{a})) };
        }
        const found: ?usize = blk: {
            inline for (names, 0..) |n, k| {
                if (std.mem.startsWith(u8, name, "--") and std.mem.eql(u8, name[2..], n)) break :blk k;
            }
            break :blk null;
        };
        const k = found orelse return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{name})) };
        if (seen[k]) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} given twice", .{name})) };
        seen[k] = true;
        values[k] = value;
    }
    if (try emptyFlag(alloc, names, &values, &seen, required)) |why| return .{ .refused = try usage(alloc, why) };
    return .{ .values = values };
}

/// Why the flags are refused when one is empty, or null: a flag not given is "", so an empty value is a required flag (one of the first
/// `required` of `names`) left out or given empty, or an optional one given empty. One function for every verb, not one per `flags`.
fn emptyFlag(alloc: Allocator, names: []const []const u8, values: []const []const u8, seen: []const bool, required: usize) Allocator.Error!?[]const u8 {
    for (names, 0..) |n, k| {
        const why: []const u8 = if (values[k].len > 0) continue else if (k < required) "is required" else if (seen[k]) "needs a value" else continue;
        return try std.fmt.allocPrint(alloc, "--{s} {s}", .{ n, why });
    }
    return null;
}

/// Each line of `lines` after `docsite: `, for exit 1.
fn refusedLines(alloc: Allocator, lines: []const []const u8) Allocator.Error!Outcome {
    var out = std.ArrayList(u8).empty;
    for (lines) |l| {
        try out.appendSlice(alloc, "docsite: ");
        try out.appendSlice(alloc, l);
        try out.append(alloc, '\n');
    }
    return .{ .code = 1, .stdout = out.items };
}

fn renderVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{ "docs", "out", "api", "cli", "skill" }, 2)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const docs, const out, const api, const cli, const skill = v;
    var root = dir.openDir(std.fs.path.dirname(docs) orelse ".", .{}) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) });
    defer root.close();
    const src = root.readFileAlloc(alloc, std.fs.path.basename(docs), dist.max_page_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) }),
    };
    const loaded = switch (try site.load(alloc, docs, src)) {
        .site => |s| s,
        .unusable => |why| return failed(alloc, "{s}", .{why}),
        .refused => |lines| return refusedLines(alloc, lines),
    };
    if (loaded.api != (api.len != 0)) return failed(alloc, "--api is given exactly when {s} names `[api] protos`, the protos of its API pages", .{docs});
    if ((loaded.cli != null) != (cli.len != 0)) return failed(alloc, "--cli is given exactly when {s} names `[api] cli`, the program of its command reference", .{docs});
    const api_pages: []const site.Source = if (api.len == 0) &.{} else switch (try apiPages(alloc, dir, api)) {
        .pages => |p| p,
        .failed => |o| return o,
    };
    const cli_bytes: ?[]const u8 = if (cli.len == 0) null else dir.readFileAlloc(alloc, cli, dist.max_page_bytes) catch |e| return cannotRead(alloc, cli, "", e);
    const s = switch (try site.withReference(alloc, loaded, api_pages, cli_bytes)) {
        .site => |s| s,
        .refused => |lines| return refusedLines(alloc, lines),
    };
    var bundle: ?std.fs.Dir = null;
    if (skill.len > 0) bundle = dir.openDir(skill, .{}) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ skill, @errorName(e) });
    defer if (bundle) |*b| b.close();
    var into = dir.makeOpenPath(out, .{}) catch |e| return failed(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    defer into.close();
    return switch (try dist.write(alloc, s, root, bundle, into, out)) {
        .written => Outcome{ .code = 0, .stdout = "" },
        .refused => |lines| try refusedLines(alloc, lines),
        .failed => |why| try failed(alloc, "{s}", .{why}),
    };
}

/// The API pages under the directory `api`: each file's path from `api` and its bytes, in the order of the paths; or the outcome that
/// says why they cannot be read (exit 2): a file that is not a `.md` page, or one that cannot be read.
fn apiPages(alloc: Allocator, dir: std.fs.Dir, api: []const u8) Allocator.Error!union(enum) { pages: []const site.Source, failed: Outcome } {
    var d = dir.openDir(api, .{ .iterate = true }) catch |e| return .{ .failed = try cannotRead(alloc, api, "", e) };
    defer d.close();
    var walker = try d.walk(alloc);
    defer walker.deinit();
    var pages = std.ArrayList(site.Source).empty;
    while (walker.next() catch |e| return .{ .failed = try cannotRead(alloc, api, "", e) }) |entry| {
        if (entry.kind == .directory) continue;
        const path = try alloc.dupe(u8, entry.path);
        if (!std.mem.endsWith(u8, path, ".md")) return .{ .failed = try failed(alloc, "cannot read {s}/{s}: not a page: the API pages are `.md` files", .{ api, path }) };
        const bytes = d.readFileAlloc(alloc, path, dist.max_page_bytes) catch |e| return .{ .failed = try cannotRead(alloc, api, path, e) };
        try pages.append(alloc, .{ .path = path, .bytes = bytes });
    }
    std.mem.sort(site.Source, pages.items, {}, lessPath);
    return .{ .pages = pages.items };
}

/// The outcome of the file `path` under `dir` (`dir` itself when `path` is empty) that cannot be read for `e`: OutOfMemory returned as
/// itself.
fn cannotRead(alloc: Allocator, dir: []const u8, path: []const u8, e: anyerror) Allocator.Error!Outcome {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    if (path.len == 0) return failed(alloc, "cannot read {s}: {s}", .{ dir, @errorName(e) });
    return failed(alloc, "cannot read {s}/{s}: {s}", .{ dir, path, @errorName(e) });
}

fn lessPath(_: void, a: site.Source, b: site.Source) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

/// `llms-lint` (`m` is llms_lint.zig) and `check-dist` (check_dist.zig): the refusals of the dist `--dist` names, one line each.
fn distVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, comptime m: type) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"dist"}, 1)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const name = v[0];
    var d = dir.openDir(name, .{ .iterate = true }) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ name, @errorName(e) });
    defer d.close();
    const found = switch (try m.lint(alloc, d)) {
        .refusals => |r| r,
        .failed => |why| return failed(alloc, "{s}", .{why}),
    };
    const lines = try alloc.alloc([]const u8, found.len);
    for (found, lines) |r, *l| l.* = try m.format(alloc, r);
    if (lines.len == 0) return .{ .code = 0, .stdout = "" };
    return refusedLines(alloc, lines);
}

/// The bytes of the docs.toml `docs` read from `dir`, or the exit 2 outcome that says why not.
const Read = union(enum) { src: []const u8, failed: Outcome };

fn readDocs(alloc: Allocator, dir: std.fs.Dir, docs: []const u8) Allocator.Error!Read {
    const src = dir.readFileAlloc(alloc, docs, dist.max_page_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) }) },
    };
    return .{ .src = src };
}

fn mcpVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"docs"}, 1)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const docs = v[0];
    const src = switch (try readDocs(alloc, dir, docs)) {
        .src => |b| b,
        .failed => |o| return o,
    };
    return switch (try site.mcpOn(alloc, docs, src)) {
        .on => Outcome{ .code = 0, .stdout = "" },
        .off => |why| try refusedLines(alloc, &.{why}),
        .unusable => |why| try failed(alloc, "{s}", .{why}),
    };
}

fn mcpFlagsVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{ "docs", "out", "descriptors" }, 2)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const docs, const out, const descriptors = v;
    const src = switch (try readDocs(alloc, dir, docs)) {
        .src => |b| b,
        .failed => |o| return o,
    };
    const text = switch (try site.mcpFlags(alloc, docs, src, if (descriptors.len == 0) null else descriptors)) {
        .flags => |text| text,
        .refused => |why| return refusedLines(alloc, &.{why}),
        .unusable => |why| return failed(alloc, "{s}", .{why}),
    };
    if (std.fs.path.dirname(out)) |parent| dir.makePath(parent) catch |e| return failed(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    dir.writeFile(.{ .sub_path = out, .data = text }) catch |e| return failed(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    return .{ .code = 0, .stdout = "" };
}

fn publishVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{ "dist", "name", "out" }, 3)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const dist_name, const name, const out = v;
    if (std.mem.indexOfNone(u8, name, "abcdefghijklmnopqrstuvwxyz0123456789_-") != null) return usage(alloc, "--name is lowercase letters, digits, _ and -");
    var d = dir.openDir(dist_name, .{ .iterate = true }) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ dist_name, @errorName(e) });
    defer d.close();
    var into = dir.makeOpenPath(out, .{}) catch |e| return failed(alloc, "cannot write {s}: {s}", .{ out, @errorName(e) });
    defer into.close();
    return switch (try publish.write(alloc, d, dist_name, into, out, name)) {
        .written => Outcome{ .code = 0, .stdout = "" },
        .refused => |lines| try refusedLines(alloc, lines),
        .failed => |why| try failed(alloc, "{s}", .{why}),
    };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "render")) return renderVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "llms-lint")) return distVerb(alloc, dir, argv, llms_lint);
    if (std.mem.eql(u8, verb, "check-dist")) return distVerb(alloc, dir, argv, check_dist);
    if (std.mem.eql(u8, verb, "publish-script")) return publishVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "mcp-on")) return mcpVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "mcp-flags")) return mcpFlagsVerb(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}
