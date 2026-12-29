//! The Linux sandbox: `run` starts one process with only its declared inputs, read-only, one writable outputs directory, exactly the
//! environment it is given, no network, none of the runner's descriptors, and limits; it waits for it and every process it starts, kills
//! them all when the timeout passes, and says what it found at each declared output.
//!
//! How. A process is made by `clone3` into new namespaces: user, mount, network, PID, IPC and cgroup. It is PID 1 of the new PID namespace,
//! the sandbox's init. It builds the sandbox's file system on a new tmpfs mounted at `<dir>/root`: each input bind-mounted at its sandbox
//! path and remounted read-only, `/dev`'s five data devices bound from the runner's, and `<dir>/out` (made empty, or the directory
//! `out_start` moved there) bound at `out_path`, after the inputs, so over the directory an input holds there; it remounts the tmpfs
//! read-only, makes it the root with `pivot_root`, and detaches the runner's root, so nothing of the runner's tree is reachable. There is
//! no `/proc`: a farm job may not mount a new one (the kernel refuses it, EPERM, as the job's own hides parts of itself), and the job's own
//! would show the command the runner's processes and their environments. The network namespace has only a `lo` that is down. The user
//! namespace maps the runner's user and group to themselves, and the command drops every capability before its exec, its bounding set too
//! (a runner that is root is root in the namespace): it cannot remount, and a user namespace it makes inside holds every mount locked.
//!
//! The init then forks the command, which sets its descriptors, limits and signals and execs. The command is not PID 1: the kernel gives a
//! namespace's PID 1 none of the signals it has no handler for (a write past the file-size limit would not end it, nor a write to a closed
//! pipe). Of the descriptors the run made, the init keeps only the report pipe's (and of the runner's, 0, 1 and 2, which the command
//! replaces with its own); it cannot be traced or read by the command (it is not dumpable), reaps every process that
//! ends, and when the command ends writes its wait status to the report pipe and exits; the kernel then kills every other process of the
//! namespace, wherever they moved in sessions and process groups. The timeout kills the init, with the same effect.
//!
//! The report pipe carries at most two records: a step of the set-up that failed (`encodeFailure`: in the init, or in the command before
//! its exec), and the command's wait status (`encodeStatus`). The runner reads it with stdout and stderr and returns a failure as
//! `Diagnostic.setup`.
//!
//! What a farm job permits, as its tests found: a user namespace and every namespace above, a tmpfs, bind mounts, read-only remounts and
//! `pivot_root`. It refuses a new `/proc` mount and `sethostname` (both EPERM), so there is no `/proc` and no UTS namespace: the command
//! sees the machine's host name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sys = @import("os.zig");
const linux = sys.linux;
const spec_mod = @import("spec.zig");
const outputs = @import("outputs.zig");

pub const Os = sys.Os;
pub const Spec = spec_mod.Spec;
pub const Result = spec_mod.Result;

/// The namespaces of every run.
/// Not UTS: a farm job may not set a host name (sethostname is refused, EPERM), so the sandbox keeps the node's.
pub const namespaces: u64 = linux.CLONE.NEWUSER | linux.CLONE.NEWNS | linux.CLONE.NEWNET | linux.CLONE.NEWPID | linux.CLONE.NEWIPC |
    linux.CLONE.NEWCGROUP;

/// The devices bound into `/dev`.
pub const devices = [_][]const u8{ "null", "zero", "full", "random", "urandom" };

/// The exit code of the init or the command's process when a step of the set-up failed.
pub const setup_exit_code = 127;

/// The steps of the set-up inside the new namespaces, in the order they run: in the init, up to `fork`; then in the command's process.
pub const Step = enum(u8) {
    parent_death_signal,
    setgroups,
    uid_map,
    gid_map,
    not_dumpable,
    private_mounts,
    root_tmpfs,
    input_mount_point,
    input_bind,
    input_statfs,
    input_read_only,
    dev_mount_point,
    dev_bind,
    out_mount_point,
    out_bind,
    out_statfs,
    out_remount,
    root_read_only,
    enter_root,
    pivot_root,
    detach_old_root,
    cwd,
    fork,
    stdin,
    stdout,
    stderr,
    close_fds,
    rlimit,
    signals,
    signal_mask,
    bounding_set,
    capabilities,
    no_new_privs,
    setsid,
    exec,
};

