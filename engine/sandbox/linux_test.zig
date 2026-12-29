//! The tests of linux.zig on the fake kernel (fake_test.zig): every call of the runner failing in turn, every step of the set-up failing
//! in turn (the init and the command run in the test process when the fake's clones answer 0), the init's reaping, the logs, the
//! timeout, the report, and running out of memory at every allocation. Nothing here makes a namespace, a mount or a process; isolation_test.zig runs the same
//! code on the kernel.

const std = @import("std");
const linux = std.os.linux;
const sandbox = @import("linux.zig");
const spec = @import("spec.zig");
const sys = @import("os.zig");
const Fake = @import("fake_test.zig").Fake;
const t = std.testing;
const Step = sandbox.Step;

const tool = spec.Input{ .path = "/bin/tool", .source = "/w/tool", .kind = .executable };
const src = spec.Input{ .path = "/src", .source = "/w/src", .kind = .directory };
const modes = [_]struct { []const u8, u32 }{
    .{ "/w/tool", linux.S.IFREG | 0o755 },
    .{ "/w/src", linux.S.IFDIR | 0o755 },
    .{ "/w/file", linux.S.IFREG | 0o644 },
    .{ "/w/link", linux.S.IFLNK | 0o777 },
};

fn base() spec.Spec {
    return .{ .argv = &.{ "/bin/tool", "x" }, .inputs = &.{ tool, src }, .dir = "/w/sb", .limits = .{ .processes = 64 } };
}

/// The calls of the runner before the clone: statx of each input, getuid, getgid, five mkdirat, the open of /dev/null, three pipes,
/// the clone.
const clone_index = 13;

fn newFake() Fake {
    return .{ .gpa = t.allocator, .modes = &modes };
}

const Outcome = struct {
    result: ?spec.Result = null,
    err: ?anyerror = null,
    diag: sandbox.Diagnostic = .none,
};

fn runOn(a: std.mem.Allocator, f: *Fake, s: spec.Spec) Outcome {
    var diag: sandbox.Diagnostic = .none;
    const r = sandbox.run(f.os(), a, s, &diag) catch |e| return .{ .err = e, .diag = diag };
    return .{ .result = r, .diag = diag };
}

test "linux: a run returns the command's exit code from the report, stdout and stderr in order, and closes every descriptor it made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.stdout = &.{ "hel", "lo" };
    f.stderr = &.{"e"};
    const status = sandbox.encodeStatus(3 << 8);
    f.report = &.{&status};
    f.polls = &.{ 1, 2, 4, 8 };
    // The init's own status is not the command's.
    f.wait_status = 0;
    const o = runOn(arena.allocator(), &f, base());
    const r = o.result.?;
    try t.expectEqual(spec.Status{ .exited = 3 }, r.status);
    try t.expectEqualStrings("hello", r.stdout);
    try t.expectEqualStrings("e", r.stderr);
    try t.expect(!r.stdout_cut and !r.stderr_cut);
    try t.expectEqual(@as(usize, 0), r.outputs.len);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
    try t.expectEqual(@as(usize, 0), f.signals.items.len);
    // The clone asked for every namespace and a pidfd.
    try t.expectEqual(sandbox.namespaces | linux.CLONE.PIDFD, f.clone_flags);
    try t.expectEqual(@as(u64, 0x7a020000), sandbox.namespaces);
}

test "linux: stdout and stderr past the log limit are read, dropped and marked cut" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.stdout = &.{ "hel", "lo" };
    f.stderr = &.{"abcd"};
    var s = base();
    s.limits.log_bytes = 3;
    const r = runOn(arena.allocator(), &f, s).result.?;
    try t.expectEqualStrings("hel", r.stdout);
    try t.expectEqualStrings("abc", r.stderr);
    try t.expect(r.stdout_cut and r.stderr_cut);
}

