//! A fake kernel for the unit tests: an `Os` (os.zig) that answers each system call from a script and logs it, so every outcome of
//! every step of linux.zig and outputs.zig is driven without a namespace, a mount or a process being made.
//!
//! Two modes. `simulate` (the default) answers every call itself: descriptors are numbers from 1000 up, each clone answers the next of
//! `clones` (a process id, or 0 to go on as the new process in the test process), reads give the scripted chunks of each pipe, a poll
//! the scripted readiness, the clock the scripted times, a wait for any child the scripted answers. `forward` passes each call to the kernel, for the tests of outputs.zig that read real directories in
//! the test's scratch directory. In both modes one call can be made to fail, or be given another answer: the call with a given index
//! (`fail_at`, `answer_at`), or the n-th call of a given number (`fail_nr` and `fail_nth`, `answer_nr` and `answer_nth`). A failure can
//! also be keyed to what the call is about, with `fail_path`: the n-th call of the number whose path is that one, whatever calls of
//! the number came before it. In `forward` mode a directory's listing can be given in reverse order (`reverse_dirents`), so a test of a
//! walk runs over both orders whatever order the file system lists the entries in.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("os.zig");
const Allocator = std.mem.Allocator;

pub const Fake = struct {
    gpa: Allocator,
    forward: bool = false,

    /// Every call, in order.
    calls: std.ArrayList(linux.SYS) = .empty,
    /// The call with this index fails with `fail_errno`.
    fail_at: ?usize = null,
    /// The `fail_nth` call (0-based) of number `fail_nr` fails with `fail_errno`.
    fail_nr: ?linux.SYS = null,
    fail_nth: usize = 0,
    /// With `fail_nr`: only the calls whose path is this one count, and the `fail_nth` of them fails. The path of an openat, statx or
    /// readlinkat is its path argument; that of a getdents64 (in `forward` mode) is the path the descriptor it reads was opened at.
    fail_path: ?[]const u8 = null,
    /// The calls of `fail_nr` whose path was `fail_path` so far.
    path_calls: usize = 0,
    fail_errno: linux.E = .IO,
    /// A raw result given in place of the answer of the call with this index (`answer_rc`).
    answer_at: ?usize = null,
    /// A raw result given in place of the answer of the `answer_nth` call (0-based) of number `answer_nr`.
    answer_nr: ?linux.SYS = null,
    answer_nth: usize = 0,
    answer_rc: usize = 0,

    /// What each clone answers, in order, the last one again when they are done: a process id for the parent's side, 0 for the new
    /// process's. The runner's clone is the first; the init's fork of the command the second.
    clones: []const usize = &.{4242},
    /// The file type and mode statx gives for a path; a path not here is ENOENT.
    modes: []const struct { []const u8, u32 } = &.{},
    /// The chunks each read of the report pipe, stdout and stderr gives, in order; then 0 (the end).
    report: []const []const u8 = &.{},
    stdout: []const []const u8 = &.{},
    stderr: []const []const u8 = &.{},
    /// One entry per ppoll: bit 0 stdout ready, bit 1 stderr, bit 2 the process ended, bit 3 the report pipe; 0 answers a timeout. When
    /// the script is done every descriptor polled is ready.
    polls: []const u8 = &.{},
    /// The times the clock gives, in order; the last one again when they are done.
    clock: []const u64 = &.{0},
    /// What wait4 writes.
    wait_status: u32 = 0,
    /// What each wait4 for any child (-1) answers, in order; then ECHILD. A wait4 for one process answers its id.
    init_waits: []const usize = &.{},
    waited: usize = 0,
    /// The last capability: a PR_CAPBSET_DROP past it is EINVAL.
    cap_last: usize = 40,
    /// What execve answers.
    exec_rc: usize = sys.errRc(.NOENT),
    /// The flags statfs gives.
    statfs_flags: i64 = 0,
    /// What openat2 answers.
    openat2_rc: usize = sys.errRc(.NOENT),
    /// In `forward` mode: each getdents64 gives the entries the kernel listed, in reverse order.
    reverse_dirents: bool = false,
    /// In `forward` mode: each descriptor an openat made and that is not closed, with the path it was opened at.
    dirs: std.ArrayList(struct { fd: usize, path: []u8 }) = .empty,

    next_fd: i32 = 1000,
    /// The descriptors made and not closed.
    open: std.ArrayList(i32) = .empty,
    /// The pipes made, in order: [read end, write end].
    pipes: std.ArrayList([2]i32) = .empty,
    pidfd: i32 = -1,
    /// The flags of the last clone.
    clone_flags: u64 = 0,
    taken: [3]usize = .{ 0, 0, 0 },
    polled: usize = 0,
    clocked: usize = 0,
    /// The bytes written to the report pipe.
    reported: std.ArrayList(u8) = .empty,
    /// Every other write, in order.
    written: std.ArrayList(u8) = .empty,
    /// The paths of openat, mkdirat, mknodat and renameat2 (`<from> -> <to>`), in order, joined by newlines.
    paths: std.ArrayList(u8) = .empty,
    exit_code: ?usize = null,
    /// The signals sent with pidfd_send_signal.
    signals: std.ArrayList(usize) = .empty,

    pub fn os(f: *Fake) sys.Os {
        return .{ .ctx = f, .call = call };
    }

    pub fn deinit(f: *Fake) void {
        f.calls.deinit(f.gpa);
        f.open.deinit(f.gpa);
        f.pipes.deinit(f.gpa);
        f.reported.deinit(f.gpa);
        f.written.deinit(f.gpa);
        f.paths.deinit(f.gpa);
        f.signals.deinit(f.gpa);
        for (f.dirs.items) |d| f.gpa.free(d.path);
        f.dirs.deinit(f.gpa);
    }

    /// How many calls of number `nr` were made.
    pub fn count(f: *const Fake, nr: linux.SYS) usize {
        var n: usize = 0;
        for (f.calls.items) |c| n += @intFromBool(c == nr);
        return n;
    }

    fn call(ctx: *anyopaque, nr: linux.SYS, a: [6]usize) usize {
        const f: *Fake = @ptrCast(@alignCast(ctx));
        const index = f.calls.items.len;
        const nth = f.count(nr);
        f.calls.append(f.gpa, nr) catch @panic("out of memory");
        if (f.fail_at == index) return sys.errRc(f.fail_errno);
        if (f.fail_nr == nr and f.failsHere(nr, a, nth)) return sys.errRc(f.fail_errno);
        if (f.answer_at == index) return f.answer_rc;
        if (f.answer_nr == nr and f.answer_nth == nth) return f.answer_rc;
        if (f.forward) return f.pass(nr, a) catch @panic("out of memory");
        return f.simulate(nr, a) catch @panic("out of memory");
    }

    /// Whether this call of `fail_nr`, the `nth` of its number, is the one that fails.
    fn failsHere(f: *Fake, nr: linux.SYS, a: [6]usize, nth: usize) bool {
        const want = f.fail_path orelse return f.fail_nth == nth;
        const got = f.pathOf(nr, a) orelse return false;
        if (!std.mem.eql(u8, want, got)) return false;
        f.path_calls += 1;
        return f.path_calls - 1 == f.fail_nth;
    }

    /// The path a call is about (`fail_path`), if it has one.
    fn pathOf(f: *const Fake, nr: linux.SYS, a: [6]usize) ?[]const u8 {
        switch (nr) {
            .openat, .statx, .readlinkat => return std.mem.span(@as([*:0]const u8, @ptrFromInt(a[1]))),
            .getdents64 => {
                for (f.dirs.items) |d| {
                    if (d.fd == a[0]) return d.path;
                }
                return null;
            },
            else => return null,
        }
    }

    /// `forward` mode: the call made in the kernel, the descriptors of openat kept with their paths, a listing reversed if asked.
    fn pass(f: *Fake, nr: linux.SYS, a: [6]usize) Allocator.Error!usize {
        const rc = linux.syscall6(nr, a[0], a[1], a[2], a[3], a[4], a[5]);
        if (sys.failed(rc)) return rc;
        switch (nr) {
            .openat => {
                const p = try f.gpa.dupe(u8, std.mem.span(@as([*:0]const u8, @ptrFromInt(a[1]))));
                errdefer f.gpa.free(p);
                try f.dirs.append(f.gpa, .{ .fd = rc, .path = p });
            },
            .close => {
                for (f.dirs.items, 0..) |d, i| {
                    if (d.fd == a[0]) {
                        f.gpa.free(d.path);
                        _ = f.dirs.swapRemove(i);
                        break;
                    }
                }
            },
            .getdents64 => if (f.reverse_dirents) try f.reverse(@as([*]u8, @ptrFromInt(a[1]))[0..rc]),
            else => {},
        }
        return rc;
    }

    /// The `linux_dirent64` records of one listing, put in reverse order.
    fn reverse(f: *Fake, list: []u8) Allocator.Error!void {
        const copy = try f.gpa.dupe(u8, list);
        defer f.gpa.free(copy);
        var starts: std.ArrayList(usize) = .empty;
        defer starts.deinit(f.gpa);
        var off: usize = 0;
        while (off < copy.len) : (off += std.mem.readInt(u16, copy[off + 16 ..][0..2], .little)) try starts.append(f.gpa, off);
        var at: usize = 0;
        var i = starts.items.len;
        while (i > 0) {
            i -= 1;
            const s = starts.items[i];
            const len = std.mem.readInt(u16, copy[s + 16 ..][0..2], .little);
            @memcpy(list[at..][0..len], copy[s..][0..len]);
            at += len;
        }
    }

    fn newFd(f: *Fake) Allocator.Error!i32 {
        const fd = f.next_fd;
        f.next_fd += 1;
        try f.open.append(f.gpa, fd);
        return fd;
    }

    fn path(f: *Fake, p: usize) Allocator.Error!void {
        const s = std.mem.span(@as([*:0]const u8, @ptrFromInt(p)));
        try f.paths.appendSlice(f.gpa, s);
        try f.paths.append(f.gpa, '\n');
    }

    /// The role of a read end: 0 report, 1 stdout, 2 stderr.
    fn role(f: *const Fake, fd: i32) ?usize {
        for (f.pipes.items, 0..) |p, i| {
            if (p[0] == fd) return i;
        }
        return null;
    }

    fn simulate(f: *Fake, nr: linux.SYS, a: [6]usize) Allocator.Error!usize {
        switch (nr) {
            .openat => {
                try f.path(a[1]);
                return @intCast(try f.newFd());
            },
            .mkdirat, .mknodat => {
                try f.path(a[1]);
                return 0;
            },
            .renameat2 => {
                try f.paths.appendSlice(f.gpa, std.mem.span(@as([*:0]const u8, @ptrFromInt(a[1]))));
                try f.paths.appendSlice(f.gpa, " -> ");
                try f.path(a[3]);
                return 0;
            },
            .close => {
                const fd: i32 = @truncate(@as(isize, @bitCast(a[0])));
                for (f.open.items, 0..) |o, i| {
                    if (o == fd) {
                        _ = f.open.swapRemove(i);
                        return 0;
                    }
                }
                return sys.errRc(.BADF);
            },
            .pipe2 => {
                const fds: *[2]i32 = @ptrFromInt(a[0]);
                fds.* = .{ try f.newFd(), try f.newFd() };
                try f.pipes.append(f.gpa, fds.*);
                return 0;
            },
            .clone3 => {
                const args: *sys.CloneArgs = @ptrFromInt(a[0]);
                f.clone_flags = args.flags;
                const rc = f.clones[@min(f.count(.clone3) - 1, f.clones.len - 1)];
                if (rc != 0 and args.flags & linux.CLONE.PIDFD != 0) {
                    f.pidfd = try f.newFd();
                    @as(*i32, @ptrFromInt(args.pidfd)).* = f.pidfd;
                }
                return rc;
            },
            .statx => {
                const p = std.mem.span(@as([*:0]const u8, @ptrFromInt(a[1])));
                const out: *linux.Statx = @ptrFromInt(a[4]);
                for (f.modes) |m| {
                    if (std.mem.eql(u8, m[0], p)) {
                        out.mode = @intCast(m[1]);
                        return 0;
                    }
                }
                return sys.errRc(.NOENT);
            },
            .read => {
                const fd: i32 = @truncate(@as(isize, @bitCast(a[0])));
                const r = f.role(fd) orelse return sys.errRc(.BADF);
                const chunks = switch (r) {
                    0 => f.report,
                    1 => f.stdout,
                    else => f.stderr,
                };
                if (f.taken[r] == chunks.len) return 0;
                const chunk = chunks[f.taken[r]];
                f.taken[r] += 1;
                const buf: [*]u8 = @ptrFromInt(a[1]);
                @memcpy(buf[0..chunk.len], chunk);
                return chunk.len;
            },
            .write => {
                const fd: i32 = @truncate(@as(isize, @bitCast(a[0])));
                const bytes = @as([*]const u8, @ptrFromInt(a[1]))[0..a[2]];
                const to = if (f.pipes.items.len > 0 and fd == f.pipes.items[0][1]) &f.reported else &f.written;
                try to.appendSlice(f.gpa, bytes);
                return bytes.len;
            },
            .ppoll => {
                const fds = @as([*]linux.pollfd, @ptrFromInt(a[0]))[0..a[1]];
                const mask: u8 = if (f.polled < f.polls.len) f.polls[f.polled] else 15;
                f.polled += 1;
                var ready: usize = 0;
                for (fds) |*p| {
                    const bit: u8 = if (p.fd == f.pidfd) 4 else switch (f.role(p.fd).?) {
                        0 => 8,
                        1 => 1,
                        else => 2,
                    };
                    p.revents = if (mask & bit != 0) linux.POLL.IN else 0;
                    ready += @intFromBool(p.revents != 0);
                }
                return ready;
            },
            .clock_gettime => {
                const ts: *linux.timespec = @ptrFromInt(a[1]);
                const t = f.clock[@min(f.clocked, f.clock.len - 1)];
                f.clocked += 1;
                ts.* = .{ .sec = @intCast(t / std.time.ns_per_s), .nsec = @intCast(t % std.time.ns_per_s) };
                return 0;
            },
            .wait4 => {
                @as(*u32, @ptrFromInt(a[1])).* = f.wait_status;
                if (a[0] != std.math.maxInt(usize)) return a[0];
                if (f.waited == f.init_waits.len) return sys.errRc(.CHILD);
                f.waited += 1;
                return f.init_waits[f.waited - 1];
            },
            .pidfd_send_signal => {
                try f.signals.append(f.gpa, a[1]);
                return 0;
            },
            .getuid, .getgid => return 1000,
            .statfs => {
                @as(*sys.Statfs, @ptrFromInt(a[1])).flags = f.statfs_flags;
                return 0;
            },
            .execve => return f.exec_rc,
            .prctl => return if (a[0] == @intFromEnum(linux.PR.CAPBSET_DROP) and a[1] > f.cap_last) sys.errRc(.INVAL) else 0,
            .exit_group => {
                f.exit_code = a[0];
                return 0;
            },
            .openat2 => return f.openat2_rc,
            else => return 0,
        }
    }
};