/// A call the runner makes outside the sandbox.
pub const Call = enum {
    make_dir,
    make_root,
    /// The making of the outputs directory, or the move of `out_start` into its place.
    make_out,
    make_home,
    make_tmp,
    open_null,
    pipe,
    clone,
    read_report,
    clock,
    poll,
    read_log,
    wait,
};

/// Why a run failed, beside its error.
pub const Diagnostic = union(enum) {
    none,
    /// error.InvalidSpec: what `spec.validate` refused.
    spec: spec_mod.Refusal,
    /// error.InputUnusable: an input's source could not be read (`errno`), or it is not what the input's kind says (`errno` 0).
    input: struct { index: usize, errno: u16 },
    /// error.InputUnusable: the input `index`, which `out_path` is below, holds no directory there reached through directories alone:
    /// `errno`, or 0 for a link or a file at `out_path` or on the way to it.
    out_path: struct { index: usize, errno: u16 },
    /// error.InputUnusable: `out_start` could not be read (`errno`), or it is not a directory (`errno` 0).
    out_start: struct { errno: u16 },
    /// error.RunFailed: a call of the runner itself failed.
    call: struct { what: Call, errno: u16 },
    /// error.SetupFailed: a step of the set-up inside the namespaces failed, at the input, device, limit or signal `index` of that step.
    setup: struct { step: Step, index: u16, errno: u16 },
    /// error.RunFailed: a call failed while the outputs were read, after the process had ended.
    output: outputs.Failure,
};

pub const Error = error{
    InvalidSpec,
    InputUnusable,
    RunFailed,
    SetupFailed,
    /// The os's exit returned in the cloned process, which the kernel's never does: a test's fake os ran the set-up in the test process.
    ExitReturned,
    OutOfMemory,
};

const Mount = struct {
    source: [*:0]const u8,
    target: [:0]u8,
    dir: bool,
};

const Limit = struct { resource: linux.rlimit_resource, value: u64 };

/// Everything the cloned process needs, made before the clone, so the set-up allocates nothing.
const Plan = struct {
    dir: [:0]const u8,
    root: [:0]const u8,
    out_source: [:0]const u8,
    out_start: ?[:0]const u8,
    out_target: [:0]u8,
    home: [:0]const u8,
    tmp: [:0]const u8,
    inputs: []Mount,
    devs: []Mount,
    cwd: [:0]const u8,
    argv: [:null]?[*:0]const u8,
    envp: [:null]?[*:0]const u8,
    uid_map: []const u8,
    gid_map: []const u8,
    limits: []const Limit,
    output_paths: [][*:0]const u8,
};

fn makePlan(a: Allocator, spec: Spec, uid: usize, gid: usize) Allocator.Error!Plan {
    const root = try std.fmt.allocPrintSentinel(a, "{s}/root", .{spec.dir}, 0);
    const inputs = try a.alloc(Mount, spec.inputs.len);
    for (spec.inputs, inputs) |in, *m| m.* = .{
        .source = (try a.dupeZ(u8, in.source)).ptr,
        .target = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, in.path }, 0),
        .dir = in.kind == .directory,
    };
    const devs = try a.alloc(Mount, devices.len);
    for (devices, devs) |d, *m| m.* = .{
        .source = (try std.fmt.allocPrintSentinel(a, "/dev/{s}", .{d}, 0)).ptr,
        .target = try std.fmt.allocPrintSentinel(a, "{s}/dev/{s}", .{ root, d }, 0),
        .dir = false,
    };
    const argv = try a.allocSentinel(?[*:0]const u8, spec.argv.len, null);
    for (spec.argv, argv) |s, *p| p.* = (try a.dupeZ(u8, s)).ptr;
    const envp = try a.allocSentinel(?[*:0]const u8, spec.env.len + 2, null);
    for (spec.env, envp[0..spec.env.len]) |e, *p| p.* = (try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ e.name, e.value }, 0)).ptr;
    envp[spec.env.len] = (try std.fmt.allocPrintSentinel(a, "HOME={s}/{s}", .{ spec.out_path, spec_mod.home_name }, 0)).ptr;
    envp[spec.env.len + 1] = (try std.fmt.allocPrintSentinel(a, "TMPDIR={s}/{s}", .{ spec.out_path, spec_mod.tmp_name }, 0)).ptr;
    const wanted = [_]struct { linux.rlimit_resource, ?u64 }{
        .{ .AS, spec.limits.address_space },
        .{ .FSIZE, spec.limits.file_size },
        .{ .NPROC, spec.limits.processes },
    };
    var set: [wanted.len]Limit = undefined;
    var n_set: usize = 0;
    for (wanted) |w| {
        const v = w[1] orelse continue;
        set[n_set] = .{ .resource = w[0], .value = v };
        n_set += 1;
    }
    const output_paths = try a.alloc([*:0]const u8, spec.outputs.len);
    for (spec.outputs, output_paths) |o, *p| p.* = (try a.dupeZ(u8, o.path)).ptr;
    const out_source = try std.fmt.allocPrintSentinel(a, "{s}/out", .{spec.dir}, 0);
    return .{
        .dir = try a.dupeZ(u8, spec.dir),
        .root = root,
        .out_source = out_source,
        .out_start = if (spec.out_start) |s| try a.dupeZ(u8, s) else null,
        .out_target = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, spec.out_path }, 0),
        .home = try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ out_source, spec_mod.home_name }, 0),
        .tmp = try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ out_source, spec_mod.tmp_name }, 0),
        .inputs = inputs,
        .devs = devs,
        .cwd = try a.dupeZ(u8, spec.cwd),
        .argv = argv,
        .envp = envp,
        .uid_map = try std.fmt.allocPrint(a, "{d} {d} 1\n", .{ uid, uid }),
        .gid_map = try std.fmt.allocPrint(a, "{d} {d} 1\n", .{ gid, gid }),
        .limits = try a.dupe(Limit, set[0..n_set]),
        .output_paths = output_paths,
    };
}

