// SPDX-License-Identifier: Apache-2.0
//! `docblocks run`, for one page: reads its blocks (page.zig) against the runner table, runs each in a directory of its own under the
//! runner contract (sandbox.zig, through the spawner it is given), compares what it printed with its output fences (compare.zig) and
//! gives the report of the page (results.zig): one row for each block, in page order.
//!
//! The runner table is the interface to the language runners: for each language, the program that runs a block and the one that checks
//! a block without running it, each given the path of the block's text as its last argument; a language without the first is only
//! shown. Three more kinds of row run no program of the table that way:
//!
//! - A bound runner (`Runner.binding`), a program a repository binds to a language in docs.toml (`[code] runner`, a section's
//!   `runner`; bound.zig): a block runs as `RUNNER FILE DIR`, the path of its text and of its directory, and passes on exit 0 (its
//!   `exit=N`) with what its output fences hold; its stderr is in the diff of a failure. A bound runner cannot check without running.
//!   A runner that did not run the block to its end (absent, not executable or past a limit: class `refused`, `hang` or
//!   `output-too-big` of the contract) is the row `refused`, whose reason says which, and the page's refusal `runner-failed` at the
//!   block's line: the runner failed, not the block.
//! - A language docblocks checks itself (`Runner.syntax`; syntax.zig: toml and json): nothing runs; the text is parsed, and the row is
//!   `checked`, with a diff naming the page line of a syntax error. It prints nothing, so an output fence of it must be empty.
//! - A language of `[code] skip` (`Runner.skip`): no block of it runs, and each is the row `skipped` with the reason.
//!
//! The work directory, empty at the start and absolute, holds what a run makes:
//!
//!     bin/            PATH of every run: a link `bin/NAME` to each tool bound (`Input.links`), and nothing else
//!     lang/           a link to the interpreter of each language runner (langs.zig), outside PATH
//!     text/<line>.<lang>
//!                     the text of each block that is run or checked, outside every block directory
//!     dirs/b<line>/   the directory of a block in no group
//!     dirs/g-<NAME>/  the one directory of the blocks of group NAME, which run in it in page order
//!
//! For each block, in page order:
//!
//! - `ignore (reason)`: row `ignored` with its reason; nothing runs.
//! - a language of `[code] skip`: row `skipped` with the skip's reason; nothing runs.
//! - a language docblocks checks itself: row `checked`, the text parsed (and with `file=PATH` written to PATH first).
//! - a language that is only shown: row `shown`.
//! - `file=PATH`: the text is written to PATH in the block's directory and not run; the language's check runs on that file when the
//!   language has one (the row is the check's), else the row is `written`.
//! - `no_run`: the check runs on the text (row `no_run`).
//! - else the block runs. It passes when its class is `ran`, its exit status is its `exit=N` (0 without one), and each stream with an
//!   output fence printed exactly the fence's bytes (compare.zig); a stream without a fence is not compared.
//!
//! Mojo (`Runner.wrap = .mojo`, `mojoRunner`): the text of a block is its program (mojo.zig), made of its hidden lines and its own,
//! in which line n is page line n; it is `text/b<line>.mojo`, a name Mojo can take as a module's. A `file=` block writes its program
//! to its path and is not checked on its own (`mojo build` refuses a file with no `main`, as a module a block imports has none): the
//! block that imports it compiles it. In what a Mojo block's run or check prints, every `<program>:` of the page's Mojo programs
//! written so far is written `<page>:` (mojo.mapPaths), before the output compare, so an error on line 41 of a program reads
//! `README.md:41`.
//!
//! A check passes when its class is `ran` and it exits 0. A row that fails holds a `diff` that says why, the first line of which is what
//! `docblocks run` prints after `<page>:<line>: ` (`output differs`, `exit 1, expected 0`, `hang: ...`).
//!
//! A page with a refusal of page.zig runs nothing: its report is those refusals. A page in a section of `blocks = "run"` (`require`)
//! of which no block ran (a block checked by docblocks itself, not written to a file, counts as run) is refused with `blocks-none` at
//! line 1. A directory or file of the work directory that cannot be made is the
//! row `refused` of that block; the work directory's own layout that cannot be made, or a link of it, stops the run (`Outcome.unwritable`).

const std = @import("std");
const compare = @import("compare.zig");
const info = @import("info.zig");
const mojo = @import("mojo.zig");
const page = @import("page.zig");
const report = @import("report.zig");
const results = @import("results.zig");
const sandbox = @import("sandbox.zig");
const Allocator = std.mem.Allocator;

