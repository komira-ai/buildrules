// SPDX-License-Identifier: Apache-2.0
//! The commands of docblocks (main.zig): their flags, the files they write, what they print and their exit status.
//!
//!     docblocks manifest --docs <docs.toml> --report <file> [--page <file>...] [--bind <name>=<kind>...]
//!         Holds docs.toml to the pages (manifest.zig), writes the report to --report and prints its lines. With no refusal it also
//!         writes the marker `<file>.sha256`: the sha256 of the inputs in hex and a newline; with one, it removes a marker left there.
//!         --page and --bind may each be given any number of times, and each takes one value or more (up to the next `--` flag); a page,
//!         or the name of a binding, given twice is bad usage. --docs and each --page are relative paths of the tree. A run that exits 2
//!         before the report is written (bad usage, a file it cannot read) writes and removes nothing.
//!     docblocks links --docs <docs.toml> --report <file> [--page <file>...] [--example-root <dir>...]
//!         Checks every link and anchor of the pages (linkcheck.zig), writes the report to --report, with the external links in its
//!         `listed` array, and prints the lines of its refusals. --page and --example-root repeat as manifest's --page does; each is a
//!         relative path of the tree, none given twice. A docs.toml that does not pass its schema, an --example-root that is not one of its
//!         `[examples] roots` (or a root not given), and a file that cannot be read are exit 2, and nothing is written.
//!     docblocks run
//!         Not implemented yet: prints so and exits 2.
//!     docblocks selftest-refuse --report <file>
//!         Writes to --report the report (report.zig) of one fixed refusal, `selftest_refusal`, prints it as
//!         `<file>:<line>:<code>: <message>` and exits 1: the report path end to end, for the tests of the tool.
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required, non-empty and given once (but the flags that repeat),
//! and any other is refused.
//! Everything goes to stdout.
//! Exit status: 0 when the report holds no refusal; 1 when it holds one; 2 on bad usage, a verb not implemented yet, a file given that
//! cannot be read, or a report or marker that cannot be written or removed.
//!
//! `flags` is ported from the argument parser of the README examples tool of the project this repository grew out of
//! (tools/build/readme_examples/cli.zig there, Apache-2.0, as this file is): the same grammar, with its allocations returned as
//! `error.OutOfMemory` instead of a panic, and without the optional flags no verb here has. `listFlags` is this file's own: the flags of
//! manifest and links, two of which repeat in each.

const std = @import("std");
const report = @import("report.zig");
const manifest = @import("manifest.zig");
const linkcheck = @import("linkcheck.zig");
const schema = @import("schema.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...]\n" ++
    "       docblocks links --docs FILE --report FILE [--page FILE...] [--example-root DIR...]\n" ++
    "       docblocks run\n" ++
    "       docblocks selftest-refuse --report FILE\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n", USAGE }) };
}

fn Flags(comptime n: usize) type {
    return union(enum) { values: [n][]const u8, refused: Outcome };
}

/// The value of each flag in `names` (from argv[2]), every one required and non-empty, none twice; or the usage outcome that refuses
/// them.
fn flags(alloc: Allocator, argv: []const []const u8, comptime names: []const []const u8) Allocator.Error!Flags(names.len) {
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
        if (!seen[k] or values[k].len == 0) return .{ .refused = try usage(alloc, "--" ++ n ++ " is required") };
    }
    return .{ .values = values };
}

/// The refusal `selftest-refuse` writes.
pub const selftest_refusal = report.Refusal{
    .file = "tools/docs/docblocks/selftest.md",
    .line = 1,
    .code = "selftest",
    .message = "the refusal selftest-refuse writes",
};