/// Whether a source's mode is what the input's kind says.
fn kindMatches(kind: spec_mod.InputKind, mode: u32) bool {
    return switch (kind) {
        .directory => linux.S.ISDIR(mode),
        .file => linux.S.ISREG(mode) and mode & 0o111 == 0,
        .executable => linux.S.ISREG(mode) and mode & 0o111 != 0,
    };
}

// ---- The set-up, in the cloned process. ----

/// The `ST_*` flags of statfs a bind remount must keep (a mount from the runner's namespaces holds them locked), as `MS_*` flags.
const kept_flags = [_][2]u32{
    .{ 8, linux.MS.NOEXEC }, // ST_NOEXEC
    .{ 1024, linux.MS.NOATIME }, // ST_NOATIME
    .{ 2048, linux.MS.NODIRATIME }, // ST_NODIRATIME
    .{ 4096, linux.MS.RELATIME }, // ST_RELATIME
};

pub fn keptFlags(st_flags: i64) u32 {
    var ms: u32 = 0;
    for (kept_flags) |k| {
        if (st_flags & @as(i64, k[0]) != 0) ms |= k[1];
    }
    return ms;
}

const Setup = struct {
    sys_os: Os,
    step: Step = .parent_death_signal,
    index: u16 = 0,
    rc: usize = 0,

    /// `rc`, or the failure of `step` at `index`.
    fn check(s: *Setup, step: Step, index: usize, rc: usize) error{Failed}!usize {
        if (sys.failed(rc)) {
            s.step = step;
            s.index = @intCast(@min(index, std.math.maxInt(u16)));
            s.rc = rc;
            return error.Failed;
        }
        return rc;
    }

    /// A raw result that counts EEXIST as success.
    fn existing(rc: usize) usize {
        return if (linux.E.init(rc) == .EXIST) 0 else rc;
    }

    fn writeFile(s: *Setup, step: Step, path: [*:0]const u8, bytes: []const u8) error{Failed}!void {
        const fd: i32 = @intCast(try s.check(step, 0, sys.openat(s.sys_os, sys.AT_FDCWD, path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0)));
        defer _ = sys.close(s.sys_os, fd);
        const n = try s.check(step, 0, sys.write(s.sys_os, fd, bytes));
        if (n != bytes.len) _ = try s.check(step, 0, sys.errRc(.IO));
    }

    /// Makes the directories leading to `path` below `root`, then `path` itself: a directory, or an empty file to mount a file on.
    fn mountPoint(s: *Setup, step: Step, index: usize, root_len: usize, path: [:0]u8, dir: bool) error{Failed}!void {
        for (root_len + 1..path.len) |i| {
            if (path[i] != '/') continue;
            path[i] = 0;
            defer path[i] = '/';
            _ = try s.check(step, index, existing(sys.mkdirat(s.sys_os, sys.AT_FDCWD, path.ptr, 0o755)));
        }
        if (dir) {
            _ = try s.check(step, index, existing(sys.mkdirat(s.sys_os, sys.AT_FDCWD, path.ptr, 0o755)));
        } else {
            _ = try s.check(step, index, sys.mknodat(s.sys_os, sys.AT_FDCWD, path.ptr, linux.S.IFREG | 0o444));
        }
    }

    /// Binds `source` on `target`, then remounts it with `flags` and the flags the source's mount holds locked.
    fn bind(s: *Setup, steps: [3]Step, index: usize, source: [*:0]const u8, target: [*:0]const u8, flags: u32) error{Failed}!void {
        _ = try s.check(steps[0], index, sys.mount(s.sys_os, source, target, null, linux.MS.BIND, null));
        var st: sys.Statfs = .{};
        _ = try s.check(steps[1], index, sys.statfs(s.sys_os, target, &st));
        const remount = linux.MS.BIND | linux.MS.REMOUNT | linux.MS.NOSUID | linux.MS.NODEV | flags | keptFlags(st.flags);
        _ = try s.check(steps[2], index, sys.mount(s.sys_os, null, target, null, remount, null));
    }

    /// `fd` as the descriptor `to` of the command.
    fn stdio(s: *Setup, step: Step, fd: i32, to: i32) error{Failed}!void {
        // dup3 refuses a descriptor onto itself; one already in place only needs its close-on-exec flag cleared.
        _ = try s.check(step, 0, if (fd == to) sys.keepOnExec(s.sys_os, fd) else sys.dup3(s.sys_os, fd, to));
    }

    /// The init's part: the namespaces' maps and the file system, up to the working directory.
    fn filesystem(s: *Setup, plan: *const Plan) error{Failed}!void {
        const os = s.sys_os;
        // The runner's death kills the init, and with it the namespace.
        _ = try s.check(.parent_death_signal, 0, sys.prctl(os, .SET_PDEATHSIG, linux.SIG.KILL));
        try s.writeFile(.setgroups, "/proc/self/setgroups", "deny");
        try s.writeFile(.uid_map, "/proc/self/uid_map", plan.uid_map);
        try s.writeFile(.gid_map, "/proc/self/gid_map", plan.gid_map);
        // Nothing the command runs can trace the init or read its memory, a copy of the runner's. After the maps: a process that is not
        // dumpable has its /proc/self files owned by root, and could not write them.
        _ = try s.check(.not_dumpable, 0, sys.prctl(os, .SET_DUMPABLE, 0));
        _ = try s.check(.private_mounts, 0, sys.mount(os, null, "/", null, linux.MS.REC | linux.MS.PRIVATE, null));
        _ = try s.check(.root_tmpfs, 0, sys.mount(os, "tmpfs", plan.root.ptr, "tmpfs", linux.MS.NOSUID | linux.MS.NODEV, "mode=0755"));
        const root_len = plan.root.len;
        for (plan.inputs, 0..) |m, i| {
            try s.mountPoint(.input_mount_point, i, root_len, m.target, m.dir);
            try s.bind(.{ .input_bind, .input_statfs, .input_read_only }, i, m.source, m.target.ptr, linux.MS.RDONLY);
        }
        for (plan.devs, 0..) |m, i| {
            try s.mountPoint(.dev_mount_point, i, root_len, m.target, false);
            _ = try s.check(.dev_bind, i, sys.mount(os, m.source, m.target.ptr, null, linux.MS.BIND, null));
        }
        try s.mountPoint(.out_mount_point, 0, root_len, plan.out_target, true);
        try s.bind(.{ .out_bind, .out_statfs, .out_remount }, 0, plan.out_source.ptr, plan.out_target.ptr, 0);
        const read_only = linux.MS.BIND | linux.MS.REMOUNT | linux.MS.RDONLY | linux.MS.NOSUID | linux.MS.NODEV;
        _ = try s.check(.root_read_only, 0, sys.mount(os, null, plan.root.ptr, null, read_only, null));
        _ = try s.check(.enter_root, 0, sys.chdir(os, plan.root.ptr));
        _ = try s.check(.pivot_root, 0, sys.pivotRoot(os, ".", "."));
        _ = try s.check(.detach_old_root, 0, sys.umount2(os, ".", linux.MNT.DETACH));
        _ = try s.check(.cwd, 0, sys.chdir(os, plan.cwd.ptr));
    }

    /// The command's part, in its own process, up to the exec: descriptors, limits, signals.
    fn command(s: *Setup, plan: *const Plan, fds: Fds) error{Failed}!void {
        const os = s.sys_os;
        try s.stdio(.stdin, fds.null_in, 0);
        try s.stdio(.stdout, fds.out_w, 1);
        try s.stdio(.stderr, fds.err_w, 2);
        _ = try s.check(.close_fds, 0, sys.closeRange(os, 3, std.math.maxInt(u32), sys.CLOSE_RANGE_CLOEXEC));
        for (plan.limits, 0..) |l, i| _ = try s.check(.rlimit, i, sys.setrlimit(os, l.resource, l.value));
        for (1..65) |sig| {
            if (sig == linux.SIG.KILL or sig == linux.SIG.STOP) continue;
            _ = try s.check(.signals, sig, sys.defaultSignal(os, sig));
        }
        _ = try s.check(.signal_mask, 0, sys.clearSignalMask(os));
        // No capability, and none to come back: a runner that is root is root in the namespace, and an exec by root would get every
        // capability of the bounding set, enough to remount an input writable. Every capability the kernel has is dropped from the
        // bounding set (EINVAL: past its last one), then the sets are emptied, which empties the ambient set too.
        var cap: usize = 0;
        while (cap < 64) : (cap += 1) {
            const rc = sys.prctl(os, .CAPBSET_DROP, cap);
            if (linux.E.init(rc) == .INVAL) break;
            _ = try s.check(.bounding_set, cap, rc);
        }
        _ = try s.check(.capabilities, 0, sys.clearCapabilities(os));
        _ = try s.check(.no_new_privs, 0, sys.prctl(os, .SET_NO_NEW_PRIVS, 1));
        _ = try s.check(.setsid, 0, sys.setsid(os));
    }

    /// Writes the failure to the report pipe and exits.
    fn fail(s: *const Setup, report_w: i32) void {
        _ = sys.write(s.sys_os, report_w, &encodeFailure(s.step, s.index, sys.errno(s.rc)));
        sys.exitGroup(s.sys_os, setup_exit_code);
    }
};