test "fake: a call fails at its index, at its n-th of a number, or is answered, else it is simulated" {
    var f = Fake{ .gpa = std.testing.allocator, .fail_at = 1, .fail_nr = .getuid, .fail_nth = 1, .answer_at = 4, .answer_rc = 7 };
    var g = Fake{ .gpa = std.testing.allocator, .answer_nr = .getgid, .answer_nth = 1, .answer_rc = 9 };
    defer g.deinit();
    try std.testing.expectEqual(@as(usize, 1000), sys.getgid(g.os()));
    try std.testing.expectEqual(@as(usize, 9), sys.getgid(g.os()));
    defer f.deinit();
    const o = f.os();
    try std.testing.expectEqual(@as(usize, 1000), sys.getuid(o));
    try std.testing.expectEqual(sys.errRc(.IO), sys.getgid(o));
    try std.testing.expectEqual(sys.errRc(.IO), sys.getuid(o));
    try std.testing.expectEqual(@as(usize, 1000), sys.getuid(o));
    try std.testing.expectEqual(@as(usize, 7), sys.getgid(o));
    try std.testing.expectEqual(@as(usize, 3), f.count(.getuid));
    try std.testing.expectEqual(sys.errRc(.BADF), sys.close(o, 5));
}

/// The names of the entries of the directory open at `fd`, listed through `f`, `.` and `..` left out, in the order given.
fn listed(a: Allocator, f: *Fake, fd: i32) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var buf: [2048]u8 align(8) = undefined;
    while (true) {
        const got = sys.getdents64(f.os(), fd, &buf);
        try std.testing.expect(!sys.failed(got));
        if (got == 0) return names.items;
        var off: usize = 0;
        while (off < got) : (off += std.mem.readInt(u16, buf[off + 16 ..][0..2], .little)) {
            const n = std.mem.span(@as([*:0]const u8, @ptrCast(&buf[off + 19])));
            if (!std.mem.eql(u8, n, ".") and !std.mem.eql(u8, n, "..")) try names.append(a, try a.dupe(u8, n));
        }
    }
}

