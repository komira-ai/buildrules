//! A fake libSystem for the unit tests of macos.zig and macos_outputs.zig: a `Mac` (os.zig) that answers each call from a script and logs
//! it, so every outcome of every step is driven without a profile, a fork or a file being made, on Linux as on a Mac.
//!
//! It answers every call itself: descriptors are numbers from 1000 up; each fork answers the next of `forks` (a process id, or 0 to go
//! on as the child in the test process); reads give the scripted chunks of each pipe; a kevent that waits gives the scripted readiness;
//! the clock the scripted times; the process list the scripted lists, less the processes already killed. A small file tree (`tree`)
//! answers the calls of the outputs walk and the modes of the inputs. One call can be made to fail, or be given another answer: the
//! call with a given index (`fail_at`, `answer_at`), or the n-th call of a given function (`fail_fn` and `fail_nth`, `answer_fn` and
//! `answer_nth`). On a Mac, `forward` passes every call but those to libSystem itself (`sys.darwin`), for the tests that read real
//! directories.

const std = @import("std");
const builtin = @import("builtin");
const sys = @import("os.zig");
const m = sys.mac;
const MacFn = sys.MacFn;
const Allocator = std.mem.Allocator;

/// A file, directory, link or fifo of the fake's tree, by its absolute path.
pub const Node = struct {
    path: []const u8,
    mode: u32,
    /// A link's text.
    link: []const u8 = "",
};

/// The profiles of the processes the sweep asks about.
pub const Profile = enum {
    /// Not under a profile.
    none,
    /// Under this run's: allows reading root, denies the canary.
    ours,
    /// Under one that allows both (an allow-default profile).
    open,
    /// Under one that denies both.
    closed,
};