/// A failed step's record on the report pipe: `F`, the step, its index (u16, little-endian), the errno (u16, little-endian).
pub const failure_len = 6;

pub fn encodeFailure(step: Step, index: u16, err: u16) [failure_len]u8 {
    var r: [failure_len]u8 = undefined;
    r[0] = 'F';
    r[1] = @intFromEnum(step);
    std.mem.writeInt(u16, r[2..4], index, .little);
    std.mem.writeInt(u16, r[4..6], err, .little);
    return r;
}

/// The command's wait status on the report pipe: `S` and the status (u32, little-endian).
pub const status_len = 5;

pub fn encodeStatus(status: u32) [status_len]u8 {
    var r: [status_len]u8 = undefined;
    r[0] = 'S';
    std.mem.writeInt(u32, r[1..5], status, .little);
    return r;
}

/// The init, PID 1 of the sandbox: the file system, then the command forked, then `reap`. Returns only on a fake os.
fn init(os: Os, plan: *const Plan, fds: Fds) void {
    var s = Setup{ .sys_os = os };
    s.filesystem(plan) catch return s.fail(fds.report_w);
    var args = sys.CloneArgs{ .exit_signal = linux.SIG.CHLD };
    const forked = s.check(.fork, 0, sys.clone3(os, &args)) catch return s.fail(fds.report_w);
    if (forked == 0) {
        s.command(plan, fds) catch return s.fail(fds.report_w);
        const rc = sys.execve(os, plan.argv[0].?, plan.argv.ptr, plan.envp.ptr);
        // The exec returned: it failed. One that returns without an error is a fake's: it is reported as the failure it would be.
        s.step = .exec;
        s.rc = if (sys.failed(rc)) rc else sys.errRc(.NOEXEC);
        return s.fail(fds.report_w);
    }
    reap(os, @intCast(forked), fds.report_w);
}

