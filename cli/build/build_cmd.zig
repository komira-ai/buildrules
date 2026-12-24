//! `buildrules build`, `test` and `run`: the command line read (args.zig) and resolved against RULES.toml in the working directory
//! (request.zig), each pattern handed to a runner (engine/runner/runner.zig) in the order of the command line, a line printed for each
//! target and test, and the summary line `Jobs: N (cached: N, ran: N, failed: N)`; `--out` copies the outputs (out.zig), `--json` prints
//! one JSON object instead of the lines, `--build-report` writes the runner's build report, and `run` runs the target's `RunInfo` with the
//! arguments after `--`. There is no daemon: each command is one process, and what a build keeps between commands is in the runner's store.

const std = @import("std");
pub const args = @import("args.zig");
pub const request = @import("request.zig");
pub const out = @import("out.zig");
pub const runner = @import("runner");
const Allocator = std.mem.Allocator;

pub const Verb = runner.Verb;
pub const Runner = runner.Runner;

pub const exit_ok: u8 = 0;
/// A target failed or was skipped, a test failed, RULES.toml, a pattern or a label was refused, an output or the report was not written.
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;
/// The runner failed (its store or its farm did not answer): the exit a caller retries, as `job-build`'s 3.
pub const exit_runner: u8 = 3;

/// What runs a program: `run` hands it the command line of the target's `RunInfo` and its arguments, and exits with the program's code.
pub const Spawn = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, argv: []const []const u8) anyerror!u8,
};

/// What a command runs in: an arena, the working directory (RULES.toml at its root), the two output streams, the runner and what runs
/// a program.
pub const Io = struct {
    /// What everything is allocated from; nothing is freed one by one, the caller frees the arena.
    arena: Allocator,
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    runner: runner.Runner,
    spawn: Spawn,
};

const flags_text =
    \\  --tree T             build the captured tree whose SHA-256 digest is T (64 lowercase hexadecimal digits), not the
    \\                       working directory; the local runner refuses it, as it builds the working directory
    \\  --platform LABEL     the target platform (default: the platform RULES.toml's detectors give)
    \\  --config KEY=VALUE   set a config key that RULES.toml declares in [config], VALUE read as the key's type (an int in
    \\                       decimal, a bool true or false, a list its items between commas); a key it does not declare is
    \\                       refused with the keys it declares; the local runner takes the key rerun alone
    \\
;

const many_text =
    \\  --keep-going         go on past a target that failed (the default)
    \\  --no-keep-going      stop at the first pattern with a target that failed; the patterns after it are skipped
    \\
;

const run_flags_text =
    \\  --jobs N             how many target jobs run at once, each its own process above 1 (1 to 1024; default 1)
    \\  --store DIR          the directory the runner keeps its results in (default ~/.cache/buildrules for the local runner)
    \\
;

const report_text =
    \\  --build-report FILE  write the request's build report to FILE: a JSON object with an entry per target, with the field
    \\                       names of Buck2's --build-report where a reader reads them
    \\
;

const labels_text =
    \\A TARGET is a target (`cell//pkg:name`, or `cell//pkg:name[sub]` for one of its sub-targets) or, but for `run`, a pattern of
    \\many (`cell//pkg:`, `cell//pkg/...`), read as Buck2's command line reads it, against the cells of RULES.toml in the working
    \\directory. There is no daemon, so no command to stop one.
    \\
;

pub const build_usage =
    \\usage: buildrules build TARGET... [--tree T] [--platform LABEL] [--config KEY=VALUE]... [--keep-going | --no-keep-going]
    \\                        [--out DIR] [--json] [--jobs N] [--store DIR] [--build-report FILE]
    \\
    \\Builds each TARGET with the runner, in the order given, and prints `Request: ID` (`buildrules log ID` prints the request's
    \\events), a line for each target the patterns name: `hit LABEL` (its result was found), `ran LABEL` (built), `failed LABEL: WHY`,
    \\`skipped LABEL` (not built: an earlier pattern failed and --no-keep-going was given); then the summary line
    \\  Jobs: N (cached: N, ran: N, failed: N)
    \\
