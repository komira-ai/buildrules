// SPDX-License-Identifier: Apache-2.0
//! The commands of docsite (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     docsite render --docs <docs.toml> --out <dir> [--skill <dir>]
//!         Writes the site docs.toml describes into --out (dist.zig): each page of its sections as an HTML document and its raw twin, the
//!         style sheets, the example files the pages link to, the skill, llms.txt and llms-full.txt, and prints nothing. --docs is the
//!         docs.toml of the tree; its directory is the root the pages are named from. --out is made when it is not there. --skill is
//!         the directory `skillbundle assemble` wrote the skill of docs.toml's `[skill]` into (its `--out`, which holds `<name>/` and
//!         `<name>.tar.gz`), given exactly when docs.toml has `[skill]`. Each is a path from the working directory, relative or
//!         absolute. What is written depends on the bytes of the tree alone: not on where the tree or --out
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
//! A flag is `--name value` or `--name=value`; every flag a verb names is required but `--skill` of render and `--descriptors` of
//! mcp-flags, each is non-empty and given once, and any other is refused.
//! Everything goes to stdout. Exit status: 0 when the site, the bundle or the flags file was written, the llms files or the dist hold
//! no refusal, or docs.toml declares the MCP server; 1 when the site, a rule of the llms files or of the dist, or a site to publish is
//! refused, docs.toml declares no MCP server, or mcp-flags refuses it; 2 on bad usage, a docs.toml that cannot be read, is not TOML or
//! fails its schema (`docblocks manifest` names why), a page or example file that cannot be read, an --out that cannot be written, a
//! --skill given for a docs.toml with no `[skill]` or none for one with it, a skill's tree or tarball that cannot be read, a --dist, a
//! file of it, its llms.txt or its llms-full.txt that cannot be read, or a flag of mcp-flags whose value holds a newline. Every setting is a flag; no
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

const USAGE = "usage: docsite render --docs FILE --out DIR [--skill DIR]\n       docsite llms-lint --dist DIR\n       docsite check-dist --dist DIR\n       docsite publish-script --dist DIR --name NAME --out DIR\n       docsite mcp-on --docs FILE\n       docsite mcp-flags --docs FILE --out FILE [--descriptors FILE]\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docsite: ", why, "\n", USAGE }) };
}

fn failed(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docsite: " ++ fmt ++ "\n", args) };
}

fn Flags(comptime n: usize) type {
    return union(enum) { values: [n][]const u8, refused: Outcome };
}

/// The value of each flag in `names` (from argv[2]), the first `required` of them required, each non-empty and none twice (an optional
/// flag not given is ""); or the usage outcome that refuses them.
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
    inline for (names, 0..) |n, k| {
        if (k < required) {
            if (!seen[k] or values[k].len == 0) return .{ .refused = try usage(alloc, "--" ++ n ++ " is required") };
        } else if (seen[k] and values[k].len == 0) return .{ .refused = try usage(alloc, "--" ++ n ++ " needs a value") };
    }
    return .{ .values = values };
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
    const v = switch (try flags(alloc, argv, &.{ "docs", "out", "skill" }, 2)) {
        .values => |v| v,
        .refused => |o| return o,
    };
    const docs, const out, const skill = v;
    var root = dir.openDir(std.fs.path.dirname(docs) orelse ".", .{}) catch |e| return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) });
    defer root.close();
    const src = root.readFileAlloc(alloc, std.fs.path.basename(docs), dist.max_page_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return failed(alloc, "cannot read {s}: {s}", .{ docs, @errorName(e) }),
    };
    const s = switch (try site.load(alloc, docs, src)) {
        .site => |s| s,
        .unusable => |why| return failed(alloc, "{s}", .{why}),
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