/// The init once the command runs. It closes every descriptor but the report pipe's, so nothing of the runner's stays open in the
/// sandbox; reaps every process that ends (orphans come to it); and when the command ends writes its status and exits.
fn reap(os: Os, command: i32, report_w: i32) void {
    // Below the report pipe from 3 (an empty range when it is 3 or less) and above it. The runner's stdin, stdout and stderr stay: they
    // are the runner's own, and the init never uses them.
    _ = sys.closeRange(os, 3, @bitCast(@as(isize, report_w) - 1), 0);
    _ = sys.closeRange(os, @intCast(report_w + 1), std.math.maxInt(u32), 0);
    while (true) {
        var status: u32 = 0;
        const rc = sys.wait4(os, -1, &status);
        if (rc == @as(usize, @intCast(command))) {
            _ = sys.write(os, report_w, &encodeStatus(status));
            return sys.exitGroup(os, 0);
        }
        // No child left before the command ended cannot happen; nothing else is to be waited for.
        if (sys.failed(rc) and linux.E.init(rc) != .INTR) return sys.exitGroup(os, setup_exit_code);
    }
}

// ---- The runner. ----

const Fds = struct {
    null_in: i32 = -1,
    report_r: i32 = -1,
    report_w: i32 = -1,
    out_r: i32 = -1,
    out_w: i32 = -1,
    err_r: i32 = -1,
    err_w: i32 = -1,

    fn closeOne(os: Os, fd: *i32) void {
        if (fd.* < 0) return;
        _ = sys.close(os, fd.*);
        fd.* = -1;
    }

    /// Closes the descriptors only the sandbox's processes use.
    fn closeChildEnds(f: *Fds, os: Os) void {
        closeOne(os, &f.null_in);
        closeOne(os, &f.report_w);
        closeOne(os, &f.out_w);
        closeOne(os, &f.err_w);
    }

    fn closeAll(f: *Fds, os: Os) void {
        f.closeChildEnds(os);
        closeOne(os, &f.report_r);
        closeOne(os, &f.out_r);
        closeOne(os, &f.err_r);
    }
};

