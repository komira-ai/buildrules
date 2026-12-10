//! `--mode ours` (README.md, "The second suite"): the scripts of starlark/tests/ours, each following one #[test] function of starlark-rust's own
//! Rust tests, run against an interpreter chunk by chunk as the vendored scripts are (runner.zig).
//!
//!   starlark_conformance --mode ours --interp PROGRAM --tests DIR --asserts FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]
//!
//! DIR/PORTED.tsv lists every upstream test (tables.zig, `ports`): the script that follows it, or `-` and why it is not ported. Each script
//! starts with three lines: `# Catches: <the defect it catches>`, `# SPDX-License-Identifier: Apache-2.0` and `# Follows starlark-rust
//! <file>, <function>.`, the row's file and function. It is split as a vendored script is (script.zig: `---` ends a chunk, `###` is the
//! chunk's expected error). A chunk whose first line is `# module NAME` is a module the other chunks load, not run: it is written to
//! WORK/ours/<stem>/modules/NAME, beside asserts.star (a copy of --asserts). Every other chunk is written to WORK/ours/<stem>/<n>.star, `n`
//! the chunk's number in the script (module chunks keep theirs, so numbers and lines agree with the file), and run as
//! `PROGRAM run --dialect D --module-dir WORK/ours/<stem>/modules WORK/ours/<stem>/<n>.star`.
//!
//! The report: a line per chunk run and per script, `<file> ported P of T` per upstream file (in the order of the table), `ours N/M`
//! (scripts that pass, of those ported) and `not ported K (PORTED.tsv)`. Every ported script must pass: else exit 1, each failed script
//! said on stderr, and --out not written. Everything is read and checked before anything runs; data that is wrong is exit 2.

const std = @import("std");
const runner = @import("runner.zig");
const text = @import("text.zig");
const tables = @import("tables.zig");
const script = @import("script.zig");

const Alloc = runner.Alloc;

/// A ported script, read, checked and split.
const Script = struct {
    port: tables.Port,
    /// Its file name without `.star`: its directory under WORK/ours.
    stem: []const u8,
    /// The chunks to run.
    runs: []const script.Chunk,
    /// The module chunks: each its name and its code.
    modules: []const [2][]const u8,
};

const module_marker = "# module ";

/// The `n`th line of `bytes` (1 for the first), without its newline and a carriage return before it; empty past the last.
fn lineOf(bytes: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var line: []const u8 = "";
    for (0..n) |_| line = it.next() orelse "";
    return std.mem.trimRight(u8, line, "\r");
}

/// The three lines a script starts with.
fn header(a: Alloc, name: []const u8, bytes: []const u8, p: tables.Port, d: *text.Diag) text.Error!void {
    const first = lineOf(bytes, 1);
    if (!std.mem.startsWith(u8, first, "# Catches: ") or std.mem.trim(u8, first["# Catches: ".len..], " ").len == 0)
        return d.fail("{s}:1: the first line is not `# Catches: <the defect the script catches>`", .{name});
    if (!std.mem.eql(u8, lineOf(bytes, 2), "# SPDX-License-Identifier: Apache-2.0"))
        return d.fail("{s}:2: the second line is not `# SPDX-License-Identifier: Apache-2.0`", .{name});
    const follows = try std.fmt.allocPrint(a, "# Follows starlark-rust {s}, {s}.", .{ p.file, p.function });
    if (!std.mem.eql(u8, lineOf(bytes, 3), follows)) return d.fail("{s}:3: the third line is not `{s}` (PORTED.tsv:{d})", .{ name, follows, p.line });
}

