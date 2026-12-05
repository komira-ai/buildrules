// SPDX-License-Identifier: Apache-2.0
//! The commands of docblocks (main.zig): their flags, the files they write, what they print and their exit status.
//!
//!     docblocks manifest --docs <docs.toml> --report <file> [--page <file>...] [--bind <name>=<kind>...]
//!         Holds docs.toml to the pages (manifest.zig), writes the report to --report and prints its lines. With no refusal it also
//!         writes the marker `<file>.sha256`: the sha256 of the inputs in hex and a newline; with one, it removes a marker left there.
//!         --page and --bind may each be given any number of times, and each takes one value or more (up to the next `--` flag); a page,
//!         or the name of a binding, given twice is bad usage. --docs and each --page are relative paths of the tree. A run that exits 2
//!         before the report is written (bad usage, a file it cannot read) writes and removes nothing.
//!     docblocks examples --docs <docs.toml> --report <file> [--file <file>...] [--listed <file>...]
//!         Holds the files under the roots of `[examples]` in docs.toml to the files the doc_examples targets list (examples.zig): each
//!         --file under a root that is not a --listed is example-untested. Writes the report to --report and prints its lines; no marker
//!         (the build fails on exit 1). --docs, each --file and each --listed are relative paths of the tree, none given twice.
//!     docblocks digest --out <file> --src <file>...
//!         Writes to --out the sha256 of the --src files (examples.zig) in hex and a newline, the srcs sorted by path first, and prints
//!         nothing: the marker of a doc_examples target, which the rule writes once its run passed. Each --src is a relative path of the
//!         tree, given once; a --src that cannot be read, or an --out that cannot be written, is exit 2.
//!     docblocks links --docs <docs.toml> --report <file> [--page <file>...] [--example-root <dir>...]
//!         Checks every link and anchor of the pages (linkcheck.zig), writes the report to --report, with the external links in its
//!         `listed` array, and prints the lines of its refusals. --page and --example-root repeat as examples' --file does; each is a
//!         relative path of the tree, none given twice. A docs.toml that does not pass its schema, an --example-root that is not one of its
//!         `[examples] roots` (or a root not given), and a file that cannot be read are exit 2, and nothing is written.
//!     docblocks run
//!         Not implemented yet: prints so and exits 2.
//!     docblocks selftest-refuse --report <file>
//!         Writes to --report the report (report.zig) of one fixed refusal, `selftest_refusal`, prints it as
//!         `<file>:<line>:<code>: <message>` and exits 1: the report path end to end, for the tests of the tool.
//!     docblocks selftest-pass --report <file>
//!         Writes to --report the report of no refusal, `{"refusals":[]}`, prints nothing and exits 0: the same path with nothing found,
//!         for the tests of the tool and for a build that checks that the docblocks it pins runs where its actions run
//!         (`docs_check`, rules/docs/defs.bzl).
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required, non-empty and given once, but for the flags that take
//! a list: --page and --bind of manifest, --file and --listed of examples and --page and --example-root of links may be left out, --src
//! of digest is required, and each may be given again; any other flag is refused.
//! Everything goes to stdout.
//! Exit status: 0 when the report holds no refusal; 1 when it holds one; 2 on bad usage, a verb not implemented yet, a file given that
//! cannot be read, or a report or marker that cannot be written or removed.
//!
//! `flags` is ported from the argument parser of the README examples tool of the project this repository grew out of
//! (tools/build/readme_examples/cli.zig there, Apache-2.0, as this file is): the same grammar, with its allocations returned as
//! `error.OutOfMemory` instead of a panic, and without the optional flags no verb here has. `manifestFlags` and `listFlags` are this
//! file's own: the flags of manifest, examples, digest and links, some of which repeat (`readFlag` reads one of them).