/// One stream from the sandbox (stdout, stderr or the report), kept up to a limit.
const Log = struct {
    fd: *i32,
    limit: usize,
    bytes: std.ArrayList(u8) = .empty,
    cut: bool = false,

    /// Reads what is there; at the end of the stream, closes its descriptor.
    fn take(l: *Log, os: Os, a: Allocator) Allocator.Error!?usize {
        var buf: [65536]u8 = undefined;
        const n = sys.read(os, l.fd.*, &buf);
        if (sys.failed(n)) return if (linux.E.init(n) == .INTR) null else n;
        if (n == 0) {
            Fds.closeOne(os, l.fd);
            return null;
        }
        const room = l.limit - l.bytes.items.len;
        if (n > room) l.cut = true;
        try l.bytes.appendSlice(a, buf[0..@min(n, room)]);
        return null;
    }
};

/// The monotonic clock in nanoseconds, into `now`; the raw result of the call.
fn nowNs(os: Os, now: *u64) usize {
    var ts: linux.timespec = undefined;
    const rc = sys.clockMonotonic(os, &ts);
    now.* = if (sys.failed(rc)) 0 else @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
    return rc;
}

/// Kills the init, and with it every process of its namespace, and reaps it. For the runner's own failures after the clone; the results
/// of both calls are not looked at: the process is ours, so the kill fails only when it has already ended.
fn abandon(os: Os, pidfd: i32, pid: i32) void {
    _ = sys.pidfdSendSignal(os, pidfd, linux.SIG.KILL);
    var status: u32 = 0;
    _ = sys.wait4(os, pid, &status);
}

fn statusOf(wait_status: u32) spec_mod.Status {
    if (linux.W.IFEXITED(wait_status)) return .{ .exited = linux.W.EXITSTATUS(wait_status) };
    return .{ .signaled = @intCast(linux.W.TERMSIG(wait_status)) };
}

/// Whether `path` is a directory, a symbolic link not followed: null, or the errno of the failure (0: it is something else).
fn notDirectory(os: Os, path: [*:0]const u8) ?u16 {
    var st: linux.Statx = undefined;
    const rc = sys.statx(os, sys.AT_FDCWD, path, sys.AT_SYMLINK_NOFOLLOW, &st);
    return if (sys.failed(rc) or !linux.S.ISDIR(st.mode)) sys.errno(rc) else null;
}

/// Refuses an `out_path` below an input that does not hold a directory there, each name on the way a directory: the set-up makes mount
/// points and mounts through these names, and one that is a link would lead it elsewhere on the machine. And an `out_start` that is not
/// a directory.
fn checkOut(os: Os, a: Allocator, spec: Spec, diag: *Diagnostic) Error!void {
    if (spec_mod.outHolder(spec)) |i| {
        const in = spec.inputs[i];
        const place = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ in.source, spec.out_path[in.path.len..] }, 0);
        for (in.source.len + 1..place.len + 1) |k| {
            const end = place[k];
            if (end != '/' and end != 0) continue;
            place[k] = 0;
            defer place[k] = end;
            if (notDirectory(os, place.ptr)) |e| {
                diag.* = .{ .out_path = .{ .index = i, .errno = e } };
                return error.InputUnusable;
            }
        }
    }
    const start = spec.out_start orelse return;
    if (notDirectory(os, try a.dupeZ(u8, start))) |e| {
        diag.* = .{ .out_start = .{ .errno = e } };
        return error.InputUnusable;
    }
}