/// The script of `p`, read from `dir`, checked and split.
fn load(a: Alloc, sys: runner.Sys, dir: []const u8, p: tables.Port, d: *text.Diag) text.Error!Script {
    const name = p.script.?;
    const bytes = try runner.read(a, sys, try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name }), d);
    try header(a, name, bytes, p, d);
    var runs: std.ArrayList(script.Chunk) = .empty;
    var modules: std.ArrayList([2][]const u8) = .empty;
    for (try script.split(a, name, bytes, &.{}, d)) |c| {
        // The first chunk starts with the header, so it always runs.
        const first = lineOf(c.code, 1);
        if (!std.mem.startsWith(u8, first, module_marker)) {
            try runs.append(a, c);
            continue;
        }
        const module = first[module_marker.len..];
        if (module.len == 0 or std.mem.indexOfScalar(u8, module, '/') != null)
            return d.fail("{s}:{d}: the module name {s} is not a file name", .{ name, c.start, module });
        if (c.expect != null) return d.fail("{s}:{d}: the module {s} has an expected error: only a chunk that runs can", .{ name, c.start, module });
        for (modules.items) |m| {
            if (std.mem.eql(u8, m[0], module)) return d.fail("{s}:{d}: the module {s} is written twice", .{ name, c.start, module });
        }
        try modules.append(a, .{ module, c.code });
    }
    return .{ .port = p, .stem = name[0 .. name.len - ".star".len], .runs = runs.items, .modules = modules.items };
}

pub fn run(a: Alloc, io: runner.Io, sys: runner.Sys, o: runner.Options, d: *text.Diag) text.Error!u8 {
    const dir = o.get(.tests);
    const ps = try tables.ports(a, try runner.read(a, sys, try std.fmt.allocPrint(a, "{s}/PORTED.tsv", .{dir}), d), d);
    var scripts: std.ArrayList(Script) = .empty;
    for (ps) |p| {
        if (p.script != null) try scripts.append(a, try load(a, sys, dir, p, d));
    }
    if (scripts.items.len == 0) return d.fail("PORTED.tsv ports no test: no row names a script", .{});
    const asserts = try runner.read(a, sys, o.get(.asserts), d);

    var r = text.Report.init(a);
    var failed: std.ArrayList([]const u8) = .empty;
    for (scripts.items) |s| {
        const base = try std.fmt.allocPrint(a, "{s}/ours/{s}", .{ o.get(.work), s.stem });
        const modules = try std.fmt.allocPrint(a, "{s}/modules", .{base});
        try runner.write(sys, try std.fmt.allocPrint(a, "{s}/asserts.star", .{modules}), asserts, d);
        for (s.modules) |m| try runner.write(sys, try std.fmt.allocPrint(a, "{s}/{s}", .{ modules, m[0] }), m[1], d);
        var passed: usize = 0;
        for (s.runs) |c| {
            const path = try std.fmt.allocPrint(a, "{s}/{d}.star", .{ base, c.index });
            try runner.write(sys, path, c.code, d);
            const argv = [_][]const u8{ o.get(.interp), "run", "--dialect", o.get(.dialect), "--module-dir", modules, path };
            const outcome = sys.runInterp(sys.ctx, a, &argv) catch |e| return d.fail("cannot run the interpreter {s}: {s}", .{ o.get(.interp), @errorName(e) });
            passed += @intFromBool(runner.judge(&r, s.port.script.?, c, outcome));
        }
        const ok = passed == s.runs.len;
        r.line("{s} {d}/{d} {s}", .{ s.port.script.?, passed, s.runs.len, if (ok) "PASS" else "FAIL" });
        if (!ok) try failed.append(a, s.port.script.?);
    }
    // The upstream files in the order of the table, each with its count of tests ported and of tests.
    for (ps, 0..) |p, i| {
        const seen = for (ps[0..i]) |q| {
            if (std.mem.eql(u8, q.file, p.file)) break true;
        } else false;
        if (seen) continue;
        var ported: usize = 0;
        var total: usize = 0;
        for (ps[i..]) |q| {
            if (!std.mem.eql(u8, q.file, p.file)) continue;
            total += 1;
            ported += @intFromBool(q.script != null);
        }
        r.line("{s} ported {d} of {d}", .{ p.file, ported, total });
    }
    r.line("ours {d}/{d}", .{ scripts.items.len - failed.items.len, scripts.items.len });
    r.line("not ported {d} (PORTED.tsv)", .{ps.len - scripts.items.len});
    if (r.failed) return error.OutOfMemory;
    runner.emit(io.out, &.{r.written()});
    for (failed.items) |name| runner.emit(io.err, &.{ "starlark_conformance: ours: ", name, " failed\n" });
    if (failed.items.len > 0) return 1;
    if (o.values[@intFromEnum(runner.Flag.out)]) |out| try runner.write(sys, out, r.written(), d);
    return 0;
}
