// SPDX-License-Identifier: Apache-2.0
//! The commands of docblocks (main.zig): their flags, the files they write, what they print and their exit status.
//!
//!     docblocks manifest --docs <docs.toml> --report <file> [--page <file>...] [--bind <name>=<kind>...] [--cli-reference <name>]
//!         Holds docs.toml to the pages (manifest.zig), writes the report to --report and prints its lines. With no refusal it also
//!         writes the marker `<file>.sha256`: the sha256 of the inputs in hex and a newline; with one, it removes a marker left there.
//!         --page and --bind may each be given any number of times, and each takes one value or more (up to the next `--` flag); a page,
//!         or the name of a binding, given twice is bad usage. --cli-reference, the program whose command reference the build writes,
//!         is given at most once, with one value. --docs and each --page are relative paths of the tree. A run that exits 2
//!         before the report is written (bad usage, a file it cannot read) writes and removes nothing.
//!     docblocks run --docs <docs.toml> --page <file> --work <dir> --report <file> [--runner <lang>=<program>...] [--sh <program>]
//!                   [--python <program>] [--rustc <program>] [--node <program> --tsc <file>] [--zig <program>] [--mojo <program>]
//!                   [--tool <name>=<program>...] [--bind <name>=<program>...]
//!         Runs the blocks of one page (run.zig) in fresh directories under <dir> (made when missing; the bin, lang, text and dirs it
//!         makes must not be there yet), writes
//!         the report (results.zig) to --report and prints the rows that failed and the refusals. The time limit of each run is
//!         `[code] timeout_secs` of docs.toml (60 when it says none), and the page must run a block (`blocks-none`) when a section of
//!         `blocks = "run"` lists it. A refusal of docs.toml is the report's refusals, and nothing runs. The runner table holds `text`,
//!         `message` and `diagram`, which are only shown, a language for each --runner: its blocks run as `<program> <file of the
//!         block's text>` in the block's directory, and cannot be checked without running (`no_run`), and the language runner
//!         (langs.zig) of each language whose flags are given: --sh, --python, --rustc, --zig, and --node with --tsc for typescript,
//!         each program linked as `lang/<link>`. --mojo is Mojo's: the compiler of the
//!         repository that runs docblocks (its pinned Mojo), which runs each ```mojo block as a program (run.mojoRunner, mojo.zig).
//!         Each --tool is linked as `bin/<name>`, and `bin` is the PATH of every block, so a block finds the tools bound and no other.
//!         Each --bind is the program of the `[[binding]]` <name> of docs.toml: docs.toml's runners and skips go over the rows the
//!         flags give, and toml and json are checked by docblocks itself when nothing else runs them (bound.zig); a runner of docs.toml
//!         whose binding is not given is `runner-unbound`, a refusal of docs.toml.
//!         --docs and --page are relative paths of the tree; a --runner language given twice, one of the three that are only shown,
//!         `mojo` (which is --mojo's), or one whose language runner's flags are given too, a flag of a language runner or --mojo given
//!         twice, --node without --tsc or --tsc without --node, a --tool name given twice or that is not a file name (langs.toolNameOk),
//!         and a --bind name given twice, is bad usage.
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
//!     docblocks selftest-refuse --report <file>
//!         Writes to --report the report (report.zig) of one fixed refusal, `selftest_refusal`, prints it as
//!         `<file>:<line>:<code>: <message>` and exits 1: the report path end to end, for the tests of the tool.
//!     docblocks selftest-pass --report <file>
//!         Writes to --report the report of no refusal, `{"refusals":[]}`, prints nothing and exits 0: the same path with nothing found,
//!         for the tests of the tool and for a build that checks that the docblocks it pins runs where its actions run
//!         (`docs_check`, rules/docs/defs.bzl).
//!
//! A flag is `--name value` or `--name=value`; every flag a verb names is required, non-empty and given once, but for the flags that take
//! a list: --page and --bind of manifest, --file and --listed of examples, --page and --example-root of links and --runner and --tool
//! and --bind of run may be left out, --src of digest is required, and each may be given again; the flags of the language runners and
//! --mojo of run may be left out; any other flag is refused.
//! Everything goes to stdout.
//! Exit status: 0 when the report holds no refusal (and, for run, no row that failed); 1 when it holds one (or, for run, a row failed);
//! 2 on bad usage, a file given that cannot be read, a work directory that cannot be made or, for a page with no fence-* refusal, already
//! holds bin, lang, text or dirs or cannot hold a link of them, or a report or marker that cannot be written or removed.
//!
//! `flags` is ported from the argument parser of the README examples tool of the project this repository grew out of
//! (tools/build/readme_examples/cli.zig there, Apache-2.0, as this file is): the same grammar, with its allocations returned as
//! `error.OutOfMemory` instead of a panic, and without the optional flags no verb here has. `manifestFlags` and `listFlags` are this
//! file's own: the flags of manifest, examples, digest and links, some of which repeat (`readFlag` reads one of them); so is `runFlags`,
//! the flags of run, whose --runner, --tool and --bind repeat.

