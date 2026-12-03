// SPDX-License-Identifier: Apache-2.0
//! The runner contract: one program run in one block directory, and the class of what happened. `run` starts the program, reads what
//! it prints, ends it at its limits and says what it was:
//!
//! | class            | what happened                                                                                     |
//! |------------------|---------------------------------------------------------------------------------------------------|
//! | `ran`            | it exited, with its status                                                                         |
//! | `hang`           | it ran past `timeout_secs` and was killed; a hang is its own class, never exit 124                 |
//! | `output-too-big` | it printed more than `max_output` bytes (stdout and stderr together) and was killed                 |
//! | `signal`         | a signal other than SIGKILL ended it, with its number                                              |
//! | `oom`            | a SIGKILL `run` did not send ended it: the kernel's out-of-memory killer is what sends one          |
//! | `refused`        | it never started: a pipe or the fork failed, the sandbox could not be made, or the exec failed     |
//!
//! What the program gets: the block directory as its working directory and HOME, an environment of exactly PATH, HOME, LC_ALL=C and
//! NO_COLOR=1, standard input from /dev/null, and its own process group, which is killed whole when it ends. It runs in a user, mount and
//! network namespace of its own: every mount it can see is read-only but the block directory, which is bound on itself and left
//! writable, so it writes nowhere else; and the new network namespace has no interface up, so there is no network. Its uid and gid are
//! its own (mapped to themselves; a caller's 0 is 65534 in the namespace), so the exec drops the namespace's capabilities and it cannot
//! undo the mounts.
//!
//! The child's steps, in order (a failure of any is `refused`, named by its step and error, `unshare: EPERM`): its own process group;
//! the block directory resolved (a chdir to it and getcwd, so that the path the mounts use is the kernel's, without a symbolic link or
//! `..`); the namespaces; `deny` to setgroups, then its uid and gid maps; the mounts made private; the block directory bound on itself; each
//! mount of /proc/self/mountinfo but that bind remounted read-only (keeping the nosuid, nodev and noexec it has, which a namespace may
//! not drop; a mount point that does not resolve, ENOENT or EACCES, is skipped: the program cannot reach it either); /dev/null, the
//! stdout and stderr pipes on 0, 1 and 2; the directory; the exec. The child reports a failure to the parent on a close-on-exec pipe,
//! so the parent learns that the exec happened when that pipe ends empty.
//!
//! Every system call goes through `os`, a value with one method per call that returns the kernel's raw result (os.zig: the kernel;
//! sandbox_test.zig: a fake), so each outcome of each step is driven by the unit tests. Nothing here reads the environment.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// The most a run may print, stdout and stderr together.
pub const max_output: usize = 1 << 20;

pub const Spec = struct {
    /// The program and its arguments; argv[0] is a path (no PATH lookup is made).
    argv: []const []const u8,
    /// The block directory, an absolute path: the working directory, HOME, and the one place the program can write.
    dir: []const u8,
    /// The value of PATH.
    path: []const u8,
    /// Seconds before the run is a hang.
    timeout_secs: u32,
    /// Bytes of stdout and stderr together past which the run is killed.
    max_output: usize = max_output,
};

pub const Class = enum { ran, hang, @"output-too-big", signal, oom, refused };

pub const Result = struct {
    class: Class,
    /// The exit status: class `ran` only.
    exit: ?u8 = null,
    /// The signal that ended it: class `signal` only.
    signal: ?u32 = null,
    /// Why it never started (`exec: ENOENT`): class `refused` only.
    refused: ?[]const u8 = null,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
};

/// A step of the child, as it reports its failure.
pub const Step = enum(u8) { setpgid, resolve, unshare, setgroups, uid_map, gid_map, private, bind, mountinfo, remount, stdin, stdout, stderr, chdir, exec };

/// The namespaces of a run.
pub const namespaces: usize = linux.CLONE.NEWUSER | linux.CLONE.NEWNS | linux.CLONE.NEWNET;

/// The bytes of /proc/self/mountinfo the child reads at most; a longer one is `mountinfo: E2BIG`.
pub const mountinfo_max: usize = 1 << 18;

/// What the child needs, made before the fork so that the child allocates nothing.
pub const Plan = struct {
    argv: [:null]const ?[*:0]const u8,
    envp: [:null]const ?[*:0]const u8,
    dir: [:0]const u8,
    uid_map: []const u8,
    gid_map: []const u8,
    /// The buffer the child reads /proc/self/mountinfo into.
    info: []u8,
    /// The buffer of one mount point, unescaped, and its NUL.
    point: []u8,
    /// The buffer of the block directory as getcwd gives it, and its NUL.
    cwd: []u8,
    /// The write ends of the stdout, stderr and report pipes.
    out: i32 = -1,
    err: i32 = -1,
    report: i32 = -1,
};

