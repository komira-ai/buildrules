// SPDX-License-Identifier: Apache-2.0
//! The tests of sandbox.zig: the runner contract against `Fake`, a stand-in for the kernel that answers each call from a script and
//! logs it, so every step of the child and every class of the parent is driven here. No test makes a real system call; os_test.zig
//! runs the contract with the kernel.

const std = @import("std");
const linux = std.os.linux;
const sandbox = @import("sandbox.zig");
const t = std.testing;

/// The call whose `nth` occurrence (1 is the first, 0 every one) fails with `e`, by its key in the log.
const Fail = struct { key: []const u8, e: linux.E, nth: usize = 0 };

/// What one `wait` gives: its raw result (the pid, or 0 for a child still running) and the status.
const Wait = struct { rc: usize, status: u32 = 0 };

const pid: usize = 100;

const default_info =
    "22 1 0:21 / / rw,relatime - overlay overlay rw\n" ++
    "23 22 0:22 / /proc rw,nosuid,nodev,noexec,relatime - proc proc rw\n" ++
    "24 22 0:23 / /my\\040disk ro,nosymfollow - tmpfs tmpfs rw\n" ++
    "25 22 0:24 /w/b1 /w/b1 rw,nosuid - ext4 /dev/x rw\n";

const Fake = struct {
    arena: std.heap.ArenaAllocator,
    fails: []const Fail = &.{},
    /// What fork gives: a pid for the parent, 0 to run the child's side.
    fork_rc: usize = pid,
    /// The bytes the report pipe gives before it ends.
    report: []const u8 = "",
    /// The chunks stdout and stderr give, in order, before each ends.
    out: []const []const u8 = &.{},
    err: []const []const u8 = &.{},
    info: []const u8 = default_info,
    /// What each `wait` gives in turn; past the end, the child exited 0.
    waits: []const Wait = &.{},
    /// Polls that report nothing ready, before they report every descriptor ready.
    quiet_polls: usize = 0,
    clock: u64 = 0,
    /// How far the clock moves at each reading.
    tick: u64 = 1,
    uid: u32 = 1000,
    gid: u32 = 1001,
    /// What getcwd gives: the block directory as the kernel names it.
    cwd: []const u8 = "/w/b1",
    /// The Landlock ABI the kernel has; 0 for none (EOPNOTSUPP), and the child takes the way of namespaces.
    landlock: usize = 0,

    log: std.ArrayList([]const u8) = .empty,
    writes: std.ArrayList([]const u8) = .empty,
    /// The path of each descriptor `open` gave, from 20.
    paths: std.ArrayList([]const u8) = .empty,
    out_i: usize = 0,
    err_i: usize = 0,
    report_read: bool = false,
    info_read: bool = false,
    wait_i: usize = 0,
    next_pipe: i32 = 3,

    fn init() Fake {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }

    fn deinit(f: *Fake) void {
        f.arena.deinit();
    }

    fn a(f: *Fake) std.mem.Allocator {
        return f.arena.allocator();
    }

    /// Logs `key` and gives the raw result of the failure the script names for this occurrence, or null.
    fn call(f: *Fake, comptime fmt: []const u8, args: anytype) ?usize {
        const k = std.fmt.allocPrint(f.a(), fmt, args) catch @panic("out of memory");
        var seen: usize = 0;
        for (f.log.items) |prev| seen += @intFromBool(std.mem.eql(u8, prev, k));
        f.log.append(f.a(), k) catch @panic("out of memory");
        for (f.fails) |fail| {
            if (std.mem.eql(u8, fail.key, k) and (fail.nth == 0 or fail.nth == seen + 1)) return errRc(fail.e);
        }
        return null;
    }

    fn name(f: *Fake, fd: i32) []const u8 {
        if (fd >= 20 and @as(usize, @intCast(fd - 20)) < f.paths.items.len) return f.paths.items[@intCast(fd - 20)];
        return std.fmt.allocPrint(f.a(), "{d}", .{fd}) catch @panic("out of memory");
    }

    pub fn getuid(f: *Fake) u32 {
        return f.uid;
    }
    pub fn getgid(f: *Fake) u32 {
        return f.gid;
    }
    pub fn pipe(f: *Fake, fds: *[2]i32) usize {
        if (f.call("pipe", .{})) |rc| return rc;
        fds.* = .{ f.next_pipe, f.next_pipe + 1 };
        f.next_pipe += 2;
        return 0;
    }
    pub fn fork(f: *Fake) usize {
        return f.call("fork", .{}) orelse f.fork_rc;
    }
    pub fn close(f: *Fake, fd: i32) usize {
        return f.call("close {s}", .{f.name(fd)}) orelse 0;
    }
    pub fn read(f: *Fake, fd: i32, buf: []u8) usize {
        const n = f.name(fd);
        if (f.call("read {s}", .{n})) |rc| return rc;
        const chunk: []const u8 = blk: {
            if (std.mem.eql(u8, n, "/proc/self/mountinfo")) {
                if (f.info_read) break :blk "";
                // A buffer smaller than the text is filled, as the kernel fills it; the next read gives the rest.
                const take = @min(buf.len, f.info.len);
                const part = f.info[0..take];
                f.info = f.info[take..];
                f.info_read = f.info.len == 0;
                break :blk part;
            }
            switch (fd) {
                3 => {
                    if (f.out_i == f.out.len) break :blk "";
                    f.out_i += 1;
                    break :blk f.out[f.out_i - 1];
                },
                5 => {
                    if (f.err_i == f.err.len) break :blk "";
                    f.err_i += 1;
                    break :blk f.err[f.err_i - 1];
                },
                7 => {
                    if (f.report_read) break :blk "";
                    f.report_read = true;
                    break :blk f.report;
                },
                else => break :blk "",
            }
        };
        @memcpy(buf[0..chunk.len], chunk);
        return chunk.len;
    }
    pub fn write(f: *Fake, fd: i32, bytes: []const u8) usize {
        const n = f.name(fd);
        if (f.call("write {s}", .{n})) |rc| return rc;
        f.writes.append(f.a(), std.fmt.allocPrint(f.a(), "{s}={s}", .{ n, bytes }) catch @panic("out of memory")) catch @panic("out of memory");
        return bytes.len;
    }
    pub fn open(f: *Fake, path: [*:0]const u8, flags: linux.O, mode: linux.mode_t) usize {
        _ = flags;
        _ = mode;
        const p = std.mem.span(path);
        if (f.call("open {s}", .{p})) |rc| return rc;
        f.paths.append(f.a(), f.a().dupe(u8, p) catch @panic("out of memory")) catch @panic("out of memory");
        return 20 + f.paths.items.len - 1;
    }
    pub fn poll(f: *Fake, fds: []linux.pollfd, timeout_ms: i32) usize {
        if (f.call("poll {d} {d}", .{ fds.len, timeout_ms })) |rc| return rc;
        var ready: usize = 0;
        for (fds) |*p| {
            p.revents = if (f.quiet_polls == 0 and p.fd >= 0) linux.POLL.IN else 0;
            ready += @intFromBool(p.revents != 0);
        }
        if (f.quiet_polls > 0) f.quiet_polls -= 1;
        return ready;
    }
    pub fn kill(f: *Fake, p: i32, sig: u32) usize {
        return f.call("kill {d} {d}", .{ p, sig }) orelse 0;
    }
    pub fn wait(f: *Fake, p: i32, status: *u32, flags: u32) usize {
        if (f.call("wait {d} {d}", .{ p, flags })) |rc| return rc;
        if (f.wait_i == f.waits.len) {
            status.* = 0;
            return pid;
        }
        const w = f.waits[f.wait_i];
        f.wait_i += 1;
        status.* = w.status;
        return w.rc;
    }
    pub fn now(f: *Fake) u64 {
        const c = f.clock;
        f.clock += f.tick;
        return c;
    }
    pub fn setpgid(f: *Fake) usize {
        return f.call("setpgid", .{}) orelse 0;
    }
    pub fn unshare(f: *Fake, flags: usize) usize {
        return f.call("unshare {d}", .{flags}) orelse 0;
    }
    pub fn mount(f: *Fake, source: ?[*:0]const u8, dir: [*:0]const u8, flags: u32) usize {
        const s: []const u8 = if (source) |x| std.mem.span(x) else "-";
        return f.call("mount {s} {s} {d}", .{ s, std.mem.span(dir), flags }) orelse 0;
    }
    pub fn dup2(f: *Fake, old: i32, new: i32) usize {
        return f.call("dup2 {s} {d}", .{ f.name(old), new }) orelse 0;
    }
    pub fn chdir(f: *Fake, path: [*:0]const u8) usize {
        return f.call("chdir {s}", .{std.mem.span(path)}) orelse 0;
    }
    pub fn getcwd(f: *Fake, buf: []u8) usize {
        if (f.call("getcwd", .{})) |rc| return rc;
        @memcpy(buf[0..f.cwd.len], f.cwd);
        buf[f.cwd.len] = 0;
        return f.cwd.len + 1;
    }
    pub fn execve(f: *Fake, path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) usize {
        _ = argv;
        _ = envp;
        return f.call("execve {s}", .{std.mem.span(path)}) orelse 0;
    }
    pub fn noNewPrivs(f: *Fake) usize {
        return f.call("prctl no_new_privs", .{}) orelse 0;
    }
    pub fn seccomp(f: *Fake, prog: *const sandbox.Program) usize {
        return f.call("seccomp {d}", .{prog.len}) orelse 0;
    }
    pub fn landlockAbi(f: *Fake) usize {
        if (f.call("landlock abi", .{})) |rc| return rc;
        return if (f.landlock == 0) errRc(.OPNOTSUPP) else f.landlock;
    }
    pub fn landlockRuleset(f: *Fake, fs: u64) usize {
        return f.call("landlock ruleset {d}", .{fs}) orelse 30;
    }
    pub fn landlockAllow(f: *Fake, ruleset: i32, dir: i32, fs: u64) usize {
        return f.call("landlock rule {d} {s} {d}", .{ ruleset, f.name(dir), fs }) orelse 0;
    }
    pub fn landlockRestrict(f: *Fake, ruleset: i32) usize {
        return f.call("landlock restrict {d}", .{ruleset}) orelse 0;
    }
    pub fn exit(f: *Fake, status: u8) void {
        _ = f.call("exit {d}", .{status});
    }
};