/// Runs `spec`; see the file comment. Everything the run allocates, the result included, comes from `a`, meant to be an arena the caller
/// frees as a whole. On an error `diag` says what failed. The directory `spec.dir` is left for the caller to remove, after a failure too.
pub fn run(os: Os, a: Allocator, spec: Spec, diag: *Diagnostic) Error!Result {
    diag.* = .none;
    if (try spec_mod.validate(a, spec)) |r| {
        diag.* = .{ .spec = r };
        return error.InvalidSpec;
    }
    for (spec.inputs, 0..) |in, i| {
        var st: linux.Statx = undefined;
        var buf: [4096]u8 = undefined;
        const source = std.fmt.bufPrintZ(&buf, "{s}", .{in.source}) catch {
            diag.* = .{ .input = .{ .index = i, .errno = @intFromEnum(linux.E.NAMETOOLONG) } };
            return error.InputUnusable;
        };
        const rc = sys.statx(os, sys.AT_FDCWD, source.ptr, 0, &st);
        if (sys.failed(rc) or !kindMatches(in.kind, st.mode)) {
            diag.* = .{ .input = .{ .index = i, .errno = sys.errno(rc) } };
            return error.InputUnusable;
        }
    }

    try checkOut(os, a, spec, diag);
    const plan = try makePlan(a, spec, sys.getuid(os), sys.getgid(os));

    const dirs = [_]struct { [*:0]const u8, Call }{
        .{ plan.dir.ptr, .make_dir },
        .{ plan.root.ptr, .make_root },
        .{ plan.out_source.ptr, .make_out },
        .{ plan.home.ptr, .make_home },
        .{ plan.tmp.ptr, .make_tmp },
    };
    for (dirs) |d| {
        const start = if (d[1] == .make_out) plan.out_start else null;
        const rc = if (start) |s| sys.rename(os, s.ptr, d[0]) else sys.mkdirat(os, sys.AT_FDCWD, d[0], 0o755);
        if (sys.failed(rc)) return callFailed(diag, d[1], rc);
    }

    var fds = Fds{};
    defer fds.closeAll(os);
    const null_rc = sys.openat(os, sys.AT_FDCWD, "/dev/null", .{ .CLOEXEC = true }, 0);
    if (sys.failed(null_rc)) return callFailed(diag, .open_null, null_rc);
    fds.null_in = @intCast(null_rc);
    const pairs = [_][2]*i32{ .{ &fds.report_r, &fds.report_w }, .{ &fds.out_r, &fds.out_w }, .{ &fds.err_r, &fds.err_w } };
    for (pairs) |p| {
        var two: [2]i32 = undefined;
        const rc = sys.pipe2(os, &two, .{ .CLOEXEC = true });
        if (sys.failed(rc)) return callFailed(diag, .pipe, rc);
        p[0].* = two[0];
        p[1].* = two[1];
    }

    var pidfd: i32 = -1;
    var args = sys.CloneArgs{ .flags = namespaces | linux.CLONE.PIDFD, .pidfd = @intFromPtr(&pidfd), .exit_signal = linux.SIG.CHLD };
    const cloned = sys.clone3(os, &args);
    if (sys.failed(cloned)) return callFailed(diag, .clone, cloned);
    if (cloned == 0) {
        init(os, &plan, fds);
        return error.ExitReturned;
    }
    const pid: i32 = @intCast(cloned);
    defer _ = sys.close(os, pidfd);
    fds.closeChildEnds(os);

    // Until the init is reaped, a failure of the run kills it, and with it the sandbox, and reaps it.
    const got = collect(os, a, spec, &fds, pidfd, diag) catch |e| {
        abandon(os, pidfd, pid);
        return e;
    };
    var init_status: u32 = 0;
    const waited = sys.wait4(os, pid, &init_status);
    if (sys.failed(waited)) {
        abandon(os, pidfd, pid);
        return callFailed(diag, .wait, waited);
    }

    const rep = got.report;
    if (rep.len >= failure_len and rep[0] == 'F') {
        diag.* = .{ .setup = .{
            .step = std.meta.intToEnum(Step, rep[1]) catch .exec,
            .index = std.mem.readInt(u16, rep[2..4], .little),
            .errno = std.mem.readInt(u16, rep[4..6], .little),
        } };
        return error.SetupFailed;
    }
    // No record: the init was killed before the command ended (by the timeout, or by the kernel); its own status says how.
    var status = init_status;
    if (rep.len == status_len and rep[0] == 'S') {
        status = std.mem.readInt(u32, rep[1..5], .little);
    } else if (rep.len != 0) return callFailed(diag, .read_report, sys.errRc(.IO));

    const states = try a.alloc(spec_mod.OutputState, spec.outputs.len);
    if (outputs.check(os, plan.out_source.ptr, spec.outputs, plan.output_paths, states)) |f| {
        diag.* = .{ .output = f };
        return error.RunFailed;
    }
    return .{
        .status = if (got.timed_out) .timed_out else statusOf(status),
        .stdout = got.out.bytes.items,
        .stderr = got.err.bytes.items,
        .stdout_cut = got.out.cut,
        .stderr_cut = got.err.cut,
        .outputs = states,
    };
}