/// A language of the runner table.
pub const Runner = struct {
    lang: []const u8,
    /// The program and its first arguments that run a block; the path of the block's text is added. Null: the language is only shown.
    run: ?[]const []const u8 = null,
    /// The same for checking a block without running it (`no_run`, `file=`). Null: the language cannot be checked so. A language
    /// without `run` is only shown, whatever its check.
    check: ?[]const []const u8 = null,
    /// What the runner is given: the block's text, or the Mojo program of the block.
    wrap: enum { none, mojo } = .none,
    /// The `[[binding]]` of docs.toml whose program `run` is: the block's directory is given after its text (`RUNNER FILE DIR`), and a
    /// runner that does not run the block to its end is `runner-failed`. Null for a runner of a flag.
    binding: ?[]const u8 = null,
    /// The check docblocks does itself, with no process (syntax.zig); `run` and `check` are then null.
    syntax: ?Syntax = null,
    /// The reason of `[code] skip`: no block of the language runs.
    skip: ?[]const u8 = null,
};

/// Where a syntax check found the text is not of its language: the line of the text (from 1; one past its last line at its end), the
/// column, and what is wrong.
pub const Fault = struct { line: u32, column: u32, message: []const u8 };

/// A syntax check of the text of a block: null when it is of the language.
pub const Syntax = *const fn (alloc: Allocator, text: []const u8) Allocator.Error!?Fault;

/// The name of what `mojo build` writes when it checks a block (`no_run`), in the block's directory: the program is compiled, not run.
pub const mojo_check_out = "docblocks-check.out";

/// The Mojo row of the runner table for the compiler `program` (an absolute path): a block runs as `<program> run -I . <file>` and is
/// checked as `<program> build -I . -o docblocks-check.out <file>`, in its directory, so a block imports the files its group wrote.
pub fn mojoRunner(alloc: Allocator, program: []const u8) Allocator.Error!Runner {
    return .{
        .lang = "mojo",
        .run = try alloc.dupe([]const u8, &.{ program, "run", "-I", "." }),
        .check = try alloc.dupe([]const u8, &.{ program, "build", "-I", ".", "-o", mojo_check_out }),
        .wrap = .mojo,
    };
}

/// The languages of `table` as the fence reader knows them.
pub fn langs(alloc: Allocator, table: []const Runner) Allocator.Error![]const info.Lang {
    const out = try alloc.alloc(info.Lang, table.len);
    for (table, out) |r, *l| {
        const runs = r.run != null or r.syntax != null or r.skip != null;
        // A block of a skipped language takes any attribute: it does not run, whatever it says.
        l.* = .{ .name = r.lang, .runs = runs, .no_run = r.skip != null or (r.run != null and r.check != null) };
    }
    return out;
}

/// What runs one program under the runner contract: `spawn(ctx, alloc, spec)` (os.zig: with the kernel; the tests: fakes). A value
/// and not a generic parameter, so that this file is compiled once, whoever calls it.
pub const Spawner = struct {
    ctx: ?*anyopaque,
    spawn: *const fn (ctx: ?*anyopaque, alloc: Allocator, spec: sandbox.Spec) Allocator.Error!sandbox.Result,
};

/// A symbolic link the run makes in the work directory before any block runs: `path`, relative to the work directory (`bin/NAME` for a
/// tool, `lang/NAME` for an interpreter), to `target`, an absolute path.
pub const Link = struct { path: []const u8, target: []const u8 };

pub const Input = struct {
    /// The page, relative to the repository (the report names it so).
    page: []const u8,
    /// The bytes of the page.
    text: []const u8,
    table: []const Runner,
    timeout_secs: u32,
    /// The page is in a section of `blocks = "run"`: a block of it must run.
    require: bool,
    /// The work directory, empty, and its absolute path.
    work: std.fs.Dir,
    work_path: []const u8,
    /// Made in `bin` and `lang` once they are made.
    links: []const Link = &.{},
};

pub const Outcome = union(enum) {
    report: results.Report,
    /// The layout of the work directory could not be made, said for a person.
    unwritable: []const u8,
};

