// SPDX-License-Identifier: Apache-2.0
//! The commands of skillbundle (main.zig): their flags, the files they write, what they print and their exit status.
//!
//!     skillbundle assemble --docs <docs.toml> --out <dir> --report <file> [--page <file>...] [--example-root <dir>...] [--cli <file>]
//!                          [--api <dir>]
//!         Assembles the skill of docs.toml (assemble.zig) and writes the report (docblocks' report.zig) to --report. With no refusal it
//!         also writes the bundle under --out: the tree `<name>/` and its tarball `<name>.tar.gz` (tar.zig); with one, it prints the
//!         refusals and writes no bundle. --page and --example-root may each be given any number of times, each with one value or more (up
//!         to the next `--` flag), and none twice; --cli and --api at most once.
//!
//! A flag is `--name value` or `--name=value`; every value is a relative path of the tree (but --out and --report, any path), and no value
//! is empty. Nothing is read from the environment: every setting is a flag. Everything goes to stdout.
//! Exit status: 0 when the report holds no refusal; 1 when it holds one; 2 on bad usage, a docs.toml that does not pass its schema or has
//! no `[skill]`, a file given that cannot be read, or a file that cannot be written.

const std = @import("std");
const lib = @import("docblocks_lib");
const assemble = @import("assemble.zig");
const report = lib.report;
const schema = lib.schema;
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "skillbundle: ", why, "\n", USAGE }) };
}

fn say(alloc: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "skillbundle: " ++ fmt ++ "\n", args) };
}

/// The flags of `assemble`.
pub const Args = struct {
    docs: []const u8 = "",
    out: []const u8 = "",
    report: []const u8 = "",
    pages: []const []const u8 = &.{},
    example_roots: []const []const u8 = &.{},
    cli: ?[]const u8 = null,
    api: ?[]const u8 = null,
};

const Parsed = union(enum) { args: Args, refused: Outcome };

fn pathBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The single flags: their names and where each goes; `relative` says whether its value is a path of the tree.
const singles = [_]struct { name: []const u8, relative: bool }{
    .{ .name = "--docs", .relative = true },
    .{ .name = "--out", .relative = false },
    .{ .name = "--report", .relative = false },
    .{ .name = "--cli", .relative = true },
    .{ .name = "--api", .relative = true },
};

/// The flags of `assemble`, from argv[2]; or the usage outcome that refuses them.
pub fn parse(alloc: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var one: [singles.len]?[]const u8 = .{null} ** singles.len;
    var pages: std.ArrayList([]const u8) = .empty;
    var roots: std.ArrayList([]const u8) = .empty;
    var i: usize = 2;
    while (i < argv.len) {
        const a = argv[i];
        i += 1;
        if (!std.mem.startsWith(u8, a, "--")) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{a})) };
        var name = a;
        var values: std.ArrayList([]const u8) = .empty;
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            try values.append(alloc, a[eq + 1 ..]);
        } else {
            while (i < argv.len and !std.mem.startsWith(u8, argv[i], "--")) : (i += 1) try values.append(alloc, argv[i]);
        }
        if (values.items.len == 0) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{name})) };
        const list: ?*std.ArrayList([]const u8) = if (std.mem.eql(u8, name, "--page")) &pages else if (std.mem.eql(u8, name, "--example-root")) &roots else null;
        if (list) |l| {
            for (values.items) |v| {
                if (!schema.pathOk(v)) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} {s} is not a relative path of the tree", .{ name, v })) };
                try l.append(alloc, v);
            }
            continue;
        }
        const k = for (singles, 0..) |s, n| {
            if (std.mem.eql(u8, s.name, name)) break n;
        } else return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{name})) };
        if (one[k] != null) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} given twice", .{name})) };
        const v = values.items[0];
        if (values.items.len != 1 or v.len == 0) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} takes one value, not empty", .{name})) };
        if (singles[k].relative and !schema.pathOk(v)) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} {s} is not a relative path of the tree", .{ name, v })) };
        one[k] = v;
    }
    for (singles[0..3], 0..) |s, k| {
        if (one[k] == null) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} is required", .{s.name})) };
    }
    std.mem.sort([]const u8, pages.items, {}, pathBefore);
    std.mem.sort([]const u8, roots.items, {}, pathBefore);
    const lists = [_]struct { name: []const u8, list: []const []const u8 }{ .{ .name = "--page", .list = pages.items }, .{ .name = "--example-root", .list = roots.items } };
    for (lists) |x| {
        for (x.list[@min(1, x.list.len)..], 1..) |v, n| {
            if (std.mem.eql(u8, v, x.list[n - 1])) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} {s} given twice", .{ x.name, v })) };
        }
    }
    return .{ .args = .{
        .docs = one[0].?,
        .out = one[1].?,
        .report = one[2].?,
        .pages = pages.items,
        .example_roots = roots.items,
        .cli = one[3],
        .api = one[4],
    } };
}