fn errRc(e: linux.E) usize {
    return @bitCast(-@as(isize, @intFromEnum(e)));
}

const spec: sandbox.Spec = .{ .argv = &.{ "/bin/runner", "/w/text/1.sh" }, .dir = "/w/b1", .path = "/w/bin", .timeout_secs = 60 };

fn expectLog(f: *const Fake, want: []const []const u8) !void {
    const got = try std.mem.join(t.allocator, "\n", f.log.items);
    defer t.allocator.free(got);
    const exp = try std.mem.join(t.allocator, "\n", want);
    defer t.allocator.free(exp);
    try t.expectEqualStrings(exp, got);
}

/// The plan of `spec` with the write ends the parent would set.
fn childPlan(f: *Fake) !sandbox.Plan {
    var p = try sandbox.plan(f.a(), f, spec);
    p.out = 4;
    p.err = 6;
    p.report = 8;
    return p;
}

/// The child's calls from the start up to, not including, the exec, with the default mountinfo.
const child_steps = [_][]const u8{
    "setpgid",
    "chdir /w/b1",
    "getcwd",
    "landlock abi",
    "unshare 1342308352",
    "open /proc/self/setgroups",
    "write /proc/self/setgroups",
    "close /proc/self/setgroups",
    "open /proc/self/uid_map",
    "write /proc/self/uid_map",
    "close /proc/self/uid_map",
    "open /proc/self/gid_map",
    "write /proc/self/gid_map",
    "close /proc/self/gid_map",
    "mount - / 278528",
    "mount /w/b1 /w/b1 4096",
    "open /proc/self/mountinfo",
    "read /proc/self/mountinfo",
    "read /proc/self/mountinfo",
    "close /proc/self/mountinfo",
    "mount - / 4129",
    "mount - /proc 4143",
    "mount - /my disk 4129",
    "open /dev/null",
    "dup2 /dev/null 0",
    "dup2 4 1",
    "dup2 6 2",
    "chdir /w/b1",
};