const Page = struct {
    alloc: Allocator,
    in: Input,
    /// Some block was run, or checked by docblocks itself and not written to a file (not checked by a runner, written, ignored, skipped or
    /// shown).
    ran: bool = false,
    /// The absolute paths of the Mojo programs written so far.
    programs: std.ArrayList([]const u8) = .empty,
    /// `runner-failed`: a refusal for each block a bound runner did not run to its end.
    failed: std.ArrayList(report.Refusal) = .empty,

    fn abs(p: *const Page, rel: []const u8) Allocator.Error![]const u8 {
        return std.fs.path.join(p.alloc, &.{ p.in.work_path, rel });
    }

    /// The spec that runs `argv` on `file` in `dir`; with `bound`, `dir` is given after `file` (`RUNNER FILE DIR`).
    fn spec(p: *Page, argv: []const []const u8, file: []const u8, dir: []const u8, bound: bool) Allocator.Error!sandbox.Spec {
        const args: []const []const u8 = if (bound) &.{ try p.abs(file), try p.abs(dir) } else &.{try p.abs(file)};
        return .{
            .argv = try std.mem.concat(p.alloc, []const u8, &.{ argv, args }),
            .dir = try p.abs(dir),
            .path = try p.abs("bin"),
            .timeout_secs = p.in.timeout_secs,
        };
    }
};

/// The runner of `lang`; a language the table does not have is only shown (page.read refused every block of one, so none comes here).
pub fn findRunner(table: []const Runner, lang: []const u8) Runner {
    var found: Runner = .{ .lang = lang };
    for (table) |r| {
        if (std.mem.eql(u8, r.lang, lang)) found = r;
    }
    return found;
}

fn refusedRow(alloc: Allocator, b: page.Block, what: []const u8, e: anyerror) Allocator.Error!results.Row {
    const why = try std.fmt.allocPrint(alloc, "{s}: {s}", .{ what, @errorName(e) });
    return .{ .line = b.line, .lang = b.lang, .class = .refused, .reason = why, .diff = try std.fmt.allocPrint(alloc, "refused: {s}", .{why}) };
}

/// The row of a run or check of `b` that ended as `got`. `fence` compares the output; a check has none and expects exit 0.
fn rowOf(p: *Page, b: page.Block, got: sandbox.Result, check: bool) Allocator.Error!results.Row {
    const a = p.alloc;
    var row: results.Row = .{ .line = b.line, .lang = b.lang, .class = undefined, .no_run = b.attrs.no_run };
    switch (got.class) {
        .ran => {
            row.class = .ran;
            row.exit = got.exit;
        },
        .hang => {
            row.class = .hang;
            row.diff = try std.fmt.allocPrint(a, "hang: ran past timeout_secs {d} and was killed; a hang has no exit status", .{p.in.timeout_secs});
            return row;
        },
        .@"output-too-big" => {
            row.class = .@"output-too-big";
            row.diff = try std.fmt.allocPrint(a, "output-too-big: printed more than {d} bytes, stdout and stderr together, and was killed", .{sandbox.max_output});
            return row;
        },
        .signal => {
            row.class = .signal;
            row.signal = got.signal;
            row.diff = try std.fmt.allocPrint(a, "signal: killed by signal {d}", .{got.signal.?});
            return row;
        },
        .oom => {
            row.class = .oom;
            row.diff = "oom: killed by a SIGKILL docblocks did not send, as the kernel's out-of-memory killer sends one";
            return row;
        },
        .refused => {
            row.class = .refused;
            row.reason = got.refused.?;
            row.diff = try std.fmt.allocPrint(a, "refused: the runner of `{s}` did not start: {s}", .{ b.lang, got.refused.? });
            return row;
        },
    }
    // The parts of the diff, each made whole and joined once: the exit status, then each output fence that differs.
    var parts = [3][]const u8{ "", "", "" };
    const want: u8 = if (check) 0 else b.attrs.exit orelse 0;
    const compare_stderr = !check and b.stderr != null;
    if (got.exit.? != want) {
        const stderr: []const u8 = if (!compare_stderr and got.stderr.len > 0) try std.fmt.allocPrint(a, "stderr:\n{s}{s}", .{
            try compare.printable(a, got.stderr),
            if (got.stderr[got.stderr.len - 1] != '\n') "\n" else "",
        }) else "";
        parts[0] = try std.fmt.allocPrint(a, "exit {d}, expected {d}\n{s}", .{ got.exit.?, want, stderr });
    }
    if (!check) {
        const fences = [_]struct { ?page.Output, []const u8, []const u8 }{ .{ b.stdout, got.stdout, "output" }, .{ b.stderr, got.stderr, "output stderr" } };
        for (fences, parts[1..]) |f, *part| {
            const fence = f[0] orelse continue;
            if (try compare.diff(a, p.in.page, fence.line, fence.text, f[1])) |d| part.* = try std.fmt.allocPrint(a, "{s} differs\n{s}", .{ f[2], d });
        }
    }
    const joined = try std.mem.concat(a, u8, &parts);
    if (joined.len > 0) row.diff = joined;
    return row;
}