pub const Fake = struct {
    gpa: Allocator,
    /// On a Mac: every call goes to libSystem, but the one a test makes fail or answer otherwise.
    forward: bool = false,

    /// Every call, in order.
    calls: std.ArrayList(MacFn) = .empty,
    /// The call with this index fails with `fail_errno`.
    fail_at: ?usize = null,
    /// The `fail_nth` call (0-based) of `fail_fn` fails with `fail_errno`.
    fail_fn: ?MacFn = null,
    fail_nth: usize = 0,
    fail_errno: m.E = .IO,
    /// A raw result given in place of the answer of the call with this index (`answer_rc`).
    answer_at: ?usize = null,
    /// A raw result given in place of the answer of the `answer_nth` call (0-based) of `answer_fn`.
    answer_fn: ?MacFn = null,
    answer_nth: usize = 0,
    answer_rc: isize = 0,

    /// What each fork answers, in order, the last one again when they are done: a process id for the runner's side, 0 for the child's.
    forks: []const isize = &.{4242},
    /// The tree: what `mode`, `realpath`, `openat`, `readlinkat` and `getdirentries` see. A path made by `mkdir` is a directory too.
    tree: []const Node = &.{},
    /// realpath's answers: a path here gives its pair; any other path of the tree, or made, gives itself; any other is ENOENT.
    reals: []const struct { []const u8, []const u8 } = &.{},
    /// The chunks each read of the report pipe, stdout and stderr gives, in order; then 0 (the end).
    report: []const []const u8 = &.{},
    stdout: []const []const u8 = &.{},
    stderr: []const []const u8 = &.{},
    /// One entry per kevent that waits: bit 0 stdout ready, bit 1 stderr, bit 2 the child ended, bit 3 the report; 0 answers a timeout.
    /// When the script is done every watched descriptor is ready, and the child's end is given once.
    polls: []const u8 = &.{},
    /// The times the clock gives, in order; the last one again when they are done.
    clock: []const u64 = &.{0},
    /// What waitpid writes.
    wait_status: u32 = 0,
    /// What execve answers.
    exec_rc: isize = m.err(.NOENT),
    /// What the kevent that watches the child's end answers.
    watch_rc: isize = 0,
    /// The user's processes, one list per read; the last again when they are done; a killed process is left out of later reads.
    pid_lists: []const []const i32 = &.{},
    /// The profile of each process the sweep asks about; any other has none.
    profiles: []const struct { i32, Profile } = &.{},
    /// Processes that have ended and are not reaped.
    zombies: []const i32 = &.{},
    /// Processes that are gone when their information is asked (ESRCH).
    vanished: []const i32 = &.{},

    next_fd: i32 = 1000,
    /// The descriptors made and not closed.
    open: std.ArrayList(i32) = .empty,
    /// Directories opened, by descriptor.
    dirs: std.ArrayList(struct { i32, []const u8 }) = .empty,
    /// Directories whose entries have been given.
    listed: std.ArrayList(i32) = .empty,
    /// The pipes made, in order: [read end, write end].
    pipes: std.ArrayList([2]i32) = .empty,
    /// The descriptors watched for reading, and whether the child's end is watched and was given.
    watched: std.ArrayList(i32) = .empty,
    watching_child: bool = false,
    child_given: bool = false,
    taken: [3]usize = .{ 0, 0, 0 },
    polled: usize = 0,
    clocked: usize = 0,
    listed_pids: usize = 0,
    /// The bytes written to the report pipe.
    reported: std.ArrayList(u8) = .empty,
    /// Every other write, in order.
    written: std.ArrayList(u8) = .empty,
    /// The paths of mkdir, rename, clonefile and symlink (`<source> -> <target>`), and chdir, in order, joined by newlines.
    paths: std.ArrayList(u8) = .empty,
    /// The paths made by mkdir.
    made: std.ArrayList([]const u8) = .empty,
    /// The profile applied, the last one (the fake's copy).
    applied: ?[]const u8 = null,
    /// The environment each execve was given, a variable a line.
    environment: std.ArrayList(u8) = .empty,
    exit_code: ?usize = null,
    /// The signals sent, in order: [pid, signal]. A process sent SIGSTOP is stopped; one sent SIGKILL is left out of later lists.
    killed: std.ArrayList([2]usize) = .empty,
    /// The descriptors made close-on-exec, and those cleared.
    cloexec: std.ArrayList(i32) = .empty,
    kept: std.ArrayList(i32) = .empty,
    /// The limits set: [resource, value].
    limits: std.ArrayList([2]u64) = .empty,

    pub fn mac(f: *Fake) sys.Mac {
        return .{ .ctx = f, .call = call };
    }

    pub fn deinit(f: *Fake) void {
        f.calls.deinit(f.gpa);
        f.open.deinit(f.gpa);
        f.dirs.deinit(f.gpa);
        f.listed.deinit(f.gpa);
        f.pipes.deinit(f.gpa);
        f.watched.deinit(f.gpa);
        f.reported.deinit(f.gpa);
        f.written.deinit(f.gpa);
        f.paths.deinit(f.gpa);
        f.environment.deinit(f.gpa);
        for (f.made.items) |p| f.gpa.free(p);
        f.made.deinit(f.gpa);
        f.killed.deinit(f.gpa);
        f.cloexec.deinit(f.gpa);
        f.kept.deinit(f.gpa);
        f.limits.deinit(f.gpa);
        if (f.applied) |p| f.gpa.free(p);
    }

    /// How many calls of `fn_` were made.
    pub fn count(f: *const Fake, fn_: MacFn) usize {
        var n: usize = 0;
        for (f.calls.items) |c| n += @intFromBool(c == fn_);
        return n;
    }

    fn call(ctx: *anyopaque, fn_: MacFn, a: [6]usize) isize {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        const index = f.calls.items.len;
        const nth = f.count(fn_);
        f.calls.append(f.gpa, fn_) catch @panic("out of memory");
        if (f.fail_at == index) return m.err(f.fail_errno);
        if (f.fail_fn == fn_ and f.fail_nth == nth) return m.err(f.fail_errno);
        if (f.answer_at == index) return f.answer_rc;
        if (f.answer_fn == fn_ and f.answer_nth == nth) return f.answer_rc;
        if (builtin.os.tag == .macos and f.forward) return sys.darwin.call(sys.darwin.ctx, fn_, a);
        return f.simulate(fn_, a) catch @panic("out of memory");
    }

    fn newFd(f: *Fake) Allocator.Error!i32 {
        const d = f.next_fd;
        f.next_fd += 1;
        try f.open.append(f.gpa, d);
        return d;
    }

    fn str(p: usize) []const u8 {
        return std.mem.span(@as([*:0]const u8, @ptrFromInt(p)));
    }

    fn fd(x: usize) i32 {
        return @truncate(@as(isize, @bitCast(x)));
    }

    fn path(f: *Fake, s: []const u8) Allocator.Error!void {
        try f.paths.appendSlice(f.gpa, s);
        try f.paths.append(f.gpa, '\n');
    }

    fn node(f: *const Fake, p: []const u8) ?Node {
        for (f.tree) |n| {
            if (std.mem.eql(u8, n.path, p)) return n;
        }
        for (f.made.items) |d| {
            if (std.mem.eql(u8, d, p)) return .{ .path = d, .mode = m.S_IFDIR | 0o755 };
        }
        return null;
    }

    fn dirOf(f: *const Fake, d: i32) ?[]const u8 {
        for (f.dirs.items) |e| {
            if (e[0] == d) return e[1];
        }
        return null;
    }

    /// The absolute path of `name` below the directory `dir` (a descriptor of the fake's, or AT_FDCWD); `buf` holds it.
    fn at(f: *const Fake, buf: []u8, dir: usize, name: []const u8) []const u8 {
        const d = fd(dir);
        if (d == m.AT_FDCWD) return name;
        const base = f.dirOf(d) orelse return name;
        return std.fmt.bufPrint(buf, "{s}/{s}", .{ base, name }) catch name;
    }

    /// The role of a read end: 0 report, 1 stdout, 2 stderr.
    fn role(f: *const Fake, d: i32) ?usize {
        for (f.pipes.items, 0..) |p, i| {
            if (p[0] == d) return i;
        }
        return null;
    }

    fn profileOf(f: *const Fake, pid: i32) Profile {
        for (f.profiles) |p| {
            if (p[0] == pid) return p[1];
        }
        return .none;
    }

    /// Whether `pid` was sent `sig`.
    fn wasSent(f: *const Fake, pid: i32, sig: usize) bool {
        for (f.killed.items) |k| {
            if (k[0] == @as(usize, @bitCast(@as(isize, pid))) and k[1] == sig) return true;
        }
        return false;
    }

    fn holds(list: []const i32, pid: i32) bool {
        return std.mem.indexOfScalar(i32, list, pid) != null;
    }

    fn simulate(f: *Fake, fn_: MacFn, a: [6]usize) Allocator.Error!isize {
        var buf: [4096]u8 = undefined;
        switch (fn_) {
            .open => {
                const d = try f.newFd();
                const p = str(a[0]);
                if (f.node(p)) |n| {
                    if (n.mode & m.S_IFMT == m.S_IFDIR) try f.dirs.append(f.gpa, .{ d, n.path });
                }
                return d;
            },
            .openat => {
                const p = f.at(&buf, a[0], str(a[1]));
                const n = f.node(p) orelse return m.err(.NOENT);
                if (n.mode & m.S_IFMT == m.S_IFLNK) return m.err(.LOOP);
                if (n.mode & m.S_IFMT != m.S_IFDIR) return m.err(.NOTDIR);
                const d = try f.newFd();
                try f.dirs.append(f.gpa, .{ d, n.path });
                return d;
            },
            .close => {
                const d = fd(a[0]);
                for (f.open.items, 0..) |o, i| {
                    if (o == d) {
                        _ = f.open.swapRemove(i);
                        if (std.mem.indexOfScalar(i32, f.watched.items, d)) |w| _ = f.watched.swapRemove(w);
                        return 0;
                    }
                }
                return m.err(.BADF);
            },
            .read => {
                const r = f.role(fd(a[0])) orelse return m.err(.BADF);
                const chunks = switch (r) {
                    0 => f.report,
                    1 => f.stdout,
                    else => f.stderr,
                };
                if (f.taken[r] == chunks.len) return 0;
                const chunk = chunks[f.taken[r]];
                f.taken[r] += 1;
                const out: [*]u8 = @ptrFromInt(a[1]);
                @memcpy(out[0..chunk.len], chunk);
                return @intCast(chunk.len);
            },
            .write => {
                const bytes = @as([*]const u8, @ptrFromInt(a[1]))[0..a[2]];
                const to = if (f.pipes.items.len > 0 and fd(a[0]) == f.pipes.items[0][1]) &f.reported else &f.written;
                try to.appendSlice(f.gpa, bytes);
                return @intCast(bytes.len);
            },
            .mkdir => {
                const p = str(a[0]);
                try f.path(p);
                if (f.node(p) != null) return m.err(.EXIST);
                try f.made.append(f.gpa, try f.gpa.dupe(u8, p));
                return 0;
            },
            .rename, .symlink, .clonefile => {
                try f.paths.appendSlice(f.gpa, str(a[0]));
                try f.paths.appendSlice(f.gpa, " -> ");
                try f.path(str(a[1]));
                return 0;
            },
            .realpath => {
                const p = str(a[0]);
                const real = for (f.reals) |r| {
                    if (std.mem.eql(u8, r[0], p)) break r[1];
                } else if (f.node(p) != null) p else return m.err(.NOENT);
                const out: *[m.path_max]u8 = @ptrFromInt(a[1]);
                @memcpy(out[0..real.len], real);
                out[real.len] = 0;
                return @intCast(real.len);
            },
            .mode => {
                const n = f.node(f.at(&buf, a[0], str(a[1]))) orelse return m.err(.NOENT);
                return n.mode;
            },
            .readlinkat => {
                const n = f.node(f.at(&buf, a[0], str(a[1]))) orelse return m.err(.NOENT);
                const out = @as([*]u8, @ptrFromInt(a[2]))[0..a[3]];
                const len = @min(n.link.len, out.len);
                @memcpy(out[0..len], n.link[0..len]);
                return @intCast(len);
            },
            .getdirentries => {
                const d = fd(a[0]);
                const dir = f.dirOf(d) orelse return m.err(.BADF);
                if (std.mem.indexOfScalar(i32, f.listed.items, d) != null) return 0;
                try f.listed.append(f.gpa, d);
                const out = @as([*]u8, @ptrFromInt(a[1]))[0..a[2]];
                var off: usize = 0;
                for ([_][]const u8{ ".", ".." }) |name| off = dirent(out, off, name);
                for (f.tree) |n| {
                    if (n.path.len <= dir.len + 1 or !std.mem.startsWith(u8, n.path, dir) or n.path[dir.len] != '/') continue;
                    const name = n.path[dir.len + 1 ..];
                    if (std.mem.indexOfScalar(u8, name, '/') != null) continue;
                    off = dirent(out, off, name);
                }
                return @intCast(off);
            },
            .pipe => {
                const fds: *[2]i32 = @ptrFromInt(a[0]);
                fds.* = .{ try f.newFd(), try f.newFd() };
                try f.pipes.append(f.gpa, fds.*);
                return 0;
            },
            .set_cloexec => {
                try (if (a[1] != 0) &f.cloexec else &f.kept).append(f.gpa, fd(a[0]));
                return 0;
            },
            .list_fds => {
                const out = @as([*]u8, @ptrFromInt(a[0]))[0..a[1]];
                var off: usize = 0;
                for ([_]i32{ 0, 1, 2 }) |d| off = fdInfo(out, off, d);
                for (f.open.items) |d| off = fdInfo(out, off, d);
                return @intCast(off);
            },
            .fork => return f.forks[@min(f.count(.fork) - 1, f.forks.len - 1)],
            .execve => {
                var envp: [*:null]const ?[*:0]const u8 = @ptrFromInt(a[2]);
                while (envp[0]) |v| : (envp += 1) {
                    try f.environment.appendSlice(f.gpa, std.mem.span(v));
                    try f.environment.append(f.gpa, '\n');
                }
                return f.exec_rc;
            },
            .exit => {
                f.exit_code = a[0];
                return 0;
            },
            .kqueue => return try f.newFd(),
            .kevent => {
                const changes: []const m.Kevent = if (a[2] == 0) &.{} else @as([*]const m.Kevent, @ptrFromInt(a[1]))[0..a[2]];
                for (changes) |c| {
                    if (c.filter == m.EVFILT_PROC) {
                        f.watching_child = true;
                        return f.watch_rc;
                    }
                    try f.watched.append(f.gpa, @intCast(c.ident));
                }
                if (a[4] == 0) return 0;
                const events = @as([*]m.Kevent, @ptrFromInt(a[3]))[0..a[4]];
                const mask: u8 = if (f.polled < f.polls.len) f.polls[f.polled] else 15;
                f.polled += 1;
                var n: usize = 0;
                if (mask & 4 != 0 and f.watching_child and !f.child_given) {
                    f.child_given = true;
                    events[n] = .{ .ident = 4242, .filter = m.EVFILT_PROC, .fflags = m.NOTE_EXIT };
                    n += 1;
                }
                for (f.watched.items) |w| {
                    const bit: u8 = switch (f.role(w).?) {
                        0 => 8,
                        1 => 1,
                        else => 2,
                    };
                    if (mask & bit == 0) continue;
                    events[n] = .{ .ident = @intCast(w), .filter = m.EVFILT_READ };
                    n += 1;
                }
                return @intCast(n);
            },
            .waitpid => {
                @as(*u32, @ptrFromInt(a[1])).* = f.wait_status;
                return @bitCast(a[0]);
            },
            .kill => {
                try f.killed.append(f.gpa, .{ a[0], a[1] });
                return 0;
            },
            .clock => {
                const ts: *m.Timespec = @ptrFromInt(a[0]);
                const t = f.clock[@min(f.clocked, f.clock.len - 1)];
                f.clocked += 1;
                ts.* = .{ .sec = @intCast(t / std.time.ns_per_s), .nsec = @intCast(t % std.time.ns_per_s) };
                return 0;
            },
            .getpid => return 4000,
            .getuid => return 501,
            .list_pids => {
                if (f.pid_lists.len == 0) return 0;
                const list = f.pid_lists[@min(f.listed_pids, f.pid_lists.len - 1)];
                f.listed_pids += 1;
                const out = @as([*]i32, @ptrFromInt(a[1]))[0 .. a[2] / @sizeOf(i32)];
                var n: usize = 0;
                for (list) |pid| {
                    if (f.wasSent(pid, m.SIGKILL)) continue;
                    out[n] = pid;
                    n += 1;
                }
                return @intCast(n * @sizeOf(i32));
            },
            .proc_info => {
                const pid = fd(a[0]);
                if (holds(f.vanished, pid)) return m.err(.SRCH);
                const out: *[m.proc_info_len]u8 = @ptrFromInt(a[1]);
                @memset(out, 0);
                const status: u32 = if (holds(f.zombies, pid)) m.SZOMB else if (f.wasSent(pid, m.SIGSTOP)) m.SSTOP else 2;
                std.mem.writeInt(u32, out[4..8], status, .little);
                return m.proc_info_len;
            },
            .sandboxed => return @intFromBool(f.profileOf(fd(a[0])) != .none),
            .sandbox_allows => {
                const canary = std.mem.endsWith(u8, str(a[2]), "/canary");
                return switch (f.profileOf(fd(a[0]))) {
                    .none, .open => 0,
                    .closed => 1,
                    .ours => @intFromBool(canary),
                };
            },
            .sandbox_init => {
                if (f.applied) |old| f.gpa.free(old);
                f.applied = try f.gpa.dupe(u8, str(a[0]));
                return 0;
            },
            .setrlimit => {
                try f.limits.append(f.gpa, .{ a[0], a[1] });
                return 0;
            },
            .chdir => {
                try f.path(str(a[0]));
                return 0;
            },
            .dup2 => return @bitCast(a[1]),
            .default_signal, .clear_signal_mask, .setsid => return 0,
        }
    }

    /// One `struct dirent` for `name` at `off` in `out`; the offset after it.
    fn dirent(out: []u8, off: usize, name: []const u8) usize {
        const reclen = std.mem.alignForward(usize, 21 + name.len + 1, 4);
        @memset(out[off..][0..reclen], 0);
        std.mem.writeInt(u16, out[off + 16 ..][0..2], @intCast(reclen), .little);
        std.mem.writeInt(u16, out[off + 18 ..][0..2], @intCast(name.len), .little);
        @memcpy(out[off + 21 ..][0..name.len], name);
        return off + reclen;
    }

    /// One `struct proc_fdinfo` for `d` at `off` in `out`; the offset after it.
    fn fdInfo(out: []u8, off: usize, d: i32) usize {
        if (off + m.fd_info_len > out.len) return off;
        std.mem.writeInt(i32, out[off..][0..4], d, .little);
        std.mem.writeInt(u32, out[off + 4 ..][0..4], 1, .little);
        return off + m.fd_info_len;
    }
};