test "linux: with no report the init's own status is the run's: one a signal ended is signaled with its number" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.wait_status = 9;
    const r = runOn(arena.allocator(), &f, base()).result.?;
    try t.expectEqual(spec.Status{ .signaled = 9 }, r.status);
}

test "linux: when the timeout passes the init is killed once and the status is timed_out, whatever ended it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = 10;
    // The deadline is read at 0; the first poll at 5 waits and times out; at 10 the deadline has passed.
    f.clock = &.{ 0, 5, 10 };
    f.polls = &.{0};
    f.wait_status = 9;
    const r = runOn(arena.allocator(), &f, s).result.?;
    try t.expectEqual(spec.Status.timed_out, r.status);
    try t.expectEqualSlices(usize, &.{linux.SIG.KILL}, f.signals.items);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
}

test "linux: a run that ends before its timeout is not killed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = 2 * std.time.ns_per_s;
    f.clock = &.{ 0, 1 };
    const r = runOn(arena.allocator(), &f, s).result.?;
    try t.expectEqual(spec.Status{ .exited = 0 }, r.status);
    try t.expectEqual(@as(usize, 0), f.signals.items.len);
}

test "linux: a timeout whose deadline is past the clock's range is no timeout" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = std.math.maxInt(u64);
    f.clock = &.{5};
    const r = runOn(arena.allocator(), &f, s).result.?;
    try t.expectEqual(spec.Status{ .exited = 0 }, r.status);
    try t.expectEqual(@as(usize, 0), f.signals.items.len);
    try t.expectEqual(@as(usize, 1), f.clocked);
}

test "linux: an interrupted poll, read of a log or read of the report is made again" {
    // One round reads stdout, stderr and the report in turn: reads 0, 1 and 2.
    for ([_]struct { linux.SYS, usize }{ .{ .ppoll, 0 }, .{ .read, 0 }, .{ .read, 1 }, .{ .read, 2 } }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.stdout = &.{"out"};
        f.fail_nr = c[0];
        f.fail_nth = c[1];
        f.fail_errno = .INTR;
        const r = runOn(arena.allocator(), &f, base()).result.?;
        try t.expectEqualStrings("out", r.stdout);
    }
}

test "linux: a declared output is judged once the process has ended" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.outputs = &.{.{ .path = "x.o", .kind = .file }};
    const r = runOn(arena.allocator(), &f, s).result.?;
    try t.expectEqualSlices(spec.OutputState, &.{.missing}, r.outputs);
}

test "linux: a refused spec runs nothing and names its reason" {
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.argv = &.{};
    const o = runOn(t.allocator, &f, s);
    try t.expectEqual(error.InvalidSpec, o.err.?);
    try t.expectEqual(sandbox.Diagnostic{ .spec = .{ .reason = .argv_empty } }, o.diag);
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}

test "linux: an input whose source is missing, too long, or not what its kind says is refused before anything is made" {
    const cases = [_]struct { spec.Input, u16 }{
        .{ .{ .path = "/a", .source = "/w/none", .kind = .file }, @intFromEnum(linux.E.NOENT) },
        .{ .{ .path = "/a", .source = "/w/file", .kind = .executable }, 0 },
        .{ .{ .path = "/a", .source = "/w/file", .kind = .directory }, 0 },
        .{ .{ .path = "/a", .source = "/w/tool", .kind = .file }, 0 },
        .{ .{ .path = "/a", .source = "/w/src", .kind = .file }, 0 },
        .{ .{ .path = "/a", .source = "/w/src", .kind = .executable }, 0 },
        .{ .{ .path = "/a", .source = "/w/" ++ "x" ** 4096, .kind = .file }, @intFromEnum(linux.E.NAMETOOLONG) },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        var s = base();
        s.inputs = &.{ tool, c[0] };
        const o = runOn(arena.allocator(), &f, s);
        try t.expectEqual(error.InputUnusable, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .input = .{ .index = 1, .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdirat));
    }
    // And the kinds it accepts: a file without an execute bit, an executable with one, a directory.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.inputs = &.{ tool, src, .{ .path = "/f", .source = "/w/file", .kind = .file } };
    try t.expect(runOn(arena.allocator(), &f, s).result != null);
}

