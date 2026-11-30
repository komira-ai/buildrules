//! `farm run`: runs one buck2 command on the farm, and runs it once more after a cut connection to the farm, once the farm answers again.
//!
//!     farm run --config <buckconfig> --log <file> --summary <file> [--wait-minutes N] -- <buck2> <subcommand> [args...]
//!
//! It runs the command with its stdout and stderr copied to this program's stdout (the job log) and to `--log` as they arrive, as `2>&1 | tee`
//! would. Then:
//!   * a run that exits 0 passes only when every action ran on the farm or came from its cache (remote.zig, `local: 0`): a runner that lost
//!     the farm's configuration must not turn green by building on itself;
//!   * a failed run of `build`, `test` or `bxl` whose every failure is a cut connection to the farm (classify.zig) runs once more, after the
//!     farm answers on the port `engine_address` of `--config` names (wait.zig: probed every 5 seconds for `--wait-minutes`, 20 by default).
//!     The first log is kept beside `--log` as `<name>.first.log`, and one line goes to `--summary` (the job summary) saying the command ran
//!     again after a cut connection and how long it waited for the farm. When the farm does not answer within the wait, the step fails
//!     saying so. The second run is final: when it is cut too, the step fails saying that; there is never a third run;
//!   * anything else is final, and says why: a failure that is not a cut (a log that mixes one real failure with any number of cuts), a run
//!     ended by a signal, a run that also ran an action on the runner, or a subcommand other than build, test or bxl. Nothing else is ever run
//!     twice, so a publish or an upload cut half way stays a failed step.
//! The exit code is buck2's own, of the last run; 1 for a passing run that is not all on the farm or a cut run whose farm did not answer; 2
//! for a wrong command line or a log that cannot be written or read.
const std = @import("std");
const classify = @import("classify.zig");
const remote = @import("remote.zig");
const wait = @import("wait.zig");
const connect = @import("connect.zig");
const args_mod = @import("args.zig");
const say_mod = @import("say.zig");
const say = say_mod.say;

pub const usage = "usage: farm run --config <buckconfig> --log <file> --summary <file> [--wait-minutes N] -- <buck2> <subcommand> [args...]\n";

/// How a run ended.
pub const End = union(enum) {
    exited: u8,
    signal: u32,
};

/// What runs the command and writes its log: the real one is `runTee`, the tests' play recorded output.
pub const Runner = struct {
    ctx: *anyopaque,
    run_fn: *const fn (ctx: *anyopaque, a: std.mem.Allocator, argv: []const []const u8, log: []const u8) anyerror!End,

    fn run(self: Runner, a: std.mem.Allocator, argv: []const []const u8, log: []const u8) !End {
        return self.run_fn(self.ctx, a, argv, log);
    }
};

/// Runs `argv` with stdout and stderr read as they arrive, each chunk copied to fd 1 and to a new file at `log`, and waits for it.
pub fn runTee(_: *anyopaque, a: std.mem.Allocator, argv: []const []const u8, log: []const u8) !End {
    const file = try std.fs.cwd().createFile(log, .{});
    defer file.close();
    var child = std.process.Child.init(argv, a);
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    try child.spawn();

    var poller = std.Io.poll(a, enum { stdout, stderr }, .{ .stdout = child.stdout.?, .stderr = child.stderr.? });
    defer poller.deinit();
    var copy = Copy{ .file = file };
    while (copy.more(poller.poll())) {
        copy.tee(poller.reader(.stdout));
        copy.tee(poller.reader(.stderr));
    }
    copy.tee(poller.reader(.stdout));
    copy.tee(poller.reader(.stderr));
    return copy.end(&child);
}

/// The copy of a running command's output to the job log and its log file. A failed write to the job log (a closed stdout) does not stop the
/// run or its log; a failed poll or write to the log file fails the run. Each step takes the result of its system call as a value, so a test
/// gives it the failures a test host never produces.
pub const Copy = struct {
    file: std.fs.File,
    /// The first failure of a poll or of a write to the log file.
    failed: ?anyerror = null,

    /// Whether to poll again, after a poll that returned `polled`.
    pub fn more(c: *Copy, polled: anyerror!bool) bool {
        return polled catch |e| {
            c.keep(e);
            return false;
        };
    }

    /// What `r` holds, copied to fd 1 and to the log file, then dropped.
    pub fn tee(c: *Copy, r: *std.Io.Reader) void {
        const chunk = r.buffered();
        if (chunk.len == 0) return;
        _ = say_mod.succeeded(std.fs.File.stdout().writeAll(chunk));
        c.keep(c.file.writeAll(chunk));
        r.toss(chunk.len);
    }

    /// Notes the failure `r` holds, unless one came first.
    pub fn keep(c: *Copy, r: anyerror!void) void {
        r catch |e| {
            if (c.failed == null) c.failed = e;
        };
    }

    /// How the run ended: the child's end, or the first failure (after the child is stopped).
    pub fn end(c: *const Copy, child: *std.process.Child) !End {
        if (c.failed) |e| {
            stopped(child.kill());
            return e;
        }
        return ended(child.wait());
    }
};