/// Writes `bytes` to `path` under `dir`, its directories made first; the exit-2 outcome when it cannot.
fn write(alloc: Allocator, dir: std.fs.Dir, path: []const u8, bytes: []const u8, exec: bool) Allocator.Error!?Outcome {
    if (std.fs.path.dirnamePosix(path)) |parent| {
        dir.makePath(parent) catch |e| return try say(alloc, "cannot make {s}: {s}", .{ parent, @errorName(e) });
    }
    dir.writeFile(.{ .sub_path = path, .data = bytes, .flags = .{ .mode = if (exec) 0o755 else 0o644 } }) catch |e| {
        return try say(alloc, "cannot write {s}: {s}", .{ path, @errorName(e) });
    };
    return null;
}

/// Writes the tree of `bundle` and its tarball under `out`; the exit-2 outcome when it cannot.
pub fn writeBundle(alloc: Allocator, dir: std.fs.Dir, out: []const u8, bundle: assemble.Bundle) Allocator.Error!?Outcome {
    const tgz = assemble.tarball(alloc, bundle) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return try say(alloc, "cannot make the tarball of {s}: {s}", .{ bundle.name, @errorName(e) }),
    };
    for (bundle.files) |f| {
        if (try write(alloc, dir, try std.fs.path.join(alloc, &.{ out, bundle.name, f.path }), f.data, f.exec)) |failed| return failed;
    }
    return write(alloc, dir, try std.fs.path.join(alloc, &.{ out, try std.mem.concat(alloc, u8, &.{ bundle.name, ".tar.gz" }) }), tgz, false);
}

/// Writes the report of `refusals` to `path` (relative to `dir`): their lines and exit 1, or nothing printed and exit 0 when there are
/// none; exit 2 when it cannot be written.
fn writeReport(alloc: Allocator, dir: std.fs.Dir, path: []const u8, refusals: []report.Refusal) Allocator.Error!Outcome {
    const bytes = report.render(alloc, refusals) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, "a refusal cannot be written in a report: {s}", .{@errorName(e)}),
    };
    if (try write(alloc, dir, path, bytes, false)) |failed| return failed;
    return .{ .code = report.exitCode(refusals), .stdout = try report.lines(alloc, refusals) };
}

fn assembleVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try parse(alloc, argv)) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const input: assemble.Input = .{ .docs = args.docs, .pages = args.pages, .example_roots = args.example_roots, .cli = args.cli, .api = args.api };
    switch (try assemble.run(alloc, dir, input)) {
        .failed => |why| return say(alloc, "{s}", .{why}),
        .refused => |r| return writeReport(alloc, dir, args.report, r),
        .bundle => |b| {
            if (try writeBundle(alloc, dir, args.out, b)) |failed| return failed;
            var none = [_]report.Refusal{};
            return writeReport(alloc, dir, args.report, &none);
        },
    }
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    if (std.mem.eql(u8, argv[1], "assemble")) return assembleVerb(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{argv[1]}));
}
