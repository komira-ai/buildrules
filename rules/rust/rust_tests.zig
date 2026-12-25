//! rust_tests: the one test command of a member's `:test` in the derived form of cargo_package (rules/rust/derived.bzl;
//! docs/design/cargo-units.md, section 3.6 and question 5 (a)). It runs every test binary of the member and reports each by name.
//!
//!   usage: rust_tests --out DIR (--test NAME COMMAND...)...
//!
//! Each `--test NAME` is followed by the command that runs one test binary (derived.bzl gives `check run [OPTIONS] -- BINARY`, rules/check),
//! which runs to the next `--test`: no command takes `--test` as an argument. The commands are started one after another, in the order
//! given, each with stdin empty and its stdout and stderr captured. Every test runs, whether one before it failed or not, so the report
//! names every test that failed.
//!
//! The report is one line per test, in the order given: `passed NAME`, or `FAILED NAME: exit status N` (`killed by signal N`, `cannot
//! start: REASON`), then `N passed, N failed`.
//!
//! Status 0 when every test exited 0: DIR is made and holds `report.txt`, the report, and `NAME.passed` for each test, what it wrote
//! (stdout, then stderr), as the table form's marker of one test holds it (rules/rust/cargo_unit.bzl, `_MARKER`). Status 1 when a test
//! failed: on stdout, for each failed test a line `---- NAME ----` and what it wrote, less its trailing newlines and with one newline
//! after it, and then the report; on stderr one line naming each test that failed; DIR is not made. Status 1 too when DIR cannot be
//! written, with the reason. Status 2 for a wrong command line, with the usage.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const usage =
    \\usage: rust_tests --out DIR (--test NAME COMMAND...)...
    \\
;

/// One test: the name the report gives it, and the command that runs it.
pub const Test = struct { name: []const u8, argv: []const []const u8 };

pub const Args = struct { out: []const u8, tests: []const Test };

pub const Error = error{OutOfMemory};

/// Why a command line is refused: `head`, the argument it is about (or nothing), and `tail`, one after another.
pub const Usage = struct { head: []const u8, arg: []const u8 = "", tail: []const u8 = "" };

/// The command line, or why it is refused.
pub const Parsed = union(enum) { args: Args, usage: Usage };

/// Reads the command line (see the file comment).
pub fn parseArgs(a: Allocator, argv: []const []const u8) Error!Parsed {
    var out: ?[]const u8 = null;
    var tests = std.ArrayList(Test).empty;
    var i: usize = 0;
    while (i < argv.len) {
        if (std.mem.eql(u8, argv[i], "--out")) {
            if (i + 1 >= argv.len) return .{ .usage = .{ .head = "--out needs a value" } };
            if (out != null) return .{ .usage = .{ .head = "--out given twice" } };
            out = argv[i + 1];
            i += 2;
        } else if (std.mem.eql(u8, argv[i], "--test")) {
            if (i + 1 >= argv.len) return .{ .usage = .{ .head = "--test needs a name" } };
            const name = argv[i + 1];
            if (!isFileName(name)) return .{ .usage = .{ .head = "--test ", .arg = name, .tail = ": a test's name is a file name (not empty, no `/`, not `.` or `..`)" } };
            for (tests.items) |x| if (std.mem.eql(u8, x.name, name)) return .{ .usage = .{ .head = "--test ", .arg = name, .tail = " given twice" } };
            var end = i + 2;
            while (end < argv.len and !std.mem.eql(u8, argv[end], "--test")) end += 1;
            if (end == i + 2) return .{ .usage = .{ .head = "--test ", .arg = name, .tail = " has no command" } };
            try tests.append(a, .{ .name = name, .argv = argv[i + 2 .. end] });
            i = end;
        } else return .{ .usage = .{ .head = "unknown argument ", .arg = argv[i] } };
    }
    if (out == null) return .{ .usage = .{ .head = "--out is required" } };
    if (tests.items.len == 0) return .{ .usage = .{ .head = "no --test: there is no test to run" } };
    return .{ .args = .{ .out = out.?, .tests = tests.items } };
}

/// A name that is one file name in DIR: not empty, no `/`, not `.` or `..`.
fn isFileName(name: []const u8) bool {
    return name.len != 0 and std.mem.indexOfScalar(u8, name, '/') == null and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..");
}

/// How one test ended: the status it exited with, the signal that ended it, or why it did not start.
pub const End = union(enum) { exited: u8, signal: u32, other: u32, not_started: []const u8 };

/// What one test did.
pub const Outcome = struct { end: End, output: []const u8 = "" };

pub fn passed(o: Outcome) bool {
    return o.end == .exited and o.end.exited == 0;
}

/// How a child that ended as `term` ended.
pub fn endOf(term: std.process.Child.Term) End {
    return switch (term) {
        .Exited => |c| .{ .exited = c },
        .Signal => |s| .{ .signal = s },
        .Stopped => |s| .{ .other = s },
        .Unknown => |s| .{ .other = s },
    };
}