test "linux: each call of the runner before the clone that fails is named, and leaves no descriptor open" {
    const want = [_]?sandbox.Call{ null, null, null, null, .make_dir, .make_root, .make_out, .make_home, .make_tmp, .open_null, .pipe, .pipe, .pipe, .clone };
    for (want, 0..) |w, k| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.fail_at = k;
        const o = runOn(arena.allocator(), &f, base());
        try t.expectEqual(@as(usize, 0), f.open.items.len);
        if (k < 2) {
            try t.expectEqual(error.InputUnusable, o.err.?);
            try t.expectEqual(sandbox.Diagnostic{ .input = .{ .index = k, .errno = @intFromEnum(linux.E.IO) } }, o.diag);
            continue;
        }
        // getuid and getgid do not fail on Linux; a failure is only a number in the maps.
        const call = w orelse continue;
        try t.expectEqual(error.RunFailed, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = call, .errno = @intFromEnum(linux.E.IO) } }, o.diag);
    }
}

test "linux: each call of the runner after the clone that fails is named, kills the sandbox and reaps it" {
    // One round reads stdout, stderr and the report in turn: reads 0, 1 and 2.
    const cases = [_]struct { linux.SYS, usize, sandbox.Call }{
        .{ .clock_gettime, 0, .clock },
        .{ .clock_gettime, 1, .clock },
        .{ .ppoll, 0, .poll },
        .{ .read, 0, .read_log },
        .{ .read, 1, .read_log },
        .{ .read, 2, .read_report },
        .{ .wait4, 0, .wait },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.stdout = &.{"o"};
        f.fail_nr = c[0];
        f.fail_nth = c[1];
        var s = base();
        s.timeout_ns = 100;
        const o = runOn(arena.allocator(), &f, s);
        try t.expectEqual(error.RunFailed, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = c[2], .errno = @intFromEnum(linux.E.IO) } }, o.diag);
        // Not reaped yet: it is killed and reaped.
        try t.expectEqualSlices(usize, &.{linux.SIG.KILL}, f.signals.items);
        try t.expectEqual(@as(usize, 0), f.open.items.len);
    }
}

test "linux: a failure to read the outputs directory is the run's failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    // openat 0 is /dev/null; 1 is the outputs directory.
    f.fail_nr = .openat;
    f.fail_nth = 1;
    const o = runOn(arena.allocator(), &f, base());
    try t.expectEqual(error.RunFailed, o.err.?);
    try t.expectEqual(sandbox.Diagnostic{ .output = .{ .what = .open_out_dir, .errno = @intFromEnum(linux.E.IO) } }, o.diag);
}

test "linux: a failed step is returned with its step, index and errno, in one read or several, the status after it or not" {
    const failure = sandbox.encodeFailure(.input_bind, 1, @intFromEnum(linux.E.PERM));
    const status = sandbox.encodeStatus(127 << 8);
    const reports = [_][]const []const u8{ &.{&failure}, &.{ failure[0..2], failure[2..] }, &.{ &failure, &status } };
    for (reports) |chunks| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.report = chunks;
        const o = runOn(arena.allocator(), &f, base());
        try t.expectEqual(error.SetupFailed, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .input_bind, .index = 1, .errno = @intFromEnum(linux.E.PERM) } }, o.diag);
        // The init exits after its report: it is reaped, not killed.
        try t.expectEqual(@as(usize, 0), f.signals.items.len);
        try t.expectEqual(@as(usize, 1), f.count(.wait4));
        try t.expectEqual(@as(usize, 0), f.open.items.len);
    }
}

