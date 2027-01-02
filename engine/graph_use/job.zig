//! `buildrules job-analyze --tree DIR --out FILE [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... PACKAGE`: the analysis of one
//! package at a tree, the job an overlay (overlay.zig) may send a package to. It writes the bytes of analysis.zig to FILE, the same bytes the
//! overlay makes of the package in its own process (docs/graph-delta.md, "The analysis of a package"). The command line opens what the
//! arguments name (`parse` reads them); `run` is handed what it opened.
//!
//! - `--tree DIR`: the tree, RULES.toml at its root (checkout.zig opens it).
//! - `--out FILE`: where the analysis is written.
//! - `--config SECTION.KEY=VALUE`: a `-c` Buck2's query is run with, as `graph build` takes it; `--cell-dir CELL=DIR`: the tree of an external cell.
//! - `PACKAGE`: `//dir` or `cell//dir`, a package of the root cell (the graph holds the packages of the root cell alone): a directory that
//!   holds a build file and that RULES.toml does not ignore.
//!
//! A package that fails to evaluate is analysed all the same: its analysis holds the message, and the run exits 0. The report, on the output
//! stream, is one line: `PACKAGE: N targets`, or `PACKAGE: failed: ` and the first line of the message.
//!
//! Exit codes: 0 the analysis was written; 1 the tree or the package was refused (the reason on the error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rule = @import("rule");
const check_corpus = @import("check_corpus");
const analysis = @import("analysis.zig");
const checkout = @import("checkout.zig");
const command = @import("command.zig");
const produce = @import("produce.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules job-analyze --tree DIR --out FILE [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... PACKAGE
    \\
    \\Evaluates the package PACKAGE (//dir or cell//dir, of the root cell) of the tree DIR (RULES.toml at its root) and writes
    \\its analysis, the rows the package gives, to FILE (for a runner, not for people). --config gives each -c Buck2's query is
    \\run with; --cell-dir the tree of an external cell. Exit 0 when the analysis is written, 1 when it was refused.
    \\
;

/// The arguments, as written.
pub const Args = struct {
    tree: []const u8,
    out: []const u8,
    package: []const u8,
    config: []const rule.buck2_config.Setting = &.{},
    cell_dirs: []const command.CellDir = &.{},
};

pub const Parsed = union(enum) { args: Args, usage: []const u8 };

const Flag = enum { @"--tree", @"--out", @"--config", @"--cell-dir" };

/// The arguments `argv` (those after `job-analyze`), or why they are not the command's.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var values: [2]?[]const u8 = @splat(null);
    var package: ?[]const u8 = null;
    var settings: std.ArrayList(rule.buck2_config.Setting) = .empty;
    var cells: std.ArrayList(command.CellDir) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const name = argv[i];
        const flag = std.meta.stringToEnum(Flag, name) orelse {
            if (std.mem.startsWith(u8, name, "--")) return problem(a, &.{ "unknown argument ", name });
            if (package != null) return problem(a, &.{ "give one package, not ", package.?, " and ", name });
            package = name;
            continue;
        };
        if (i + 1 == argv.len) return problem(a, &.{ name, " needs a value" });
        i += 1;
        const value = argv[i];
        switch (flag) {
            .@"--config" => try settings.append(a, command.setting(value) orelse return problem(a, &.{ "--config takes SECTION.KEY=VALUE, not ", value })),
            .@"--cell-dir" => {
                const c = command.cellDir(value) orelse return problem(a, &.{ "--cell-dir takes CELL=DIR, not ", value });
                for (cells.items) |x| {
                    if (std.mem.eql(u8, x.cell, c.cell)) return problem(a, &.{ "--cell-dir names the cell ", c.cell, " twice" });
                }
                try cells.append(a, c);
            },
            .@"--tree", .@"--out" => {
                const held = &values[@intFromEnum(flag)];
                if (held.* != null) return problem(a, &.{ name, " given twice" });
                held.* = value;
            },
        }
    }
    return .{ .args = .{
        .tree = values[@intFromEnum(Flag.@"--tree")] orelse return .{ .usage = "give the tree: --tree DIR" },
        .out = values[@intFromEnum(Flag.@"--out")] orelse return .{ .usage = "give the file the analysis is written to: --out FILE" },
        .package = package orelse return .{ .usage = "give the package: //dir or cell//dir" },
        .config = settings.items,
        .cell_dirs = cells.items,
    } };
}