const Collected = struct {
    out: Log,
    err: Log,
    /// The report's records; a report longer than both is refused here.
    report: []const u8,
    timed_out: bool,
};

/// Reads stdout, stderr and the report until all three end and the init has exited, and kills the init when the timeout passes.
fn collect(os: Os, a: Allocator, spec: Spec, fds: *Fds, pidfd: i32, diag: *Diagnostic) Error!Collected {
    var out = Log{ .fd = &fds.out_r, .limit = spec.limits.log_bytes };
    var err = Log{ .fd = &fds.err_r, .limit = spec.limits.log_bytes };
    // Room for both records (a command that fails before its exec reports its step, and the init then its status); more is refused.
    var report = Log{ .fd = &fds.report_r, .limit = failure_len + status_len };
    var exited = false;
    var timed_out = false;
    var deadline: ?u64 = null;
    if (spec.timeout_ns) |t| {
        var now: u64 = 0;
        const rc = nowNs(os, &now);
        if (sys.failed(rc)) return callFailed(diag, .clock, rc);
        // A deadline past the clock's range is no deadline.
        deadline = std.math.add(u64, now, t) catch null;
    }
    while (!exited or fds.out_r >= 0 or fds.err_r >= 0 or fds.report_r >= 0) {
        var wait: linux.timespec = undefined;
        var wait_ptr: ?*const linux.timespec = null;
        if (deadline != null and !timed_out) {
            const d = deadline.?;
            var now: u64 = 0;
            const rc = nowNs(os, &now);
            if (sys.failed(rc)) return callFailed(diag, .clock, rc);
            if (now >= d) {
                // The init: the kernel kills every other process of its namespace.
                _ = sys.pidfdSendSignal(os, pidfd, linux.SIG.KILL);
                timed_out = true;
                continue;
            }
            wait = .{ .sec = @intCast((d - now) / std.time.ns_per_s), .nsec = @intCast((d - now) % std.time.ns_per_s) };
            wait_ptr = &wait;
        }
        var polled: [4]linux.pollfd = undefined;
        var n: usize = 0;
        for ([_]i32{ fds.out_r, fds.err_r, fds.report_r, if (exited) -1 else pidfd }) |fd| {
            if (fd < 0) continue;
            polled[n] = .{ .fd = fd, .events = linux.POLL.IN, .revents = 0 };
            n += 1;
        }
        const ready = sys.ppoll(os, polled[0..n], wait_ptr);
        if (sys.failed(ready)) {
            if (linux.E.init(ready) == .INTR) continue;
            return callFailed(diag, .poll, ready);
        }
        for (polled[0..n]) |p| {
            if (p.revents == 0) continue;
            if (p.fd == pidfd) {
                exited = true;
                continue;
            }
            const log = if (p.fd == fds.out_r) &out else if (p.fd == fds.err_r) &err else &report;
            if (try log.take(os, a)) |rc| return callFailed(diag, if (log == &report) .read_report else .read_log, rc);
        }
    }
    if (report.cut) return callFailed(diag, .read_report, sys.errRc(.IO));
    return .{ .out = out, .err = err, .report = report.bytes.items, .timed_out = timed_out };
}

fn callFailed(diag: *Diagnostic, what: Call, rc: usize) Error {
    diag.* = .{ .call = .{ .what = what, .errno = sys.errno(rc) } };
    return error.RunFailed;
}
