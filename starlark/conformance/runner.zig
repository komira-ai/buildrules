//! The conformance runner (README.md): runs every chunk of the vendored scripts against an interpreter and reports, per chunk and per script,
//! whether it behaved as the script says, then holds the result to the ratchet (expected_pass.txt).
//!
//!   starlark_conformance --interp PROGRAM --data DIR --asserts FILE --expected-pass FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]
//!   starlark_conformance --mode syntax --interp PROGRAM --data DIR [--out FILE] [--dialect standard|bzl|buck]
//!   starlark_conformance --mode ours --interp PROGRAM --tests DIR --asserts FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]
//!
//! `--mode ours` runs the second suite, the scripts of starlark/tests/ours that follow starlark-rust's own Rust tests (ours.zig).
//!
//! `--mode syntax` runs `PROGRAM parse --dialect D DIR/parse/<file>.star` for every corpus file PINS.tsv pins under `parse/`, each checked
//! against its pin first, and reports a line per file and `parse N/M`; every file must parse (exit 0), else it exits 1. The rest of this
//! comment is the default mode, `--mode chunks`.
//!
//! For each chunk it writes `WORK/<script>/<n>.star` and runs `PROGRAM run --dialect D --module-dir WORK/modules WORK/<script>/<n>.star`, where
//! WORK/modules holds a copy of the --asserts file as `asserts.star`. Before it runs anything it reads every table and script and refuses data
//! that is wrong: a script whose bytes are not the ones PINS.tsv pins, a malformed table, a row naming no script, an expected error it cannot
//! read or match, an entry of tolerated.tsv that names no chunk.
//!
//! Exit status: 0 the ratchet holds (the report is on stdout, and in --out when given); 1 it does not (a listed script failed, or a script passed
//! that is not listed; each is said on stderr, and --out is not written); 2 an error of the command line, the data, a file or the interpreter's
//! start, said on stderr.
//!
//! `entry` is the whole program but for the process's own streams, arguments and the real filesystem and processes (`Sys`), which main.zig
//! passes (sys.zig); the tests pass their own. It allocates from an arena and frees nothing.

const std = @import("std");
const text = @import("text.zig");
const tables = @import("tables.zig");
const script = @import("script.zig");
const ours = @import("ours.zig");

pub const Alloc = std.mem.Allocator;

/// How the interpreter's run of one chunk ended.
pub const Outcome = struct {
    /// Its exit status, or null when it did not exit (a signal ended it).
    exited: ?u8,
    stderr: []const u8,
};