const std = @import("std");
const report = @import("report.zig");
const manifest = @import("manifest.zig");
const schema = @import("schema.zig");
const examples = @import("examples.zig");
const linkcheck = @import("linkcheck.zig");
const toml = @import("toml.zig");
const runner = @import("run.zig");
const langs = @import("langs.zig");
const bound = @import("bound.zig");
const results = @import("results.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

const USAGE = "usage: docblocks manifest --docs FILE --report FILE [--page FILE...] [--bind NAME=KIND...] [--cli-reference NAME]\n" ++
    "       docblocks run --docs FILE --page FILE --work DIR --report FILE [--runner LANG=PROGRAM...] [--sh PROGRAM] [--python PROGRAM]\n" ++
    "                     [--rustc PROGRAM] [--node PROGRAM --tsc FILE] [--zig PROGRAM] [--mojo PROGRAM] [--tool NAME=PROGRAM...]\n" ++
    "                     [--bind NAME=PROGRAM...]\n" ++
    "       docblocks examples --docs FILE --report FILE [--file FILE...] [--listed FILE...]\n" ++
    "       docblocks digest --out FILE --src FILE...\n" ++
    "       docblocks links --docs FILE --report FILE [--page FILE...] [--example-root DIR...]\n" ++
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

/// What the verb `run` needs of the machine: `cwd`, the absolute path of the directory the tool works in, and `spawner`, what runs one
/// program (main.zig gives os.zig's, which runs it under the runner contract with the kernel). A value and not a generic parameter, so
/// that this file is compiled once, whoever calls it.
pub const Host = struct { cwd: []const u8, spawner: runner.Spawner };

/// What the tool does with `argv`, paths read and written relative to `dir`, the machine as `host` says.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, host: Host) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "manifest")) return manifestVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "examples")) return examplesVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "digest")) return digestVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "links")) return linksVerb(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "run")) return runVerb(alloc, dir, argv, host);
    if (std.mem.eql(u8, verb, "selftest-refuse")) return selftestRefuse(alloc, dir, argv);
    if (std.mem.eql(u8, verb, "selftest-pass")) return selftestPass(alloc, dir, argv);
    return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
}

