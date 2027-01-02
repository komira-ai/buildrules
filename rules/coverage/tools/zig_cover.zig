//! zig_cover: the coverage of one Zig test target, in one action: build its test executable with instrumentation, run it under kcov,
//! and write two reports in repository paths.
//!
//!   zig_cover --zig <dir> --runner <zig_cov_runner.zig> --target <triple> --root <zig root: a file or @argfile>
//!             --kcov <dir> --normalize <exe> --out-lines <cobertura.xml> --out-blocks <file>
//!             --must-contain <repository path> --include <repository path>... --limit-s <seconds> --label <text>
//!             [--no-blocks] [--test-filter <text>]... [--skip <test name>]...
//!             [--shard <k>/<n> | --sweep-share <k>/<n>] [--out-counters <file>, in place of --out-blocks]
//!   zig_cover merge --out-blocks <file> --include <repository path>... <counters file>...
//!
//! `--shard` and `--sweep-share` run one share of the program: the k-th of n shares of its cases, or every case with the k-th of n shares of the
//! runs of each sweep (zig_cov_runner.zig says which runs). A share writes, with `--out-counters` (which it needs), the counter of each block of
//! the executable instead of the report: the runner's rows in repository paths (`# counters v1 <rows>`, then `<file> TAB <line> TAB <column> TAB <hits>
//! TAB <function>` per block, in the runner's order; `?` for a file outside the tree), so that `merge` can add up the shares block by block. The n
//! shares build the same executable (the same root, filters and zig), so the blocks are the same rows in the same order in each. `merge` checks that
//! they are (a report whose rows differ is refused, naming the row), takes a block as run when any share ran it, and writes the report one run of
//! the whole program writes. Merged as reports instead (cov_summary, the most of each position that any report ran), two shares that each ran
//! another instantiation of a generic function at one position would count one of them.
//!
//! `--skip` is a case the coverage rule lists as one that cannot run under kcov (zig_cover.bzl, `not_under_kcov`, with the reason): the runner
//! does not run it, prints `NOT UNDER KCOV` for it, and fails when the name is no case of the program (zig_cov_runner.zig). zig's own runner has
//! no such option, so `--skip` is refused with `--no-blocks`.
//!
//! `--limit-s` is the time limit of the run under kcov: a run that has not ended by then hung (a test never waits on time), and zig_cover
//! prints what it was doing (hang_report.zig: the test that was running, and every process of the run with its state, its tracer and its
//! wchan), kills every process of the run and exits 125 with the hang line of these rules, which names `--label`. The run is under the
//! supervisor of the gate runner (rules/gate/supervise.zig), in a process group of its own; its stdout and stderr are collected and printed
//! after it.
//!
//! `--no-blocks` is for a test built by zig 0.12, which has no `-ffuzz` (and not `-fllvm`, which is its only code generator for x86_64):
//! the executable is built plainly, run under kcov with zig's own test runner, and only the line report is written (`--runner` and `--out-blocks`
//! are then not taken).
//!
//! `--test-filter` is zig's: only the tests whose name holds one of the texts are built and run (a file of a `zig_test`'s `split`).
//!
//! Lines are kcov's: the executable is built `-fllvm` (the self-hosted backend writes line tables kcov finds no lines in) and run under
//! kcov, whose Cobertura report cov_normalize maps to repository paths. Blocks are the compiler's: `-ffuzz` has LLVM count the runs of
//! every basic block, and zig_cov_runner.zig (the test runner of this build) resolves each block to a source position (after its counter increment) and writes
//! them. kcov records no branch for a Zig executable (its report has no `branch` attribute: the line table has no branch information), so the
//! blocks are the branch figure; see README.md.
//!
//! Both come from one executable run once, in the directory it was built in: its debug information names the sources by absolute path,
//! which the run must find again. The test's environment is the caller's (zig_launch run): the executable sees what `zig test` would give it.
//!
//! The blocks file is `# blocks v3`, then one row per block of a source position of an included file, sorted:
//! `<file> TAB <line> TAB <column> TAB <k> TAB <blocks that ran> TAB <blocks>`. A position holds several blocks when it is the position of a
//! branch (the debug information gives both arms of a condition the lines around it, so two arms can share one) or of a generic function's
//! instantiations, and each counts. `k` tells the blocks of one function at one position apart: the first in the runner's rows is 0, the next 1,
//! and so on. A function compiled from the same source lists its blocks in the same order in every test executable, so `k` names the same block
//! in the report of each test of a package, and cov_summary.zig keeps a block that one test ran and another did not as run. The row of `k` counts
//! that block in each function that has it (each instantiation of a generic function).
//!
//! Rows of the test functions themselves are left out: the `try` error exits of a test's assertions never run in a passing test and are not the
//! code under test.
//!
//! Exit status: the test's when it fails (kcov passes it on); 125 when the run passed `--limit-s`; 1 when zig, kcov or cov_normalize fail,
//! kcov wrote no report, or no block of an included file was recorded; 2 for a usage error.

