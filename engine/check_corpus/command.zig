//! `buildrules check-corpus --repo DIR --against FILE [--listed FILE] [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... [--allow-empty]
//! [--summary FILE [--name NAME]]`: every
//! package of a checkout evaluated through the engine (evaluate.zig), and its targets compared with those `buck2 uquery //...
//! --output-all-attributes --json` printed for the same checkout (compare.zig), each difference looked up in the page of listed differences
//! (listed.zig). The command line opens what the arguments name (`parse` reads them); `run` is handed what it opened.
//!
//! - `--repo DIR`: the checkout, RULES.toml at its root. Its build files are read as Buck2 names them, `BUCK`, whatever RULES.toml's
//!   `build_file_name` says.
//! - `--against FILE`: what Buck2's query printed for that checkout.
//! - `--listed FILE`: the page of listed differences (docs/corpus-differences.md); without it, no difference is listed.
//! - `--config SECTION.KEY=VALUE`: a `-c` the query was run with; `read_config` answers these, and the default of any other key
//!   (engine/rule's buck2_config.zig). RULES.toml's `[config]` is not read.
//! - `--cell-dir CELL=DIR`: DIR holds the tree of the external cell CELL of RULES.toml, checked against its pin.
//! - `--summary FILE`: the report is also written to FILE, appended, as Markdown for the page of a CI check (summary.zig).
//! - `--name NAME`: the repository the summary names; without it, the `--repo` DIR as written.
//! - `--allow-empty`: a run that compares no node passes. Without it such a run fails: Buck2's output names no target, so nothing was
//!   compared, as when the query ran over the wrong directory or printed `{}`.
//!
//! The report: one line per difference, `listed: ROW` or `unlisted: ROW` (ROW is the row of the page that lists it, without its question:
//! listed.zig's `row`), then `stale: ROW` for each row of the page that lists no difference (ROW as the page has it), then the summary:
//!
//! ```
//! unlisted: | attribute | `root//pkg:a` | `out` | `"x"` | `"y"` |
//! packages 12, nodes 40, differences 1 (listed 0, unlisted 1, stale 0)
//! ```
//!
//! `nodes` counts the targets Buck2 printed; `packages` the packages the engine evaluated. A run with `nodes 0` and no `--allow-empty` adds,
//! after the report, a line on the error stream that names the counts:
//!
//! ```
//! buildrules: check-corpus: the run compared no node (packages 1, nodes 0, differences 0): Buck2's output names no target; give --allow-empty when the checkout is meant to have none
//! ```
//!
//! Exit codes: 0 every difference is listed, no row is stale and a node was compared (or `--allow-empty` was given); 1 a difference is not
//! listed, a row is stale, no node was compared without `--allow-empty`, or the checkout, the query's output or the page was refused (the
//! reason on the error stream); 2 usage. A report or a summary that cannot be written does not change the code: it is the outcome of the comparison.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const compare = @import("compare.zig");
const evaluate = @import("evaluate.zig");
const listed = @import("listed.zig");
const summary = @import("summary.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules check-corpus --repo DIR --against FILE [--listed FILE] [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... [--allow-empty]
    \\                               [--summary FILE [--name NAME]]
    \\
    \\Evaluates every BUCK file of the checkout DIR (RULES.toml at its root) through the build engine and compares its
    \\targets with FILE, what `buck2 uquery //... --output-all-attributes --json` printed for the same checkout: one
    \\line per difference (an extra target, a missing target, an attribute whose values differ, a package the engine
    \\could not evaluate), each `listed` when the page of listed differences (--listed) has its row, then the counts.
    \\--config gives each -c the query was run with; --cell-dir the tree of an external cell. --summary appends the
    \\report to FILE as Markdown, a table with the repository (--name, else DIR), the package, the target and the
    \\attribute of each difference. Exit 0 when every difference is listed, every row of the page lists one and FILE
    \\names a target, 1 otherwise; --allow-empty lets a FILE that names no target pass.
    \\
;

/// `--cell-dir CELL=DIR`.
pub const CellDir = struct { cell: []const u8, dir: []const u8 };

/// The arguments, as written.
pub const Args = struct {
    repo: []const u8,
    against: []const u8,
    listed: ?[]const u8 = null,
    config: []const rule.buck2_config.Setting = &.{},
    cell_dirs: []const CellDir = &.{},
    summary: ?[]const u8 = null,
    name: ?[]const u8 = null,
    /// `--allow-empty`: a run that compares no node passes.
    allow_empty: bool = false,
};

pub const Parsed = union(enum) { args: Args, usage: []const u8 };

/// The arguments `argv` (those after `check-corpus`), or why they are not the command's.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var repo: ?[]const u8 = null;
    var against: ?[]const u8 = null;
    var page: ?[]const u8 = null;
    var to: ?[]const u8 = null;
    var name: ?[]const u8 = null;
    var settings: std.ArrayList(rule.buck2_config.Setting) = .empty;
    var cells: std.ArrayList(CellDir) = .empty;
    var allow_empty = false;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const flag = argv[i];
        if (std.mem.eql(u8, flag, "--allow-empty")) {
            if (allow_empty) return .{ .usage = "--allow-empty given twice" };
            allow_empty = true;
            continue;
        }
        // The flags given once each hold their value in a slot; `--config` and `--cell-dir` are given as often as needed.
        const slots = [_]struct { []const u8, *?[]const u8 }{ .{ "--repo", &repo }, .{ "--against", &against }, .{ "--listed", &page }, .{ "--summary", &to }, .{ "--name", &name } };
        var slot: ?*?[]const u8 = null;
        for (slots) |x| {
            if (std.mem.eql(u8, flag, x[0])) slot = x[1];
        }
        if (slot == null and !std.mem.eql(u8, flag, "--config") and !std.mem.eql(u8, flag, "--cell-dir"))
            return .{ .usage = try std.mem.concat(a, u8, &.{ "unknown argument ", flag }) };
        if (i + 1 == argv.len) return .{ .usage = try std.mem.concat(a, u8, &.{ flag, " needs a value" }) };
        i += 1;
        const value = argv[i];
        if (slot) |held| {
            if (held.* != null) return .{ .usage = try std.mem.concat(a, u8, &.{ flag, " given twice" }) };
            held.* = value;
            continue;
        }
        if (std.mem.eql(u8, flag, "--config")) {
            const eq = std.mem.indexOfScalar(u8, value, '=');
            const dot = std.mem.indexOfScalar(u8, value[0 .. eq orelse 0], '.');
            if (eq == null or dot == null or dot.? == 0 or dot.? + 1 == eq.?)
                return .{ .usage = try std.mem.concat(a, u8, &.{ "--config takes SECTION.KEY=VALUE, not ", value }) };
            try settings.append(a, .{ .section = value[0..dot.?], .key = value[dot.? + 1 .. eq.?], .value = value[eq.? + 1 ..] });
            continue;
        }
        // `--cell-dir`, the one flag left.
        const eq = std.mem.indexOfScalar(u8, value, '=') orelse 0;
        if (eq == 0 or eq + 1 == value.len) return .{ .usage = try std.mem.concat(a, u8, &.{ "--cell-dir takes CELL=DIR, not ", value }) };
        for (cells.items) |c| {
            if (std.mem.eql(u8, c.cell, value[0..eq])) return .{ .usage = try std.mem.concat(a, u8, &.{ "--cell-dir names the cell ", c.cell, " twice" }) };
        }
        try cells.append(a, .{ .cell = value[0..eq], .dir = value[eq + 1 ..] });
    }
    return .{ .args = .{
        .repo = repo orelse return .{ .usage = "give the checkout: --repo DIR" },
        .against = against orelse return .{ .usage = "give what Buck2's query printed: --against FILE" },
        .listed = page,
        .config = settings.items,
        .cell_dirs = cells.items,
        .summary = to,
        .name = name,
        .allow_empty = allow_empty,
    } };
}