const ManifestArgs = struct {
    docs: []const u8,
    report: []const u8,
    pages: []const []const u8,
    binds: []const manifest.Bind,
    cli_reference: ?[]const u8,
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

/// The flags of `manifest`: --docs and --report once each, --cli-reference at most once, each with one value, and --page and --bind any
/// number of times, each with one value or more.
fn manifestFlags(alloc: Allocator, argv: []const []const u8) Allocator.Error!ManifestFlags {
    var docs: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var cli_reference: ?[]const u8 = null;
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
        if (std.mem.eql(u8, name, "--docs") or std.mem.eql(u8, name, "--report") or std.mem.eql(u8, name, "--cli-reference")) {
            const slot = if (std.mem.eql(u8, name, "--docs")) &docs else if (std.mem.eql(u8, name, "--report")) &out else &cli_reference;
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
    return .{ .args = .{ .docs = d, .report = r, .pages = pages.items, .binds = binds.items, .cli_reference = cli_reference } };
}

fn manifestVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    const args = switch (try manifestFlags(alloc, argv)) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const checked = switch (try manifest.run(alloc, dir, .{ .docs = args.docs, .pages = args.pages, .binds = args.binds, .cli_reference = args.cli_reference })) {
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

/// The languages of the runner table that are only shown.
pub const shown = [_][]const u8{ "text", "message", "diagram" };

/// The time limit of a run when docs.toml gives none.
pub const default_timeout_secs: u32 = 60;

const RunArgs = struct {
    docs: []const u8,
    page: []const u8,
    work: []const u8,
    report: []const u8,
    /// The --runner flags as given: `<lang>=<program>`, sorted by language.
    runners: []const [2][]const u8,
    /// The program of each flag of langs.flags (`--sh`, `--node`, `--tsc`, ...), in its order; null when it is not given.
    programs: [langs.flags.len]?[]const u8,
    /// The --tool flags as given: `<name>=<program>`, sorted by name.
    tools: []const [2][]const u8,
    /// The --bind flags as given: `<name>=<program>`, sorted by name.
    binds: []const [2][]const u8,
    /// The Mojo compiler, as given.
    mojo: ?[]const u8 = null,
};

const RunFlags = union(enum) { args: RunArgs, refused: Outcome };

fn runRefused(alloc: Allocator, why: Allocator.Error![]u8) Allocator.Error!RunFlags {
    return .{ .refused = try usage(alloc, try why) };
}

fn langBefore(_: void, a: [2][]const u8, b: [2][]const u8) bool {
    return std.mem.lessThan(u8, a[0], b[0]);
}

/// Sorts `pairs` by key and gives the first key that is there twice, or null.
fn repeatedKey(pairs: [][2][]const u8) ?[]const u8 {
    std.mem.sort([2][]const u8, pairs, {}, langBefore);
    for (pairs[@min(1, pairs.len)..], 1..) |p, k| {
        if (std.mem.eql(u8, p[0], pairs[k - 1][0])) return p[0];
    }
    return null;
}

/// The flags of `run` it requires, each given once.
const run_required = [_][]const u8{ "--docs", "--page", "--work", "--report" };

/// The flag of each program of the language runners, in the order of langs.flags.
fn langFlags() [langs.flags.len][]const u8 {
    var out: [langs.flags.len][]const u8 = undefined;
    for (langs.flags, &out) |l, *f| f.* = l.bind.flag;
    return out;
}

/// The flags of `run` given at most once: the required ones, then the language runners' and --mojo, which may be left out.
const run_once = run_required ++ langFlags() ++ [_][]const u8{"--mojo"};

/// The flags of `run`: --docs, --page, --work and --report once each, the flags of the language runners and --mojo at most once,
/// --runner, --tool and --bind any number of times with one value or more.
fn runFlags(alloc: Allocator, argv: []const []const u8) Allocator.Error!RunFlags {
    var got: [run_once.len]?[]const u8 = .{null} ** run_once.len;
    var runners: std.ArrayList([2][]const u8) = .empty;
    var tools: std.ArrayList([2][]const u8) = .empty;
    var binds: std.ArrayList([2][]const u8) = .empty;
    var i: usize = 2;
    while (i < argv.len) {
        const a = argv[i];
        i += 1;
        if (!std.mem.startsWith(u8, a, "--")) return runRefused(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{a}));
        var name = a;
        var values: std.ArrayList([]const u8) = .empty;
        if (std.mem.indexOfScalar(u8, a, '=')) |eq| {
            name = a[0..eq];
            try values.append(alloc, a[eq + 1 ..]);
        } else {
            while (i < argv.len and !std.mem.startsWith(u8, argv[i], "--")) : (i += 1) try values.append(alloc, argv[i]);
        }
        if (values.items.len == 0) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} needs a value", .{name}));
        const pairs = std.mem.eql(u8, name, "--runner") or std.mem.eql(u8, name, "--tool") or std.mem.eql(u8, name, "--bind");
        if (pairs) {
            const runner_flag = std.mem.eql(u8, name, "--runner");
            const bind_flag = std.mem.eql(u8, name, "--bind");
            for (values.items) |v| {
                const eq = std.mem.indexOfScalar(u8, v, '=') orelse v.len;
                const form = if (runner_flag) "LANG=PROGRAM" else "NAME=PROGRAM";
                if (eq == 0 or eq + 1 >= v.len) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} {s} is not {s}", .{ name, v, form }));
                const key = v[0..eq];
                if (runner_flag) {
                    for (shown) |l| {
                        if (std.mem.eql(u8, l, key)) return runRefused(alloc, std.fmt.allocPrint(alloc, "--runner {s}: `{s}` is only shown", .{ v, key }));
                    }
                    if (std.mem.eql(u8, key, "mojo")) return runRefused(alloc, std.fmt.allocPrint(alloc, "--runner {s}: `mojo` is run by --mojo", .{v}));
                } else if (!bind_flag and !langs.toolNameOk(key)) {
                    return runRefused(alloc, std.fmt.allocPrint(alloc, "--tool {s}: `{s}` is not a tool name: 1 to {d} letters, digits, " ++
                        "`_`, `-`, `.` and `+`, not starting with `.` or `-`", .{ v, key, langs.max_tool_name }));
                }
                try (if (runner_flag) &runners else if (bind_flag) &binds else &tools).append(alloc, .{ key, v[eq + 1 ..] });
            }
            continue;
        }
        const k = for (run_once, 0..) |o, k| {
            if (std.mem.eql(u8, o, name)) break k;
        } else return runRefused(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{name}));
        if (got[k] != null) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} given twice", .{name}));
        if (values.items.len != 1 or values.items[0].len == 0) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} takes one value, not empty", .{name}));
        got[k] = values.items[0];
    }
    for (run_required, got[0..run_required.len]) |o, v| {
        if (v == null) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} is required", .{o}));
    }
    for (run_required[0..2], got[0..2]) |o, v| {
        if (!schema.pathOk(v.?)) return runRefused(alloc, std.fmt.allocPrint(alloc, "{s} {s} is not a relative path of the tree", .{ o, v.? }));
    }
    if (repeatedKey(runners.items)) |l| return runRefused(alloc, std.fmt.allocPrint(alloc, "--runner {s} given twice", .{l}));
    if (repeatedKey(tools.items)) |n| return runRefused(alloc, std.fmt.allocPrint(alloc, "--tool {s} given twice", .{n}));
    if (repeatedKey(binds.items)) |n| return runRefused(alloc, std.fmt.allocPrint(alloc, "--bind {s} given twice", .{n}));
    const programs = got[run_required.len..][0..langs.flags.len].*;
    for (langs.table, 0..) |l, k| {
        // The flags of language k that are given, and the first of them.
        var given: usize = 0;
        var first: ?[]const u8 = null;
        for (langs.flags, programs) |f, p| {
            if (f.lang != k or p == null) continue;
            given += 1;
            first = first orelse f.bind.flag;
        }
        if (given > 0 and given < l.binds.len) {
            var flag_names: [langs.max_binds][]const u8 = undefined;
            for (l.binds, 0..) |b, n| flag_names[n] = b.flag;
            const names = try std.mem.join(alloc, " and ", flag_names[0..l.binds.len]);
            return runRefused(alloc, std.fmt.allocPrint(alloc, "`{s}` is bound by {s} together: give each of them or none", .{ l.name, names }));
        }
        for (runners.items) |r| {
            if (given > 0 and std.mem.eql(u8, r[0], l.name)) return runRefused(alloc, std.fmt.allocPrint(alloc, "--runner {s} and {s} both bind `{s}`", .{ r[0], first.?, r[0] }));
        }
    }
    return .{ .args = .{
        .docs = got[0].?,
        .page = got[1].?,
        .work = got[2].?,
        .report = got[3].?,
        .runners = runners.items,
        .programs = programs,
        .tools = tools.items,
        .binds = binds.items,
        .mojo = got[run_once.len - 1],
    } };
}