++ labels_text ++ "\n" ++ flags_text ++ run_flags_text ++ many_text ++
    \\  --out DIR            copy the outputs to DIR and print `LABEL PATH` for each: one output is copied to DIR itself (a
    \\                       directory's tree into DIR), several each into DIR under its name; `-` writes the one output, a
    \\                       file, to standard output (the lines then go to standard error)
    \\  --json               print one JSON object (success, request, targets, out, jobs) instead of the lines
    \\
++ report_text ++
    \\
    \\Exit codes: 0 every target built or found, 1 a target failed or was skipped, a pattern, a label or RULES.toml was refused, or
    \\an output or the report was not written, 2 usage (a --config key that RULES.toml does not declare included), 3 the runner
    \\failed (retry).
;

pub const test_usage =
    \\usage: buildrules test TARGET... [--tree T] [--platform LABEL] [--config KEY=VALUE]... [--keep-going | --no-keep-going]
    \\                       [--json] [--jobs N] [--store DIR] [--build-report FILE]
    \\
    \\Builds and runs the tests each TARGET selects (a test, the members of a test_suite), in the order given, and prints
    \\`Request: ID`, a line for each target built as `build` does, a line for each test (`pass LABEL`, `fail LABEL: WHY`, `timeout
    \\LABEL: WHY`, `skip LABEL`, `refused LABEL: WHY`), the line `Tests: N (pass: N, fail: N, timeout: N, skip: N, refused: N)` and
    \\the summary line `Jobs: N (cached: N, ran: N, failed: N)`. The config key `rerun`, when RULES.toml declares it, runs every test
    \\again under a new value (--config rerun=VALUE).
    \\
++ labels_text ++ "\n" ++ flags_text ++ run_flags_text ++ many_text ++
    \\  --json               print one JSON object (success, request, targets, tests, jobs) instead of the lines
    \\
++ report_text ++
    \\
    \\Exit codes: 0 every test passed or skipped, 1 a target or a test failed, timed out, was refused or skipped, a pattern, a label
    \\or RULES.toml was refused, or the report was not written, 2 usage, 3 the runner failed (retry).
;

pub const run_usage =
    \\usage: buildrules run TARGET [--tree T] [--platform LABEL] [--config KEY=VALUE]... [--jobs N] [--store DIR]
    \\                       [--build-report FILE] [-- ARGS...]
    \\
    \\Builds TARGET, then runs the command line of its RunInfo, its artifacts at the paths the runner put them, with ARGS after it,
    \\verbatim, in the working directory. `Request: ID`, the target's line and the summary line `Jobs: N (cached: N, ran: N, failed:
    \\N)` go to standard error; standard output is the program's.
    \\
++ labels_text ++ "\n" ++ flags_text ++ run_flags_text ++ report_text ++
    \\
    \\Exit codes: the program's; before it runs, 1 the target failed or has no RunInfo, a label or RULES.toml was refused, or the
    \\report was not written, 2 usage, 3 the runner failed (retry).
;

/// The verb `cmd` names, or null.
pub fn verbOf(cmd: []const u8) ?Verb {
    return std.meta.stringToEnum(Verb, cmd);
}

pub fn usageText(verb: Verb) []const u8 {
    return switch (verb) {
        .build => build_usage,
        .@"test" => test_usage,
        .run => run_usage,
    };
}

/// The runner of a `buildrules` that has none to build with: each call fails with `error.NoRunner`, which a command reports and exits 1.
pub fn noRunner() runner.Runner {
    return .{ .ctx = &none_ctx, .vtable = &none_vtable };
}

var none_ctx: u8 = 0;
const none_vtable = runner.Runner.VTable{ .begin = noneBegin, .build = noneBuild, .testPattern = noneTest, .end = noneEnd, .report = noneReport };

fn noneBegin(_: *anyopaque, _: Allocator, _: *const runner.Request) anyerror![]const u8 {
    return error.NoRunner;
}

fn noneBuild(_: *anyopaque, _: Allocator, _: runner.Pattern) anyerror!runner.Batch {
    return error.NoRunner;
}

fn noneTest(_: *anyopaque, _: Allocator, _: runner.Pattern) anyerror!runner.Tested {
    return error.NoRunner;
}

fn noneEnd(_: *anyopaque, _: Allocator) anyerror!void {
    return error.NoRunner;
}

fn noneReport(_: *anyopaque, _: Allocator) anyerror![]const u8 {
    return error.NoRunner;
}

/// Runs `verb` with `argv`, the arguments after it; returns the exit code.
pub fn run(io: Io, verb: Verb, argv: []const []const u8) u8 {
    return runIn(io.arena, io, verb, argv) catch tell(io, verb, exit_fail, "out of memory", .{});
}

const Error = error{OutOfMemory};

fn runIn(a: Allocator, io: Io, verb: Verb, argv: []const []const u8) Error!u8 {
    var refusal: args.Refusal = .{};
    const parsed = args.parse(a, verb, argv, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Usage => return usage(io, verb, refusal.message),
    };
    const text = io.dir.readFileAlloc(a, "RULES.toml", 64 << 20) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return tell(io, verb, exit_fail, "cannot read RULES.toml in the working directory: {s}", .{@errorName(e)}),
    };
    var fault: request.Fault = .{};
    const resolved = request.resolve(a, &parsed, text, &fault) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return if (fault.usage) usage(io, verb, fault.message) else tell(io, verb, exit_fail, "{s}", .{fault.message}),
    };
    const id = io.runner.begin(a, &resolved.request) catch |e| return failed(io, verb, e);
    var r: Results = .{};
    if (try gather(a, io, verb, resolved, &r)) |code| return code;
    io.runner.end(a) catch |e| return try failed(io, verb, e);
    var code: u8 = if (r.ok) exit_ok else exit_fail;
    var copies: []const out.Copy = &.{};
    if (parsed.out) |dest| {
        if (r.ok) {
            if (try copyOut(a, io, dest, r.targets.items)) |c| copies = c else code = exit_fail;
        }
    }
    if (parsed.report) |path| code = @max(code, try writeReport(a, io, verb, path));
    // `run`'s standard output is the program's, and `--out -`'s the output's bytes: their lines go to standard error.
    const quiet = verb == .run or (parsed.out != null and std.mem.eql(u8, parsed.out.?, "-"));
    try print(a, if (quiet) io.err else io.out, parsed.json, id, &r, copies, verb, code);
    if (verb != .run or code != exit_ok) return code;
    return runProgram(a, io, &parsed, r.targets.items);
}

/// What the patterns gave: their targets and tests, the jobs the runner ran, and whether every one succeeded.
const Results = struct {
    targets: std.ArrayList(runner.Built) = .empty,
    tests: std.ArrayList(runner.TestResult) = .empty,
    jobs: runner.Summary = .{},
    ok: bool = true,
};

/// Hands each pattern to the runner, in order; once a pattern failed and the request does not keep going, the patterns after it are
/// skipped. Returns the exit code when the runner failed, null otherwise.
fn gather(a: Allocator, io: Io, verb: Verb, resolved: request.Resolved, r: *Results) Error!?u8 {
    var stopped = false;
    for (resolved.patterns) |p| {
        if (stopped) {
            try r.targets.append(a, .{ .label = try p.text(a), .status = .skipped });
            continue;
        }
        var batch: runner.Batch = undefined;
        var good = false;
        if (verb == .@"test") {
            const tested = io.runner.testPattern(a, p) catch |e| return try failed(io, verb, e);
            try r.tests.appendSlice(a, tested.tests);
            batch = tested.batch;
            good = tested.ok();
        } else {
            batch = io.runner.build(a, p) catch |e| return try failed(io, verb, e);
            good = batch.ok();
        }
        try r.targets.appendSlice(a, batch.targets);
        r.jobs = runner.add(r.jobs, batch.jobs);
        if (!good) {
            r.ok = false;
            stopped = !resolved.request.keep_going;
        }
    }
    return null;
}

/// The exit of an error of the runner: out of memory is the command's; a runner that is none says so (exit 1); any other is the
/// runner's own failure (exit 3, retry).
fn failed(io: Io, verb: Verb, e: anyerror) Error!u8 {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    if (e == error.NoRunner) return tell(io, verb, exit_fail, "this buildrules has no runner to build with", .{});
    return tell(io, verb, exit_runner, "the runner failed ({s})", .{@errorName(e)});
}

/// Copies the outputs of `targets` to `dest` (out.zig); returns what was copied, or null when the copy was refused or failed (said on
/// the error stream). With `-`, the output's bytes go to standard output and nothing is listed as copied.
fn copyOut(a: Allocator, io: Io, dest: []const u8, targets: []const runner.Built) Error!?[]const out.Copy {
    var items: std.ArrayList(out.Item) = .empty;
    for (targets) |t| for (t.outputs) |o| try items.append(a, .{ .label = t.label, .path = o.path });
    var message: []const u8 = "";
    const copies = out.plan(a, dest, items.items, &message) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return silent(tell(io, .build, exit_fail, "{s}", .{message})),
    };
    if (std.mem.eql(u8, dest, "-")) {
        const bytes = io.dir.readFileAlloc(a, copies[0].from, std.math.maxInt(usize)) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return silent(tell(io, .build, exit_fail, "--out -: cannot read {s}: {s}", .{ copies[0].from, @errorName(e) })),
        };
        io.out.writeAll(bytes) catch return silent(tell(io, .build, exit_fail, "--out -: cannot write standard output", .{}));
        return &.{};
    }
    for (copies) |c| out.copy(a, io.dir, c.from, c.to) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return silent(tell(io, .build, exit_fail, "--out: cannot copy {s} to {s}: {s}", .{ c.from, c.to, @errorName(e) })),
    };
    return copies;
}

fn silent(_: u8) ?[]const out.Copy {
    return null;
}

/// Writes the runner's build report to `path`; returns the exit code (0 written).
fn writeReport(a: Allocator, io: Io, verb: Verb, path: []const u8) Error!u8 {
    const text = io.runner.report(a) catch |e| return failed(io, verb, e);
    io.dir.writeFile(.{ .sub_path = path, .data = text }) catch |e| return tell(io, verb, exit_fail, "cannot write the build report {s}: {s}", .{ path, @errorName(e) });
    return exit_ok;
}

/// Runs the `RunInfo` of the one target `run` built, with the arguments after `--`; returns the program's exit code.
fn runProgram(a: Allocator, io: Io, parsed: *const args.Args, targets: []const runner.Built) Error!u8 {
    if (targets.len != 1) return tell(io, .run, exit_fail, "{s} is {d} targets, and run runs one", .{ parsed.patterns[0], targets.len });
    const t = targets[0];
    const command = t.run orelse return tell(io, .run, exit_fail, "{s} has no RunInfo to run", .{t.label});
    if (command.len == 0) return tell(io, .run, exit_fail, "the RunInfo of {s} is an empty command line", .{t.label});
    const argv = try std.mem.concat(a, []const u8, &.{ command, parsed.args });
    return io.spawn.call(io.spawn.ctx, argv) catch |e| tell(io, .run, exit_fail, "cannot run {s}: {s}", .{ argv[0], @errorName(e) });
}

/// Prints what the request gave to `w`: the lines, or with `json` one JSON object.
fn print(a: Allocator, w: *std.Io.Writer, json: bool, id: []const u8, r: *const Results, copies: []const out.Copy, verb: Verb, code: u8) Error!void {
    if (json) return printJson(a, w, id, r, copies, verb, code);
    line(w, "Request: {s}", .{id});
    for (r.targets.items) |t| status(w, @tagName(t.status), t.label, t.message);
    for (copies) |c| line(w, "{s} {s}", .{ c.label, c.to });
    if (verb == .@"test") {
        var counts = [_]usize{0} ** @typeInfo(runner.TestStatus).@"enum".fields.len;
        for (r.tests.items) |x| {
            counts[@intFromEnum(x.status)] += 1;
            status(w, @tagName(x.status), x.label, x.message);
        }
        line(w, "Tests: {d} (pass: {d}, fail: {d}, timeout: {d}, skip: {d}, refused: {d})", .{ r.tests.items.len, counts[0], counts[1], counts[2], counts[3], counts[4] });
    }
    line(w, "{s}", .{try r.jobs.line(a)});
}

fn status(w: *std.Io.Writer, tag: []const u8, label: []const u8, message: []const u8) void {
    line(w, "{s} {s}{s}{s}", .{ tag, label, if (message.len == 0) "" else ": ", message });
}

const JsonTarget = struct { label: []const u8, status: []const u8, outputs: []const []const u8, message: ?[]const u8 };
const JsonTest = struct { label: []const u8, status: []const u8, message: ?[]const u8 };
const JsonCopy = struct { label: []const u8, path: []const u8 };
const JsonDoc = struct {
    success: bool,
    request: []const u8,
    targets: []const JsonTarget,
    tests: ?[]const JsonTest,
    out: ?[]const JsonCopy,
    jobs: runner.Summary,
};

fn printJson(a: Allocator, w: *std.Io.Writer, id: []const u8, r: *const Results, copies: []const out.Copy, verb: Verb, code: u8) Error!void {
    const targets = try a.alloc(JsonTarget, r.targets.items.len);
    for (r.targets.items, targets) |t, *j| {
        const paths = try a.alloc([]const u8, t.outputs.len);
        for (t.outputs, paths) |o, *p| p.* = o.path;
        j.* = .{ .label = t.label, .status = @tagName(t.status), .outputs = paths, .message = orNull(t.message) };
    }
    const tests = try a.alloc(JsonTest, r.tests.items.len);
    for (r.tests.items, tests) |x, *j| j.* = .{ .label = x.label, .status = @tagName(x.status), .message = orNull(x.message) };
    const copied = try a.alloc(JsonCopy, copies.len);
    for (copies, copied) |c, *j| j.* = .{ .label = c.label, .path = c.to };
    const doc: JsonDoc = .{
        .success = code == exit_ok,
        .request = id,
        .targets = targets,
        .tests = if (verb == .@"test") tests else null,
        .out = if (copies.len == 0) null else copied,
        .jobs = r.jobs,
    };
    line(w, "{s}", .{try std.json.Stringify.valueAlloc(a, doc, .{ .whitespace = .indent_2, .emit_null_optional_fields = false })});
}

fn orNull(s: []const u8) ?[]const u8 {
    return if (s.len == 0) null else s;
}

fn line(w: *std.Io.Writer, comptime fmt: []const u8, values: anytype) void {
    w.print(fmt ++ "\n", values) catch {};
}

/// Prints `buildrules: VERB: message` to the error stream; returns `code`.
fn tell(io: Io, verb: Verb, code: u8, comptime fmt: []const u8, values: anytype) u8 {
    io.err.print("buildrules: {s}: " ++ fmt ++ "\n", .{@tagName(verb)} ++ values) catch {};
    return code;
}

/// Prints the usage error and the verb's usage; returns 2.
fn usage(io: Io, verb: Verb, message: []const u8) u8 {
    io.err.print("buildrules: {s}: {s}\n{s}\n", .{ @tagName(verb), message, usageText(verb) }) catch {};
    return exit_usage;
}