test "the plan holds exactly the environment of the contract, argv and the maps of the caller's ids" {
    var f = Fake.init();
    defer f.deinit();
    const p = try sandbox.plan(f.a(), &f, spec);
    var env: std.ArrayList([]const u8) = .empty;
    for (p.envp) |e| try env.append(f.a(), std.mem.span(e.?));
    const want = [_][]const u8{ "HOME=/w/b1", "LC_ALL=C", "NO_COLOR=1", "PATH=/w/bin" };
    try t.expectEqual(want.len, env.items.len);
    for (want, env.items) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqual(@as(usize, 2), p.argv.len);
    try t.expectEqualStrings("/bin/runner", std.mem.span(p.argv[0].?));
    try t.expectEqualStrings("/w/text/1.sh", std.mem.span(p.argv[1].?));
    try t.expectEqualStrings("/w/b1", p.dir);
    try t.expectEqualStrings("1000 1000 1\n", p.uid_map);
    try t.expectEqualStrings("1001 1001 1\n", p.gid_map);
}

test "a caller that is root runs the program as 65534 in its namespace, so the exec drops the namespace's capabilities" {
    var f = Fake.init();
    defer f.deinit();
    f.uid = 0;
    f.gid = 0;
    const p = try sandbox.plan(f.a(), &f, spec);
    try t.expectEqualStrings("65534 0 1\n", p.uid_map);
    try t.expectEqualStrings("65534 0 1\n", p.gid_map);
}