/// Drops the end of a child that was stopped because its output could not be copied: the copy's failure is what the run reports.
pub fn stopped(killed: anyerror!std.process.Child.Term) void {
    if (killed) |_| {} else |_| {}
}

/// The end of a child, from what waiting for it returned.
pub fn ended(waited: anyerror!std.process.Child.Term) !End {
    return endOf(try waited);
}

/// How a child's end reads here: its exit code, or the signal (or status) that ended it.
pub fn endOf(term: std.process.Child.Term) End {
    return switch (term) {
        .Exited => |c| .{ .exited = c },
        .Signal, .Stopped, .Unknown => |s| .{ .signal = s },
    };
}

/// `<dir>/<name>.first.log` for `<dir>/<name>.log` (`<log>.first` for a name without `.log`).
pub fn firstLogPath(a: std.mem.Allocator, log: []const u8) ![]u8 {
    if (std.mem.endsWith(u8, log, ".log")) return std.fmt.allocPrint(a, "{s}.first.log", .{log[0 .. log.len - 4]});
    return std.fmt.allocPrint(a, "{s}.first", .{log});
}

/// The exit code for a run that ended as `end`: buck2's own, or 128 plus the signal.
fn exitCode(end: End) u8 {
    return switch (end) {
        .exited => |c| c,
        .signal => |s| @truncate(128 +% s),
    };
}

const Options = struct {
    config: []const u8,
    log: []const u8,
    summary: []const u8,
    wait_ms: u64,
    command: []const []const u8,
};

const flags = [_][]const u8{ "config", "log", "summary", "wait-minutes" };

/// The options of `args`, or null after the reason and the usage are on `w`.
fn parse(args: []const []const u8, w: *std.Io.Writer) ?Options {
    const o = options(args, w);
    if (o == null) say(w, &.{usage});
    return o;
}

fn options(args: []const []const u8, w: *std.Io.Writer) ?Options {
    const dash = for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--")) break i;
    } else {
        say(w, &.{"farm run: no `--` before the command\n"});
        return null;
    };
    const command = args[dash + 1 ..];
    // The command is a program and its buck2 subcommand at least.
    if (command.len < 2) {
        say(w, &.{"farm run: the command after `--` is a buck2 and its subcommand at least\n"});
        return null;
    }
    var got = args_mod.Flags(flags.len).init(&flags);
    if (!got.parse(args[0..dash], w)) return null;
    for ([_][]const u8{ "config", "log", "summary" }) |name| {
        if ((got.get(name) orelse "").len == 0) {
            say(w, &.{ "farm run: --", name, " is required\n" });
            return null;
        }
    }
    const wait_ms = args_mod.waitMs(got.get("wait-minutes"), "farm run", w) orelse return null;
    return .{ .config = got.get("config").?, .log = got.get("log").?, .summary = got.get("summary").?, .wait_ms = wait_ms, .command = command };
}

/// Reads the log a run wrote, or null after the reason is on `w`.
fn readLog(a: std.mem.Allocator, path: []const u8, w: *std.Io.Writer) ?[]u8 {
    return std.fs.cwd().readFileAlloc(a, path, max_log_bytes) catch |e| {
        say(w, &.{ "farm run: cannot read ", path, ": ", @errorName(e), "\n" });
        return null;
    };
}

/// The largest log read. A log over it is refused unread, never truncated: a verdict on part of a log would pass a run it had not seen.
pub const max_log_bytes: usize = 2048 * 1024 * 1024;

/// The end of a run that exited 0: 0 when it was all on the farm, 1 (and why) when not, 2 when its log cannot be read.
fn passed(a: std.mem.Allocator, log_path: []const u8, w: *std.Io.Writer) u8 {
    const log = readLog(a, log_path, w) orelse return 2;
    defer a.free(log);
    const v = remote.verdict(log);
    if (v == .ok) return 0;
    var n: [20]u8 = undefined;
    const d = remote.describe(v, &n);
    say(w, &.{ "farm run: FAILED: buck2 passed, but ", d[0], d[1], d[2], d[3], d[4], "\n" });
    return 1;
}