const std = @import("std");
const C = @import("cov_run.zig");
const H = @import("hang_report.zig");
const supervise = @import("supervise");

pub const Args = struct {
    zig: []const u8 = "",
    runner: []const u8 = "",
    target: []const u8 = "",
    root: []const u8 = "",
    kcov: []const u8 = "",
    normalize: []const u8 = "",
    out_lines: []const u8 = "",
    out_blocks: []const u8 = "",
    /// `--out-counters`: the counters of a share, written in place of the block report.
    out_counters: []const u8 = "",
    /// `--shard` and `--sweep-share`, as given (`<k>/<n>`); empty when not given.
    shard: []const u8 = "",
    sweep_share: []const u8 = "",
    must_contain: []const u8 = "",
    includes: []const []const u8 = &.{},
    filters: []const []const u8 = &.{},
    /// Build with block counters and write the block report; false for `--no-blocks`.
    blocks: bool = true,
    /// The time limit of the run under kcov, in seconds (`--limit-s`): a whole number above 0.
    limit_s: u64 = 0,
    /// What the hang line calls the run (`--label`).
    label: []const u8 = "",
    /// The cases not run under kcov (`--skip`), by their exact names.
    skips: []const []const u8 = &.{},
};

pub const UsageError = error{Usage};

/// `<k>/<n>`, two decimal numbers with 1 <= k <= n (what zig_cov_runner.zig takes for `--shard` and `--sweep-share`); null for any other text.
pub fn parseShare(text: []const u8) ?struct { k: usize, n: usize } {
    const slash = std.mem.indexOfScalar(u8, text, '/') orelse return null;
    const k = std.fmt.parseUnsigned(usize, text[0..slash], 10) catch return null;
    const n = std.fmt.parseUnsigned(usize, text[slash + 1 ..], 10) catch return null;
    if (k == 0 or k > n) return null;
    return .{ .k = k, .n = n };
}