test "macos fake: a call fails at its index, at its n-th of a function, or is answered, else it is simulated" {
    var f = Fake{ .gpa = std.testing.allocator, .fail_at = 1, .fail_fn = .getuid, .fail_nth = 1, .answer_at = 4, .answer_rc = 7 };
    defer f.deinit();
    var g = Fake{ .gpa = std.testing.allocator, .answer_fn = .getpid, .answer_nth = 1, .answer_rc = 9 };
    defer g.deinit();
    try std.testing.expectEqual(@as(isize, 4000), m.getpid(g.mac()));
    try std.testing.expectEqual(@as(isize, 9), m.getpid(g.mac()));
    const o = f.mac();
    try std.testing.expectEqual(@as(isize, 501), m.getuid(o));
    try std.testing.expectEqual(m.err(.IO), m.getpid(o));
    try std.testing.expectEqual(m.err(.IO), m.getuid(o));
    try std.testing.expectEqual(@as(isize, 501), m.getuid(o));
    try std.testing.expectEqual(@as(isize, 7), m.getpid(o));
    try std.testing.expectEqual(@as(usize, 3), f.count(.getuid));
    try std.testing.expectEqual(m.err(.BADF), m.close(o, 5));
    try std.testing.expectEqual(m.err(.BADF), m.read(o, 5, &.{}));
    try std.testing.expectEqual(m.err(.BADF), m.getdirentries(o, 5, &.{}));
}

test "macos fake: errno and failed read a raw result, and err makes one" {
    try std.testing.expect(m.failed(m.err(.PERM)));
    try std.testing.expect(!m.failed(0));
    try std.testing.expectEqual(@as(u16, 1), m.errno(m.err(.PERM)));
    try std.testing.expectEqual(@as(u16, 0), m.errno(3));
    try std.testing.expect(m.is(m.err(.SRCH), .SRCH));
    try std.testing.expect(!m.is(0, .SRCH));
}
