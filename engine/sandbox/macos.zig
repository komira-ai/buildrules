//! The macOS sandbox: `run` starts one process with only its declared inputs, read-only, one writable outputs directory, exactly the
//! environment it is given, no network, none of the runner's descriptors, and limits; it waits for it, kills every process it started
//! when it ends or when the timeout passes, and says what it found at each declared output. It takes the `Spec` and gives the `Result`
//! of spec.zig, as linux.zig does.
//!
//! How. macOS has no namespaces and no chroot for a user who is not root, so the sandbox is a Seatbelt profile, the kernel's sandbox,
//! applied by the command's own process just before its exec, over a directory the run lays out. The run makes `<dir>/root` and
//! `<dir>/out`, the second empty or the directory `out_start` moved there (`dir` here is the real path of `spec.dir`), copies each input to
//! `<root><path>` with clonefile (copy on write: no data is copied, and the copy is not the source, so nothing the command does reaches a
//! source), and makes `<root><out_path>` a symbolic link to `<dir>/out`. When `out_path` is below an input, a link would not do: `..` of a
//! working directory there would lead out of `root`, not to what is beside it in the input. So the outputs directory itself is moved over
//! the input's copy: the copy's directory goes to `<dir>/covered`, which the profile refuses, `<dir>/out` to `<root><out_path>`, and once
//! the processes have ended, or the run has failed, back to `<dir>/out`. The profile (`profile`) denies everything, then allows reading and
//! executing below `root`; reading, writing and executing below the outputs directory, where it is while the command runs; what every
//! program needs to start (reading the system's libraries and the dyld cache, the names in `/`, the metadata of `/` and of each directory
//! down to `dir`, sysctls); reading /dev/null, /dev/zero, /dev/random and /dev/urandom and writing the first two; forking, and signalling
//! the processes of its own sandbox. It ends with denies of the network and of making a set-user-ID file, which no rule after them lifts. A
//! profile holds for the process and everything it starts, for good, and macOS lets no process under a profile apply another (EPERM), so
//! the command cannot loosen it.
//!
//! The command runs in `<root><cwd>`, from `<root><argv[0]>`, with `HOME` and `TMPDIR` at `.home` and `.tmp` of the outputs directory: the
//! machine's paths, not the sandbox's. An absolute sandbox path in an argument does not name an input; a command names its inputs relative
//! to its working directory, as an action does.
//!
//! The process. The runner forks; the child sets stdin to /dev/null and stdout and stderr to pipes, makes every other descriptor it has
//! close on exec, sets the limits, puts every signal at its default with none blocked, starts a session of its own, enters the working
//! directory, applies the profile and execs. A step that fails writes a record to the report pipe (`encodeFailure`) and exits 127; a
//! successful exec closes the pipe. The runner reads stdout, stderr and the report and watches the child's end in one kqueue. When the
//! child ends, or the timeout passes, it kills every process of the sandbox (`sweep`): macOS has no PID namespace, so they are found by
//! their profile. Of the user's processes, each one whose profile allows reading `root` and denies reading `<dir>/canary` (a directory
//! the run makes beside `root`, which a profile that names `root` and not `dir` refuses; it exists, so a profile that allows reading
//! `dir` is not taken for this run's) is stopped, the list read again until none is running, and then each is killed, until none is
//! left. That finds a process that left the command's session and was handed to launchd, which a process group would not.
//!
//! What it cannot stop, or does differently from linux.zig:
//! - Inside another sandbox (a farm Mac's job runs under one) every run fails at `apply_profile` with EPERM: the command never runs
//!   without the profile.
//! - The address-space limit: macOS does not enforce RLIMIT_AS, so a spec that sets it is refused (`Unsupported`), not run without it.
//! - What the profile allows to read: the system's libraries, frameworks and dyld cache, every sysctl (the host name among them), the
//!   names in `/` (dyld reads it as a program starts), and the metadata of the directories above `root` (their own names and modes,
//!   not their entries).
//! - A refused path is EPERM, not ENOENT: the machine's file system is there, the profile refuses it.
//! - clonefile needs the input and `dir` on one APFS volume; an input it cannot copy is refused (`InputUnusable`, with its errno).
//! - With `out_path` below an input, the directory the input holds there and the one holding it must be writable by their owner, and so
//!   must the outputs directory when the command ends (`uncover_out`): moving a directory changes it and what holds it.
//! - The processes limit is RLIMIT_NPROC, which counts every process of the user, as on Linux.
//! - A process stuck in the kernel stops and dies only when it leaves it; the sweep reads the list again until it has.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sys = @import("os.zig");
const m = sys.mac;
const spec_mod = @import("spec.zig");
const outputs = @import("outputs.zig");
const macos_outputs = @import("macos_outputs.zig");

pub const Mac = sys.Mac;
pub const Spec = spec_mod.Spec;
pub const Result = spec_mod.Result;

/// The exit code of the child when a step of the set-up failed.
pub const setup_exit_code = 127;