test "fake: forward mode lists a directory in reverse when asked, and fails the call about a path, a listing by its descriptor's path" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const dir = try std.fs.path.join(a, &.{ work, "fake", "listing" });
    try std.fs.cwd().makePath(dir);
    defer std.fs.cwd().deleteTree(dir) catch {};
    for ([_][]const u8{ "a", "b", "c" }) |n| try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ dir, n }));
    const dir_z = try a.dupeZ(u8, dir);
    const flags: linux.O = .{ .DIRECTORY = true, .CLOEXEC = true };

    var f = Fake{ .gpa = std.testing.allocator, .forward = true };
    defer f.deinit();
    const fd: i32 = @intCast(sys.openat(f.os(), sys.AT_FDCWD, dir_z, flags, 0));
    const kernel = try listed(a, &f, fd);
    try std.testing.expectEqual(@as(usize, 3), kernel.len);
    try std.testing.expectEqual(@as(usize, 1), f.dirs.items.len);
    try std.testing.expectEqualStrings(dir, f.dirs.items[0].path);
    try std.testing.expectEqual(@as(usize, 0), sys.close(f.os(), fd));
    try std.testing.expectEqual(@as(usize, 0), f.dirs.items.len);

    var g = Fake{ .gpa = std.testing.allocator, .forward = true, .reverse_dirents = true };
    defer g.deinit();
    const gd: i32 = @intCast(sys.openat(g.os(), sys.AT_FDCWD, dir_z, flags, 0));
    const reversed = try listed(a, &g, gd);
    try std.testing.expectEqual(kernel.len, reversed.len);
    for (kernel, 0..) |n, i| try std.testing.expectEqualStrings(n, reversed[reversed.len - 1 - i]);
    _ = sys.close(g.os(), gd);

    // The second listing of `dir` fails; a listing of another descriptor and a call with no path are not counted.
    var h = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .getdents64, .fail_path = dir, .fail_nth = 1 };
    defer h.deinit();
    const sub_z = try a.dupeZ(u8, try std.fs.path.join(a, &.{ dir, "a" }));
    const other: i32 = @intCast(sys.openat(h.os(), sys.AT_FDCWD, sub_z, flags, 0));
    var buf: [2048]u8 align(8) = undefined;
    try std.testing.expect(!sys.failed(sys.getdents64(h.os(), other, &buf)));
    try std.testing.expectEqual(@as(usize, 0), sys.close(h.os(), other));
    const hd: i32 = @intCast(sys.openat(h.os(), sys.AT_FDCWD, dir_z, flags, 0));
    try std.testing.expect(!sys.failed(sys.getdents64(h.os(), hd, &buf)));
    try std.testing.expectEqual(sys.errRc(.IO), sys.getdents64(h.os(), hd, &buf));
    try std.testing.expectEqual(@as(usize, 2), h.path_calls);
    _ = sys.close(h.os(), hd);
    // A failed openat keeps no descriptor; a getdents64 of a descriptor no openat made has no path, and is not counted.
    var k = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .openat, .fail_path = dir };
    defer k.deinit();
    try std.testing.expectEqual(sys.errRc(.IO), sys.openat(k.os(), sys.AT_FDCWD, dir_z, flags, 0));
    try std.testing.expectEqual(@as(usize, 0), k.dirs.items.len);
    var m = Fake{ .gpa = std.testing.allocator, .forward = true, .fail_nr = .getdents64, .fail_path = dir };
    defer m.deinit();
    try std.testing.expectEqual(sys.errRc(.BADF), sys.getdents64(m.os(), -1, &buf));
    try std.testing.expectEqual(@as(usize, 0), m.path_calls);
}