/// The report's line for a test called `name`.
pub fn line(a: Allocator, name: []const u8, o: Outcome) Error![]const u8 {
    return switch (o.end) {
        .exited => |c| if (c == 0) std.fmt.allocPrint(a, "passed {s}\n", .{name}) else std.fmt.allocPrint(a, "FAILED {s}: exit status {d}\n", .{ name, c }),
        .signal => |s| std.fmt.allocPrint(a, "FAILED {s}: killed by signal {d}\n", .{ name, s }),
        .other => |s| std.fmt.allocPrint(a, "FAILED {s}: ended otherwise ({d})\n", .{ name, s }),
        .not_started => |why| std.fmt.allocPrint(a, "FAILED {s}: cannot start: {s}\n", .{ name, why }),
    };
}

/// Starts `argv` with stdin empty and waits for it; what it wrote is its stdout, then its stderr.
pub fn start(a: Allocator, argv: []const []const u8) Error!Outcome {
    const r = std.process.Child.run(.{ .allocator = a, .argv = argv, .max_output_bytes = 1 << 30 }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .end = .{ .not_started = @errorName(e) } },
    };
    return .{ .end = endOf(r.term), .output = try std.mem.concat(a, u8, &.{ r.stdout, r.stderr }) };
}

/// The report of `tests`, which ended as `outcomes`: a line each, then the counts.
pub fn report(a: Allocator, tests: []const Test, outcomes: []const Outcome) Error![]const u8 {
    const lines = try a.alloc([]const u8, tests.len + 1);
    var failed: usize = 0;
    for (tests, outcomes, lines[0..tests.len]) |x, o, *l| {
        l.* = try line(a, x.name, o);
        if (!passed(o)) failed += 1;
    }
    lines[tests.len] = try std.fmt.allocPrint(a, "{d} passed, {d} failed\n", .{ tests.len - failed, failed });
    return std.mem.concat(a, u8, lines);
}

/// Writes DIR: `report.txt` and each test's `NAME.passed`. Null when it did, else the reason.
fn writeDir(a: Allocator, cwd: std.fs.Dir, args: Args, outcomes: []const Outcome, text: []const u8) Error!?[]const u8 {
    cwd.makePath(args.out) catch |e| return try std.fmt.allocPrint(a, "rust_tests: cannot make {s}: {s}\n", .{ args.out, @errorName(e) });
    const files = try a.alloc([2][]const u8, args.tests.len + 1);
    files[0] = .{ "report.txt", text };
    for (args.tests, outcomes, files[1..]) |x, o, *f| f.* = .{ try std.mem.concat(a, u8, &.{ x.name, ".passed" }), o.output };
    for (files) |f| {
        const path = try std.fs.path.join(a, &.{ args.out, f[0] });
        cwd.writeFile(.{ .sub_path = path, .data = f[1] }) catch |e| return try std.fmt.allocPrint(a, "rust_tests: cannot write {s}: {s}\n", .{ path, @errorName(e) });
    }
    return null;
}

/// The command (see the file comment): the status, what it says in `out` (stdout) and `err` (stderr), each empty when given. `cwd` is
/// where DIR is.
pub fn run(a: Allocator, cwd: std.fs.Dir, argv: []const []const u8, out: *std.ArrayList(u8), err: *std.ArrayList(u8)) Error!u8 {
    const args = switch (try parseArgs(a, argv)) {
        .args => |x| x,
        .usage => |u| {
            try err.appendSlice(a, try std.mem.concat(a, u8, &.{ "rust_tests: ", u.head, u.arg, u.tail, "\n", usage }));
            return 2;
        },
    };
    const outcomes = try a.alloc(Outcome, args.tests.len);
    for (args.tests, outcomes) |x, *o| o.* = try start(a, x.argv);
    const text = try report(a, args.tests, outcomes);
    // For each failed test, its name and a block of what it wrote; then the report.
    const names = try a.alloc([]const u8, args.tests.len);
    const blocks = try a.alloc([]const u8, args.tests.len + 1);
    var failed: usize = 0;
    for (args.tests, outcomes) |x, o| {
        if (passed(o)) continue;
        names[failed] = x.name;
        blocks[failed] = try std.fmt.allocPrint(a, "---- {s} ----\n{s}\n", .{ x.name, std.mem.trimRight(u8, o.output, "\n") });
        failed += 1;
    }
    if (failed != 0) {
        blocks[failed] = text;
        try out.appendSlice(a, try std.mem.concat(a, u8, blocks[0 .. failed + 1]));
        const which = try std.mem.join(a, ", ", names[0..failed]);
        try err.appendSlice(a, try std.fmt.allocPrint(a, "rust_tests: {d} of {d} test binaries failed: {s}\n", .{ failed, args.tests.len, which }));
        return 1;
    }
    const why = try writeDir(a, cwd, args, outcomes, text) orelse return 0;
    try err.appendSlice(a, why);
    return 1;
}