test "linux: a report that is too long or neither record is the runner's failure, and a step it does not know is the exec" {
    // Longer than both records: read and refused before the init is reaped, so it is killed first.
    const bad = [_][]const u8{ "x" ** 12, "\x01\x02", "S\x00\x00\x00", "S\x00\x00\x00\x00\x00" };
    for (bad, 0..) |b, k| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.report = &.{b};
        const o = runOn(arena.allocator(), &f, base());
        try t.expectEqual(error.RunFailed, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .read_report, .errno = @intFromEnum(linux.E.IO) } }, o.diag);
        try t.expectEqual(@as(usize, if (k == 0) 1 else 0), f.signals.items.len);
        try t.expectEqual(@as(usize, 1), f.count(.wait4));
    }

    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var g = newFake();
    defer g.deinit();
    g.report = &.{"F\xff\x00\x00\x02\x00"};
    const p = runOn(arena.allocator(), &g, base());
    try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .exec, .index = 0, .errno = 2 } }, p.diag);
}

/// `base()` with the outputs directory below the input /src, started from /w/start.
fn placed() spec.Spec {
    var s = base();
    s.out_path = "/src/pkg/a";
    s.out_start = "/w/start";
    return s;
}

/// The directories `placed()` needs, beside `modes`.
const placed_modes = modes ++ [_]struct { []const u8, u32 }{
    .{ "/w/src/pkg", linux.S.IFDIR | 0o755 },
    .{ "/w/src/pkg/a", linux.S.IFDIR | 0o755 },
    .{ "/w/start", linux.S.IFDIR | 0o700 },
};

test "linux: the start of the outputs directory is moved into its place, and an outputs directory below an input is mounted after it" {
    var f = newFake();
    defer f.deinit();
    f.modes = &placed_modes;
    try runChild(&f, placed());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(linux.E.NOENT)), f.reported.items);
    try t.expect(std.mem.startsWith(u8, f.paths.items, "/w/sb\n/w/sb/root\n/w/start -> /w/sb/out\n/w/sb/out/.home\n/w/sb/out/.tmp\n"));
    try t.expect(std.mem.endsWith(u8, f.paths.items, "/w/sb/root/src\n/w/sb/root/src/pkg\n/w/sb/root/src/pkg/a\n"));
    try t.expectEqual(@as(usize, 1), f.count(.renameat2));
}

test "linux: an outputs directory below an input that holds no directory there, or a link or a file on the way, is refused before anything is made" {
    const noent = @intFromEnum(linux.E.NOENT);
    const Mode = struct { []const u8, u32 };
    const cases = [_]struct { []const Mode, u16 }{
        .{ &.{}, noent },
        .{ &.{.{ "/w/src/pkg", linux.S.IFDIR | 0o755 }}, noent },
        .{ &.{.{ "/w/src/pkg", linux.S.IFLNK | 0o777 }}, 0 },
        .{ &.{ .{ "/w/src/pkg", linux.S.IFDIR | 0o755 }, .{ "/w/src/pkg/a", linux.S.IFLNK | 0o777 } }, 0 },
        .{ &.{ .{ "/w/src/pkg", linux.S.IFDIR | 0o755 }, .{ "/w/src/pkg/a", linux.S.IFREG | 0o644 } }, 0 },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.modes = try std.mem.concat(arena.allocator(), Mode, &.{ &modes, c[0] });
        const o = runOn(arena.allocator(), &f, placed());
        try t.expectEqual(error.InputUnusable, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .out_path = .{ .index = 1, .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdirat) + f.count(.renameat2));
    }
}