/// How many descriptors of the runner's the child reads in one list, and how many processes of the user the sweep reads; a list that
/// fills its buffer is refused (ENOBUFS) rather than read in part.
pub const max_fds = 1 << 14;
pub const max_pids = 1 << 14;

/// The steps of the set-up in the child, in the order they run.
pub const Step = enum(u8) {
    stdin,
    stdout,
    stderr,
    close_fds,
    rlimit,
    signals,
    signal_mask,
    setsid,
    cwd,
    apply_profile,
    exec,
};

/// A call the runner makes outside the sandbox.
pub const Call = enum {
    make_dir,
    real_dir,
    make_root,
    /// The making of the outputs directory, or the move of `out_start` into its place.
    make_out,
    make_home,
    make_tmp,
    make_canary,
    make_parent,
    link_out,
    /// The moves that put the outputs directory over the directory the input holds at `out_path`: that one away, then this one in.
    cover_input,
    /// The move of the outputs directory back to `<dir>/out`.
    uncover_out,
    open_null,
    pipe,
    kqueue,
    watch_logs,
    fork,
    watch,
    read_report,
    clock,
    poll,
    read_log,
    wait,
    sweep,
};

/// What this sandbox cannot do for a spec.
pub const Unsupported = enum {
    /// An address-space limit: macOS does not enforce RLIMIT_AS.
    address_space,
    /// A real path of `dir` holding `"`, `\` or a control character, which the profile cannot hold.
    dir_path,
    /// An `out_path` below an input holding one of those: the profile names it.
    out_path,
};

/// Why a run failed, beside its error.
pub const Diagnostic = union(enum) {
    none,
    /// error.InvalidSpec: what `spec.validate` refused.
    spec: spec_mod.Refusal,
    /// error.Unsupported.
    unsupported: Unsupported,
    /// error.InputUnusable: an input's source could not be read or copied (`errno`), or it is not what the input's kind says (`errno` 0).
    input: struct { index: usize, errno: u16 },
    /// error.InputUnusable: the input `index`, which `out_path` is below, holds no directory there reached through directories alone:
    /// `errno`, or 0 for a link or a file at `out_path` or on the way to it.
    out_path: struct { index: usize, errno: u16 },
    /// error.InputUnusable: `out_start` could not be read (`errno`), or it is not a directory (`errno` 0).
    out_start: struct { errno: u16 },
    /// error.RunFailed: a call of the runner itself failed; `index` is the input of `make_parent` (`inputs.len`: the outputs link's).
    call: struct { what: Call, index: usize = 0, errno: u16 },
    /// error.SetupFailed: a step of the set-up in the child failed, at the limit, signal or descriptor `index` of that step.
    setup: struct { step: Step, index: u16, errno: u16 },
    /// error.RunFailed: a call failed while the outputs were read, after the processes had ended.
    output: outputs.Failure,
};

pub const Error = error{
    InvalidSpec,
    Unsupported,
    InputUnusable,
    RunFailed,
    SetupFailed,
    /// The exit returned in the forked process, which libSystem's never does: a test's fake ran the set-up in the test process.
    ExitReturned,
    OutOfMemory,
};

/// The profile's first lines: deny everything, then what every program needs to start.
const profile_head =
    \\(version 1)
    \\(deny default)
    \\(allow process-fork)
    \\(allow signal (target same-sandbox))
    \\(allow process-info* (target self))
    \\(allow sysctl-read)
    \\(allow file-read-data (literal "/"))
    \\(allow file-read* file-map-executable (subpath "/usr/lib") (subpath "/System/Library") (subpath "/System/Cryptexes")
    \\  (subpath "/System/Volumes/Preboot/Cryptexes") (subpath "/private/var/db/dyld"))
    \\(allow file-read* (literal "/dev/null") (literal "/dev/zero") (literal "/dev/random") (literal "/dev/urandom"))
    \\(allow file-write-data (literal "/dev/null") (literal "/dev/zero"))
    \\
;

/// The profile's last lines, which win over every allow before them.
const profile_tail =
    \\(deny network*)
    \\(deny file-write-setugid)
    \\
;

/// Whether `path` can be written between double quotes in a profile: no `"`, no `\`, no control character. A path is refused, never
/// escaped.
pub fn quotable(path: []const u8) bool {
    for (path) |b| {
        if (b == '"' or b == '\\' or b < 0x20 or b == 0x7f) return false;
    }
    return true;
}

/// Where `writeProfile` writes: with no buffer it only counts the bytes, so the profile is measured, allocated once and then written.
const Sink = struct {
    buf: ?[]u8 = null,
    len: usize = 0,

    fn put(s: *Sink, bytes: []const u8) void {
        if (s.buf) |b| @memcpy(b[s.len..][0..bytes.len], bytes);
        s.len += bytes.len;
    }

    /// ` (<kind> "<path><suffix>")`.
    fn literal(s: *Sink, kind: []const u8, path: []const u8, suffix: []const u8) void {
        for ([_][]const u8{ " (", kind, " \"", path, suffix, "\")" }) |part| s.put(part);
    }
};