const std = @import("std");
const report = @import("report.zig");
const manifest = @import("manifest.zig");
const schema = @import("schema.zig");
const examples = @import("examples.zig");
const linkcheck = @import("linkcheck.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...]\n" ++
    "       docblocks examples --docs FILE --report FILE [--file FILE...] [--listed FILE...]\n" ++
    "       docblocks digest --out FILE --src FILE...\n" ++
    "       docblocks links --docs FILE --report FILE [--page FILE...] [--example-root DIR...]\n" ++
    "       docblocks run\n" ++
    "       docblocks selftest-refuse --report FILE\n" ++
    "       docblocks selftest-pass --report FILE\n";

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

fn selftestPass(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try flags(alloc, argv, &.{"report"})) {
        .values => |v| v,
        .refused => |o| return o,
    };
    var none = [_]report.Refusal{};
    return writeReport(alloc, dir, v[0], &none, null);
}

fn notImplemented(alloc: Allocator, verb: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: {s} is not implemented\n", .{verb}) };
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "manifest")) return manifestVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "examples")) return examplesVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "digest")) return digestVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "links")) return linksVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "run")) return notImplemented(alloc, verb);
    if (std.mem.eql(u8, verb, "selftest-refuse")) return selftestRefuse(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "selftest-pass")) return selftestPass(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}

const ManifestArgs = struct {
    docs: []const u8,
    report: []const u8,
    pages: []const []const u8,
    binds: []const manifest.Bind,
};

const ManifestFlags = union(enum) { args: ManifestArgs, refused: Outcome };

fn refused(alloc: Allocator, why: Allocator.Error![]u8) Allocator.Error!ManifestFlags {
    return .{ .refused = try usage(alloc, try why) };
}

fn pathBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The first value of the sorted `values` that is there twice, or null.
fn repeated(values: []const []const u8) ?[]const u8 {
    for (values[@min(1, values.len)..], 1..) |v, k| {
        if (std.mem.eql(u8, v, values[k - 1])) return v;
    }
    return null;
}

fn bindBefore(_: void, a: manifest.Bind, b: manifest.Bind) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

/// One flag and its values: `--name=value`, or `--name` and every argument after it up to the next that starts with `--`.
const Flag = struct { name: []const u8, values: std.ArrayList([]const u8) };

const ReadFlag = union(enum) { flag: Flag, refused: Outcome };

/// The flag at `argv[i.*]` and its values, `i.*` moved past them; or the usage outcome that refuses an argument that is no flag, or a
/// flag with no value.
fn readFlag(alloc: Allocator, argv: []const []const u8, i: *usize) Allocator.Error!ReadFlag {
    const a = argv[i.*];
    i.* += 1;
    if (!std.mem.startsWith(u8, a, "--")) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{a})) };
    var flag: Flag = .{ .name = a, .values = .empty };
    if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
        flag.name = a[0..eq];
        try flag.values.append(alloc, a[eq + 1 ..]);
    } else {
        while (i.* < argv.len and !std.mem.startsWith(u8, argv[i.*], "--")) : (i.* += 1) try flag.values.append(alloc, argv[i.*]);
    }
    if (flag.values.items.len == 0) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{flag.name})) };
    return .{ .flag = flag };
}