test "linux: a start of the outputs directory that is missing, a file or a link is refused before anything is made, and a move that fails is make_out's" {
    for ([_]struct { []const u8, u16 }{ .{ "/w/none", @intFromEnum(linux.E.NOENT) }, .{ "/w/file", 0 }, .{ "/w/link", 0 } }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        var s = base();
        s.out_start = c[0];
        const o = runOn(arena.allocator(), &f, s);
        try t.expectEqual(error.InputUnusable, o.err.?);
        try t.expectEqual(sandbox.Diagnostic{ .out_start = .{ .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdirat));
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.modes = &placed_modes;
    f.fail_nr = .renameat2;
    f.fail_errno = .XDEV;
    const o = runOn(arena.allocator(), &f, placed());
    try t.expectEqual(error.RunFailed, o.err.?);
    try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .make_out, .errno = @intFromEnum(linux.E.XDEV) } }, o.diag);
}

/// The set-up's calls for `base()`, in order, in the init and then in the command: the step and index a failure of each names, or null
/// for a close, whose failure is ignored.
fn setupCalls(list: *std.ArrayList(?struct { Step, u16 })) !void {
    const a = t.allocator;
    try list.append(a, .{ .parent_death_signal, 0 });
    for ([_]Step{ .setgroups, .uid_map, .gid_map }) |s| try list.appendSlice(a, &.{ .{ s, 0 }, .{ s, 0 }, null });
    try list.append(a, .{ .not_dumpable, 0 });
    try list.appendSlice(a, &.{ .{ .private_mounts, 0 }, .{ .root_tmpfs, 0 } });
    // /bin/tool: the directory /bin, the file, the bind, its statfs, the read-only remount.
    try list.appendSlice(a, &.{ .{ .input_mount_point, 0 }, .{ .input_mount_point, 0 }, .{ .input_bind, 0 }, .{ .input_statfs, 0 }, .{ .input_read_only, 0 } });
    // /src: the directory, the bind, its statfs, the remount.
    try list.appendSlice(a, &.{ .{ .input_mount_point, 1 }, .{ .input_bind, 1 }, .{ .input_statfs, 1 }, .{ .input_read_only, 1 } });
    for (0..sandbox.devices.len) |i| {
        const n: u16 = @intCast(i);
        try list.appendSlice(a, &.{ .{ .dev_mount_point, n }, .{ .dev_mount_point, n }, .{ .dev_bind, n } });
    }
    try list.appendSlice(a, &.{ .{ .out_mount_point, 0 }, .{ .out_bind, 0 }, .{ .out_statfs, 0 }, .{ .out_remount, 0 } });
    for ([_]Step{ .root_read_only, .enter_root, .pivot_root, .detach_old_root, .cwd, .fork, .stdin, .stdout, .stderr, .close_fds, .rlimit }) |s| {
        try list.append(a, .{ s, 0 });
    }
    for (1..65) |sig| {
        if (sig == linux.SIG.KILL or sig == linux.SIG.STOP) continue;
        try list.append(a, .{ .signals, @intCast(sig) });
    }
    try list.append(a, .{ .signal_mask, 0 });
    // The fake's last capability is 40: the drop of 41 is EINVAL, which ends the drops; its other failures are failures.
    for (0..42) |cap| try list.append(a, .{ .bounding_set, @intCast(cap) });
    for ([_]Step{ .capabilities, .no_new_privs, .setsid, .exec }) |s| try list.append(a, .{ s, 0 });
}

/// Runs `s` as the init and then as the command, as the fake's clones answer 0 to both.
fn runChild(f: *Fake, s: spec.Spec) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    f.clones = &.{0};
    const o = runOn(arena.allocator(), f, s);
    try t.expectEqual(error.ExitReturned, o.err.?);
    try t.expectEqual(@as(?usize, sandbox.setup_exit_code), f.exit_code);
}