pub fn parse(a: std.mem.Allocator, argv: []const []const u8, diag: *[]const u8) (UsageError || std.mem.Allocator.Error)!Args {
    var r = Args{};
    var includes = std.ArrayList([]const u8).empty;
    var filters = std.ArrayList([]const u8).empty;
    var skips = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) {
        const flag = argv[i];
        if (std.mem.eql(u8, flag, "--no-blocks")) {
            r.blocks = false;
            i += 1;
            continue;
        }
        i += 2;
        if (i - 1 >= argv.len) {
            diag.* = try std.fmt.allocPrint(a, "{s} needs a value", .{flag});
            return error.Usage;
        }
        const v = argv[i - 1];
        if (std.mem.eql(u8, flag, "--zig")) {
            r.zig = v;
        } else if (std.mem.eql(u8, flag, "--runner")) {
            r.runner = v;
        } else if (std.mem.eql(u8, flag, "--target")) {
            r.target = v;
        } else if (std.mem.eql(u8, flag, "--root")) {
            r.root = v;
        } else if (std.mem.eql(u8, flag, "--kcov")) {
            r.kcov = v;
        } else if (std.mem.eql(u8, flag, "--normalize")) {
            r.normalize = v;
        } else if (std.mem.eql(u8, flag, "--out-lines")) {
            r.out_lines = v;
        } else if (std.mem.eql(u8, flag, "--out-blocks")) {
            r.out_blocks = v;
        } else if (std.mem.eql(u8, flag, "--out-counters")) {
            r.out_counters = v;
        } else if (std.mem.eql(u8, flag, "--shard") or std.mem.eql(u8, flag, "--sweep-share")) {
            if (parseShare(v) == null) {
                diag.* = try std.fmt.allocPrint(a, "{s} {s} is not <k>/<n> with 1 <= k <= n", .{ flag, v });
                return error.Usage;
            }
            if (std.mem.eql(u8, flag, "--shard")) r.shard = v else r.sweep_share = v;
        } else if (std.mem.eql(u8, flag, "--must-contain")) {
            r.must_contain = v;
        } else if (std.mem.eql(u8, flag, "--skip")) {
            if (v.len == 0) {
                diag.* = "--skip must name a case";
                return error.Usage;
            }
            try skips.append(a, v);
        } else if (std.mem.eql(u8, flag, "--label")) {
            r.label = v;
        } else if (std.mem.eql(u8, flag, "--limit-s")) {
            r.limit_s = std.fmt.parseInt(u64, v, 10) catch 0;
            if (r.limit_s == 0) {
                diag.* = try std.fmt.allocPrint(a, "--limit-s {s} must be a whole number of seconds above 0", .{v});
                return error.Usage;
            }
        } else if (std.mem.eql(u8, flag, "--test-filter")) {
            // The empty text is in every name: it would keep every test, which is what no filter does.
            if (v.len == 0) {
                diag.* = "--test-filter must not be empty";
                return error.Usage;
            }
            try filters.append(a, v);
        } else if (std.mem.eql(u8, flag, "--include")) {
            // A repository path: kcov's option splits on a comma and a colon, and a path with `..` or a leading slash names no file of the tree.
            if (v.len == 0 or v[0] == '/' or std.mem.indexOfAny(u8, v, ",: ") != null or std.mem.indexOf(u8, v, "..") != null) {
                diag.* = try std.fmt.allocPrint(a, "--include {s} must be a clean relative path without a space, , or :", .{v});
                return error.Usage;
            }
            try includes.append(a, v);
        } else {
            diag.* = try std.fmt.allocPrint(a, "unknown option {s}", .{flag});
            return error.Usage;
        }
    }
    const required = [_]struct { flag: []const u8, value: []const u8, only_blocks: bool }{
        .{ .flag = "--zig", .value = r.zig, .only_blocks = false },
        .{ .flag = "--runner", .value = r.runner, .only_blocks = true },
        .{ .flag = "--target", .value = r.target, .only_blocks = false },
        .{ .flag = "--root", .value = r.root, .only_blocks = false },
        .{ .flag = "--kcov", .value = r.kcov, .only_blocks = false },
        .{ .flag = "--normalize", .value = r.normalize, .only_blocks = false },
        .{ .flag = "--out-lines", .value = r.out_lines, .only_blocks = false },
        .{ .flag = "--must-contain", .value = r.must_contain, .only_blocks = false },
        .{ .flag = "--label", .value = r.label, .only_blocks = false },
    };
    for (required) |q| {
        if (q.value.len == 0 and (r.blocks or !q.only_blocks)) {
            diag.* = try std.fmt.allocPrint(a, "{s} is required", .{q.flag});
            return error.Usage;
        }
    }
    if (!r.blocks and (r.runner.len != 0 or r.out_blocks.len != 0 or r.out_counters.len != 0)) {
        diag.* = "--no-blocks takes neither --runner nor --out-blocks nor --out-counters";
        return error.Usage;
    }
    if (r.blocks and (r.out_blocks.len == 0) == (r.out_counters.len == 0)) {
        diag.* = "give one of --out-blocks and --out-counters: the report, or the counters of a share";
        return error.Usage;
    }
    if (!r.blocks and (r.shard.len != 0 or r.sweep_share.len != 0)) {
        diag.* = "--no-blocks takes neither --shard nor --sweep-share: zig's own test runner runs every case";
        return error.Usage;
    }
    if (r.shard.len != 0 and r.sweep_share.len != 0) {
        diag.* = "--shard and --sweep-share are two ways to split one program: give one";
        return error.Usage;
    }
    if ((r.shard.len != 0 or r.sweep_share.len != 0) != (r.out_counters.len != 0)) {
        diag.* = "a share (--shard or --sweep-share) writes --out-counters, for merge, and only a share does: the shares' block reports would merge as different programs";
        return error.Usage;
    }
    if (!r.blocks and skips.items.len != 0) {
        diag.* = "--no-blocks takes no --skip: zig's own test runner cannot leave a case out";
        return error.Usage;
    }
    if (r.limit_s == 0) {
        diag.* = "--limit-s is required: a run under kcov that hangs must end, and say where";
        return error.Usage;
    }
    if (includes.items.len == 0) {
        diag.* = "at least one --include is required: nothing else is measured";
        return error.Usage;
    }
    r.includes = try includes.toOwnedSlice(a);
    r.filters = try filters.toOwnedSlice(a);
    r.skips = try skips.toOwnedSlice(a);
    return r;
}

/// The command that builds the instrumented test executable at `bin`: LLVM's code generator (zig's own writes line tables kcov finds no
/// line in), the block counters of `-ffuzz`, this build's test runner, and no run. Without blocks, the plain build.
pub fn zigArgv(a: std.mem.Allocator, r: Args, bin: []const u8) ![]const []const u8 {
    const zig = try std.fs.path.join(a, &.{ r.zig, "zig" });
    const emit = try std.fmt.allocPrint(a, "-femit-bin={s}", .{bin});
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ zig, "test" });
    if (r.blocks) try argv.appendSlice(a, &.{ "-fllvm", "-ffuzz", "--test-runner", r.runner });
    try argv.appendSlice(a, &.{ "--test-no-exec", "-target", r.target });
    for (r.filters) |f| try argv.appendSlice(a, &.{ "--test-filter", f });
    try argv.appendSlice(a, &.{ emit, r.root });
    return argv.toOwnedSlice(a);
}

/// The directories of the included files, once each (a file with no directory stays itself): what cov_run's kcovArgv is given, which names their
/// top-level directories to kcov (cov_run.zig `topDirs`, where kcov's limit on the length of an option is). The report is the same, since kcov lists
/// only files the executable holds code of, and what is not counted is left out by cov_summary.
pub fn includeDirs(a: std.mem.Allocator, includes: []const []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (includes) |inc| {
        const entry = std.fs.path.dirname(inc) orelse inc;
        var seen = false;
        for (out.items) |o| seen = seen or std.mem.eql(u8, o, entry);
        if (!seen) try out.append(a, entry);
    }
    return out.toOwnedSlice(a);
}