/// What the runner does outside itself: read a file, write one (its directories made), run the interpreter.
pub const Sys = struct {
    ctx: *anyopaque,
    readFile: *const fn (ctx: *anyopaque, a: Alloc, path: []const u8) anyerror![]const u8,
    writeFile: *const fn (ctx: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void,
    /// Runs `argv` (argv[0] a path), its stdin empty, and gives how it ended and what it wrote on stderr; an error when it cannot be started.
    runInterp: *const fn (ctx: *anyopaque, a: Alloc, argv: []const []const u8) anyerror!Outcome,
};

pub const Io = struct { out: *std.Io.Writer, err: *std.Io.Writer };

pub const usage = "usage: starlark_conformance --interp PROGRAM --data DIR --asserts FILE --expected-pass FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]\n" ++
    "       starlark_conformance --mode syntax --interp PROGRAM --data DIR [--out FILE] [--dialect standard|bzl|buck]\n" ++
    "       starlark_conformance --mode ours --interp PROGRAM --tests DIR --asserts FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]";

const dialects = [_][]const u8{ "standard", "bzl", "buck" };

/// The flags, in the order of `usage`, then `--tests`. Each mode requires some and refuses others (`Mode`'s tables); the rest are optional.
pub const Flag = enum { interp, data, asserts, expected_pass, work, out, dialect, mode, tests };
const flag_names = [_][]const u8{ "--interp", "--data", "--asserts", "--expected-pass", "--work", "--out", "--dialect", "--mode", "--tests" };

const Mode = enum {
    chunks,
    syntax,
    ours,

    /// The flags the mode requires, in the order a missing one is named.
    fn required(m: Mode) []const Flag {
        return switch (m) {
            .chunks => &.{ .interp, .data, .asserts, .expected_pass, .work },
            .syntax => &.{ .interp, .data },
            .ours => &.{ .interp, .tests, .asserts, .work },
        };
    }

    /// The flags the mode refuses.
    fn refused(m: Mode) []const Flag {
        return switch (m) {
            .chunks => &.{.tests},
            .syntax => &.{ .asserts, .expected_pass, .work, .tests },
            .ours => &.{ .data, .expected_pass },
        };
    }
};

pub const Options = struct {
    values: [flag_names.len]?[]const u8 = .{null} ** flag_names.len,

    pub fn get(o: Options, f: Flag) []const u8 {
        return o.values[@intFromEnum(f)].?;
    }
};

/// The process's exit status for the arguments `args` (after the program's name).
pub fn entry(a: Alloc, io: Io, sys: Sys, args: []const []const u8) u8 {
    var d = text.Diag{};
    return run(a, io, sys, args, &d) catch |e| {
        emit(io.err, &.{ "starlark_conformance: ", if (e == error.Data) d.message() else "out of memory", "\n" });
        return 2;
    };
}

/// Writes `parts` to `w`; a write that fails ends it (a message that cannot be written has nowhere else to go).
pub fn emit(w: *std.Io.Writer, parts: []const []const u8) void {
    for (parts) |p| w.writeAll(p) catch return;
}

fn parse(args: []const []const u8, d: *text.Diag) error{Data}!Options {
    var o = Options{};
    var i: usize = 0;
    next: while (i < args.len) : (i += 2) {
        if (i + 1 == args.len) return d.fail("{s} wants a value\n" ++ usage, .{args[i]});
        for (flag_names, 0..) |name, k| {
            if (std.mem.eql(u8, args[i], name)) {
                o.values[k] = args[i + 1];
                continue :next;
            }
        }
        return d.fail("unknown argument {s}\n" ++ usage, .{args[i]});
    }
    const mode_name = o.values[@intFromEnum(Flag.mode)] orelse "chunks";
    const mode = std.meta.stringToEnum(Mode, mode_name) orelse return d.fail("--mode {s}: want chunks, syntax or ours", .{mode_name});
    o.values[@intFromEnum(Flag.mode)] = mode_name;
    for (mode.required()) |f| {
        if (o.values[@intFromEnum(f)] == null) return d.fail("{s} is required\n" ++ usage, .{flag_names[@intFromEnum(f)]});
    }
    for (mode.refused()) |f| {
        if (o.values[@intFromEnum(f)] != null) return d.fail("{s} is not a flag of --mode {s}\n" ++ usage, .{ flag_names[@intFromEnum(f)], mode_name });
    }
    const dialect = o.values[@intFromEnum(Flag.dialect)] orelse "bzl";
    for (dialects) |known| {
        if (std.mem.eql(u8, dialect, known)) break;
    } else return d.fail("--dialect {s}: want standard, bzl or buck", .{dialect});
    o.values[@intFromEnum(Flag.dialect)] = dialect;
    return o;
}

pub fn read(a: Alloc, sys: Sys, path: []const u8, d: *text.Diag) error{Data}![]const u8 {
    return sys.readFile(sys.ctx, a, path) catch |e| return d.fail("cannot read {s}: {s}", .{ path, @errorName(e) });
}

pub fn write(sys: Sys, path: []const u8, bytes: []const u8, d: *text.Diag) error{Data}!void {
    return sys.writeFile(sys.ctx, path, bytes) catch |e| return d.fail("cannot write {s}: {s}", .{ path, @errorName(e) });
}

/// A script of PINS.tsv, read and split, with its result once run.
const Script = struct {
    /// Its name: its file under `eval_go/`.
    name: []const u8,
    pin: tables.Pin,
    chunks: []script.Chunk,
    listed: bool = false,
    passed: bool = false,
};

const scripts_dir = "eval_go/";

/// The substrings of `rules` for the script `name`.
fn substrings(a: Alloc, rules: []const tables.Rule, name: []const u8) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (rules) |r| {
        if (std.mem.eql(u8, r.script, name)) try out.append(a, r.substring);
    }
    return out.toOwnedSlice(a);
}

fn find(scripts: []Script, name: []const u8) ?*Script {
    for (scripts) |*s| {
        if (std.mem.eql(u8, s.name, name)) return s;
    }
    return null;
}

/// Every row of `rules` (the table `table`) names a script.
fn named(scripts: []Script, table: []const u8, rules: []const tables.Rule, d: *text.Diag) error{Data}!void {
    for (rules) |r| {
        if (find(scripts, r.script) == null) return d.fail("{s}:{d}: {s} is no script of PINS.tsv", .{ table, r.line, r.script });
    }
}