/// Runs `argv` on `file` in `dir` for a block of runner `r`; the output of a Mojo block names the page for its programs' paths.
fn spawnOf(p: *Page, spawner: Spawner, r: Runner, argv: []const []const u8, file: []const u8, dir: []const u8) Allocator.Error!sandbox.Result {
    var got = try spawner.spawn(spawner.ctx, p.alloc, try p.spec(argv, file, dir, r.binding != null));
    if (r.wrap == .mojo) {
        got.stdout = try mojo.mapPaths(p.alloc, got.stdout, p.programs.items, p.in.page);
        got.stderr = try mojo.mapPaths(p.alloc, got.stderr, p.programs.items, p.in.page);
    }
    return got;
}

/// The text of block `b` as runner `r` is given it: for Mojo, its program.
fn textOf(p: *Page, r: Runner, b: page.Block) Allocator.Error![]const u8 {
    if (r.wrap == .none) return page.text(p.alloc, b.body);
    return mojo.blockProgram(p.alloc, b, p.in.page, mojo.header);
}

/// Writes `text` to `rel` in the work directory; a Mojo program's path is kept, for `spawnOf` to map.
fn writeText(p: *Page, r: Runner, rel: []const u8, text: []const u8) !void {
    try p.in.work.writeFile(.{ .sub_path = rel, .data = text });
    if (r.wrap == .mojo) try p.programs.append(p.alloc, try p.abs(rel));
}

/// Writes `text`, of block `b` of runner `r`, to `path` in its directory `dir` (relative to the work directory), which it makes; gives
/// the path relative to the work directory, or the row `refused` that says what could not be made.
fn writeFileOf(p: *Page, r: Runner, b: page.Block, dir: []const u8, path: []const u8, text: []const u8) Allocator.Error!union(enum) { rel: []const u8, refused: results.Row } {
    const a = p.alloc;
    p.in.work.makePath(dir) catch |e| return .{ .refused = try refusedRow(a, b, "cannot make its directory", e) };
    const rel = try std.fs.path.join(a, &.{ dir, path });
    p.in.work.makePath(std.fs.path.dirname(rel).?) catch |e| return .{ .refused = try refusedRow(a, b, "cannot make the directory of its file", e) };
    writeText(p, r, rel, text) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .refused = try refusedRow(a, b, "cannot write its file", e) },
    };
    return .{ .rel = rel };
}

/// The row of block `b` of a language docblocks checks itself with `check`: its text (written to its `file=` path first, when it has
/// one) parsed, and each output fence of it held to the nothing a check prints.
fn checkedRow(p: *Page, r: Runner, b: page.Block, dir: []const u8, check: Syntax) Allocator.Error!results.Row {
    const a = p.alloc;
    const text = try page.text(a, b.body);
    var row: results.Row = .{ .line = b.line, .lang = b.lang, .class = .checked, .file = b.attrs.file };
    if (b.attrs.file) |path| {
        switch (try writeFileOf(p, r, b, dir, path, text)) {
            .rel => {},
            .refused => |refused| return refused,
        }
    } else {
        p.ran = true;
    }
    var parts = [3][]const u8{ "", "", "" };
    if (try check(a, text)) |f| {
        parts[0] = try std.fmt.allocPrint(a, "{s} syntax error at {s}:{d}, column {d}: {s}\n", .{ b.lang, p.in.page, b.line + f.line, f.column, f.message });
    }
    const fences = [_]struct { ?page.Output, []const u8 }{ .{ b.stdout, "output" }, .{ b.stderr, "output stderr" } };
    for (fences, parts[1..]) |f, *part| {
        const fence = f[0] orelse continue;
        if (try compare.diff(a, p.in.page, fence.line, fence.text, "")) |d| part.* = try std.fmt.allocPrint(a, "{s} differs: a block docblocks checks itself prints nothing\n{s}", .{ f[1], d });
    }
    const joined = try std.mem.concat(a, u8, &parts);
    if (joined.len > 0) row.diff = joined;
    return row;
}

/// The row of block `b`, which bound runner `r` ran as `got`: a runner that did not run it to its end (absent, not executable, past a
/// limit) is the row `refused` and the page's refusal `runner-failed`; else the row of the run.
fn boundRow(p: *Page, r: Runner, b: page.Block, got: sandbox.Result) Allocator.Error!results.Row {
    const a = p.alloc;
    const why = switch (got.class) {
        .refused => got.refused.?,
        .hang => try std.fmt.allocPrint(a, "hang: ran past timeout_secs {d} and was killed", .{p.in.timeout_secs}),
        .@"output-too-big" => try std.fmt.allocPrint(a, "output-too-big: printed more than {d} bytes, stdout and stderr together, and was killed", .{sandbox.max_output}),
        .ran, .signal, .oom => return rowOf(p, b, got, false),
    };
    const what = try std.fmt.allocPrint(a, "the runner `{s}` of `{s}` failed: {s}", .{ r.binding.?, b.lang, why });
    try p.failed.append(a, .{ .file = p.in.page, .line = b.line, .code = "runner-failed", .message = what });
    return .{ .line = b.line, .lang = b.lang, .class = .refused, .reason = why, .diff = try std.fmt.allocPrint(a, "refused: {s}", .{what}) };
}