/// cov_normalize's command line: the report `raw`, the tree rooted at `cwd` mapped to repository paths.
pub fn normalizeArgv(a: std.mem.Allocator, r: Args, raw: []const u8, out: []const u8, cwd: []const u8) ![]const []const u8 {
    return a.dupe([]const u8, &.{
        r.normalize,
        "--in",
        raw,
        "--out",
        out,
        "--map",
        try std.fmt.allocPrint(a, "{s}/=", .{cwd}),
        "--must-contain",
        r.must_contain,
        "--forbid-path",
        cwd,
    });
}

/// The `k`-th block of the functions at one source position of one file: how many there are (one per function that has it) and how many ran.
/// A position can hold several (the two arms of a branch, or one block per instantiation of a generic function): they are counted, not merged,
/// or an arm that never ran would hide behind the arm that did.
pub const Block = struct { file: []const u8, line: u32, column: u32, k: u32, hit: u32, total: u32 };

/// Where a block is: its source position and its `k` there.
const Spot = struct { line: u32, column: u32, k: u32 };

pub const BlocksError = error{ BadRow, NoBlocks, OutOfMemory };

/// True for the function a `test "..."` block compiles to: its name is `<file stem>.test.<name>` (or `<file stem>.test_<n>` for a test
/// without a name).
pub fn isTestFunction(file: []const u8, function: []const u8) bool {
    const base = std.fs.path.basename(file);
    const stem = if (std.mem.endsWith(u8, base, ".zig")) base[0 .. base.len - 4] else base;
    if (!std.mem.startsWith(u8, function, stem)) return false;
    const rest = function[stem.len..];
    if (std.mem.startsWith(u8, rest, ".test.")) return true;
    if (std.mem.startsWith(u8, rest, ".test_")) {
        const digits = rest[".test_".len..];
        if (digits.len == 0) return false;
        for (digits) |c| if (c < '0' or c > '9') return false;
        return true;
    }
    return false;
}

fn lessBlock(_: void, x: Block, y: Block) bool {
    const f = std.mem.order(u8, x.file, y.file);
    if (f != .eq) return f == .lt;
    if (x.line != y.line) return x.line < y.line;
    if (x.column != y.column) return x.column < y.column;
    return x.k < y.k;
}

/// One row of the runner's block report, or of a counters file: a block's position, how often it ran (0..255) and its function.
pub const Row = struct { file: []const u8, line: u32, column: u32, hits: u8, function: []const u8 };

/// The rows of `text`, whose first line that is not empty must start with `header`: each row five tab-separated fields, or the text is refused.
fn rowsOf(a: std.mem.Allocator, text: []const u8, header: []const u8) error{ BadRow, OutOfMemory }![]Row {
    var out = std.ArrayList(Row).empty;
    var rows = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (rows.next()) |row| {
        if (row.len == 0) continue;
        if (first) {
            first = false;
            if (std.mem.startsWith(u8, row, header)) continue;
            return error.BadRow;
        }
        var f = std.mem.splitScalar(u8, row, '\t');
        const file = f.next() orelse return error.BadRow;
        const line_s = f.next() orelse return error.BadRow;
        const col_s = f.next() orelse return error.BadRow;
        const hits_s = f.next() orelse return error.BadRow;
        const function = f.next() orelse return error.BadRow;
        if (f.next() != null) return error.BadRow;
        try out.append(a, .{
            .file = file,
            .line = std.fmt.parseInt(u32, line_s, 10) catch return error.BadRow,
            .column = std.fmt.parseInt(u32, col_s, 10) catch return error.BadRow,
            .hits = std.fmt.parseInt(u8, hits_s, 10) catch return error.BadRow,
            .function = function,
        });
    }
    return out.toOwnedSlice(a);
}

/// `file` (a path the debug information gives) relative to the tree rooted at `cwd`; null for one outside it, or with no position (`?`).
fn inTree(file: []const u8, cwd: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, file, cwd) or file.len <= cwd.len or file[cwd.len] != '/') return null;
    return file[cwd.len + 1 ..];
}

/// The blocks of `raw` (the runner's rows) that lie in the included files of the tree rooted at `cwd`, outside the test functions, counted
/// per source position and `k` (a `Block` each, written as a six-field row by `render`), sorted. A runner row that is not five tab-separated
/// fields is refused; so is a run that
/// recorded no block of an included file, since a build whose instrumentation did nothing must not read as 0 of 0.
pub fn blocks(a: std.mem.Allocator, raw: []const u8, cwd: []const u8, includes: []const []const u8) BlocksError![]Block {
    const rows = try rowsOf(a, raw, sancov_header);
    for (rows) |*row| row.file = inTree(row.file, cwd) orelse "?";
    return count(a, rows, includes);
}