fn errOf(rc: usize) linux.E {
    return linux.E.init(rc);
}

fn failed(rc: usize) bool {
    return errOf(rc) != .SUCCESS;
}

/// `E<NAME>` of a raw result, or `E<number>` for a number without a name here.
fn errName(alloc: Allocator, e: linux.E) Allocator.Error![]const u8 {
    if (std.enums.tagName(linux.E, e)) |name| return std.fmt.allocPrint(alloc, "E{s}", .{name});
    return std.fmt.allocPrint(alloc, "E{d}", .{@intFromEnum(e)});
}

fn refusedBy(alloc: Allocator, what: []const u8, e: linux.E) Allocator.Error!Result {
    return .{ .class = .refused, .refused = try std.fmt.allocPrint(alloc, "{s}: {s}", .{ what, try errName(alloc, e) }) };
}

/// The plan of `spec`: argv, the environment of the contract and the maps of the caller's uid and gid.
pub fn plan(alloc: Allocator, os: anytype, spec: Spec) Allocator.Error!Plan {
    const argv = try alloc.allocSentinel(?[*:0]const u8, spec.argv.len, null);
    for (spec.argv, argv) |a, *z| z.* = (try alloc.dupeZ(u8, a)).ptr;
    const env = [_][]const u8{
        try std.mem.concat(alloc, u8, &.{ "HOME=", spec.dir }),
        "LC_ALL=C",
        "NO_COLOR=1",
        try std.mem.concat(alloc, u8, &.{ "PATH=", spec.path }),
    };
    const envp = try alloc.allocSentinel(?[*:0]const u8, env.len, null);
    for (env, envp) |e, *z| z.* = (try alloc.dupeZ(u8, e)).ptr;
    const uid = os.getuid();
    const gid = os.getgid();
    return .{
        .argv = argv,
        .envp = envp,
        .dir = try alloc.dupeZ(u8, spec.dir),
        .uid_map = try std.fmt.allocPrint(alloc, "{d} {d} 1\n", .{ inner(uid), uid }),
        .gid_map = try std.fmt.allocPrint(alloc, "{d} {d} 1\n", .{ inner(gid), gid }),
        .info = try alloc.alloc(u8, mountinfo_max),
        .point = try alloc.alloc(u8, 4097),
        .cwd = try alloc.alloc(u8, 4097),
    };
}

/// A step of the child that failed, and its raw result.
pub const Fail = struct { step: Step, rc: usize };

fn step(s: Step, rc: usize) ?Fail {
    return if (failed(rc)) .{ .step = s, .rc = rc } else null;
}

/// Writes `text` to the file `path` (a file of /proc/self), as one write.
fn writeFile(os: anytype, path: [*:0]const u8, text: []const u8) usize {
    const fd = os.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
    if (failed(fd)) return fd;
    const rc = os.write(@intCast(fd), text);
    _ = os.close(@intCast(fd));
    return rc;
}