/// The row of block `b` of the page, in the directory `dir` (relative to the work directory).
fn block(p: *Page, spawner: Spawner, b: page.Block, dir: []const u8) Allocator.Error!results.Row {
    const a = p.alloc;
    if (b.attrs.ignore) |why| return .{ .line = b.line, .lang = b.lang, .class = .ignored, .reason = why };
    const r = findRunner(p.in.table, b.lang);
    if (r.skip) |why| return .{ .line = b.line, .lang = b.lang, .class = .skipped, .reason = why };
    if (r.syntax) |check| return checkedRow(p, r, b, dir, check);
    const run_argv = r.run orelse return .{ .line = b.line, .lang = b.lang, .class = .shown };
    p.in.work.makePath(dir) catch |e| return refusedRow(a, b, "cannot make its directory", e);
    const text = try textOf(p, r, b);
    if (b.attrs.file) |path| {
        const rel = switch (try writeFileOf(p, r, b, dir, path, text)) {
            .rel => |rel| rel,
            .refused => |refused| return refused,
        };
        const check = (if (r.wrap == .mojo) null else r.check) orelse return .{ .line = b.line, .lang = b.lang, .class = .written, .file = path };
        var row = try rowOf(p, b, try spawnOf(p, spawner, r, check, rel, dir), true);
        row.file = path;
        return row;
    }
    const file = if (r.wrap == .mojo) try std.fmt.allocPrint(a, "text/b{d}.mojo", .{b.line}) else try std.fmt.allocPrint(a, "text/{d}.{s}", .{ b.line, b.lang });
    writeText(p, r, file, text) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return refusedRow(a, b, "cannot write its text", e),
    };
    // A block that says no_run has a check: page.read refused no_run for a language without one.
    if (b.attrs.no_run) return rowOf(p, b, try spawnOf(p, spawner, r, r.check.?, file, dir), true);
    p.ran = true;
    const got = try spawnOf(p, spawner, r, run_argv, file, dir);
    if (r.binding != null) return boundRow(p, r, b, got);
    return rowOf(p, b, got, false);
}

/// The directory of block `b`, relative to the work directory.
fn dirOf(alloc: Allocator, b: page.Block) Allocator.Error![]const u8 {
    if (b.attrs.group) |g| return std.fmt.allocPrint(alloc, "dirs/g-{s}", .{g});
    return std.fmt.allocPrint(alloc, "dirs/b{d}", .{b.line});
}

/// Runs the blocks of `in.page` and gives its report; `spawner` runs each program. Allocates with `alloc`, an arena.
pub fn run(alloc: Allocator, spawner: Spawner, in: Input) Allocator.Error!Outcome {
    const read = try page.read(alloc, in.page, in.text, try langs(alloc, in.table));
    if (read.refusals.len > 0) return .{ .report = .{ .page = in.page, .rows = &.{}, .refusals = read.refusals } };
    for ([_][]const u8{ "bin", "lang", "text", "dirs" }) |d| {
        in.work.makeDir(d) catch |e| return .{ .unwritable = try std.fmt.allocPrint(alloc, "cannot make {s} in the work directory: {s}", .{ d, @errorName(e) }) };
    }
    for (in.links) |l| {
        in.work.symLink(l.target, l.path, .{}) catch |e| return .{ .unwritable = try std.fmt.allocPrint(alloc, "cannot link {s} to {s} in the work directory: {s}", .{ l.path, l.target, @errorName(e) }) };
    }
    var p: Page = .{ .alloc = alloc, .in = in };
    const rows = try alloc.alloc(results.Row, read.blocks.len);
    for (read.blocks, rows) |b, *row| row.* = try block(&p, spawner, b, try dirOf(alloc, b));
    var refusals = p.failed;
    if (in.require and !p.ran) {
        try refusals.append(alloc, .{ .file = in.page, .line = 1, .code = "blocks-none", .message = "the page is in a section of " ++
            "`blocks = \"run\"` and no block of it ran: it holds no block of a language that runs, or every such block is no_run, " ++
            "ignored or written to a file" });
    }
    return .{ .report = .{ .page = in.page, .rows = rows, .refusals = refusals.items } };
}