test "the child takes every step in order, binds the block directory, remounts every other mount read-only and execs" {
    var f = Fake.init();
    defer f.deinit();
    const p = try childPlan(&f);
    sandbox.child(&f, &p);
    try expectLog(&f, &(child_steps ++ [_][]const u8{"execve /bin/runner"}));
    try t.expectEqual(@as(usize, 3), f.writes.items.len);
    try t.expectEqualStrings("/proc/self/setgroups=deny\n", f.writes.items[0]);
    try t.expectEqualStrings("/proc/self/uid_map=1000 1000 1\n", f.writes.items[1]);
    try t.expectEqualStrings("/proc/self/gid_map=1001 1001 1\n", f.writes.items[2]);
}

/// The bytes the child writes on the report pipe for `step` failing with `e`.
fn reportOf(step: sandbox.Step, e: linux.E) [3]u8 {
    const v: u16 = @intFromEnum(e);
    return .{ @intFromEnum(step), @truncate(v), @truncate(v >> 8) };
}

test "the child reports each step that fails with its step and error, writes nothing more and exits 127" {
    const cases = [_]struct { key: []const u8, step: sandbox.Step, e: linux.E = .PERM, nth: usize = 0 }{
        .{ .key = "setpgid", .step = .setpgid },
        .{ .key = "chdir /w/b1", .step = .resolve, .e = .NOENT, .nth = 1 },
        .{ .key = "getcwd", .step = .resolve, .e = .NAMETOOLONG },
        .{ .key = "unshare 1342308352", .step = .unshare },
        .{ .key = "open /proc/self/setgroups", .step = .setgroups, .e = .NOENT },
        .{ .key = "write /proc/self/setgroups", .step = .setgroups },
        .{ .key = "write /proc/self/uid_map", .step = .uid_map },
        .{ .key = "write /proc/self/gid_map", .step = .gid_map },
        .{ .key = "mount - / 278528", .step = .private },
        .{ .key = "mount /w/b1 /w/b1 4096", .step = .bind },
        .{ .key = "open /proc/self/mountinfo", .step = .mountinfo, .e = .ACCES },
        .{ .key = "read /proc/self/mountinfo", .step = .mountinfo, .e = .IO },
        .{ .key = "mount - /proc 4143", .step = .remount },
        .{ .key = "open /dev/null", .step = .stdin, .e = .NOENT },
        .{ .key = "dup2 /dev/null 0", .step = .stdin, .e = .BADF },
        .{ .key = "dup2 4 1", .step = .stdout, .e = .BADF },
        .{ .key = "dup2 6 2", .step = .stderr, .e = .BADF },
        .{ .key = "chdir /w/b1", .step = .chdir, .e = .NOENT, .nth = 2 },
        .{ .key = "execve /bin/runner", .step = .exec, .e = .NOENT },
    };
    for (cases) |c| {
        var f = Fake.init();
        defer f.deinit();
        f.fails = &.{.{ .key = c.key, .e = c.e, .nth = c.nth }};
        const p = try childPlan(&f);
        sandbox.child(&f, &p);
        const n = f.log.items.len;
        var failed_at: ?usize = null;
        for (f.log.items, 0..) |k, i| {
            if (std.mem.eql(u8, k, c.key)) failed_at = i;
        }
        // The failed call, then at most the close of the file it was about, then the report.
        try t.expect(failed_at.? + 3 >= n - 1);
        try t.expectEqualStrings("write 8", f.log.items[n - 2]);
        try t.expectEqualStrings("exit 127", f.log.items[n - 1]);
        const last = f.writes.items[f.writes.items.len - 1];
        try t.expectEqualStrings("8=", last[0..2]);
        try t.expectEqualSlices(u8, &reportOf(c.step, c.e), last[2..]);
    }
}

/// The child's calls with Landlock ABI 3, from the start up to, not including, the exec.
const confined_steps = [_][]const u8{
    "setpgid",
    "chdir /w/b1",
    "getcwd",
    "landlock abi",
    "prctl no_new_privs",
    "seccomp 13",
    "landlock ruleset 32754",
    "open /w/b1",
    "landlock rule 30 /w/b1 32754",
    "open /dev/null",
    "landlock rule 30 /dev/null 16386",
    "landlock restrict 30",
    "open /dev/null",
    "dup2 /dev/null 0",
    "dup2 4 1",
    "dup2 6 2",
    "chdir /w/b1",
};

test "with Landlock the child sets no_new_privs, the filter and a ruleset that lets it write beneath its directory and to /dev/null, and makes no namespace" {
    var f = Fake.init();
    defer f.deinit();
    f.landlock = 3;
    const p = try childPlan(&f);
    sandbox.child(&f, &p);
    try expectLog(&f, &(confined_steps ++ [_][]const u8{"execve /bin/runner"}));
    try t.expectEqual(@as(usize, 0), f.writes.items.len);
}