/// Where the summary goes (`--summary`), and the repository it names (`--name`).
pub const Summary = struct { writer: *Writer, name: []const u8 };

/// The tree of an external cell, opened from `--cell-dir`.
pub const CellTree = struct { cell: []const u8, tree: tree.Tree };

/// What `run` reads: the opened checkout and cells, and the texts of the files the arguments name.
pub const Io = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The checkout (`--repo`).
    repo: tree.Tree,
    /// The text of `--against`.
    against: []const u8,
    /// The text of `--listed`, and the name a refusal of it gives; null: no page.
    listed: ?[]const u8 = null,
    listed_name: []const u8 = "",
    /// The tree of each `--cell-dir`.
    cells: []const CellTree = &.{},
    /// `--config`.
    config: []const rule.buck2_config.Setting = &.{},
    /// `--summary` and `--name`; null: no summary.
    summary: ?Summary = null,
    /// The machine `host_info()` describes: the command line's own.
    machine: rule.load_natives.Machine = .{},
    /// `--allow-empty`.
    allow_empty: bool = false,
};

/// Runs the comparison and writes its report; answers the exit code.
pub fn run(io: Io) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io) catch {
        say(io.err, &.{"out of memory"});
        return exit_fail;
    };
}

/// `run` with every allocation of the command's own made from `a`: `run` gives it an arena, and a test gives it an allocator that refuses.
pub fn runIn(a: Allocator, io: Io) Allocator.Error!u8 {
    var tf: tree.Failure = .{};
    const text = io.repo.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return fail(io.err, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return fail(io.err, &.{refusal.message}),
    };
    rules.build_file_name = evaluate.build_file;
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return fail(io.err, &.{lf.message}),
    };
    const mounts = try a.alloc(tree.loader.Mount, io.cells.len);
    for (io.cells, mounts) |c, *m| {
        const pin = for (rules.external_cells) |*x| {
            if (std.mem.eql(u8, x.name, c.cell)) break x;
        } else return fail(io.err, &.{ "--cell-dir names `", c.cell, "`, which is not an external cell of RULES.toml" });
        const external = try a.create(tree.ExternalTree);
        external.* = tree.ExternalTree.init(a, c.tree, rules, pin);
        m.* = .{ .cell = c.cell, .tree = external.tree() };
    }
    const theirs = std.json.parseFromSliceLeaky(std.json.Value, a, io.against, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(io.err, &.{ "the uquery output is not JSON: ", @errorName(e) }),
    };
    var why: []const u8 = "";
    var rows: []const listed.Row = &.{};
    if (io.listed) |page| rows = listed.parse(a, io.listed_name, page, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    };

    const got = evaluate.evaluate(a, .{
        .gpa = io.gpa,
        .rules = rules,
        .resolver = resolver,
        .repository = io.repo,
        .external = mounts,
        .machine = io.machine,
        .buck2_config = io.config,
    }, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    };
    // The engine's output is engine/query's JSON: it parses, as an object of objects.
    const ours = std.json.parseFromSliceLeaky(std.json.Value, a, got.json, .{}) catch return error.OutOfMemory;
    const result = compare.compare(a, theirs, .{ .nodes = ours.object, .failed = got.failed, .sets = &got.sets }, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    };
    const no_node = result.nodes == 0 and !io.allow_empty;
    const code = try report(a, io.out, io.summary, no_node, got.packages, result, rows);
    if (!no_node) return code;
    const named = try std.fmt.allocPrint(a, "packages {d}, nodes 0, differences {d}", .{ got.packages, result.differences.len });
    return fail(io.err, &.{ "the run compared no node (", named, "): Buck2's output names no target; give --allow-empty when the checkout is meant to have none" });
}