/// `farm run <args>`: the header says what it does. `out` is the job log (stdout); `w` gets the verdicts and errors (stderr).
pub fn main(a: std.mem.Allocator, args: []const []const u8, runner: Runner, waiter: connect.Waiter, out: *std.Io.Writer, w: *std.Io.Writer) !u8 {
    const p = parse(args, w) orelse return 2;

    // Read before the build: a run cut while the farm is gone must know where to wait for it.
    const cfg = std.fs.cwd().readFileAlloc(a, p.config, 1 << 20) catch |e| {
        say(w, &.{ "farm run: cannot read the farm's buckconfig ", p.config, ": ", @errorName(e), "\n" });
        return 2;
    };
    defer a.free(cfg);
    const target = wait.hostPort(wait.engineAddress(cfg) orelse "") orelse {
        say(w, &.{ "farm run: ", p.config, " names no engine_address with a host and port: there is no farm to build on\n" });
        return 2;
    };

    var n: [20]u8 = undefined;
    const first = runner.run(a, p.command, p.log) catch |e| {
        say(w, &.{ "farm run: cannot run the command or write ", p.log, ": ", @errorName(e), "\n" });
        return 2;
    };
    switch (first) {
        .exited => |c| if (c == 0) return passed(a, p.log, w),
        .signal => |s| {
            say(w, &.{ "farm run: not run again: buck2 was ended by signal ", say_mod.num(&n, s), "\n" });
            return exitCode(first);
        },
    }
    const subcommand = p.command[1];
    if (!classify.retriable(subcommand)) {
        say(w, &.{ "farm run: not run again: `", subcommand, "` is not build, test or bxl\n" });
        return exitCode(first);
    }
    const log1 = readLog(a, p.log, w) orelse return 2;
    defer a.free(log1);
    const v1 = try classify.classify(a, log1);
    if (v1 != .cut) {
        const d = classify.describe(v1, &n);
        say(w, &.{ "farm run: not run again: ", d[0], d[1], d[2], "\n" });
        return exitCode(first);
    }
    const local1 = remote.localActions(log1);
    if (local1 != 0) {
        const local = say_mod.num(&n, local1);
        say(w, &.{ "farm run: not run again: the cut run also ran ", local, " action(s) on this runner (`local: ", local, "`); a farm build runs every action on the farm\n" });
        return exitCode(first);
    }
    const first_log = try firstLogPath(a, p.log);
    defer a.free(first_log);
    std.fs.cwd().rename(p.log, first_log) catch |e| {
        say(w, &.{ "farm run: cannot keep the first log as ", first_log, ": ", @errorName(e), "\n" });
        return 2;
    };
    const blocks = say_mod.num(&n, v1.cut);
    say(out, &.{ "farm run: the connection to the farm was cut (", blocks, " failed block(s), each buck2's `RE channel error`); waiting for the farm to answer before running `", subcommand, "` again\n" });

    var took: [32]u8 = undefined;
    const waited = try waiter.untilAnswers(target, p.wait_ms, out);
    const note = try switch (waited) {
        .gave_up => |spent| std.mem.concat(a, u8, &.{ "farm run: `", subcommand, "` was cut by a lost connection to the farm (", blocks, " failed block(s)), and the farm did not answer within a wait of ", wait.duration(&took, spent), ": not run again; the run's log is ", std.fs.path.basename(first_log), "\n" }),
        .answered => |spent| std.mem.concat(a, u8, &.{ "farm run: `", subcommand, "` ran again after a cut connection to the farm (buck2's `RE channel error` in each of ", blocks, " failed block(s)), once the farm answered after a wait of ", wait.duration(&took, spent), "; the first run's log is ", std.fs.path.basename(first_log), "\n" }),
    };
    defer a.free(note);
    connect.appendLine(p.summary, note) catch |e| {
        say(w, &.{ "farm run: cannot write the job summary ", p.summary, ": ", @errorName(e), "\n" });
        return 2;
    };
    say(w, &.{note});
    if (waited == .gave_up) {
        say(w, &.{"farm run: FAILED: the farm did not answer again\n"});
        return exitCode(first);
    }

    const second = runner.run(a, p.command, p.log) catch |e| {
        say(w, &.{ "farm run: cannot run the command again or write ", p.log, ": ", @errorName(e), "\n" });
        return 2;
    };
    switch (second) {
        .exited => |c| if (c == 0) {
            const code = passed(a, p.log, w);
            if (code == 0) say(w, &.{"farm run: the second run passed\n"});
            return code;
        },
        .signal => |s| {
            say(w, &.{ "farm run: FAILED: the second run was ended by signal ", say_mod.num(&n, s), "\n" });
            return exitCode(second);
        },
    }
    const log2 = readLog(a, p.log, w) orelse return 2;
    defer a.free(log2);
    const v2 = try classify.classify(a, log2);
    if (v2 == .cut) {
        say(w, &.{"farm run: FAILED: the second run was cut too: the connection to the farm was cut again (buck2's `RE channel error`); not run a third time\n"});
    } else {
        const d = classify.describe(v2, &n);
        say(w, &.{ "farm run: FAILED: the second run failed: ", d[0], d[1], d[2], "\n" });
    }
    return exitCode(second);
}