test "with Landlock ABI 1 the rule of /dev/null grants write_file alone" {
    var f = Fake.init();
    defer f.deinit();
    f.landlock = 1;
    const p = try childPlan(&f);
    sandbox.child(&f, &p);
    try t.expectEqualStrings("landlock rule 30 /dev/null 2", f.log.items[10]);
}

test "every allocation of run failing is OutOfMemory: a run that printed, and refusals with a named and an unnamed error" {
    const reports = [_]?[3]u8{ null, reportOf(.exec, .NOENT), reportOf(.unshare, @enumFromInt(4000)) };
    for (reports) |rep| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var f = Fake.init();
            defer f.deinit();
            f.out = &.{"x\n"};
            f.err = &.{"e"};
            const bytes = rep orelse [3]u8{ 0, 0, 0 };
            if (rep != null) f.report = &bytes;
            var failing = t.FailingAllocator.init(f.a(), .{ .fail_index = n });
            if (sandbox.run(failing.allocator(), &f, spec)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "the rights of writing grow with the Landlock ABI: refer from 2, truncate from 3" {
    try t.expectEqual(@as(u64, 0x1ff2), sandbox.writeRights(1));
    try t.expectEqual(@as(u64, 0x3ff2), sandbox.writeRights(2));
    try t.expectEqual(@as(u64, 0x7ff2), sandbox.writeRights(3));
    try t.expectEqual(@as(u64, 0x7ff2), sandbox.writeRights(6));
}

test "each step of the Landlock way that fails is reported with its step and error" {
    const cases = [_]struct { key: []const u8, step: sandbox.Step, e: linux.E = .PERM, nth: usize = 0 }{
        .{ .key = "prctl no_new_privs", .step = .no_new_privs, .e = .INVAL },
        .{ .key = "seccomp 13", .step = .seccomp, .e = .ACCES },
        .{ .key = "landlock ruleset 32754", .step = .landlock, .e = .INVAL },
        .{ .key = "open /w/b1", .step = .landlock, .e = .NOENT },
        .{ .key = "landlock rule 30 /w/b1 32754", .step = .landlock, .e = .BADFD },
        .{ .key = "open /dev/null", .step = .landlock, .e = .NOENT, .nth = 1 },
        .{ .key = "landlock rule 30 /dev/null 16386", .step = .landlock, .e = .INVAL },
        .{ .key = "landlock restrict 30", .step = .landlock },
    };
    for (cases) |c| {
        var f = Fake.init();
        defer f.deinit();
        f.landlock = 3;
        f.fails = &.{.{ .key = c.key, .e = c.e, .nth = c.nth }};
        const p = try childPlan(&f);
        sandbox.child(&f, &p);
        const n = f.log.items.len;
        try t.expectEqualStrings(c.key, f.log.items[n - 3]);
        try t.expectEqualStrings("write 8", f.log.items[n - 2]);
        try t.expectEqualStrings("exit 127", f.log.items[n - 1]);
        const last = f.writes.items[f.writes.items.len - 1];
        try t.expectEqualSlices(u8, &reportOf(c.step, c.e), last[2..]);
    }
}

/// What the seccomp filter answers for a syscall: a classic BPF interpreter of the instructions the filter uses.
fn verdict(arch: u32, nr: u32, a0: u32) u32 {
    var acc: u32 = 0;
    var pc: usize = 0;
    while (true) {
        const i = sandbox.filter[pc];
        pc += 1;
        switch (i.code) {
            0x20 => acc = switch (i.k) {
                0 => nr,
                4 => arch,
                16 => a0,
                else => unreachable,
            },
            0x15 => pc += if (acc == i.k) i.jt else i.jf,
            0x35 => pc += if (acc >= i.k) i.jt else i.jf,
            0x06 => return i.k,
            else => unreachable,
        }
    }
}

test "the filter refuses every socket but a unix one, io_uring, x32 and another arch's calls, and allows the rest" {
    const arch = sandbox.audit_arch;
    const socket: u32 = @intFromEnum(linux.SYS.socket);
    const errno: u32 = linux.SECCOMP.RET.ERRNO;
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.AFNOSUPPORT)), verdict(arch, socket, linux.AF.INET));
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.AFNOSUPPORT)), verdict(arch, socket, linux.AF.INET6));
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.AFNOSUPPORT)), verdict(arch, socket, linux.AF.NETLINK));
    try t.expectEqual(@as(u32, linux.SECCOMP.RET.ALLOW), verdict(arch, socket, linux.AF.UNIX));
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.PERM)), verdict(arch, @intFromEnum(linux.SYS.io_uring_setup), 0));
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.PERM)), verdict(arch, 0x40000000 | socket, linux.AF.INET));
    try t.expectEqual(@as(u32, errno | @intFromEnum(linux.E.PERM)), verdict(arch ^ 1, socket, linux.AF.UNIX));
    try t.expectEqual(@as(u32, linux.SECCOMP.RET.ALLOW), verdict(arch, @intFromEnum(linux.SYS.write), 1));
    try t.expectEqual(@as(usize, sandbox.filter.len), sandbox.program.len);
}