/// `w.print(fmt, args)`; a line that cannot be written is dropped: the exit code says the outcome of the comparison either way.
fn line(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch return;
}

/// Writes the report the file comment shows, and the summary when `to` is given (`no_node`: the run compared no node and fails for it);
/// answers the exit code of the comparison.
fn report(a: Allocator, w: *Writer, to: ?Summary, no_node: bool, packages: usize, result: compare.Result, rows: []const listed.Row) Allocator.Error!u8 {
    const used = try a.alloc(bool, rows.len);
    @memset(used, false);
    // The rows of the summary: each difference, then each stale row of the page, in the report's order.
    const lines = try a.alloc(summary.Row, result.differences.len + rows.len);
    var unlisted: usize = 0;
    for (result.differences, lines[0..result.differences.len]) |d, *s| {
        const at = listed.find(rows, d);
        if (at) |i| used[i] = true else unlisted += 1;
        s.* = .{ .difference = d, .status = if (at == null) .unlisted else .listed };
        line(w, "{s}: {s}\n", .{ @tagName(s.status), try listed.row(a, d) });
    }
    var stale: usize = 0;
    for (rows, used) |r, u| {
        if (u) continue;
        lines[result.differences.len + stale] = .{ .difference = r.difference, .status = .stale };
        stale += 1;
        line(w, "stale: {s} {s} |\n", .{ try listed.row(a, r.difference), r.question });
    }
    const n = result.differences.len;
    const counts = try std.fmt.allocPrint(a, "packages {d}, nodes {d}, differences {d} (listed {d}, unlisted {d}, stale {d})", .{ packages, result.nodes, n, n - unlisted, unlisted, stale });
    line(w, "{s}\n", .{counts});
    w.flush() catch {};
    if (to) |s| summary.write(a, s.writer, s.name, counts, no_node, lines[0 .. n + stale]) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        // A summary that cannot be written is dropped, as a line of the report is.
        error.WriteFailed => {},
    };
    return if (unlisted == 0 and stale == 0) exit_ok else exit_fail;
}

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written: the exit code still says what happened.
fn writeParts(w: *Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

/// Writes `buildrules: check-corpus: ` and `parts` on one line to `err`.
pub fn say(err: *Writer, parts: []const []const u8) void {
    writeParts(err, &.{"buildrules: check-corpus: "});
    writeParts(err, parts);
    writeParts(err, &.{"\n"});
}

/// `say`, and exit 1.
pub fn fail(err: *Writer, parts: []const []const u8) u8 {
    say(err, parts);
    return exit_fail;
}

/// `say` the usage error `why`, then the usage, and exit 2.
pub fn usage(err: *Writer, why: []const u8) u8 {
    say(err, &.{why});
    writeParts(err, &.{usage_text});
    return exit_usage;
}