/// The first line of the runner's block report, before the number of its rows.
const sancov_header = "# sancov v1 ";

/// The first line of a counters file, before the number of its rows.
pub const counters_header = "# counters v1 ";

/// The counters file of a share (`--out-counters`): the runner's rows `raw`, each file in repository paths (relative to the tree rooted at `cwd`)
/// or `?` outside the tree, in the runner's order, after a first line with their number. Refused as `blocks` refuses a malformed report.
pub fn counters(a: std.mem.Allocator, raw: []const u8, cwd: []const u8) error{ BadRow, OutOfMemory }![]u8 {
    const rows = try rowsOf(a, raw, sancov_header);
    var o = std.ArrayList(u8).empty;
    try o.print(a, "{s}{d}\n", .{ counters_header, rows.len });
    for (rows) |row| try o.print(a, "{s}\t{d}\t{d}\t{d}\t{s}\n", .{ inTree(row.file, cwd) orelse "?", row.line, row.column, row.hits, row.function });
    return o.toOwnedSlice(a);
}

pub const MergeError = error{ BadRow, NoShares, RowsDiffer, OutOfMemory };

/// The rows of a counters file, refused (`BadRow`) unless its first line gives their number.
fn countersOf(a: std.mem.Allocator, text: []const u8) error{ BadRow, OutOfMemory }![]Row {
    const rows = try rowsOf(a, text, counters_header);
    const head = std.mem.sliceTo(text, '\n');
    const n = std.fmt.parseInt(usize, head[@min(head.len, counters_header.len)..], 10) catch return error.BadRow;
    if (n != rows.len) return error.BadRow;
    return rows;
}

/// Where the shares given to `merge` differ: the share (from 0, in the order given) and the row (from 1) that is not the first share's; row 0
/// when the numbers of rows differ.
pub const Differ = struct { share: usize = 0, row: usize = 0 };

/// The rows of the counters files `shares` (`counters`' output, one per share of one program), added up: a block ran when it ran in any share.
/// Every share must list the same blocks (file, line, column and function of each row, in order), since the shares build one executable; where
/// they do not, the merge is refused and `differ` says where. The count of a block is the most any share counted (the report reads only whether
/// it ran).
pub fn merge(a: std.mem.Allocator, shares: []const []const u8, differ: *Differ) MergeError![]Row {
    if (shares.len == 0) return error.NoShares;
    const out = try countersOf(a, shares[0]);
    for (shares[1..], 1..) |text, i| {
        const rows = try countersOf(a, text);
        if (rows.len != out.len) {
            differ.* = .{ .share = i, .row = 0 };
            return error.RowsDiffer;
        }
        for (out, rows, 1..) |*o, r, n| {
            if (!std.mem.eql(u8, o.file, r.file) or o.line != r.line or o.column != r.column or !std.mem.eql(u8, o.function, r.function)) {
                differ.* = .{ .share = i, .row = n };
                return error.RowsDiffer;
            }
            o.hits = @max(o.hits, r.hits);
        }
    }
    return out;
}

/// The blocks of `rows` (files in repository paths, `?` for none) that lie in the included files, outside the test functions, counted per
/// source position and `k`, sorted; a run that recorded no block of an included file is refused. What `blocks` counts once the files are in
/// repository paths, and what `merge`'s rows give.
pub fn count(a: std.mem.Allocator, rows: []const Row, includes: []const []const u8) error{ NoBlocks, OutOfMemory }![]Block {
    var list = std.ArrayList(Block).empty;
    var index = std.StringArrayHashMapUnmanaged(std.AutoArrayHashMapUnmanaged(Spot, usize)).empty;
    // Per function, file and position: how many of its blocks there were before (the next block's `k`).
    var seen = std.StringHashMapUnmanaged(u32).empty;
    for (rows) |row| {
        if (std.mem.eql(u8, row.file, "?")) continue;
        const rel = row.file;
        var wanted = false;
        for (includes) |inc| wanted = wanted or std.mem.eql(u8, inc, rel);
        if (!wanted) continue;
        if (isTestFunction(rel, row.function)) continue;
        const which = try std.fmt.allocPrint(a, "{s}\x00{s}\x00{d}\x00{d}", .{ row.function, rel, row.line, row.column });
        const before = try seen.getOrPut(a, which);
        if (!before.found_existing) before.value_ptr.* = 0;
        const key: Spot = .{ .line = row.line, .column = row.column, .k = before.value_ptr.* };
        before.value_ptr.* += 1;
        const gop = try index.getOrPut(a, rel);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        const pos = try gop.value_ptr.getOrPut(a, key);
        if (pos.found_existing) {
            const b = &list.items[pos.value_ptr.*];
            b.total += 1;
            if (row.hits > 0) b.hit += 1;
        } else {
            pos.value_ptr.* = list.items.len;
            try list.append(a, .{ .file = rel, .line = row.line, .column = row.column, .k = key.k, .hit = @intFromBool(row.hits > 0), .total = 1 });
        }
    }
    if (list.items.len == 0) return error.NoBlocks;
    std.mem.sort(Block, list.items, {}, lessBlock);
    return list.toOwnedSlice(a);
}