test "a mount point that does not resolve (ENOENT, EACCES) is skipped; the remounts go on past it" {
    for ([_]linux.E{ .NOENT, .ACCES }) |e| {
        var f = Fake.init();
        defer f.deinit();
        f.fails = &.{.{ .key = "mount - /proc 4143", .e = e }};
        const p = try childPlan(&f);
        sandbox.child(&f, &p);
        try expectLog(&f, &(child_steps ++ [_][]const u8{"execve /bin/runner"}));
    }
}

test "the mounts and the last chdir use the directory as getcwd names it, not as the caller spelt it" {
    var f = Fake.init();
    defer f.deinit();
    f.cwd = "/real/b1";
    f.info = "22 1 0:21 / / rw - overlay overlay rw\n25 22 0:24 /real/b1 /real/b1 rw - ext4 /dev/x rw\n";
    const p = try childPlan(&f);
    sandbox.child(&f, &p);
    const n = f.log.items.len;
    try t.expectEqualStrings("mount /real/b1 /real/b1 4096", f.log.items[15]);
    try t.expectEqualStrings("mount - / 4129", f.log.items[20]);
    try t.expectEqualStrings("open /dev/null", f.log.items[21]);
    try t.expectEqualStrings("chdir /real/b1", f.log.items[n - 2]);
    try t.expectEqualStrings("execve /bin/runner", f.log.items[n - 1]);
}

test "a mountinfo longer than the child's buffer is E2BIG, read in as many reads as it takes until then" {
    var f = Fake.init();
    defer f.deinit();
    var p = try childPlan(&f);
    p.info = try f.a().alloc(u8, 20);
    sandbox.child(&f, &p);
    const last = f.writes.items[f.writes.items.len - 1];
    try t.expectEqualSlices(u8, &reportOf(.mountinfo, .@"2BIG"), last[2..]);
}

test "a mountinfo line without six fields is EINVAL at the mountinfo step" {
    var f = Fake.init();
    defer f.deinit();
    f.info = "22 1 0:21 / /\n";
    const p = try childPlan(&f);
    sandbox.child(&f, &p);
    const last = f.writes.items[f.writes.items.len - 1];
    try t.expectEqualSlices(u8, &reportOf(.mountinfo, .INVAL), last[2..]);
}

test "mountLine undoes the octal escapes, keeps nosuid, nodev and noexec, and refuses what does not fit" {
    var buf: [16]u8 = undefined;
    const m = sandbox.mountLine("1 2 0:1 / /a\\040b\\134c rw,nodev,relatime - x y rw", &buf).?;
    try t.expectEqualStrings("/a b\\c", m.point);
    try t.expectEqual(@as(u32, linux.MS.NODEV), m.keep);
    // Not an escape: a backslash without three octal digits after it, or one past 255, is kept as it is.
    try t.expectEqualStrings("/a\\08x\\9", sandbox.mountLine("1 2 0:1 / /a\\08x\\9 ro - x y rw", &buf).?.point);
    try t.expectEqualStrings("/\\777", sandbox.mountLine("1 2 0:1 / /\\777 ro - x y rw", &buf).?.point);
    try t.expectEqualStrings("/a\\0/c", sandbox.mountLine("1 2 0:1 / /a\\0/c ro - x y rw", &buf).?.point);
    try t.expectEqual(@as(u32, linux.MS.NOSUID | linux.MS.NOEXEC), sandbox.mountLine("1 2 0:1 / /p noexec,nosuid - x y rw", &buf).?.keep);
    // 16 bytes hold a point of 15 and its NUL; one more does not fit.
    try t.expectEqualStrings("/23456789012345", sandbox.mountLine("1 2 0:1 / /23456789012345 rw - x y rw", &buf).?.point);
    try t.expect(sandbox.mountLine("1 2 0:1 / /234567890123456 rw - x y rw", &buf) == null);
    try t.expect(sandbox.mountLine("1 2 0:1 /", &buf) == null);
    try t.expect(sandbox.mountLine("1 2", &buf) == null);
}

test "a pipe that cannot be made is refused, and the pipes made before it are closed" {
    for (1..4) |nth| {
        var f = Fake.init();
        defer f.deinit();
        f.fails = &.{.{ .key = "pipe", .e = .MFILE, .nth = nth }};
        const got = try sandbox.run(f.a(), &f, spec);
        try t.expectEqual(sandbox.Class.refused, got.class);
        try t.expectEqualStrings("pipe: EMFILE", got.refused.?);
        var closes: usize = 0;
        for (f.log.items) |k| closes += @intFromBool(std.mem.startsWith(u8, k, "close "));
        try t.expectEqual(2 * (nth - 1), closes);
    }
}