/// The flags of `manifest`: --docs and --report once each, --page and --bind any number of times, each with one value or more.
fn manifestFlags(alloc: Allocator, argv: []const []const u8) Allocator.Error!ManifestFlags {
    var docs: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var pages: std.ArrayList([]const u8) = .empty;
    var binds: std.ArrayList(manifest.Bind) = .empty;
    var i: usize = 2;
    while (i < argv.len) {
        const flag = switch (try readFlag(alloc, argv, &i)) {
            .flag => |x| x,
            .refused => |o| return .{ .refused = o },
        };
        const name = flag.name;
        const values = flag.values;
        if (std.mem.eql(u8, name, "--docs") or std.mem.eql(u8, name, "--report")) {
            const slot = if (std.mem.eql(u8, name, "--docs")) &docs else &out;
            if (slot.* != null) return refused(alloc, std.fmt.allocPrint(alloc, "{s} given twice", .{name}));
            if (values.items.len != 1 or values.items[0].len == 0) return refused(alloc, std.fmt.allocPrint(alloc, "{s} takes one value, not empty", .{name}));
            slot.* = values.items[0];
        } else if (std.mem.eql(u8, name, "--page")) {
            for (values.items) |v| {
                if (!schema.pathOk(v)) return refused(alloc, std.fmt.allocPrint(alloc, "--page {s} is not a relative path of the tree", .{v}));
                try pages.append(alloc, v);
            }
        } else if (std.mem.eql(u8, name, "--bind")) {
            for (values.items) |v| {
                const eq = std.mem.indexOfScalar(u8, v, '=') orelse v.len;
                if (eq == 0 or eq + 1 >= v.len) return refused(alloc, std.fmt.allocPrint(alloc, "--bind {s} is not NAME=KIND", .{v}));
                try binds.append(alloc, .{ .name = v[0..eq], .kind = v[eq + 1 ..] });
            }
        } else {
            return refused(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{name}));
        }
    }
    const d = docs orelse return refused(alloc, std.fmt.allocPrint(alloc, "--docs is required", .{}));
    if (!schema.pathOk(d)) return refused(alloc, std.fmt.allocPrint(alloc, "--docs {s} is not a relative path of the tree", .{d}));
    const r = out orelse return refused(alloc, std.fmt.allocPrint(alloc, "--report is required", .{}));
    std.mem.sort([]const u8, pages.items, {}, pathBefore);
    std.mem.sort(manifest.Bind, binds.items, {}, bindBefore);
    const names = try alloc.alloc([]const u8, binds.items.len);
    for (binds.items, names) |b, *n| n.* = b.name;
    const twice: ?[2][]const u8 = if (repeated(pages.items)) |p| .{ "--page", p } else if (repeated(names)) |n| .{ "--bind", n } else null;
    if (twice) |x| return refused(alloc, std.fmt.allocPrint(alloc, "{s} {s} given twice", .{ x[0], x[1] }));
    return .{ .args = .{ .docs = d, .report = r, .pages = pages.items, .binds = binds.items } };
}

fn manifestVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try manifestFlags(alloc, argv)) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const checked = switch (try manifest.run(alloc, dir, .{ .docs = args.docs, .pages = args.pages, .binds = args.binds })) {
        .checked => |c| c,
        .unreadable => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    const marker = try std.mem.concat(alloc, u8, &.{ args.report, ".sha256" });
    var got = try writeReport(alloc, dir, args.report, checked.refusals, null);
    if (got.code == 0) {
        if (try writeDigest(alloc, dir, marker, checked.digest)) |failed| return failed;
    } else {
        dir.deleteFile(marker) catch |e| switch (e) {
            error.FileNotFound => {},
            else => got = .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot remove {s}: {s}\n", .{ marker, @errorName(e) }) },
        };
    }
    return got;
}

/// Writes `sum` to `path` (relative to `dir`) as 64 lower-case hex digits and a newline; returns the exit-2 outcome when it cannot.
fn writeDigest(alloc: Allocator, dir: std.fs.Dir, path: []const u8, sum: [32]u8) Allocator.Error!?Outcome {
    var line: [65]u8 = undefined;
    line[0..64].* = std.fmt.bytesToHex(sum, .lower);
    line[64] = '\n';
    dir.writeFile(.{ .sub_path = path, .data = &line }) catch |e| {
        return .{ .code = 2, .stdout = try std.fmt.allocPrint(alloc, "docblocks: cannot write {s}: {s}\n", .{ path, @errorName(e) }) };
    };
    return null;
}

/// The values of `examples` and `digest`: of each of `singles` (given once, one value, not empty, required) and of each of `lists`
/// (given any number of times with one value or more, each a relative path of the tree, sorted, none twice; none at all is allowed).
const Lists = struct { singles: [2][]const u8 = .{ "", "" }, lists: [2][]const []const u8 = .{ &.{}, &.{} } };