test "linux: the set-up makes the mount points, writes the maps and reaches the exec, whose failure it reports" {
    var f = newFake();
    defer f.deinit();
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(linux.E.NOENT)), f.reported.items);
    try t.expectEqualStrings("deny1000 1000 1\n1000 1000 1\n", f.written.items);
    try t.expectEqualStrings(
        \\/w/sb
        \\/w/sb/root
        \\/w/sb/out
        \\/w/sb/out/.home
        \\/w/sb/out/.tmp
        \\/dev/null
        \\/proc/self/setgroups
        \\/proc/self/uid_map
        \\/proc/self/gid_map
        \\/w/sb/root/bin
        \\/w/sb/root/bin/tool
        \\/w/sb/root/src
        \\/w/sb/root/dev
        \\/w/sb/root/dev/null
        \\/w/sb/root/dev
        \\/w/sb/root/dev/zero
        \\/w/sb/root/dev
        \\/w/sb/root/dev/full
        \\/w/sb/root/dev
        \\/w/sb/root/dev/random
        \\/w/sb/root/dev
        \\/w/sb/root/dev/urandom
        \\/w/sb/root/out
        \\
    , f.paths.items);
    try t.expectEqual(@as(usize, 2), f.count(.chdir));
    try t.expectEqual(@as(usize, 0), f.count(.fcntl));
}

test "linux: an exec that returns without an error is reported as ENOEXEC" {
    var f = newFake();
    defer f.deinit();
    f.exec_rc = 0;
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(linux.E.NOEXEC)), f.reported.items);
}

test "linux: each call of the set-up that fails is reported with its step and index, and the process exits" {
    var list: std.ArrayList(?struct { Step, u16 }) = .empty;
    defer list.deinit(t.allocator);
    try setupCalls(&list);
    for (list.items, 0..) |want, k| {
        var f = newFake();
        defer f.deinit();
        f.fail_at = clone_index + 1 + k;
        try runChild(&f, base());
        const report = if (want) |w| sandbox.encodeFailure(w[0], w[1], @intFromEnum(linux.E.IO)) else sandbox.encodeFailure(.exec, 0, @intFromEnum(linux.E.NOENT));
        try t.expectEqualSlices(u8, &report, f.reported.items);
    }
    // The exec is the last call of the set-up: the report and the exit follow it.
    var f = newFake();
    defer f.deinit();
    try runChild(&f, base());
    const after = clone_index + 1 + list.items.len;
    try t.expectEqual(linux.SYS.execve, f.calls.items[after - 1]);
    try t.expectEqual(linux.SYS.write, f.calls.items[after]);
    try t.expectEqual(linux.SYS.exit_group, f.calls.items[after + 1]);
}

test "linux: a mount point directory that is already there is used; a file mount point that is already there is a failure" {
    // Call clone_index + 14 is the mkdirat of /bin; + 15 the mknodat of /bin/tool (after a prctl, nine calls for the maps, a prctl and two
    // mounts).
    var f = newFake();
    defer f.deinit();
    f.answer_at = clone_index + 14;
    f.answer_rc = sys.errRc(.EXIST);
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(linux.E.NOENT)), f.reported.items);

    var g = newFake();
    defer g.deinit();
    g.answer_at = clone_index + 15;
    g.answer_rc = sys.errRc(.EXIST);
    try runChild(&g, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.input_mount_point, 0, @intFromEnum(linux.E.EXIST)), g.reported.items);
}

test "linux: a map written short is EIO" {
    var f = newFake();
    defer f.deinit();
    // Call clone_index + 6 is the write of the uid map, after the prctl and the three calls for setgroups.
    f.answer_at = clone_index + 6;
    f.answer_rc = 1;
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.uid_map, 0, @intFromEnum(linux.E.IO)), f.reported.items);
}

test "linux: a descriptor already at its place has its close-on-exec flag cleared instead of a dup3" {
    var f = newFake();
    defer f.deinit();
    // Call 9 is the open of /dev/null: it answers 0, which is stdin's place.
    f.answer_at = 9;
    f.answer_rc = 0;
    try runChild(&f, base());
    try t.expectEqual(@as(usize, 1), f.count(.fcntl));
    try t.expectEqual(@as(usize, 2), f.count(.dup3));
}