test "a fork that fails is refused, and every pipe is closed" {
    var f = Fake.init();
    defer f.deinit();
    f.fails = &.{.{ .key = "fork", .e = .AGAIN }};
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.refused, got.class);
    try t.expectEqualStrings("fork: EAGAIN", got.refused.?);
    try expectLog(&f, &.{ "pipe", "pipe", "pipe", "fork", "close 3", "close 4", "close 5", "close 6", "close 7", "close 8" });
}

test "on the child's side of the fork run takes the child's steps with the write ends of the pipes" {
    var f = Fake.init();
    defer f.deinit();
    f.fork_rc = 0;
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqualStrings("the child came back", got.refused.?);
    try expectLog(&f, &([_][]const u8{ "pipe", "pipe", "pipe", "fork" } ++ child_steps ++ [_][]const u8{"execve /bin/runner"}));
}

test "a step the child reports is refused by its name and error, with an error the kernel has no name for by its number" {
    var f = Fake.init();
    defer f.deinit();
    const enoent = reportOf(.exec, .NOENT);
    f.report = &enoent;
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.refused, got.class);
    try t.expectEqualStrings("exec: ENOENT", got.refused.?);
    try expectLog(&f, &.{ "pipe", "pipe", "pipe", "fork", "close 4", "close 6", "close 8", "read 7", "wait 100 0", "close 3", "close 5", "close 7" });

    var g = Fake.init();
    defer g.deinit();
    const unnamed = reportOf(.unshare, @enumFromInt(4000));
    g.report = &unnamed;
    try t.expectEqualStrings("unshare: E4000", (try sandbox.run(g.a(), &g, spec)).refused.?);

    var h = Fake.init();
    defer h.deinit();
    h.report = &.{ 200, 1, 0 };
    try t.expectEqualStrings("the child reported a step it does not have", (try sandbox.run(h.a(), &h, spec)).refused.?);
}

test "a kernel with no Landlock that also refuses unprivileged user namespaces refuses the block as unshare: EPERM or setgroups: EACCES" {
    const cases = [_]struct { key: []const u8, e: linux.E, want: []const u8 }{
        .{ .key = "unshare 1342308352", .e = .PERM, .want = "unshare: EPERM" },
        .{ .key = "write /proc/self/setgroups", .e = .ACCES, .want = "setgroups: EACCES" },
    };
    for (cases) |c| {
        // The child's side: no Landlock, so it takes the way of namespaces, and the kernel refuses the step.
        var child = Fake.init();
        defer child.deinit();
        child.fails = &.{.{ .key = c.key, .e = c.e }};
        const p = try childPlan(&child);
        sandbox.child(&child, &p);
        try t.expectEqualStrings("exit 127", child.log.items[child.log.items.len - 1]);
        const sent = child.writes.items[child.writes.items.len - 1];
        try t.expectEqualStrings("8=", sent[0..2]);

        // The parent's side: the bytes the child sent are the report it reads, and the block is refused by its step and errno.
        var parent = Fake.init();
        defer parent.deinit();
        parent.report = sent[2..];
        const got = try sandbox.run(parent.a(), &parent, spec);
        try t.expectEqual(sandbox.Class.refused, got.class);
        try t.expectEqualStrings(c.want, got.refused.?);
    }
}

test "ran: stdout and stderr as printed, the exit status, and the whole group killed after the wait" {
    var f = Fake.init();
    defer f.deinit();
    f.out = &.{ "hel", "lo\n" };
    f.err = &.{"warn\n"};
    f.waits = &.{.{ .rc = pid, .status = 3 << 8 }};
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.ran, got.class);
    try t.expectEqual(@as(?u8, 3), got.exit);
    try t.expectEqualStrings("hello\n", got.stdout);
    try t.expectEqualStrings("warn\n", got.stderr);
    const n = f.log.items.len;
    try t.expectEqualStrings("wait 100 1", f.log.items[n - 5]);
    try t.expectEqualStrings("kill -100 9", f.log.items[n - 4]);
}

test "signal: a signal other than SIGKILL ends it; oom: a SIGKILL run did not send" {
    var f = Fake.init();
    defer f.deinit();
    f.waits = &.{.{ .rc = pid, .status = 15 }};
    const sig = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.signal, sig.class);
    try t.expectEqual(@as(?u32, 15), sig.signal);
    try t.expectEqual(@as(?u8, null), sig.exit);

    var g = Fake.init();
    defer g.deinit();
    g.waits = &.{.{ .rc = pid, .status = 9 }};
    const oom = try sandbox.run(g.a(), &g, spec);
    try t.expectEqual(sandbox.Class.oom, oom.class);
    try t.expectEqual(@as(?u32, null), oom.signal);
}