/// The scripts of the data directory, read, checked against their pins, and split into chunks; the ratchet's names marked.
fn load(a: Alloc, sys: Sys, o: Options, d: *text.Diag) text.Error![]Script {
    const data = o.get(.data);
    const ps = try tables.pins(a, try read(a, sys, try std.fmt.allocPrint(a, "{s}/PINS.tsv", .{data}), d), d);
    const drops = try tables.rules(a, "exclusions.tsv", try read(a, sys, try std.fmt.allocPrint(a, "{s}/exclusions.tsv", .{data}), d), d);
    const tolerated = try tables.rules(a, "tolerated.tsv", try read(a, sys, try std.fmt.allocPrint(a, "{s}/tolerated.tsv", .{data}), d), d);
    const listed = try tables.names(a, try read(a, sys, o.get(.expected_pass), d), d);

    var scripts: std.ArrayList(Script) = .empty;
    for (ps) |p| {
        if (!std.mem.startsWith(u8, p.file, scripts_dir) or !std.mem.endsWith(u8, p.file, ".star")) continue;
        try scripts.append(a, .{ .name = p.file[scripts_dir.len..], .pin = p, .chunks = &.{} });
    }
    try named(scripts.items, "exclusions.tsv", drops, d);
    try named(scripts.items, "tolerated.tsv", tolerated, d);
    for (listed) |n| {
        const s = find(scripts.items, n.name) orelse return d.fail("expected_pass.txt:{d}: {s} is no script of PINS.tsv", .{ n.line, n.name });
        s.listed = true;
    }
    for (scripts.items) |*s| {
        const bytes = try read(a, sys, try std.fmt.allocPrint(a, "{s}/{s}", .{ data, s.pin.file }), d);
        try tables.check(s.pin, bytes, d);
        s.chunks = try script.split(a, s.name, bytes, try substrings(a, drops, s.name), d);
        try script.tolerate(s.chunks, s.name, try substrings(a, tolerated, s.name), d);
    }
    return scripts.toOwnedSlice(a);
}

/// The first line of `stderr` that is not blank, trimmed and cut at 200 bytes, for the report.
pub fn firstLine(stderr: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, stderr, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len != 0) return line[0..@min(line.len, 200)];
    }
    return "(nothing on stderr)";
}

/// Reports the chunk `c` of the script `name` that ended as `o`, and gives whether it passed.
pub fn judge(r: *text.Report, name: []const u8, c: script.Chunk, o: Outcome) bool {
    const head = "{s} chunk {d} (line {d}) ";
    const failed: []const u8 = if (c.tolerated != null) "FAIL (tolerated)" else "FAIL";
    const msg = firstLine(o.stderr);
    const code = o.exited orelse {
        r.line(head ++ "{s}: killed by a signal: {s}", .{ name, c.index, c.start, failed, msg });
        return false;
    };
    if (c.expect) |e| {
        if (code == 0) {
            r.line(head ++ "{s}: exited 0, want an error matching \"{s}\"", .{ name, c.index, c.start, failed, e.source });
            return false;
        }
        if (!e.pattern.matchesSomeLine(o.stderr)) {
            r.line(head ++ "{s}: exited {d}, and the error does not match \"{s}\": {s}", .{ name, c.index, c.start, failed, code, e.source, msg });
            return false;
        }
    } else if (code != 0) {
        r.line(head ++ "{s}: exited {d}, want 0: {s}", .{ name, c.index, c.start, failed, code, msg });
        return false;
    }
    r.line(head ++ "PASS", .{ name, c.index, c.start });
    return true;
}