/// Exit 2 with `why`, made by the caller as `docblocks: ...` and a newline (one function, not one for each message).
fn exit2(why: Allocator.Error![]u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try why };
}

/// Writes the report of `r` to `path` (relative to `dir`) and returns the outcome: the lines of what failed, and exit 1 when there is
/// one, else 0; exit 2 and no report when it cannot be rendered or written.
fn writeResults(alloc: Allocator, dir: std.fs.Dir, path: []const u8, r: results.Report) Allocator.Error!Outcome {
    const bytes = results.render(alloc, r) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        // The page and docs.toml are relative paths (runFlags), so it is text that is not UTF-8 that comes here, as a name or a refusal.
        error.AbsolutePath, error.InvalidUtf8 => |bad| return exit2(std.fmt.allocPrint(alloc, "docblocks: the report cannot be written: {s}\n", .{@errorName(bad)})),
    };
    dir.writeFile(.{ .sub_path = path, .data = bytes }) catch |e| return exit2(std.fmt.allocPrint(alloc, "docblocks: cannot write {s}: {s}\n", .{ path, @errorName(e) }));
    return .{ .code = results.exitCode(r), .stdout = try results.lines(alloc, r) };
}

/// `path` as an absolute path: as it is when it is one, else under `cwd`.
fn absolute(alloc: Allocator, cwd: []const u8, path: []const u8) Allocator.Error![]const u8 {
    return if (std.fs.path.isAbsolute(path)) path else try std.fs.path.join(alloc, &.{ cwd, path });
}

/// Whether the language `k` of langs.table has its programs in `programs`: every flag of it given (runFlags refused it given in part).
fn langBound(programs: [langs.flags.len]?[]const u8, k: usize) bool {
    for (langs.flags, programs) |f, p| {
        if (f.lang == k and p != null) return true;
    }
    return false;
}