fn problem(a: Allocator, parts: []const []const u8) Allocator.Error!Parsed {
    return .{ .usage = try std.mem.concat(a, u8, parts) };
}

/// What `run` reads and writes.
pub const Io = struct {
    /// The session of the package.
    gpa: Allocator,
    /// The report.
    out: *Writer,
    err: *Writer,
    /// Where the analysis is written (`--out`).
    result: *Writer,
    /// The tree (`--tree`) and the tree of each `--cell-dir`.
    repo: tree.Tree,
    cells: []const checkout.CellTree = &.{},
    config: []const rule.buck2_config.Setting = &.{},
    /// The machine `host_info()` describes: the command line's own.
    machine: rule.load_natives.Machine = .{},
    /// `PACKAGE`, as written.
    package: []const u8,
};

/// Analyses the package and writes its analysis and the report; answers the exit code.
pub fn run(io: Io) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io) catch {
        say(io.err, &.{"out of memory"});
        return exit_fail;
    };
}

/// `run` with every allocation of the command's own made from `a`.
pub fn runIn(a: Allocator, io: Io) Allocator.Error!u8 {
    var why: []const u8 = "";
    const o = checkout.open(a, .{ .gpa = io.gpa, .repo = io.repo, .cells = io.cells, .config = io.config, .machine = io.machine }, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    };
    const cp = try packageOf(a, o, io.package, &why) orelse return fail(io.err, &.{why});
    const e = try produce.evaluate(a, o, try check_corpus.evaluate.natives(a), cp);
    const bytes = try analysis.encode(a, e);
    io.result.writeAll(bytes) catch return fail(io.err, &.{"cannot write the analysis"});
    io.result.flush() catch return fail(io.err, &.{"cannot write the analysis"});
    if (e.failed) |message| {
        writeParts(io.out, &.{ e.package, ": failed: ", std.mem.sliceTo(message, '\n'), "\n" });
    } else io.out.print("{s}: {d} targets\n", .{ e.package, e.nodes.len }) catch {};
    io.out.flush() catch {};
    return exit_ok;
}

/// The package `text` names; null when it is not a package of the root cell of `o`, `why` saying why.
fn packageOf(a: Allocator, o: produce.Options, text: []const u8, why: *[]const u8) Allocator.Error!?labels.CellPath {
    const slashes = std.mem.indexOf(u8, text, "//") orelse return no(a, why, &.{ text, " is no package: give //dir or cell//dir" });
    const cell = if (slashes == 0) o.resolver.root else text[0..slashes];
    const dir = std.mem.trimEnd(u8, text[slashes + 2 ..], "/");
    var lf: labels.Failure = .{};
    const path = o.resolver.projectPath(a, .{ .cell = cell, .path = dir }, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return no(a, why, &.{lf.message}),
    };
    if (!std.mem.eql(u8, cell, o.resolver.root)) return no(a, why, &.{ text, " is not of the root cell `", o.resolver.root, "`: the graph holds the packages of the root cell alone" });
    const found = try o.resolver.packagesUnder(a, .{ .cell = cell, .path = "" }, &.{path});
    var tf: tree.Failure = .{};
    const build_file = try rule.package.join(a, path, @tagName(o.rules.build_file_name));
    const st = o.repository.stat(a, build_file, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => null,
    };
    if (found.len == 0 or st == null or st.?.kind != .file) return no(a, why, &.{ text, " is no package of the tree: its directory holds no ", @tagName(o.rules.build_file_name), " file, or RULES.toml ignores it" });
    return found[0];
}

fn no(a: Allocator, why: *[]const u8, parts: []const []const u8) Allocator.Error!?labels.CellPath {
    why.* = try std.mem.concat(a, u8, parts);
    return null;
}

fn writeParts(w: *Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

/// Writes `buildrules: job-analyze: ` and `parts` on one line to `err`.
pub fn say(err: *Writer, parts: []const []const u8) void {
    writeParts(err, &.{"buildrules: job-analyze: "});
    writeParts(err, parts);
    writeParts(err, &.{"\n"});
}

fn fail(err: *Writer, parts: []const []const u8) u8 {
    say(err, parts);
    return exit_fail;
}

/// `say` the usage error `why`, then the usage, and exit 2.
pub fn usage(err: *Writer, why: []const u8) u8 {
    say(err, &.{why});
    writeParts(err, &.{usage_text});
    return exit_usage;
}