/// The text of the blocks file.
pub fn render(a: std.mem.Allocator, bs: []const Block) ![]u8 {
    var o = std.ArrayList(u8).empty;
    try o.appendSlice(a, "# blocks v3\n");
    for (bs) |b| try o.print(a, "{s}\t{d}\t{d}\t{d}\t{d}\t{d}\n", .{ b.file, b.line, b.column, b.k, b.hit, b.total });
    return o.toOwnedSlice(a);
}

fn die(code: u8, comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("zig_cover: " ++ fmt ++ "\n", args);
    std.process.exit(code);
}

fn run(a: std.mem.Allocator, argv: []const []const u8, cwd: ?[]const u8) !u8 {
    var child = std.process.Child.init(argv, a);
    child.cwd = cwd;
    const term = try child.spawnAndWait();
    return switch (term) {
        .Exited => |c| c,
        .Signal => |s| @intCast(128 + (s & 0x7f)),
        else => 255,
    };
}

/// The arguments of the test executable: for a block build, where the runner writes its blocks, each case it does not run (`--skip`), and the
/// share of the program it runs (`--shard` or `--sweep-share`).
pub fn runnerArgs(a: std.mem.Allocator, r: Args, raw_blocks: []const u8) ![]const []const u8 {
    if (!r.blocks) return &.{};
    var out = std.ArrayList([]const u8).empty;
    try out.append(a, try std.fmt.allocPrint(a, "--cov-out={s}", .{raw_blocks}));
    for (r.skips) |n| try out.append(a, try std.fmt.allocPrint(a, "--skip={s}", .{n}));
    if (r.shard.len != 0) try out.append(a, try std.fmt.allocPrint(a, "--shard={s}", .{r.shard}));
    if (r.sweep_share.len != 0) try out.append(a, try std.fmt.allocPrint(a, "--sweep-share={s}", .{r.sweep_share}));
    return out.toOwnedSlice(a);
}

/// What the hook of the limit needs: where the run's output is and what to call the run.
const Watch = struct {
    a: std.mem.Allocator,
    log_path: []const u8,
    label: []const u8,
    limit_s: u64,

    /// `supervise.Spec.on_limit`: the report of hang_report.zig, read while the processes are as the limit found them.
    fn onLimit(ctx: *anyopaque, c: i32) void {
        const w: *Watch = @ptrCast(@alignCast(ctx));
        const text = report(w, c) catch "zig_cover: the report of the hang could not be made (out of memory)\n";
        std.fs.File.stderr().writeAll(text) catch {};
    }

    fn report(w: *Watch, c: i32) ![]u8 {
        const output = std.fs.cwd().readFileAlloc(w.a, w.log_path, 1 << 30) catch "";
        var procs: []const H.Proc = &.{};
        if (std.fs.openDirAbsolute("/proc", .{ .iterate = true })) |d| {
            var dir = d;
            defer dir.close();
            procs = H.readProcs(w.a, dir) catch &.{};
        } else |_| {}
        return H.render(w.a, try supervise.hangLine(w.a, w.label, w.limit_s), try H.tree(w.a, procs, c), output);
    }
};

/// Runs `argv` in `cwd` under the supervisor with the limit `limit_s`, its stdout and stderr into `log_path`, which is printed to stderr after.
/// Returns the run's status; when the limit passed, the report is printed (by the hook) and zig_cover exits with the hang status.
fn runLimited(a: std.mem.Allocator, argv: []const []const u8, cwd: []const u8, log_path: []const u8, limit_s: u64, label: []const u8) !u8 {
    const log = try std.fs.cwd().createFile(log_path, .{});
    defer log.close();
    const z = try a.allocSentinel(?[*:0]const u8, argv.len, null);
    for (argv, 0..) |x, i| z[i] = (try a.dupeZ(u8, x)).ptr;
    const envp = try a.allocSentinel(?[*:0]const u8, std.os.environ.len, null);
    for (std.os.environ, 0..) |e, i| envp[i] = e;
    var w = Watch{ .a = a, .log_path = log_path, .label = label, .limit_s = limit_s };
    const o = try supervise.run(a, .{
        .path = z[0].?,
        .argv = z.ptr,
        .envp = envp.ptr,
        .cwd = (try a.dupeZ(u8, cwd)).ptr,
        .stdout_fd = log.handle,
        .stderr_fd = log.handle,
        .limit = .{ .group_ms = limit_s *| 1000 },
        .on_limit = .{ .ctx = &w, .call = Watch.onLimit },
    });
    if (o.signal != 0) {
        // The output so far says what the run was doing when zig_cover was told to stop.
        if (std.fs.cwd().readFileAlloc(a, log_path, 1 << 30)) |text| std.fs.File.stderr().writeAll(text) catch {} else |_| {}
        return 128 +| o.signal;
    }
    if (o.timer_failed) die(1, "the clock cannot be read, so the run under kcov could not be held to its limit and was not started or was stopped", .{});
    if (o.limit_hit) {
        for (o.survivors) |m| std.debug.print("zig_cover: after the kill, process {d} ({c} {s}) of the run survived; it is killed again\n", .{ m.pid, m.state, m.comm });
        std.process.exit(supervise.hang_status);
    }
    if (std.fs.cwd().readFileAlloc(a, log_path, 1 << 30)) |text| std.fs.File.stderr().writeAll(text) catch {} else |_| {}
    return o.status;
}