test "hang: past the deadline while it prints, the group is killed and waited for, never an exit status" {
    var f = Fake.init();
    defer f.deinit();
    f.tick = 61 * std.time.ns_per_s;
    f.out = &.{"partial\n"};
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.hang, got.class);
    try t.expectEqual(@as(?u8, null), got.exit);
    const n = f.log.items.len;
    try t.expectEqualStrings("kill -100 9", f.log.items[n - 5]);
    try t.expectEqualStrings("wait 100 0", f.log.items[n - 4]);
}

fn withTimeout(secs: u32) sandbox.Spec {
    var s = spec;
    s.timeout_secs = secs;
    return s;
}

test "hang: past the deadline after its output ends, while the child still runs" {
    var f = Fake.init();
    defer f.deinit();
    f.tick = std.time.ns_per_s;
    f.waits = &.{ .{ .rc = 0 }, .{ .rc = 0 } };
    const got = try sandbox.run(f.a(), &f, withTimeout(2));
    try t.expectEqual(sandbox.Class.hang, got.class);
    try expectLog(&f, &.{ "pipe", "pipe", "pipe", "fork", "close 4", "close 6", "close 8", "read 7", "poll 2 1000", "read 3", "read 5", "wait 100 1", "kill -100 9", "wait 100 0", "close 3", "close 5", "close 7" });
}

test "a child still running when its output ends is waited for, a short sleep between the waits" {
    var f = Fake.init();
    defer f.deinit();
    f.waits = &.{ .{ .rc = 0 }, .{ .rc = pid, .status = 0 } };
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.ran, got.class);
    try t.expectEqual(@as(?u8, 0), got.exit);
    try expectLog(&f, &.{ "pipe", "pipe", "pipe", "fork", "close 4", "close 6", "close 8", "read 7", "poll 2 60000", "read 3", "read 5", "wait 100 1", "poll 0 10", "wait 100 1", "kill -100 9", "close 3", "close 5", "close 7" });
}

test "output-too-big: past max_output bytes, stdout and stderr together, the group is killed; what was read is kept up to the limit" {
    var f = Fake.init();
    defer f.deinit();
    f.out = &.{"he"};
    f.err = &.{"llo"};
    var s = spec;
    s.max_output = 4;
    const got = try sandbox.run(f.a(), &f, s);
    try t.expectEqual(sandbox.Class.@"output-too-big", got.class);
    try t.expectEqualStrings("he", got.stdout);
    try t.expectEqualStrings("ll", got.stderr);
    try t.expectEqual(@as(?u8, null), got.exit);
}

test "exactly max_output bytes is not too big" {
    var f = Fake.init();
    defer f.deinit();
    f.out = &.{"four"};
    var s = spec;
    s.max_output = 4;
    const got = try sandbox.run(f.a(), &f, s);
    try t.expectEqual(sandbox.Class.ran, got.class);
    try t.expectEqualStrings("four", got.stdout);
}

test "a poll that fails is tried again, a poll with nothing ready reads nothing, and a read that fails ends that stream" {
    var f = Fake.init();
    defer f.deinit();
    f.fails = &.{ .{ .key = "poll 2 60000", .e = .INTR, .nth = 1 }, .{ .key = "read 3", .e = .IO } };
    f.quiet_polls = 1;
    f.err = &.{"e\n"};
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.ran, got.class);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqualStrings("e\n", got.stderr);
    try expectLog(&f, &.{ "pipe", "pipe", "pipe", "fork", "close 4", "close 6", "close 8", "read 7", "poll 2 60000", "poll 2 60000", "poll 2 60000", "read 3", "read 5", "poll 2 60000", "read 5", "wait 100 1", "kill -100 9", "close 3", "close 5", "close 7" });
}

test "a wait that fails is refused, and the group is killed" {
    var f = Fake.init();
    defer f.deinit();
    f.fails = &.{.{ .key = "wait 100 1", .e = .CHILD }};
    const got = try sandbox.run(f.a(), &f, spec);
    try t.expectEqual(sandbox.Class.refused, got.class);
    try t.expectEqualStrings("wait: ECHILD", got.refused.?);
    var killed = false;
    for (f.log.items) |l| killed = killed or std.mem.eql(u8, l, "kill -100 9");
    try t.expect(killed);
}

test "a timeout longer than poll can wait is waited for in the longest poll there is" {
    var f = Fake.init();
    defer f.deinit();
    _ = try sandbox.run(f.a(), &f, withTimeout(std.math.maxInt(u32)));
    try t.expectEqualStrings("poll 2 2147483647", f.log.items[8]);
}