/// The profile of a run whose real directory is `dir` (absolute, `quotable`), its root `<dir>/root` and its outputs directory
/// `out_dir` (`quotable` too).
pub fn profile(a: Allocator, dir: []const u8, out_dir: []const u8) Allocator.Error![:0]u8 {
    var count: Sink = .{};
    writeProfile(&count, dir, out_dir);
    const out = try a.allocSentinel(u8, count.len, 0);
    var sink: Sink = .{ .buf = out };
    writeProfile(&sink, dir, out_dir);
    return out;
}

fn writeProfile(s: *Sink, dir: []const u8, out_dir: []const u8) void {
    s.put(profile_head);
    // A program's start reads the metadata of the directories down to its own (its real path).
    s.put("(allow file-read-metadata");
    s.literal("literal", "/", "");
    var from: usize = 1;
    while (std.mem.indexOfScalarPos(u8, dir, from, '/')) |slash| : (from = slash + 1) s.literal("literal", dir[0..slash], "");
    s.literal("literal", dir, "");
    s.put(")\n(allow file-read* file-map-executable process-exec");
    s.literal("subpath", dir, "/root");
    s.put(")\n(allow file-read* file-write* file-link file-clone file-map-executable process-exec");
    s.literal("subpath", out_dir, "");
    s.put(")\n");
    s.put(profile_tail);
}

const Limit = struct { resource: usize, value: u64 };

/// Everything the child needs, made before the fork, so the set-up allocates nothing.
const Plan = struct {
    root: [:0]const u8,
    /// `<dir>/out`, where the outputs directory is made and where it is when the run ends.
    out: [:0]const u8,
    out_start: ?[:0]const u8,
    home: [:0]const u8,
    tmp: [:0]const u8,
    canary: [:0]const u8,
    targets: [][:0]u8,
    /// `<root><out_path>`: the link to `out`; or, when an input holds `out_path`, where the outputs directory is while the command runs.
    out_place: [:0]u8,
    /// Where the directory an input holds at `out_path` goes; null when no input holds it.
    covered: ?[:0]const u8,
    exe: [:0]const u8,
    cwd: [:0]const u8,
    argv: [:null]?[*:0]const u8,
    envp: [:null]?[*:0]const u8,
    profile: [:0]const u8,
    limits: []const Limit,
    fd_list: []u8,
    pids: []i32,
};

fn makePlan(a: Allocator, spec: Spec, dir: []const u8) Allocator.Error!Plan {
    const root = try std.fmt.allocPrintSentinel(a, "{s}/root", .{dir}, 0);
    const out = try std.fmt.allocPrintSentinel(a, "{s}/out", .{dir}, 0);
    const targets = try a.alloc([:0]u8, spec.inputs.len);
    for (spec.inputs, targets) |in, *t| t.* = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, in.path }, 0);
    const argv = try a.allocSentinel(?[*:0]const u8, spec.argv.len, null);
    for (spec.argv, argv) |s, *p| p.* = (try a.dupeZ(u8, s)).ptr;
    const home = try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ out, spec_mod.home_name }, 0);
    const tmp = try std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ out, spec_mod.tmp_name }, 0);
    const out_place = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, spec.out_path }, 0);
    const over = spec_mod.outHolder(spec) != null;
    const run_out = if (over) out_place else out;
    const envp = try a.allocSentinel(?[*:0]const u8, spec.env.len + 2, null);
    for (spec.env, envp[0..spec.env.len]) |e, *p| p.* = (try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ e.name, e.value }, 0)).ptr;
    envp[spec.env.len] = (try std.fmt.allocPrintSentinel(a, "HOME={s}/{s}", .{ run_out, spec_mod.home_name }, 0)).ptr;
    envp[spec.env.len + 1] = (try std.fmt.allocPrintSentinel(a, "TMPDIR={s}/{s}", .{ run_out, spec_mod.tmp_name }, 0)).ptr;
    const wanted = [_]struct { usize, ?u64 }{ .{ m.RLIMIT_FSIZE, spec.limits.file_size }, .{ m.RLIMIT_NPROC, spec.limits.processes } };
    var set: [wanted.len]Limit = undefined;
    var n_set: usize = 0;
    for (wanted) |w| {
        const v = w[1] orelse continue;
        set[n_set] = .{ .resource = w[0], .value = v };
        n_set += 1;
    }
    return .{
        .root = root,
        .out = out,
        .out_start = if (spec.out_start) |s| try a.dupeZ(u8, s) else null,
        .home = home,
        .tmp = tmp,
        .canary = try std.fmt.allocPrintSentinel(a, "{s}/canary", .{dir}, 0),
        .targets = targets,
        .out_place = out_place,
        .covered = if (over) try std.fmt.allocPrintSentinel(a, "{s}/covered", .{dir}, 0) else null,
        .exe = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, spec.argv[0] }, 0),
        .cwd = if (spec.cwd.len == 1) root else try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ root, spec.cwd }, 0),
        .argv = argv,
        .envp = envp,
        .profile = try profile(a, dir, run_out),
        .limits = try a.dupe(Limit, set[0..n_set]),
        .fd_list = try a.alloc(u8, max_fds * m.fd_info_len),
        .pids = try a.alloc(i32, max_pids),
    };
}