/// `zig_cover merge`'s command line: the report to write, the included files, and the counters files of the shares.
pub const MergeArgs = struct { out_blocks: []const u8 = "", includes: []const []const u8 = &.{}, shares: []const []const u8 = &.{} };

pub fn parseMerge(a: std.mem.Allocator, argv: []const []const u8, diag: *[]const u8) (UsageError || std.mem.Allocator.Error)!MergeArgs {
    var r = MergeArgs{};
    var includes = std.ArrayList([]const u8).empty;
    var shares = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!std.mem.startsWith(u8, arg, "--")) {
            try shares.append(a, arg);
            continue;
        }
        if (i + 1 >= argv.len) {
            diag.* = try std.fmt.allocPrint(a, "{s} needs a value", .{arg});
            return error.Usage;
        }
        i += 1;
        if (std.mem.eql(u8, arg, "--out-blocks")) {
            r.out_blocks = argv[i];
        } else if (std.mem.eql(u8, arg, "--include")) {
            try includes.append(a, argv[i]);
        } else {
            diag.* = try std.fmt.allocPrint(a, "merge: unknown option {s}", .{arg});
            return error.Usage;
        }
    }
    if (r.out_blocks.len == 0) {
        diag.* = "merge: --out-blocks is required";
        return error.Usage;
    }
    if (includes.items.len == 0) {
        diag.* = "merge: at least one --include is required: nothing else is measured";
        return error.Usage;
    }
    // One share is a program run whole, which writes its report itself.
    if (shares.items.len < 2) {
        diag.* = "merge: give the counters files of two shares or more";
        return error.Usage;
    }
    r.includes = try includes.toOwnedSlice(a);
    r.shares = try shares.toOwnedSlice(a);
    return r;
}

/// `zig_cover merge` over the files of `dir`: the block report of a program run in shares, from their counters files, written to `--out-blocks`.
/// False, with `diag` saying why, when the command line, a file or the shares are refused (exit 2 for the command line, 1 for the rest).
pub fn runMerge(a: std.mem.Allocator, dir: std.fs.Dir, argv: []const []const u8, diag: *[]const u8, status: *u8) !bool {
    status.* = 2;
    const m = parseMerge(a, argv, diag) catch |e| switch (e) {
        error.Usage => return false,
        else => return e,
    };
    status.* = 1;
    const texts = try a.alloc([]const u8, m.shares.len);
    for (m.shares, texts) |path, *text| text.* = dir.readFileAlloc(a, path, 1 << 28) catch |e| {
        diag.* = try std.fmt.allocPrint(a, "merge: cannot read {s}: {s}", .{ path, @errorName(e) });
        return false;
    };
    var differ: Differ = .{};
    const rows = merge(a, texts, &differ) catch |e| {
        diag.* = switch (e) {
            error.BadRow => "merge: a file given is not a share's counters file (zig_cover --out-counters)",
            error.RowsDiffer => if (differ.row == 0)
                try std.fmt.allocPrint(a, "merge: {s} lists another number of blocks than {s}: the shares did not build one executable", .{ m.shares[differ.share], m.shares[0] })
            else
                try std.fmt.allocPrint(a, "merge: row {d} of {s} is not row {d} of {s}: the shares did not build one executable", .{ differ.row, m.shares[differ.share], differ.row, m.shares[0] }),
            error.NoShares, error.OutOfMemory => return e,
        };
        return false;
    };
    const bs = count(a, rows, m.includes) catch |e| switch (e) {
        error.NoBlocks => {
            diag.* = "merge: no block of an included file was recorded by the shares";
            return false;
        },
        error.OutOfMemory => return e,
    };
    dir.writeFile(.{ .sub_path = m.out_blocks, .data = try render(a, bs) }) catch |e| {
        diag.* = try std.fmt.allocPrint(a, "merge: cannot write {s}: {s}", .{ m.out_blocks, @errorName(e) });
        return false;
    };
    return true;
}