const ListFlags = union(enum) { values: Lists, refused: Outcome };

fn indexOf(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |n, k| {
        if (std.mem.eql(u8, n, name)) return k;
    }
    return null;
}

/// The flags of a verb that takes `singles` (at most two) and `lists` (at most two), as `Lists` says; or the usage outcome that refuses
/// them.
fn listFlags(alloc: Allocator, argv: []const []const u8, singles: []const []const u8, lists: []const []const u8) Allocator.Error!ListFlags {
    var one: [2]?[]const u8 = .{ null, null };
    var many: [2]std.ArrayList([]const u8) = .{ .empty, .empty };
    var i: usize = 2;
    while (i < argv.len) {
        const flag = switch (try readFlag(alloc, argv, &i)) {
            .flag => |x| x,
            .refused => |o| return .{ .refused = o },
        };
        const name = flag.name;
        const values = flag.values.items;
        if (indexOf(singles, name[2..])) |k| {
            if (one[k] != null) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} given twice", .{name})) };
            if (values.len != 1 or values[0].len == 0) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} takes one value, not empty", .{name})) };
            one[k] = values[0];
        } else if (indexOf(lists, name[2..])) |k| {
            for (values) |v| {
                if (!schema.pathOk(v)) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} {s} is not a relative path of the tree", .{ name, v })) };
                try many[k].append(alloc, v);
            }
        } else {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{name})) };
        }
    }
    var got: Lists = .{};
    for (singles, 0..) |n, k| {
        got.singles[k] = one[k] orelse return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "--{s} is required", .{n})) };
    }
    for (lists, 0..) |n, k| {
        std.mem.sort([]const u8, many[k].items, {}, pathBefore);
        if (repeated(many[k].items)) |v| return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "--{s} {s} given twice", .{ n, v })) };
        got.lists[k] = many[k].items;
    }
    return .{ .values = got };
}

fn examplesVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try listFlags(alloc, argv, &.{ "docs", "report" }, &.{ "file", "listed" })) {
        .values => |x| x,
        .refused => |o| return o,
    };
    const docs = v.singles[0];
    if (!schema.pathOk(docs)) return usage(alloc, try std.fmt.allocPrint(alloc, "--docs {s} is not a relative path of the tree", .{docs}));
    const refusals = switch (try examples.check(alloc, dir, .{ .docs = docs, .files = v.lists[0], .listed = v.lists[1] })) {
        .refusals => |r| r,
        .unreadable => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    return writeReport(alloc, dir, v.singles[1], refusals, null);
}

fn digestVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try listFlags(alloc, argv, &.{"out"}, &.{"src"})) {
        .values => |x| x,
        .refused => |o| return o,
    };
    const srcs = v.lists[0];
    if (srcs.len == 0) return usage(alloc, "--src is required");
    const sum = switch (try examples.digest(alloc, dir, srcs)) {
        .sha256 => |d| d,
        .unreadable => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    if (try writeDigest(alloc, dir, v.singles[0], sum)) |failed| return failed;
    return .{ .code = 0, .stdout = "" };
}

fn linksVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const v = switch (try listFlags(alloc, argv, &.{ "docs", "report" }, &.{ "page", "example-root" })) {
        .values => |x| x,
        .refused => |o| return o,
    };
    const docs = v.singles[0];
    if (!schema.pathOk(docs)) return usage(alloc, try std.fmt.allocPrint(alloc, "--docs {s} is not a relative path of the tree", .{docs}));
    const checked = switch (try linkcheck.run(alloc, dir, .{ .docs = docs, .pages = v.lists[0], .example_roots = v.lists[1] })) {
        .checked => |c| c,
        .failed => |why| return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "docblocks: ", why, "\n" }) },
    };
    return writeReport(alloc, dir, v.singles[1], checked.refusals, checked.listed);
}
