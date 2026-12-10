// SPDX-License-Identifier: Apache-2.0
//! How a call runs: the repository's own command line, started once for each call, so the server never holds a credential (the
//! command reads its own, as it does in a terminal).
//!
//! The command line is `EXE ARG... <the tool's argv> --request -`, and `--json` after it when the tool's argv is the `call` form
//! (`call <package>.<Service>/<Method>`, protodoc's `--cli-style call`), whose command prints JSON only when asked: EXE is `--call`,
//! looked up in PATH when it holds no `/` (`find`), and each ARG a `--call-arg`. Its environment is `HOME` alone (the HOME protomcp was
//! started with; nothing when it had none): no PATH, no token, nothing else of protomcp's own. The arguments, as one JSON object and a
//! newline, are written to its stdin, which is then closed; its stderr is protomcp's own (the client's log); its stdout is read.
//!
//! It runs in a process group of its own, so what it starts is stopped with it. It is stopped:
//!
//! - when it prints more than `max_output_bytes` on stdout: SIGKILL at once, and nothing it printed is returned (`over_cap`), so a reply
//!   never holds part of a JSON document;
//! - when it runs past `timeout_ms`: SIGTERM, then SIGKILL `grace_ms` later if it is still running (`timed_out`);
//! - when the call is cancelled (`stop` set): the same SIGTERM, then SIGKILL (`cancelled`).
//!
//! After each, and after it exits on its own, the rest of its process group gets SIGKILL. It is waited for before `run` returns.
//!
//! What it gives (`reply`): exit 0 with one JSON object on stdout is a success, whose text is that object as printed (white space
//! around it taken off) and whose structured content is the object. Anything else is `isError: true` with a fixed text for each
//! outcome and each exit status, never the command's own output: exit 0 without one JSON object, each exit status of the table below,
//! a signal, the time limit, the output cap, and a command that could not be started. Exit status 9, which the job scheduler's `js`
//! gives when it sent the request and read no answer, also marks the reply unconfirmed.