test "linux: every capability of the bounding set is dropped, up to the kernel's last or to 63, and the sets are emptied" {
    for ([_]struct { usize, usize }{ .{ 40, 42 }, .{ 63, 64 } }) |c| {
        var f = newFake();
        defer f.deinit();
        f.cap_last = c[0];
        try runChild(&f, base());
        // Two prctl in the init, one in the command, and the drops.
        try t.expectEqual(@as(usize, 3 + c[1]), f.count(.prctl));
        try t.expectEqual(@as(usize, 1), f.count(.capset));
    }
}

test "linux: every limit of the spec is set, and the locked flags of a mount are kept on its remount" {
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.limits = .{ .address_space = 1, .file_size = 2, .processes = 3 };
    try runChild(&f, s);
    try t.expectEqual(@as(usize, 3), f.count(.prlimit64));
    try t.expectEqual(@as(u32, linux.MS.NOEXEC | linux.MS.RELATIME), sandbox.keptFlags(1 | 8 | 4096));
    try t.expectEqual(@as(u32, linux.MS.NOATIME | linux.MS.NODIRATIME), sandbox.keptFlags(2 | 4 | 1024 | 2048));
    try t.expectEqual(@as(u32, 0), sandbox.keptFlags(0));
}

test "linux: the init closes every descriptor but the report pipe, reaps every child until the command, then reports its status and exits" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    // The runner's clone and the init's fork: the init goes on, the command is 77.
    f.clones = &.{ 0, 77 };
    // An interrupted wait, an orphan, then the command.
    f.init_waits = &.{ sys.errRc(.INTR), 5, 77 };
    f.wait_status = 3 << 8;
    const o = runOn(arena.allocator(), &f, base());
    try t.expectEqual(error.ExitReturned, o.err.?);
    try t.expectEqualSlices(u8, &sandbox.encodeStatus(3 << 8), f.reported.items);
    try t.expectEqual(@as(?usize, 0), f.exit_code);
    try t.expectEqual(@as(usize, 3), f.count(.wait4));
    // Below the report pipe's write end and above it.
    try t.expectEqual(@as(usize, 2), f.count(.close_range));
    try t.expectEqual(@as(usize, 0), f.count(.execve));
}

test "linux: an init left with no child before the command ended exits with the set-up's code and reports nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.clones = &.{ 0, 77 };
    const o = runOn(arena.allocator(), &f, base());
    try t.expectEqual(error.ExitReturned, o.err.?);
    try t.expectEqual(@as(usize, 0), f.reported.items.len);
    try t.expectEqual(@as(?usize, sandbox.setup_exit_code), f.exit_code);
}

test "linux: a run out of memory at any allocation fails with OutOfMemory and nothing else" {
    var s = placed();
    s.env = &.{.{ .name = "A", .value = "1" }};
    s.outputs = &.{.{ .path = "o", .kind = .file }};
    s.limits = .{ .address_space = 1, .file_size = 2, .processes = 3 };
    // How many allocations a whole run makes, each run on a fresh arena so the number is the same every time: the loop fails each of
    // them once.
    var whole_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer whole_arena.deinit();
    var counting = t.FailingAllocator.init(whole_arena.allocator(), .{});
    var whole = newFake();
    defer whole.deinit();
    whole.modes = &placed_modes;
    whole.stdout = &.{ "a", "b", "c", "d", "e" };
    try t.expect(runOn(counting.allocator(), &whole, s).result != null);
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.modes = &placed_modes;
        f.stdout = &.{ "a", "b", "c", "d", "e" };
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const o = runOn(failing.allocator(), &f, s);
        if (o.err) |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expectEqual(@as(usize, 0), f.open.items.len);
            continue;
        }
        try t.expectEqualStrings("abcde", o.result.?.stdout);
        break;
    }
    try t.expectEqual(counting.alloc_index, i);
}