fn run(a: Alloc, io: Io, sys: Sys, args: []const []const u8, d: *text.Diag) text.Error!u8 {
    const o = try parse(args, d);
    if (std.mem.eql(u8, o.get(.mode), "syntax")) return runSyntax(a, io, sys, o, d);
    if (std.mem.eql(u8, o.get(.mode), "ours")) return ours.run(a, io, sys, o, d);
    const scripts = try load(a, sys, o, d);
    const work = o.get(.work);
    const modules = try std.fmt.allocPrint(a, "{s}/modules", .{work});
    try write(sys, try std.fmt.allocPrint(a, "{s}/asserts.star", .{modules}), try read(a, sys, o.get(.asserts), d), d);

    var r = text.Report.init(a);
    var scripts_passed: usize = 0;
    var chunks_passed: usize = 0;
    var chunks_total: usize = 0;
    for (scripts) |*s| {
        var passed: usize = 0;
        s.passed = true;
        for (s.chunks) |c| {
            const path = try std.fmt.allocPrint(a, "{s}/{s}/{d}.star", .{ work, s.name, c.index });
            try write(sys, path, c.code, d);
            const argv = [_][]const u8{ o.get(.interp), "run", "--dialect", o.get(.dialect), "--module-dir", modules, path };
            const outcome = sys.runInterp(sys.ctx, a, &argv) catch |e| return d.fail("cannot run the interpreter {s}: {s}", .{ o.get(.interp), @errorName(e) });
            if (judge(&r, s.name, c, outcome)) {
                passed += 1;
            } else if (c.tolerated == null) {
                s.passed = false;
            }
        }
        r.line("{s} {d}/{d} {s}", .{ s.name, passed, s.chunks.len, if (s.passed) "PASS" else "FAIL" });
        scripts_passed += @intFromBool(s.passed);
        chunks_passed += passed;
        chunks_total += s.chunks.len;
    }
    r.line("scripts {d}/{d} chunks {d}/{d}", .{ scripts_passed, scripts.len, chunks_passed, chunks_total });
    if (r.failed) return error.OutOfMemory;
    emit(io.out, &.{r.written()});

    var held = true;
    for (scripts) |s| {
        if (s.listed and !s.passed) {
            emit(io.err, &.{ "starlark_conformance: ratchet: ", s.name, " is listed in expected_pass.txt and failed\n" });
            held = false;
        } else if (!s.listed and s.passed) {
            emit(io.err, &.{ "starlark_conformance: ratchet: ", s.name, " passed and is not listed in expected_pass.txt: list it in the change that makes it pass\n" });
            held = false;
        }
    }
    if (!held) return 1;
    if (o.values[@intFromEnum(Flag.out)]) |out| try write(sys, out, r.written(), d);
    return 0;
}

/// The corpus of `--mode syntax`: the files PINS.tsv pins under this directory of the data, and the upstream path of those it pins with
/// `-` (not copied: excluded_syntax.tsv says why).
const corpus_dir = "parse/";
const corpus_upstream = "/testcases/parse/";

/// `--mode syntax`: every corpus file, checked against its pin, parsed by the interpreter; `parse N/M`, and the ratchet that all parse.
fn runSyntax(a: Alloc, io: Io, sys: Sys, o: Options, d: *text.Diag) text.Error!u8 {
    const data = o.get(.data);
    const ps = try tables.pins(a, try read(a, sys, try std.fmt.allocPrint(a, "{s}/PINS.tsv", .{data}), d), d);
    var r = text.Report.init(a);
    var failed: std.ArrayList([]const u8) = .empty;
    var total: usize = 0;
    var not_copied: usize = 0;
    for (ps) |p| {
        if (std.mem.eql(u8, p.file, "-")) {
            not_copied += @intFromBool(std.mem.indexOf(u8, p.upstream, corpus_upstream) != null);
            continue;
        }
        if (!std.mem.startsWith(u8, p.file, corpus_dir) or !std.mem.endsWith(u8, p.file, ".star")) continue;
        const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ data, p.file });
        try tables.check(p, try read(a, sys, path, d), d);
        const argv = [_][]const u8{ o.get(.interp), "parse", "--dialect", o.get(.dialect), path };
        const outcome = sys.runInterp(sys.ctx, a, &argv) catch |e| return d.fail("cannot run the interpreter {s}: {s}", .{ o.get(.interp), @errorName(e) });
        const name = p.file[corpus_dir.len..];
        total += 1;
        if (outcome.exited) |code| {
            if (code == 0) {
                r.line("{s} PASS", .{name});
                continue;
            }
            r.line("{s} FAIL: exited {d}: {s}", .{ name, code, firstLine(outcome.stderr) });
        } else r.line("{s} FAIL: killed by a signal: {s}", .{ name, firstLine(outcome.stderr) });
        try failed.append(a, name);
    }
    if (total == 0) return d.fail("PINS.tsv pins no {s}*.star file to parse", .{corpus_dir});
    r.line("parse {d}/{d}", .{ total - failed.items.len, total });
    r.line("not copied {d} (excluded_syntax.tsv)", .{not_copied});
    if (r.failed) return error.OutOfMemory;
    emit(io.out, &.{r.written()});
    for (failed.items) |name| emit(io.err, &.{ "starlark_conformance: ratchet: ", corpus_dir, name, " does not parse\n" });
    if (failed.items.len > 0) return 1;
    if (o.values[@intFromEnum(Flag.out)]) |out| try write(sys, out, r.written(), d);
    return 0;
}