const std = @import("std");
const posix = std.posix;
const catalog = @import("catalog.zig");
const server = @import("server.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// How long a command has after SIGTERM before SIGKILL.
pub const default_grace_ms: u64 = 2000;

/// The longest protomcp waits before it looks again at a call's stop flag and clock.
const slice_ms: u64 = 20;

/// The most of the request written to the command's stdin at once: what a pipe that polls writable takes without blocking.
const write_chunk: usize = 4096;

pub const Settings = struct {
    /// The program: a path (with a `/`), as `find` gives it.
    exe: []const u8,
    /// The `--call-arg` words, put before the tool's argv.
    exe_args: []const []const u8 = &.{},
    /// The HOME the command gets; null gives it an empty environment.
    home: ?[]const u8,
    timeout_ms: u64,
    grace_ms: u64 = default_grace_ms,
    max_output_bytes: usize,
    /// Milliseconds on a monotonic clock, read for the deadline: `now`, or a test's own clock, so a test moves past the deadline on an
    /// event rather than racing it.
    clock: *const fn () u64 = now,
};

/// How a run ended.
pub const Outcome = union(enum) {
    /// It exited with this status; what it printed on stdout.
    exited: struct { code: u8, stdout: []const u8 },
    /// A signal ended it (not one protomcp sent).
    signaled: u32,
    timed_out,
    over_cap,
    cancelled,
    /// It could not be started, or protomcp could not watch it (it was then stopped): the error's name.
    not_started: []const u8,
};

/// The fixed text of each exit status but 0 that the command lines protomcp serves give (hostkeeper's `hkctl`: 1 to 3; the job
/// scheduler's `js`: 1 to 4 and 9); any other status has `other_status`.
pub const status_texts = [_]struct { u8, []const u8 }{
    .{ 1, "protomcp: the call failed (exit status 1): the server could not be reached, failed, or answered with an error the command gives no status of its own" },
    .{ 2, "protomcp: the request was refused (exit status 2): the command or the server found the request wrong; check the arguments against the tool's input schema" },
    .{ 3, "protomcp: the call was refused (exit status 3): the caller may not make it, or the server refused it" },
    .{ 4, "protomcp: the request was refused (exit status 4): the server found the request itself invalid" },
    .{ 9, "protomcp: the call is unconfirmed (exit status 9): the request was sent and no answer was read, so it may have taken effect; read the state before calling again" },
};

/// The text of an exit status that `status_texts` does not hold.
pub const other_status = "protomcp: the call failed (exit status {d})";
pub const not_json_text = "protomcp: the command exited 0 and did not print one JSON object";
pub const signaled_text = "protomcp: the command was ended by signal {d}; the call may have taken effect";
pub const timed_out_text = "protomcp: the call ran past its time limit (--timeout-secs) and was stopped; it may have taken effect";
pub const over_cap_text = "protomcp: the call printed more than {d} bytes (--max-output-bytes) and was stopped; none of its output is returned, and it may have taken effect";
pub const cancelled_text = "protomcp: the call was cancelled";
pub const not_started_text = "protomcp: the command could not be run ({s})";

/// The exit status whose reply is marked unconfirmed.
pub const unconfirmed_status: u8 = 9;

/// The command line of a call of `tool`.
pub fn argv(a: Allocator, s: *const Settings, tool: *const catalog.Tool) Allocator.Error![]const []const u8 {
    const call_form = tool.argv.len == 2 and std.mem.eql(u8, tool.argv[0], "call");
    const tail: []const []const u8 = if (call_form) &.{ "--request", "-", "--json" } else &.{ "--request", "-" };
    return std.mem.concat(a, []const u8, &.{ &.{s.exe}, s.exe_args, tool.argv, tail });
}

/// The program `--call` names, read relative to `cwd`: `exe` itself when it holds a `/`, else the first `<dir>/exe` of a directory of
/// `path` (protomcp's own PATH; an empty entry is the working directory, and no PATH at all is no directory); either only when it is a
/// file someone may execute, and null when there is none.
pub fn find(a: Allocator, cwd: std.fs.Dir, exe: []const u8, path: ?[]const u8) Allocator.Error!?[]const u8 {
    if (std.mem.indexOfScalar(u8, exe, '/') != null) return if (runnable(cwd, exe)) exe else null;
    var dirs = std.mem.splitScalar(u8, path orelse return null, ':');
    while (dirs.next()) |dir| {
        const candidate = try std.fs.path.join(a, &.{ if (dir.len == 0) "." else dir, exe });
        if (runnable(cwd, candidate)) return candidate;
    }
    return null;
}

fn runnable(cwd: std.fs.Dir, file: []const u8) bool {
    const st = cwd.statFile(file) catch return false;
    return st.kind == .file and st.mode & 0o111 != 0;
}

/// The runner of `serve`: each call runs its command line (`run`) and gives its reply (`reply`).
pub const Exec = struct {
    settings: Settings,

    pub fn runner(self: *Exec) server.Runner {
        return .{ .ptr = self, .callFn = call };
    }

    fn call(ptr: *anyopaque, a: Allocator, tool: *const catalog.Tool, arguments: Value, stop: *const server.Stop) Allocator.Error!server.Reply {
        const self: *Exec = @ptrCast(@alignCast(ptr));
        const input = try std.fmt.allocPrint(a, "{f}\n", .{std.json.fmt(arguments, .{})});
        return reply(a, &self.settings, try run(a, &self.settings, try argv(a, &self.settings, tool), input, stop));
    }
};

/// The reply of a run that ended as `outcome`.
pub fn reply(a: Allocator, s: *const Settings, outcome: Outcome) Allocator.Error!server.Reply {
    return switch (outcome) {
        .exited => |e| if (e.code == 0) success(a, e.stdout) else .{
            .text = try statusText(a, e.code),
            .is_error = true,
            .unconfirmed = e.code == unconfirmed_status,
        },
        .signaled => |n| .{ .text = try std.fmt.allocPrint(a, signaled_text, .{n}), .is_error = true },
        .timed_out => .{ .text = timed_out_text, .is_error = true },
        .over_cap => .{ .text = try std.fmt.allocPrint(a, over_cap_text, .{s.max_output_bytes}), .is_error = true },
        .cancelled => .{ .text = cancelled_text, .is_error = true },
        .not_started => |why| .{ .text = try std.fmt.allocPrint(a, not_started_text, .{why}), .is_error = true },
    };
}

/// The fixed text of exit status `code` (not 0).
pub fn statusText(a: Allocator, code: u8) Allocator.Error![]const u8 {
    for (status_texts) |row| if (row[0] == code) return row[1];
    return std.fmt.allocPrint(a, other_status, .{code});
}

fn success(a: Allocator, stdout: []const u8) Allocator.Error!server.Reply {
    const value = rpc.parseValue(a, stdout) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotJson => return .{ .text = not_json_text, .is_error = true },
    };
    if (value != .object) return .{ .text = not_json_text, .is_error = true };
    return .{ .text = std.mem.trim(u8, stdout, " \t\r\n"), .structured = value };
}

fn notStarted(e: anyerror) Allocator.Error!Outcome {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return .{ .not_started = @errorName(e) };
}

/// Milliseconds on the monotonic clock, for the deadline of one run. Linux and macOS always have that clock, so the call's result is
/// not checked.
pub fn now() u64 {
    var ts: posix.timespec = .{ .sec = 0, .nsec = 0 };
    _ = posix.system.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1000 + @as(u64, @intCast(ts.nsec)) / std.time.ns_per_ms;
}