/// What a run writes from the runner's rows `raw` in the tree rooted at `cwd`: the counters file of a share (`--out-counters`), or the block
/// report. Null, with `diag` saying why, when the rows are not the runner's or no block of an included file was recorded.
pub fn outputOf(a: std.mem.Allocator, r: Args, raw: []const u8, cwd: []const u8, diag: *[]const u8) !?[]u8 {
    if (r.out_counters.len != 0) {
        return counters(a, raw, cwd) catch |e| switch (e) {
            error.BadRow => {
                diag.* = "the runner's block report is not one";
                return null;
            },
            error.OutOfMemory => return e,
        };
    }
    const bs = blocks(a, raw, cwd, r.includes) catch |e| switch (e) {
        error.NoBlocks => {
            diag.* = try std.fmt.allocPrint(a, "no block of an included file was recorded: the executable was not built with block counters, or its debug information does not name the sources under {s}", .{cwd});
            return null;
        },
        error.BadRow => {
            diag.* = "the runner's block report is not one";
            return null;
        },
        error.OutOfMemory => return e,
    };
    return try render(a, bs);
}

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena_state.allocator();
    const argv = try std.process.argsAlloc(a);
    var diag: []const u8 = "";
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "merge")) {
        var status: u8 = 0;
        if (!try runMerge(a, std.fs.cwd(), argv[2..], &diag, &status)) die(status, "{s}", .{diag});
        return;
    }
    const r = parse(a, argv[1..], &diag) catch |e| switch (e) {
        error.Usage => die(2, "{s}", .{diag}),
        else => return e,
    };
    const cwd = try std.fs.cwd().realpathAlloc(a, ".");
    const abs = struct {
        fn of(al: std.mem.Allocator, base: []const u8, p: []const u8) ![]u8 {
            return if (std.fs.path.isAbsolute(p)) al.dupe(u8, p) else std.fs.path.join(al, &.{ base, p });
        }
    }.of;
    var rr = r;
    rr.zig = try abs(a, cwd, r.zig);
    rr.runner = try abs(a, cwd, r.runner);
    rr.kcov = try abs(a, cwd, r.kcov);
    rr.normalize = try abs(a, cwd, r.normalize);

    const work = try std.fmt.allocPrint(a, "{s}.work", .{r.out_lines});
    std.fs.cwd().makePath(work) catch |e| die(1, "cannot create {s}: {s}", .{ work, @errorName(e) });
    const work_abs = try std.fs.cwd().realpathAlloc(a, work);

    // 1. The instrumented test executable.
    const bin = try std.fs.path.join(a, &.{ work_abs, "test" });
    const zcode = run(a, try zigArgv(a, rr, bin), null) catch |e| die(1, "cannot run zig: {s}", .{@errorName(e)});
    if (zcode != 0) die(zcode, "zig failed to build the test executable (exit {d})", .{zcode});

    // 2. kcov runs it; the runner writes its blocks beside kcov's report.
    const raw_blocks = try std.fs.path.join(a, &.{ work_abs, "blocks.raw" });
    var kc = C.Args{
        .kcov = rr.kcov,
        .binary = bin,
        .includes = try includeDirs(a, r.includes),
        .binary_args = try runnerArgs(a, r, raw_blocks),
    };
    kc.share = cwd;
    const kcov_out = try std.fs.path.join(a, &.{ work_abs, "kcov" });
    const log_path = try std.fs.path.join(a, &.{ work_abs, "run.log" });
    const kcode = runLimited(a, try C.kcovArgv(a, kc, cwd, kcov_out), cwd, log_path, r.limit_s, r.label) catch |e| die(1, "cannot run kcov: {s}", .{@errorName(e)});
    if (kcode != 0) die(kcode, "kcov (or the test under it) exited {d}", .{kcode});
    const raw_xml = try std.fs.path.join(a, &.{ kcov_out, "cov.xml" });
    std.fs.cwd().access(raw_xml, .{}) catch die(1, "kcov wrote no {s}", .{raw_xml});

    // 3. The line report, in repository paths.
    const out_lines = try abs(a, cwd, r.out_lines);
    const ncode = run(a, try normalizeArgv(a, rr, raw_xml, out_lines, cwd), null) catch |e| die(1, "cannot run cov_normalize: {s}", .{@errorName(e)});
    if (ncode != 0) die(1, "cov_normalize refused the report (exit {d})", .{ncode});

    // 4. The block report.
    if (!r.blocks) {
        std.fs.cwd().deleteTree(work) catch {};
        return;
    }
    const raw = std.fs.cwd().readFileAlloc(a, raw_blocks, 1 << 28) catch |e| die(1, "the runner wrote no block report {s}: {s}", .{ raw_blocks, @errorName(e) });
    const text = (try outputOf(a, r, raw, cwd, &diag)) orelse die(1, "{s} ({s})", .{ diag, raw_blocks });
    const dest = if (r.out_counters.len != 0) r.out_counters else r.out_blocks;
    std.fs.cwd().writeFile(.{ .sub_path = dest, .data = text }) catch |e| die(1, "cannot write {s}: {s}", .{ dest, @errorName(e) });
    std.fs.cwd().deleteTree(work) catch {};
}