/// Writes the report of `refusals` to `path` (relative to `dir`) and returns the outcome of a verb that found them: their lines and exit 1,
/// or exit 0 and nothing printed when there are none. Sorts `refusals` (report.render); with `listed` (the links verb), the report has
/// those rows too (report.renderListed), which are not refusals and are not printed. A row that names a file by an absolute path, or a file
/// that cannot be written, is exit 2 and no report.
pub fn writeReport(alloc: Allocator, dir: std.fs.Dir, path: []const u8, refusals: []report.Refusal, listed: ?[]report.Refusal) Allocator.Error!Outcome {
    const rendered = if (listed) |l| report.renderListed(alloc, refusals, l) else report.render(alloc, refusals);
    const bytes = rendered catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.AbsolutePath => return .{ .code = 2, .stdout = "docblocks: a refusal names its file by an absolute path; a report names files relative to the repository\n" },
        error.InvalidUtf8 => return .{ .code = 2, .stdout = "docblocks: a refusal holds text that is not UTF-8; a report is JSON, which is UTF-8\n" },
    };
    dir.writeFile(.{ .sub_path = path, .data = bytes }) catch |e| {
        return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot write {s}: {s}\n", .{ path, @errorName(e) }) };
    };
    return .{ .code = report.exitCode(refusals), .stdout = try report.lines(alloc, refusals) };
}

fn selftestRefuse(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"report"})) {
        .values => |v| v,
        .refused => |o| return o,
    };
    var refusals = [_]report.Refusal{selftest_refusal};
    return writeReport(alloc, dir, v[0], &refusals, null);
}

fn notImplemented(alloc: Allocator, verb: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: {s} is not implemented\n", .{verb}) };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "manifest")) return manifestVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "links")) return linksVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "run")) return notImplemented(alloc, verb);
    if (std.mem.eql(u8, verb, "selftest-refuse")) return selftestRefuse(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}

/// A flag that may be given any number of times, each time with one value or more: its name, what each value must be (`ok`), the words
/// that refuse one that is not (after `--name value`), and the part of a value that may not be given twice (`key`).
const Repeated = struct {
    name: []const u8,
    ok: *const fn ([]const u8) bool,
    bad: []const u8,
    key: *const fn ([]const u8) []const u8,
};

/// The flags of manifest and links: --docs and --report, and the values of their two repeated flags, each sorted by its key.
const ListArgs = struct { docs: []const u8, report: []const u8, values: [2][]const []const u8 };

const ListFlags = union(enum) { args: ListArgs, refused: Outcome };

fn refused(alloc: Allocator, why: Allocator.Error![]u8) Allocator.Error!ListFlags {
    return .{ .refused = try usage(alloc, try why) };
}

fn whole(v: []const u8) []const u8 {
    return v;
}

/// The order of the values of a repeated flag: by their `key`.
const Keyed = struct {
    key: *const fn ([]const u8) []const u8,

    fn before(k: Keyed, a: []const u8, b: []const u8) bool {
        return std.mem.lessThan(u8, k.key(a), k.key(b));
    }
};

/// The first key of the sorted `values` that is there twice, or null.
fn repeated(values: []const []const u8, key: *const fn ([]const u8) []const u8) ?[]const u8 {
    for (values[@min(1, values.len)..], 1..) |v, k| {
        if (std.mem.eql(u8, key(v), key(values[k - 1]))) return key(v);
    }
    return null;
}

/// --docs and --report once each, and the two flags of `lists` any number of times, each with one value or more.
fn listFlags(alloc: Allocator, argv: []const []const u8, lists: [2]Repeated) Allocator.Error!ListFlags {
    var docs: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var given: [2]std.ArrayList([]const u8) = .{ .empty, .empty };
    var i: usize = 2;
    while (i < argv.len) {
        const a = argv[i];
        i += 1;
        if (!std.mem.startsWith(u8, a, "--")) return refused(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{a}));
        var name = a;
        var values: std.ArrayList([]const u8) = .empty;
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            try values.append(alloc, a[eq + 1 ..]);
        } else {
            while (i < argv.len and !std.mem.startsWith(u8, argv[i], "--")) : (i += 1) try values.append(alloc, argv[i]);
        }
        if (values.items.len == 0) return refused(alloc, std.fmt.allocPrint(alloc, "{s} needs a value", .{name}));
        if (std.mem.eql(u8, name, "--docs") or std.mem.eql(u8, name, "--report")) {
            const slot = if (std.mem.eql(u8, name, "--docs")) &docs else &out;
            if (slot.* != null) return refused(alloc, std.fmt.allocPrint(alloc, "{s} given twice", .{name}));
            if (values.items.len != 1 or values.items[0].len == 0) return refused(alloc, std.fmt.allocPrint(alloc, "{s} takes one value, not empty", .{name}));
            slot.* = values.items[0];
            continue;
        }
        const n = for (lists, 0..) |l, k| {
            if (std.mem.eql(u8, name[2..], l.name)) break k;
        } else return refused(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{name}));
        for (values.items) |v| {
            if (!lists[n].ok(v)) return refused(alloc, std.fmt.allocPrint(alloc, "{s} {s} {s}", .{ name, v, lists[n].bad }));
            try given[n].append(alloc, v);
        }
    }
    const d = docs orelse return refused(alloc, std.fmt.allocPrint(alloc, "--docs is required", .{}));
    if (!schema.pathOk(d)) return refused(alloc, std.fmt.allocPrint(alloc, "--docs {s} is not a relative path of the tree", .{d}));
    const r = out orelse return refused(alloc, std.fmt.allocPrint(alloc, "--report is required", .{}));
    for (lists, &given) |l, g| std.mem.sort([]const u8, g.items, Keyed{ .key = l.key }, Keyed.before);
    for (lists, given) |l, g| {
        if (repeated(g.items, l.key)) |x| return refused(alloc, std.fmt.allocPrint(alloc, "--{s} {s} given twice", .{ l.name, x }));
    }
    return .{ .args = .{ .docs = d, .report = r, .values = .{ given[0].items, given[1].items } } };
}