/// Runs `cmd` with `input` on its stdin and returns how it ended, once it has been waited for.
pub fn run(a: Allocator, s: *const Settings, cmd: []const []const u8, input: []const u8, stop: *const server.Stop) Allocator.Error!Outcome {
    var env = std.process.EnvMap.init(a);
    if (s.home) |home| try env.put("HOME", home);
    var child = std.process.Child.init(cmd, a);
    child.env_map = &env;
    child.stdin_behavior = .Pipe;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Inherit;
    child.pgid = 0;
    child.spawn() catch |e| return notStarted(e);
    var p: Process = .{ .pid = child.id, .stdin = child.stdin.?.handle, .stdout = child.stdout.?.handle, .grace_ms = s.grace_ms };
    defer p.close();
    // memory failing once it runs: it is stopped and waited for before the error is returned
    errdefer _ = p.kill(.cancelled);
    child.waitForSpawn() catch |e| {
        p.reap();
        // what the child reports from before its exec: never memory, which only the parent allocates
        return .{ .not_started = @errorName(e) };
    };
    var out: std.ArrayList(u8) = .empty;
    var pending = input;
    const deadline = s.clock() +| s.timeout_ms;
    while (true) {
        if (stop.load(.acquire)) return p.stopWith(.cancelled);
        const t = s.clock();
        if (t >= deadline) return p.stopWith(.timed_out);
        // the end is its stdout closed and the command ended; while stdout is open, an ended command waits to be reaped
        if (p.stdout == null) {
            p.poke();
            if (p.status != null) break;
        }
        var fds: [2]posix.pollfd = undefined;
        var n: usize = 0;
        if (p.stdin) |fd| {
            fds[n] = .{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 };
            n += 1;
        }
        const out_at = n;
        if (p.stdout) |fd| {
            fds[n] = .{ .fd = fd, .events = posix.POLL.IN, .revents = 0 };
            n += 1;
        }
        // a poll that fails (memory, a signal) is only a slice gone: nothing is ready, and the loop checks the stop flag and the
        // deadline again
        _ = posix.system.poll(&fds, @intCast(n), @intCast(@min(deadline - t, slice_ms)));
        if (p.stdin != null and fds[0].revents != 0) {
            const wrote = posix.write(p.stdin.?, pending[0..@min(pending.len, write_chunk)]) catch pending.len;
            pending = pending[wrote..];
            if (pending.len == 0) p.closeStdin();
        }
        if (p.stdout != null and fds[out_at].revents != 0) {
            var buf: [4096]u8 = undefined;
            const got = posix.read(p.stdout.?, &buf) catch 0;
            if (got == 0) p.closeStdout() else try out.appendSlice(a, buf[0..got]);
            if (out.items.len > s.max_output_bytes) return p.kill(.over_cap);
        }
    }
    p.group(posix.SIG.KILL);
    const status = p.status.?;
    if (posix.W.IFEXITED(status)) return .{ .exited = .{ .code = posix.W.EXITSTATUS(status), .stdout = out.items } };
    // waitpid without WUNTRACED reports an exit or a signal only
    return .{ .signaled = posix.W.TERMSIG(status) };
}

/// A started command: its pid (the leader of its process group), the ends of its pipes still open, and its wait status once reaped.
const Process = struct {
    pid: posix.pid_t,
    stdin: ?posix.fd_t,
    stdout: ?posix.fd_t,
    grace_ms: u64,
    status: ?u32 = null,

    /// Reaps it if it has ended, without waiting.
    fn poke(self: *Process) void {
        const r = posix.waitpid(self.pid, posix.W.NOHANG);
        if (r.pid != 0) self.status = r.status;
    }

    /// Waits for it to end.
    fn reap(self: *Process) void {
        if (self.status == null) self.status = posix.waitpid(self.pid, 0).status;
    }

    /// Sends `sig` to its whole process group; a group with no process left is not an error.
    fn group(self: *Process, sig: u8) void {
        posix.kill(-self.pid, sig) catch {};
    }

    /// SIGKILL to its group, waited for: the outcome `why`.
    fn kill(self: *Process, why: Outcome) Outcome {
        self.group(posix.SIG.KILL);
        self.reap();
        return why;
    }

    /// SIGTERM to its group, then SIGKILL once it has ended or `grace_ms` later: the outcome `why`.
    fn stopWith(self: *Process, why: Outcome) Outcome {
        if (self.status == null) {
            self.group(posix.SIG.TERM);
            // counted in slices, not read from the clock
            var left = self.grace_ms / slice_ms;
            while (true) : (left -|= 1) {
                self.poke();
                if (self.status != null or left == 0) break;
                std.Thread.sleep(slice_ms * std.time.ns_per_ms);
            }
        }
        return self.kill(why);
    }

    fn closeStdin(self: *Process) void {
        if (self.stdin) |fd| posix.close(fd);
        self.stdin = null;
    }

    fn closeStdout(self: *Process) void {
        if (self.stdout) |fd| posix.close(fd);
        self.stdout = null;
    }

    fn close(self: *Process) void {
        self.closeStdin();
        self.closeStdout();
    }
};