/// Whether a source's mode is what the input's kind says.
fn kindMatches(kind: spec_mod.InputKind, mode: u32) bool {
    const t = mode & m.S_IFMT;
    return switch (kind) {
        .directory => t == m.S_IFDIR,
        .file => t == m.S_IFREG and mode & 0o111 == 0,
        .executable => t == m.S_IFREG and mode & 0o111 != 0,
    };
}

// ---- The set-up, in the child. ----

const Setup = struct {
    sm: Mac,
    step: Step = .stdin,
    index: u16 = 0,
    rc: isize = 0,

    /// `rc`, or the failure of `step` at `index`.
    fn check(s: *Setup, step: Step, index: usize, rc: isize) error{Failed}!isize {
        if (m.failed(rc)) {
            s.step = step;
            s.index = @intCast(@min(index, std.math.maxInt(u16)));
            s.rc = rc;
            return error.Failed;
        }
        return rc;
    }

    /// `fd` as the descriptor `to` of the command.
    fn stdio(s: *Setup, step: Step, fd: i32, to: i32) error{Failed}!void {
        // A descriptor already in place only needs its close-on-exec flag cleared.
        _ = try s.check(step, 0, if (fd == to) m.setCloexec(s.sm, fd, false) else m.dup2(s.sm, fd, to));
    }

    /// Everything up to the exec: descriptors, limits, signals, session, working directory, profile.
    fn command(s: *Setup, plan: *const Plan, fds: Fds) error{Failed}!void {
        const sm = s.sm;
        try s.stdio(.stdin, fds.null_in, 0);
        try s.stdio(.stdout, fds.out_w, 1);
        try s.stdio(.stderr, fds.err_w, 2);
        // Every descriptor of the runner's above 2 closes at the exec. The report pipe's already does, and is written to until then.
        const listed: usize = @intCast(try s.check(.close_fds, 0, m.listFds(sm, plan.fd_list)));
        if (listed >= plan.fd_list.len) _ = try s.check(.close_fds, 0, m.err(.NOBUFS));
        var off: usize = 0;
        while (off + m.fd_info_len <= listed) : (off += m.fd_info_len) {
            const fd = std.mem.readInt(i32, plan.fd_list[off..][0..4], .little);
            if (fd <= 2 or fd == fds.report_w) continue;
            _ = try s.check(.close_fds, @intCast(fd), m.setCloexec(sm, fd, true));
        }
        for (plan.limits, 0..) |l, i| _ = try s.check(.rlimit, i, m.setrlimit(sm, l.resource, l.value));
        for (1..m.NSIG) |sig| {
            if (sig == m.SIGKILL or sig == m.SIGSTOP) continue;
            _ = try s.check(.signals, sig, m.defaultSignal(sm, sig));
        }
        _ = try s.check(.signal_mask, 0, m.clearSignalMask(sm));
        _ = try s.check(.setsid, 0, m.setsid(sm));
        _ = try s.check(.cwd, 0, m.chdir(sm, plan.cwd.ptr));
        _ = try s.check(.apply_profile, 0, m.sandboxInit(sm, plan.profile.ptr));
    }

    /// Writes the failure to the report pipe and exits.
    fn fail(s: *const Setup, report_w: i32) void {
        _ = m.write(s.sm, report_w, &encodeFailure(s.step, s.index, m.errno(s.rc)));
        m.exit(s.sm, setup_exit_code);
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

/// The child: the set-up, then the exec. Returns only on a fake.
fn child(sm: Mac, plan: *const Plan, fds: Fds) void {
    var s = Setup{ .sm = sm };
    s.command(plan, fds) catch return s.fail(fds.report_w);
    const rc = m.execve(sm, plan.exe.ptr, plan.argv.ptr, plan.envp.ptr);
    // The exec returned: it failed. One that returns without an error is a fake's: it is reported as the failure it would be.
    s.step = .exec;
    s.rc = if (m.failed(rc)) rc else m.err(.NOEXEC);
    s.fail(fds.report_w);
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
    kq: i32 = -1,

    fn closeOne(sm: Mac, fd: *i32) void {
        if (fd.* < 0) return;
        _ = m.close(sm, fd.*);
        fd.* = -1;
    }

    /// Closes the descriptors only the child uses.
    fn closeChildEnds(f: *Fds, sm: Mac) void {
        closeOne(sm, &f.null_in);
        closeOne(sm, &f.report_w);
        closeOne(sm, &f.out_w);
        closeOne(sm, &f.err_w);
    }

    fn closeAll(f: *Fds, sm: Mac) void {
        f.closeChildEnds(sm);
        closeOne(sm, &f.report_r);
        closeOne(sm, &f.out_r);
        closeOne(sm, &f.err_r);
        closeOne(sm, &f.kq);
    }
};

/// One stream from the child (stdout, stderr or the report), kept up to a limit.
const Log = struct {
    fd: *i32,
    limit: usize,
    bytes: std.ArrayList(u8) = .empty,
    cut: bool = false,

    /// Reads what is there; at the end of the stream, closes its descriptor. Null, or the raw result of a read that failed.
    fn take(l: *Log, sm: Mac, a: Allocator) Allocator.Error!?isize {
        var buf: [65536]u8 = undefined;
        const n = m.read(sm, l.fd.*, &buf);
        if (m.failed(n)) return if (m.is(n, .INTR)) null else n;
        if (n == 0) {
            Fds.closeOne(sm, l.fd);
            return null;
        }
        const got: usize = @intCast(n);
        const room = l.limit - l.bytes.items.len;
        if (got > room) l.cut = true;
        try l.bytes.appendSlice(a, buf[0..@min(got, room)]);
        return null;
    }
};

/// The monotonic clock in nanoseconds, into `now`; the raw result of the call.
fn nowNs(sm: Mac, now: *u64) isize {
    var ts: m.Timespec = .{};
    const rc = m.clock(sm, &ts);
    now.* = if (m.failed(rc)) 0 else @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
    return rc;
}

/// Whether `pid` runs under this run's profile: one that allows reading `root` and denies reading the canary, which exists. Every
/// process the command starts inherits the profile and cannot shed it.
fn ours(sm: Mac, plan: *const Plan, pid: i32) bool {
    return m.sandboxed(sm, pid) == 1 and m.sandboxAllows(sm, pid, "file-read-data", plan.root.ptr) == 0 and
        m.sandboxAllows(sm, pid, "file-read-data", plan.canary.ptr) == 1;
}

/// Kills every process of the sandbox: reads the user's processes, stops each live one under the run's profile and reads them again
/// until none is running, then kills each the same way until a read finds none. A process that has ended and waits to be reaped is
/// not live. 0, or the raw result of a list that failed.
fn sweep(sm: Mac, plan: *const Plan, uid: usize) isize {
    // Each is stopped first: a stopped process cannot fork, and keeps its place under RLIMIT_NPROC, so no process of the sandbox can
    // start another while they are killed. Killed straight away, each one killed frees a place a fork bomb fills again.
    const stopped = signalAll(sm, plan, uid, m.SIGSTOP);
    if (m.failed(stopped)) return stopped;
    return signalAll(sm, plan, uid, m.SIGKILL);
}

/// Sends `sig` to each live process of the sandbox, the list read again until it has none to send it to: for SIGSTOP, none that is
/// not stopped yet; for SIGKILL, none at all.
fn signalAll(sm: Mac, plan: *const Plan, uid: usize, sig: usize) isize {
    while (true) {
        const bytes = m.listPids(sm, uid, plan.pids);
        if (m.failed(bytes)) return bytes;
        const count: usize = @intCast(@divTrunc(bytes, @sizeOf(i32)));
        if (count >= plan.pids.len) return m.err(.NOBUFS);
        var live: usize = 0;
        for (plan.pids[0..count]) |pid| {
            if (pid <= 0 or !ours(sm, plan, pid)) continue;
            var info: [m.proc_info_len]u8 = undefined;
            // Gone since the list was read, or ended: nothing to signal.
            if (m.failed(m.procInfo(sm, pid, &info))) continue;
            const status = std.mem.readInt(u32, info[4..8], .little);
            if (status == m.SZOMB or (sig == m.SIGSTOP and status == m.SSTOP)) continue;
            live += 1;
            _ = m.kill(sm, pid, sig);
        }
        if (live == 0) return 0;
    }
}

/// Kills the child and every process of the sandbox, and reaps the child. For the runner's own failures after the fork; the results
/// are not looked at: the child is ours, and the run has already failed.
fn abandon(sm: Mac, plan: *const Plan, uid: usize, pid: i32) void {
    _ = m.kill(sm, pid, m.SIGKILL);
    _ = sweep(sm, plan, uid);
    var status: u32 = 0;
    _ = m.waitpid(sm, pid, &status);
}

fn statusOf(wait_status: u32) spec_mod.Status {
    if (wait_status & 0x7f == 0) return .{ .exited = @truncate(wait_status >> 8) };
    return .{ .signaled = @truncate(wait_status & 0x7f) };
}

fn callFailed(diag: *Diagnostic, what: Call, index: usize, rc: isize) Error {
    diag.* = .{ .call = .{ .what = what, .index = index, .errno = m.errno(rc) } };
    return error.RunFailed;
}

fn inputFailed(diag: *Diagnostic, index: usize, rc: isize) Error {
    diag.* = .{ .input = .{ .index = index, .errno = m.errno(rc) } };
    return error.InputUnusable;
}

/// Whether `path` is a directory, a symbolic link not followed: null, or the errno of the failure (0: it is something else).
fn notDirectory(sm: Mac, path: [*:0]const u8) ?u16 {
    const mode = m.mode(sm, m.AT_FDCWD, path, false);
    return if (m.failed(mode) or !kindMatches(.directory, @intCast(mode))) m.errno(mode) else null;
}

/// Refuses an `out_path` below an input that does not hold a directory there, each name on the way a directory: the set-up moves
/// directories through these names, and one that is a link would lead it elsewhere on the machine. And an `out_start` that is not a
/// directory. `sources` are the inputs' real paths.
fn checkOut(sm: Mac, a: Allocator, spec: Spec, sources: []const [:0]const u8, diag: *Diagnostic) Error!void {
    if (spec_mod.outHolder(spec)) |i| {
        const source = sources[i];
        const place = try std.fmt.allocPrintSentinel(a, "{s}{s}", .{ source, spec.out_path[spec.inputs[i].path.len..] }, 0);
        for (source.len + 1..place.len + 1) |k| {
            const end = place[k];
            if (end != '/' and end != 0) continue;
            place[k] = 0;
            defer place[k] = end;
            if (notDirectory(sm, place.ptr)) |e| {
                diag.* = .{ .out_path = .{ .index = i, .errno = e } };
                return error.InputUnusable;
            }
        }
        if (!quotable(spec.out_path)) {
            diag.* = .{ .unsupported = .out_path };
            return error.Unsupported;
        }
    }
    const start = spec.out_start orelse return;
    if (notDirectory(sm, try a.dupeZ(u8, start))) |e| {
        diag.* = .{ .out_start = .{ .errno = e } };
        return error.InputUnusable;
    }
}

/// Puts the outputs directory at `out_path` once the inputs are laid out: a link to it, or, over the directory an input holds there
/// (moved to `covered`), itself. `n_inputs` is the index a failure to make the link's parents is given.
fn placeOut(sm: Mac, plan: *const Plan, n_inputs: usize, diag: *Diagnostic) Error!void {
    if (plan.covered) |covered| {
        for ([_][2][*:0]const u8{ .{ plan.out_place.ptr, covered.ptr }, .{ plan.out.ptr, plan.out_place.ptr } }) |move| {
            const rc = m.rename(sm, move[0], move[1]);
            if (m.failed(rc)) return callFailed(diag, .cover_input, 0, rc);
        }
        return;
    }
    const p = parents(sm, plan.root.len, plan.out_place);
    if (m.failed(p)) return callFailed(diag, .make_parent, n_inputs, p);
    const linked = m.symlink(sm, plan.out.ptr, plan.out_place.ptr);
    if (m.failed(linked)) return callFailed(diag, .link_out, 0, linked);
}

/// Moves the outputs directory from over an input back to `<dir>/out`: 0, or the raw result of the move that failed.
fn takeOut(sm: Mac, plan: *const Plan) isize {
    return if (plan.covered == null) 0 else m.rename(sm, plan.out_place.ptr, plan.out.ptr);
}

/// Makes the directories between `root` and `path` (`path` itself excluded), those already there kept.
fn parents(sm: Mac, root_len: usize, path: [:0]u8) isize {
    for (root_len + 1..path.len) |i| {
        if (path[i] != '/') continue;
        path[i] = 0;
        defer path[i] = '/';
        const rc = m.mkdir(sm, path.ptr, 0o755);
        if (m.failed(rc) and !m.is(rc, .EXIST)) return rc;
    }
    return 0;
}

/// Runs `spec`; see the file comment. Everything the run allocates, the result included, comes from `a`, meant to be an arena the caller
/// frees as a whole. On an error `diag` says what failed. The directory `spec.dir` is left for the caller to remove, after a failure too.
pub fn run(sm: Mac, a: Allocator, spec: Spec, diag: *Diagnostic) Error!Result {
    diag.* = .none;
    if (try spec_mod.validate(a, spec)) |r| {
        diag.* = .{ .spec = r };
        return error.InvalidSpec;
    }
    if (spec.limits.address_space != null) {
        diag.* = .{ .unsupported = .address_space };
        return error.Unsupported;
    }
    const sources = try a.alloc([:0]const u8, spec.inputs.len);
    for (spec.inputs, sources, 0..) |in, *real, i| {
        var buf: [m.path_max]u8 = undefined;
        const rc = m.realpath(sm, (try a.dupeZ(u8, in.source)).ptr, &buf);
        if (m.failed(rc)) return inputFailed(diag, i, rc);
        real.* = try a.dupeZ(u8, buf[0..@intCast(rc)]);
        const mode = m.mode(sm, m.AT_FDCWD, real.ptr, true);
        if (m.failed(mode) or !kindMatches(in.kind, @intCast(mode))) return inputFailed(diag, i, mode);
    }
    try checkOut(sm, a, spec, sources, diag);

    const dir_z = try a.dupeZ(u8, spec.dir);
    const made = m.mkdir(sm, dir_z.ptr, 0o755);
    if (m.failed(made)) return callFailed(diag, .make_dir, 0, made);
    var dir_buf: [m.path_max]u8 = undefined;
    const dir_len = m.realpath(sm, dir_z.ptr, &dir_buf);
    if (m.failed(dir_len)) return callFailed(diag, .real_dir, 0, dir_len);
    const dir = dir_buf[0..@intCast(dir_len)];
    if (!quotable(dir)) {
        diag.* = .{ .unsupported = .dir_path };
        return error.Unsupported;
    }
    const plan = try makePlan(a, spec, dir);
    const uid: usize = @bitCast(m.getuid(sm));

    const dirs = [_]struct { [*:0]const u8, Call }{
        .{ plan.root.ptr, .make_root },
        .{ plan.out.ptr, .make_out },
        .{ plan.home.ptr, .make_home },
        .{ plan.tmp.ptr, .make_tmp },
        .{ plan.canary.ptr, .make_canary },
    };
    for (dirs) |d| {
        const start = if (d[1] == .make_out) plan.out_start else null;
        const rc = if (start) |s| m.rename(sm, s.ptr, d[0]) else m.mkdir(sm, d[0], 0o755);
        if (m.failed(rc)) return callFailed(diag, d[1], 0, rc);
    }
    for (plan.targets, sources, 0..) |target, source, i| {
        const p = parents(sm, plan.root.len, target);
        if (m.failed(p)) return callFailed(diag, .make_parent, i, p);
        const rc = m.clonefile(sm, source.ptr, target.ptr);
        if (m.failed(rc)) return inputFailed(diag, i, rc);
    }
    try placeOut(sm, &plan, spec.inputs.len, diag);
    const ran = runPlaced(sm, a, spec, &plan, uid, diag);
    // After a failure too, so that the outputs directory is at `<dir>/out` again. The run's own failure is the one reported: a move back that
    // fails after it is not, and leaves the directory at `out_place`.
    const back = takeOut(sm, &plan);
    var result = try ran;
    if (m.failed(back)) return callFailed(diag, .uncover_out, 0, back);

    const states = try a.alloc(spec_mod.OutputState, spec.outputs.len);
    if (macos_outputs.check(sm, plan.out.ptr, spec.outputs, states)) |f| {
        diag.* = .{ .output = f };
        return error.RunFailed;
    }
    result.outputs = states;
    return result;
}

/// Runs the command of `spec` in the directory laid out by `plan`, until it and every process it started have ended. The outputs are not
/// looked at: the result holds none.
fn runPlaced(sm: Mac, a: Allocator, spec: Spec, plan: *const Plan, uid: usize, diag: *Diagnostic) Error!Result {
    var fds = Fds{};
    defer fds.closeAll(sm);
    const null_rc = m.open(sm, "/dev/null", m.O_RDONLY | m.O_CLOEXEC, 0);
    if (m.failed(null_rc)) return callFailed(diag, .open_null, 0, null_rc);
    fds.null_in = @intCast(null_rc);
    const pairs = [_][2]*i32{ .{ &fds.report_r, &fds.report_w }, .{ &fds.out_r, &fds.out_w }, .{ &fds.err_r, &fds.err_w } };
    for (pairs) |pair| {
        var two: [2]i32 = .{ -1, -1 };
        var rc = m.pipe(sm, &two);
        if (m.failed(rc)) return callFailed(diag, .pipe, 0, rc);
        pair[0].* = two[0];
        pair[1].* = two[1];
        for (two) |fd| {
            rc = m.setCloexec(sm, fd, true);
            if (m.failed(rc)) return callFailed(diag, .pipe, 0, rc);
        }
    }
    const kq = m.kqueue(sm);
    if (m.failed(kq)) return callFailed(diag, .kqueue, 0, kq);
    fds.kq = @intCast(kq);
    var reads: [3]m.Kevent = undefined;
    for ([_]i32{ fds.out_r, fds.err_r, fds.report_r }, &reads) |fd, *ev| ev.* = .{ .ident = @intCast(fd), .filter = m.EVFILT_READ, .flags = m.EV_ADD };
    const watched = m.kevent(sm, fds.kq, &reads, &.{}, null);
    if (m.failed(watched)) return callFailed(diag, .watch_logs, 0, watched);

    const forked = m.fork(sm);
    if (m.failed(forked)) return callFailed(diag, .fork, 0, forked);
    if (forked == 0) {
        child(sm, plan, fds);
        return error.ExitReturned;
    }
    const pid: i32 = @intCast(forked);
    fds.closeChildEnds(sm);

    // A child that has already ended cannot be watched (ESRCH): it is reaped below.
    const watch = [_]m.Kevent{.{ .ident = @intCast(pid), .filter = m.EVFILT_PROC, .flags = m.EV_ADD, .fflags = m.NOTE_EXIT }};
    const rc = m.kevent(sm, fds.kq, &watch, &.{}, null);
    if (m.failed(rc) and !m.is(rc, .SRCH)) {
        abandon(sm, plan, uid, pid);
        return callFailed(diag, .watch, 0, rc);
    }

    // Until the child is reaped, a failure of the run kills the sandbox and reaps it.
    const got = collect(sm, a, spec, plan, &fds, pid, uid, m.failed(rc), diag) catch |e| {
        abandon(sm, plan, uid, pid);
        return e;
    };
    var status: u32 = 0;
    var waited = m.waitpid(sm, pid, &status);
    while (m.is(waited, .INTR)) waited = m.waitpid(sm, pid, &status);
    if (m.failed(waited)) {
        abandon(sm, plan, uid, pid);
        return callFailed(diag, .wait, 0, waited);
    }

    const rep = got.report;
    if (rep.len == failure_len and rep[0] == 'F') {
        diag.* = .{ .setup = .{
            .step = std.meta.intToEnum(Step, rep[1]) catch .exec,
            .index = std.mem.readInt(u16, rep[2..4], .little),
            .errno = std.mem.readInt(u16, rep[4..6], .little),
        } };
        return error.SetupFailed;
    }
    if (rep.len != 0) return callFailed(diag, .read_report, 0, m.err(.IO));

    return .{
        .status = if (got.timed_out) .timed_out else statusOf(status),
        .stdout = got.out.bytes.items,
        .stderr = got.err.bytes.items,
        .stdout_cut = got.out.cut,
        .stderr_cut = got.err.cut,
        .outputs = &.{},
    };
}

const Collected = struct {
    out: Log,
    err: Log,
    /// The report's record; a report longer than one is refused here.
    report: []const u8,
    timed_out: bool,
};

/// Reads stdout, stderr and the report until all three end and the child has ended, kills every process of the sandbox when the child
/// ends, and kills the child and them when the timeout passes.
fn collect(sm: Mac, a: Allocator, spec: Spec, plan: *const Plan, fds: *Fds, pid: i32, uid: usize, ended: bool, diag: *Diagnostic) Error!Collected {
    var out = Log{ .fd = &fds.out_r, .limit = spec.limits.log_bytes };
    var err = Log{ .fd = &fds.err_r, .limit = spec.limits.log_bytes };
    var report = Log{ .fd = &fds.report_r, .limit = failure_len };
    var exited = ended;
    var timed_out = false;
    if (exited) {
        const rc = sweep(sm, plan, uid);
        if (m.failed(rc)) return callFailed(diag, .sweep, 0, rc);
    }
    var deadline: ?u64 = null;
    if (spec.timeout_ns) |t| {
        var now: u64 = 0;
        const rc = nowNs(sm, &now);
        if (m.failed(rc)) return callFailed(diag, .clock, 0, rc);
        // A deadline past the clock's range is no deadline.
        deadline = std.math.add(u64, now, t) catch null;
    }
    while (!exited or fds.out_r >= 0 or fds.err_r >= 0 or fds.report_r >= 0) {
        var wait: m.Timespec = .{};
        var wait_ptr: ?*const m.Timespec = null;
        if (deadline != null and !timed_out) {
            const d = deadline.?;
            var now: u64 = 0;
            const rc = nowNs(sm, &now);
            if (m.failed(rc)) return callFailed(diag, .clock, 0, rc);
            if (now >= d) {
                // The child too: before its profile is applied, the sweep does not know it.
                _ = m.kill(sm, pid, m.SIGKILL);
                const swept = sweep(sm, plan, uid);
                if (m.failed(swept)) return callFailed(diag, .sweep, 0, swept);
                timed_out = true;
                continue;
            }
            wait = .{ .sec = @intCast((d - now) / std.time.ns_per_s), .nsec = @intCast((d - now) % std.time.ns_per_s) };
            wait_ptr = &wait;
        }
        var events: [4]m.Kevent = undefined;
        const ready = m.kevent(sm, fds.kq, &.{}, &events, wait_ptr);
        if (m.failed(ready)) {
            if (m.is(ready, .INTR)) continue;
            return callFailed(diag, .poll, 0, ready);
        }
        for (events[0..@intCast(ready)]) |ev| {
            if (ev.filter == m.EVFILT_PROC) {
                // The child ended: everything it left running is killed, so the logs reach their end.
                exited = true;
                const swept = sweep(sm, plan, uid);
                if (m.failed(swept)) return callFailed(diag, .sweep, 0, swept);
                continue;
            }
            const fd: i32 = @intCast(ev.ident);
            const log = if (fd == fds.out_r) &out else if (fd == fds.err_r) &err else &report;
            if (try log.take(sm, a)) |rc| return callFailed(diag, if (log == &report) .read_report else .read_log, 0, rc);
        }
    }
    if (report.cut) return callFailed(diag, .read_report, 0, m.err(.IO));
    return .{ .out = out, .err = err, .report = report.bytes.items, .timed_out = timed_out };
}