fn bindOk(v: []const u8) bool {
    const eq = std.mem.indexOfScalar(u8, v, '=') orelse v.len;
    return eq != 0 and eq + 1 < v.len;
}

fn bindName(v: []const u8) []const u8 {
    // bindOk let only a value with a `=` through.
    return v[0..std.mem.indexOfScalar(u8, v, '=').?];
}

const page_flag = Repeated{ .name = "page", .ok = schema.pathOk, .bad = "is not a relative path of the tree", .key = whole };

fn manifestVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try listFlags(alloc, argv, .{
        page_flag,
        .{ .name = "bind", .ok = bindOk, .bad = "is not NAME=KIND", .key = bindName },
    })) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const binds = try alloc.alloc(manifest.Bind, args.values[1].len);
    for (args.values[1], binds) |v, *b| {
        const eq = std.mem.indexOfScalar(u8, v, '=').?;
        b.* = .{ .name = v[0..eq], .kind = v[eq + 1 ..] };
    }
    const checked = switch (try manifest.run(alloc, dir, .{ .docs = args.docs, .pages = args.values[0], .binds = binds })) {
        .checked => |c| c,
        .unreadable => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    const marker = try std.mem.concat(alloc, u8, &.{ args.report, ".sha256" });
    var got = try writeReport(alloc, dir, args.report, checked.refusals, null);
    if (got.code == 0) {
        var line: [65]u8 = undefined;
        line[0..64].* = std.fmt.bytesToHex(checked.digest, .lower);
        line[64] = '\n';
        dir.writeFile(.{ .sub_path = marker, .data = &line }) catch |e| {
            return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot write {s}: {s}\n", .{ marker, @errorName(e) }) };
        };
    } else {
        dir.deleteFile(marker) catch |e| switch (e) {
            error.FileNotFound => {},
            else => got = .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot remove {s}: {s}\n", .{ marker, @errorName(e) }) },
        };
    }
    return got;
}

fn linksVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try listFlags(alloc, argv, .{
        page_flag,
        .{ .name = "example-root", .ok = schema.pathOk, .bad = "is not a relative path of the tree", .key = whole },
    })) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const checked = switch (try linkcheck.run(alloc, dir, .{ .docs = args.docs, .pages = args.values[0], .example_roots = args.values[1] })) {
        .checked => |c| c,
        .failed => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    return writeReport(alloc, dir, args.report, checked.refusals, checked.listed);
}