/// The bytes of /proc/self/mountinfo in `buf`, or the raw result of the failure (E2BIG when they do not fit).
fn readMountinfo(os: anytype, buf: []u8) union(enum) { text: []const u8, rc: usize } {
    const fd = os.open("/proc/self/mountinfo", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (failed(fd)) return .{ .rc = fd };
    defer _ = os.close(@intCast(fd));
    var n: usize = 0;
    while (true) {
        if (n == buf.len) return .{ .rc = @bitCast(-@as(isize, @intFromEnum(linux.E.@"2BIG"))) };
        const got = os.read(@intCast(fd), buf[n..]);
        if (failed(got)) return .{ .rc = got };
        if (got == 0) return .{ .text = buf[0..n] };
        n += got;
    }
}

/// The mount point of a line of mountinfo (its fifth field, with the octal escapes `\040` and the like undone) in `buf` with a NUL
/// after it, and the per-mount flags of its sixth field that a remount must keep; null for a line without six fields or a mount point
/// that does not fit.
pub fn mountLine(line: []const u8, buf: []u8) ?struct { point: [:0]const u8, keep: u32 } {
    var fields = std.mem.tokenizeScalar(u8, line, ' ');
    for (0..4) |_| _ = fields.next() orelse return null;
    const raw = fields.next() orelse return null;
    const opts = fields.next() orelse return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (n += 1) {
        if (n + 1 >= buf.len) return null;
        const escaped: ?u8 = if (raw[i] == '\\' and i + 3 < raw.len) octal(raw[i + 1 .. i + 4]) else null;
        if (escaped) |c| {
            buf[n] = c;
            i += 4;
        } else {
            buf[n] = raw[i];
            i += 1;
        }
    }
    buf[n] = 0;
    var keep: u32 = 0;
    var it = std.mem.splitScalar(u8, opts, ',');
    while (it.next()) |o| {
        if (std.mem.eql(u8, o, "nosuid")) keep |= linux.MS.NOSUID;
        if (std.mem.eql(u8, o, "nodev")) keep |= linux.MS.NODEV;
        if (std.mem.eql(u8, o, "noexec")) keep |= linux.MS.NOEXEC;
    }
    return .{ .point = buf[0..n :0], .keep = keep };
}

/// The id of the program in its namespace for the caller's `id`: the same, but for 0, which would keep the namespace's capabilities
/// through the exec and let the program undo the mounts; root's program is `nobody` (65534) in its namespace.
fn inner(id: u32) u32 {
    return if (id == 0) 65534 else id;
}

/// The byte of three octal digits, or null.
fn octal(d: []const u8) ?u8 {
    var v: u16 = 0;
    for (d) |c| {
        if (c < '0' or c > '7') return null;
        v = v * 8 + (c - '0');
    }
    return if (v <= 255) @intCast(v) else null;
}

/// Every mount but the block directory's bind (`dir`) made read-only.
fn remountAll(os: anytype, p: *const Plan, dir: []const u8) ?Fail {
    const info = switch (readMountinfo(os, p.info)) {
        .text => |t| t,
        .rc => |rc| return .{ .step = .mountinfo, .rc = rc },
    };
    var lines = std.mem.tokenizeScalar(u8, info, '\n');
    while (lines.next()) |line| {
        const m = mountLine(line, p.point) orelse return .{ .step = .mountinfo, .rc = @bitCast(-@as(isize, @intFromEnum(linux.E.INVAL))) };
        if (std.mem.eql(u8, m.point, dir)) continue;
        const rc = os.mount(null, m.point.ptr, linux.MS.REMOUNT | linux.MS.BIND | linux.MS.RDONLY | m.keep);
        switch (errOf(rc)) {
            .SUCCESS, .NOENT, .ACCES => {},
            else => return .{ .step = .remount, .rc = rc },
        }
    }
    return null;
}

/// The child's steps up to the exec; the first that failed, or null.
fn setUp(os: anytype, p: *const Plan) ?Fail {
    if (step(.setpgid, os.setpgid())) |f| return f;
    if (step(.resolve, os.chdir(p.dir.ptr))) |f| return f;
    const n = os.getcwd(p.cwd);
    if (step(.resolve, n)) |f| return f;
    // getcwd counts the NUL it writes after the path.
    const dir: [:0]const u8 = p.cwd[0 .. n - 1 :0];
    if (step(.unshare, os.unshare(namespaces))) |f| return f;
    if (step(.setgroups, writeFile(os, "/proc/self/setgroups", "deny\n"))) |f| return f;
    if (step(.uid_map, writeFile(os, "/proc/self/uid_map", p.uid_map))) |f| return f;
    if (step(.gid_map, writeFile(os, "/proc/self/gid_map", p.gid_map))) |f| return f;
    if (step(.private, os.mount(null, "/", linux.MS.REC | linux.MS.PRIVATE))) |f| return f;
    if (step(.bind, os.mount(dir.ptr, dir.ptr, linux.MS.BIND))) |f| return f;
    if (remountAll(os, p, dir)) |f| return f;
    const null_fd = os.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (step(.stdin, null_fd)) |f| return f;
    if (step(.stdin, os.dup2(@intCast(null_fd), 0))) |f| return f;
    if (step(.stdout, os.dup2(p.out, 1))) |f| return f;
    if (step(.stderr, os.dup2(p.err, 2))) |f| return f;
    // Again: the directory is a new mount now, and the working directory taken before it is the one under it.
    if (step(.chdir, os.chdir(dir.ptr))) |f| return f;
    return step(.exec, os.execve(p.argv[0].?, p.argv.ptr, p.envp.ptr));
}

/// The child: its steps and the exec. With the kernel it never returns: the exec replaces it, or it reports the failed step on the
/// report pipe (its step, then its error as two bytes) and exits 127.
pub fn child(os: anytype, p: *const Plan) void {
    const f = setUp(os, p) orelse return;
    const e: u16 = @intFromEnum(errOf(f.rc));
    const msg = [3]u8{ @intFromEnum(f.step), @truncate(e), @truncate(e >> 8) };
    _ = os.write(p.report, &msg);
    os.exit(127);
}

const ns_per_ms = std.time.ns_per_ms;

/// The milliseconds from `now` to `deadline`, rounded up, at most what poll takes.
fn msUntil(now: u64, deadline: u64) i32 {
    const ms = (deadline - now + ns_per_ms - 1) / ns_per_ms;
    return @intCast(@min(ms, std.math.maxInt(i32)));
}

fn closePipes(os: anytype, pipes: []const [2]i32) void {
    for (pipes) |p| {
        _ = os.close(p[0]);
        _ = os.close(p[1]);
    }
}

/// Runs `spec` under the contract and gives its class, its status and what it printed. Allocates with `alloc` (an arena).
pub fn run(alloc: Allocator, os: anytype, spec: Spec) Allocator.Error!Result {
    var p = try plan(alloc, os, spec);
    var pipes: [3][2]i32 = undefined;
    for (&pipes, 0..) |*fds, k| {
        const rc = os.pipe(fds);
        if (failed(rc)) {
            closePipes(os, pipes[0..k]);
            return refusedBy(alloc, "pipe", errOf(rc));
        }
    }
    p.out = pipes[0][1];
    p.err = pipes[1][1];
    p.report = pipes[2][1];
    const forked = os.fork();
    if (failed(forked)) {
        closePipes(os, &pipes);
        return refusedBy(alloc, "fork", errOf(forked));
    }
    if (forked == 0) {
        child(os, &p);
        // The kernel's child never comes here: it is the program now, or it exited.
        return .{ .class = .refused, .refused = "the child came back" };
    }
    const pid: i32 = @intCast(forked);
    for (pipes) |fds| _ = os.close(fds[1]);
    defer for (pipes) |fds| {
        _ = os.close(fds[0]);
    };
    var msg: [3]u8 = undefined;
    if (os.read(pipes[2][0], &msg) == 3) {
        var status: u32 = 0;
        _ = os.wait(pid, &status, 0);
        const s = std.enums.fromInt(Step, msg[0]) orelse return .{ .class = .refused, .refused = "the child reported a step it does not have" };
        const e: linux.E = @enumFromInt(@as(u16, msg[1]) | @as(u16, msg[2]) << 8);
        return refusedBy(alloc, @tagName(s), e);
    }
    return watch(alloc, os, spec, pid, .{ pipes[0][0], pipes[1][0] });
}

/// Reads stdout and stderr of `pid` until both end, its limits pass, or it prints too much; then waits for it and gives its class.
fn watch(alloc: Allocator, os: anytype, spec: Spec, pid: i32, fds: [2]i32) Allocator.Error!Result {
    const deadline = os.now() + @as(u64, spec.timeout_secs) * std.time.ns_per_s;
    var bufs: [2]std.ArrayList(u8) = .{ .empty, .empty };
    var open = [2]bool{ true, true };
    var killed: ?Class = null;
    var chunk: [65536]u8 = undefined;
    var total: usize = 0;
    read: while (open[0] or open[1]) {
        const now = os.now();
        if (now >= deadline) {
            killed = .hang;
            break;
        }
        var pfds: [2]linux.pollfd = undefined;
        for (&pfds, fds, open) |*pf, fd, o| pf.* = .{ .fd = if (o) fd else -1, .events = linux.POLL.IN, .revents = 0 };
        if (failed(os.poll(&pfds, msUntil(now, deadline)))) continue;
        for (pfds, 0..) |pf, k| {
            if (!open[k] or pf.revents == 0) continue;
            const n = os.read(fds[k], &chunk);
            if (failed(n) or n == 0) {
                open[k] = false;
                continue;
            }
            const room = spec.max_output - total;
            try bufs[k].appendSlice(alloc, chunk[0..@min(n, room)]);
            total += n;
            if (total > spec.max_output) {
                killed = .@"output-too-big";
                break :read;
            }
        }
    }
    var status: u32 = 0;
    while (killed == null) {
        const r = os.wait(pid, &status, linux.W.NOHANG);
        if (failed(r)) {
            // It may still run: its group goes, as after any end.
            _ = os.kill(-pid, linux.SIG.KILL);
            return refusedBy(alloc, "wait", errOf(r));
        }
        if (r != 0) break;
        if (os.now() >= deadline) {
            killed = .hang;
        } else {
            var none = [0]linux.pollfd{};
            _ = os.poll(&none, 10);
        }
    }
    // The whole group: what the program started goes with it.
    _ = os.kill(-pid, linux.SIG.KILL);
    if (killed) |class| {
        _ = os.wait(pid, &status, 0);
        return .{ .class = class, .stdout = bufs[0].items, .stderr = bufs[1].items };
    }
    var got: Result = .{ .class = .ran, .stdout = bufs[0].items, .stderr = bufs[1].items };
    if (linux.W.IFEXITED(status)) {
        got.exit = linux.W.EXITSTATUS(status);
    } else if (linux.W.TERMSIG(status) == linux.SIG.KILL) {
        got.class = .oom;
    } else {
        got.class = .signal;
        got.signal = linux.W.TERMSIG(status);
    }
    return got;
}