fn runVerb(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, host: Host) Allocator.Error!Outcome {
    const args = switch (try runFlags(alloc, argv)) {
        .args => |x| x,
        .refused => |o| return o,
    };
    const src = dir.readFileAlloc(alloc, args.docs, manifest.max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return exit2(std.fmt.allocPrint(alloc, "docblocks: cannot read --docs {s}: {s}\n", .{ args.docs, @errorName(e) })),
    };
    const text = dir.readFileAlloc(alloc, args.page, manifest.max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return exit2(std.fmt.allocPrint(alloc, "docblocks: cannot read --page {s}: {s}\n", .{ args.page, @errorName(e) })),
    };
    var f: schema.Found = .{ .arena = alloc };
    const m = switch (try toml.read(alloc, args.docs, src, .{})) {
        .refused => |r| {
            try f.list.appendSlice(alloc, r);
            return writeResults(alloc, dir, args.report, .{ .page = args.page, .rows = &.{}, .refusals = f.list.items });
        },
        .doc => |root| try schema.decode(&f, args.docs, root),
    };
    const binds = try alloc.alloc(bound.Bind, args.binds.len);
    for (args.binds, binds) |x, *b| b.* = .{ .name = x[0], .program = try absolute(alloc, host.cwd, x[1]) };
    try bound.unbound(&f, args.docs, m, binds);
    if (f.list.items.len > 0) return writeResults(alloc, dir, args.report, .{ .page = args.page, .rows = &.{}, .refusals = f.list.items });
    var require = false;
    for (m.sections) |sec| {
        for (sec.pages) |pg| require = require or (sec.run and std.mem.eql(u8, pg.text, args.page));
    }
    var work = dir.makeOpenPath(args.work, .{}) catch |e| return exit2(std.fmt.allocPrint(alloc, "docblocks: cannot make --work {s}: {s}\n", .{ args.work, @errorName(e) }));
    defer work.close();
    const work_path = if (std.fs.path.isAbsolute(args.work)) args.work else try std.fs.path.join(alloc, &.{ host.cwd, args.work });
    // The languages of langs.table bound (every flag of each given: runFlags refused a language given in part), and their programs.
    var langs_bound: usize = 0;
    var programs_bound: usize = 0;
    for (langs.table, 0..) |_, k| langs_bound += @intFromBool(langBound(args.programs, k));
    for (args.programs) |p| programs_bound += @intFromBool(p != null);
    const table = try alloc.alloc(runner.Runner, shown.len + args.runners.len + langs_bound + @intFromBool(args.mojo != null));
    const links = try alloc.alloc(runner.Link, programs_bound + args.tools.len);
    for (shown, table[0..shown.len]) |l, *row| row.* = .{ .lang = l };
    for (args.runners, table[shown.len..][0..args.runners.len]) |r, *row| {
        row.* = .{ .lang = r[0], .run = try alloc.dupe([]const u8, &.{try absolute(alloc, host.cwd, r[1])}) };
    }
    var at: usize = 0;
    for (langs.table, 0..) |l, k| {
        if (!langBound(args.programs, k)) continue;
        table[shown.len + args.runners.len + at] = try langs.runner(alloc, l, work_path);
        at += 1;
    }
    at = 0;
    for (langs.flags, args.programs) |lf, p| {
        const program = p orelse continue;
        links[at] = .{ .path = try langs.linkPath(alloc, lf.bind), .target = try absolute(alloc, host.cwd, program) };
        at += 1;
    }
    for (args.tools, links[programs_bound..]) |tl, *link| {
        link.* = .{ .path = try std.fs.path.join(alloc, &.{ "bin", tl[0] }), .target = try absolute(alloc, host.cwd, tl[1]) };
    }
    if (args.mojo) |compiler| table[table.len - 1] = try runner.mojoRunner(alloc, try absolute(alloc, host.cwd, compiler));
    const outcome = try runner.run(alloc, host.spawner, .{
        .page = args.page,
        .text = text,
        .table = try bound.table(alloc, m, args.page, binds, table),
        .timeout_secs = m.timeout_secs orelse default_timeout_secs,
        .require = require,
        .work = work,
        .work_path = work_path,
        .links = links,
    });
    return switch (outcome) {
        .report => |r| writeResults(alloc, dir, args.report, r),
        .unwritable => |why| exit2(std.fmt.allocPrint(alloc, "docblocks: {s}\n", .{why})),
    };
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
