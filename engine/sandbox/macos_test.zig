//! The tests of macos.zig on the fake libSystem (macos_fake_test.zig): every call of the runner failing in turn, every step of the
//! set-up failing in turn (the child runs in the test process when the fake's fork answers 0), the sweep, the logs, the timeout, the
//! report, the profile, and running out of memory at every allocation. Nothing here applies a profile, forks or makes a file; on a Mac,
//! macos_isolation_test.zig runs the same code on the system.

const std = @import("std");
const sandbox = @import("macos.zig");
const spec = @import("spec.zig");
const sys = @import("os.zig");
const m = sys.mac;
const fake = @import("macos_fake_test.zig");
const Fake = fake.Fake;
const Node = fake.Node;
const t = std.testing;
const Step = sandbox.Step;

const tool = spec.Input{ .path = "/bin/tool", .source = "/w/tool", .kind = .executable };
const src = spec.Input{ .path = "/src", .source = "/w/src", .kind = .directory };
const tree = [_]Node{
    .{ .path = "/w/tool", .mode = m.S_IFREG | 0o755 },
    .{ .path = "/w/src", .mode = m.S_IFDIR | 0o755 },
    .{ .path = "/w/file", .mode = m.S_IFREG | 0o644 },
    .{ .path = "/w/link", .mode = m.S_IFLNK | 0o777, .link = "/w/src" },
};

fn base() spec.Spec {
    return .{ .argv = &.{ "/bin/tool", "x" }, .inputs = &.{ tool, src }, .dir = "/w/sb", .limits = .{ .processes = 64 } };
}

/// The calls of the runner before the fork: realpath and mode of each input, mkdir and realpath of the directory, getuid, four mkdir,
/// the mkdir of the canary, the mkdir of /bin and two clonefile, the symlink of the outputs, the open of /dev/null, three pipes each made close-on-exec, the
/// kqueue and the kevent that watches the pipes.
const fork_index = 28;

fn newFake() Fake {
    return .{ .gpa = t.allocator, .tree = &tree };
}

const Outcome = struct {
    result: ?spec.Result = null,
    err: ?anyerror = null,
    diag: sandbox.Diagnostic = .none,
};

fn runOn(a: std.mem.Allocator, f: *Fake, s: spec.Spec) Outcome {
    var diag: sandbox.Diagnostic = .none;
    const r = sandbox.run(f.mac(), a, s, &diag) catch |e| return .{ .err = e, .diag = diag };
    return .{ .result = r, .diag = diag };
}

/// The result of a run that must have returned one, else the test fails, saying what the run gave.
fn success(o: Outcome) !spec.Result {
    return o.result orelse {
        std.debug.print("the run failed: {any} {any}\n", .{ o.err, o.diag });
        return error.TestUnexpectedResult;
    };
}

/// That the run failed with `want`, else the test fails, saying what the run gave.
fn expectFailure(want: anyerror, o: Outcome) !void {
    const got: anyerror = o.err orelse error.NoError;
    if (got != want) {
        std.debug.print("want {s}, the run gave {any} {any} {any}\n", .{ @errorName(want), o.err, o.result, o.diag });
        return error.TestUnexpectedResult;
    }
}

fn io() u16 {
    return @intFromEnum(m.E.IO);
}

test "macos: a run returns the command's exit code, stdout and stderr in order, and closes every descriptor it made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.stdout = &.{ "hel", "lo" };
    f.stderr = &.{"e"};
    f.polls = &.{ 1, 2, 4, 1, 8 };
    f.wait_status = 3 << 8;
    const o = runOn(arena.allocator(), &f, base());
    const r = (try success(o));
    try t.expectEqual(spec.Status{ .exited = 3 }, r.status);
    try t.expectEqualStrings("hello", r.stdout);
    try t.expectEqualStrings("e", r.stderr);
    try t.expect(!r.stdout_cut and !r.stderr_cut);
    try t.expectEqual(@as(usize, 0), r.outputs.len);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
    try t.expectEqual(@as(usize, 0), f.killed.items.len);
    try t.expectEqual(sys.MacFn.fork, f.calls.items[fork_index]);
    // The layout: the run's directory, root and outputs, the copies of the inputs and the outputs link.
    try t.expectEqualStrings(
        \\/w/sb
        \\/w/sb/root
        \\/w/sb/out
        \\/w/sb/out/.home
        \\/w/sb/out/.tmp
        \\/w/sb/canary
        \\/w/sb/root/bin
        \\/w/tool -> /w/sb/root/bin/tool
        \\/w/src -> /w/sb/root/src
        \\/w/sb/out -> /w/sb/root/out
        \\
    , f.paths.items);
}

test "macos: stdout and stderr past the log limit are read, dropped and marked cut" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.stdout = &.{ "hel", "lo" };
    f.stderr = &.{"abcd"};
    var s = base();
    s.limits.log_bytes = 3;
    const r = (try success(runOn(arena.allocator(), &f, s)));
    try t.expectEqualStrings("hel", r.stdout);
    try t.expectEqualStrings("abc", r.stderr);
    try t.expect(r.stdout_cut and r.stderr_cut);
}

test "macos: a command a signal ended is signaled with its number" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.wait_status = 9;
    const r = (try success(runOn(arena.allocator(), &f, base())));
    try t.expectEqual(spec.Status{ .signaled = 9 }, r.status);
}

test "macos: when the child ends every live process under the run's profile is stopped, then killed, read after read until none is left" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    // 10, 13 and 14 are under the run's profile, 13 has ended and 14 is gone; 11 is under an open profile, 12 under a closed one, 1
    // under none, and 0 is no process. 15 is a child 10 made before it was killed, found by the second read.
    f.pid_lists = &.{ &.{ 1, 0, 10, 11, 12, 13, 14 }, &.{ 10, 15 } };
    f.profiles = &.{ .{ 10, .ours }, .{ 11, .open }, .{ 12, .closed }, .{ 13, .ours }, .{ 14, .ours }, .{ 15, .ours } };
    f.zombies = &.{13};
    f.vanished = &.{14};
    const r = (try success(runOn(arena.allocator(), &f, base())));
    try t.expectEqual(spec.Status{ .exited = 0 }, r.status);
    // Stopped, list after list until none is running; then killed, until none is left.
    try t.expectEqualSlices([2]usize, &.{ .{ 10, m.SIGSTOP }, .{ 15, m.SIGSTOP }, .{ 10, m.SIGKILL }, .{ 15, m.SIGKILL } }, f.killed.items);
    try t.expectEqual(@as(usize, 5), f.count(.list_pids));
}

test "macos: when the timeout passes the child is killed, then every process of the sandbox, once, and the status is timed_out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = 10;
    // The deadline is read at 0; the first wait at 5 times out; at 10 the deadline has passed.
    f.clock = &.{ 0, 5, 10 };
    f.polls = &.{0};
    f.pid_lists = &.{&.{20}};
    f.profiles = &.{.{ 20, .ours }};
    f.wait_status = 9;
    const r = (try success(runOn(arena.allocator(), &f, s)));
    try t.expectEqual(spec.Status.timed_out, r.status);
    try t.expectEqualSlices([2]usize, &.{ .{ 4242, m.SIGKILL }, .{ 20, m.SIGSTOP }, .{ 20, m.SIGKILL } }, f.killed.items);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
}

test "macos: a run that ends before its timeout is not killed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = 2 * std.time.ns_per_s;
    f.clock = &.{ 0, 1 };
    const r = (try success(runOn(arena.allocator(), &f, s)));
    try t.expectEqual(spec.Status{ .exited = 0 }, r.status);
    try t.expectEqual(@as(usize, 0), f.killed.items.len);
}

test "macos: a timeout whose deadline is past the clock's range is no timeout" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = std.math.maxInt(u64);
    f.clock = &.{5};
    const r = (try success(runOn(arena.allocator(), &f, s)));
    try t.expectEqual(spec.Status{ .exited = 0 }, r.status);
    try t.expectEqual(@as(usize, 0), f.killed.items.len);
    try t.expectEqual(@as(usize, 1), f.clocked);
}

test "macos: an interrupted wait, read of a log, read of the report or reap is made again" {
    // The first wait is the third kevent; one round reads stdout, stderr and the report in turn: reads 0, 1 and 2; then the reap.
    for ([_]struct { sys.MacFn, usize }{ .{ .kevent, 2 }, .{ .read, 0 }, .{ .read, 1 }, .{ .read, 2 }, .{ .waitpid, 0 } }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.stdout = &.{"out"};
        f.fail_fn = c[0];
        f.fail_nth = c[1];
        f.fail_errno = .INTR;
        const r = (try success(runOn(arena.allocator(), &f, base())));
        try t.expectEqualStrings("out", r.stdout);
    }
}

test "macos: a child that has ended before its end is watched is reaped, and the sandbox is swept before the logs are read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.watch_rc = m.err(.SRCH);
    f.stdout = &.{"late"};
    f.pid_lists = &.{&.{30}};
    f.profiles = &.{.{ 30, .ours }};
    const r = (try success(runOn(arena.allocator(), &f, base())));
    try t.expectEqualStrings("late", r.stdout);
    try t.expectEqualSlices([2]usize, &.{ .{ 30, m.SIGSTOP }, .{ 30, m.SIGKILL } }, f.killed.items);
    try t.expectEqual(@as(usize, 1), f.count(.waitpid));
}

test "macos: a declared output is judged once the processes have ended" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.outputs = &.{.{ .path = "x.o", .kind = .file }};
    const r = (try success(runOn(arena.allocator(), &f, s)));
    try t.expectEqualSlices(spec.OutputState, &.{.missing}, r.outputs);
}

test "macos: a refused spec runs nothing and names its reason, and an address-space limit is refused by name" {
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.argv = &.{};
    const o = runOn(t.allocator, &f, s);
    try expectFailure(error.InvalidSpec, o);
    try t.expectEqual(sandbox.Diagnostic{ .spec = .{ .reason = .argv_empty } }, o.diag);
    var u = base();
    u.limits.address_space = 1 << 30;
    const q = runOn(t.allocator, &f, u);
    try expectFailure(error.Unsupported, q);
    try t.expectEqual(sandbox.Diagnostic{ .unsupported = .address_space }, q.diag);
    try t.expectEqual(@as(usize, 0), f.calls.items.len);
}

test "macos: an input whose source is missing or not what its kind says is refused before anything is made" {
    const cases = [_]struct { spec.Input, u16 }{
        .{ .{ .path = "/a", .source = "/w/none", .kind = .file }, @intFromEnum(m.E.NOENT) },
        .{ .{ .path = "/a", .source = "/w/file", .kind = .executable }, 0 },
        .{ .{ .path = "/a", .source = "/w/file", .kind = .directory }, 0 },
        .{ .{ .path = "/a", .source = "/w/tool", .kind = .file }, 0 },
        .{ .{ .path = "/a", .source = "/w/src", .kind = .file }, 0 },
        .{ .{ .path = "/a", .source = "/w/src", .kind = .executable }, 0 },
        .{ .{ .path = "/a", .source = "/w/tool", .kind = .directory }, 0 },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        var s = base();
        s.inputs = &.{ tool, c[0] };
        const o = runOn(arena.allocator(), &f, s);
        try expectFailure(error.InputUnusable, o);
        try t.expectEqual(sandbox.Diagnostic{ .input = .{ .index = 1, .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdir));
    }
    // And the kinds it accepts, through a source that is a link to them: a file without an execute bit, an executable, a directory.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.reals = &.{.{ "/w/link", "/w/file" }};
    var s = base();
    s.inputs = &.{ tool, src, .{ .path = "/f", .source = "/w/link", .kind = .file } };
    try t.expect(runOn(arena.allocator(), &f, s).result != null);
    try t.expect(std.mem.indexOf(u8, f.paths.items, "/w/file -> /w/sb/root/f\n") != null);
}

test "macos: a directory whose real path the profile cannot hold is refused by name" {
    for ([_][]const u8{ "/w/s\"b", "/w/s\\b", "/w/s\nb", "/w/s\x7fb" }) |real| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.reals = &.{.{ "/w/sb", real }};
        const o = runOn(arena.allocator(), &f, base());
        try expectFailure(error.Unsupported, o);
        try t.expectEqual(sandbox.Diagnostic{ .unsupported = .dir_path }, o.diag);
    }
    try t.expect(sandbox.quotable("/w/me/a b (c)/d"));
}

test "macos: each call of the runner before the fork that fails is named, and leaves no descriptor open" {
    const D = sandbox.Diagnostic;
    const E = error{ InputUnusable, RunFailed };
    const want = [_]?struct { E, D }{
        .{ error.InputUnusable, .{ .input = .{ .index = 0, .errno = io() } } },
        .{ error.InputUnusable, .{ .input = .{ .index = 0, .errno = io() } } },
        .{ error.InputUnusable, .{ .input = .{ .index = 1, .errno = io() } } },
        .{ error.InputUnusable, .{ .input = .{ .index = 1, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_dir, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .real_dir, .errno = io() } } },
        // getuid does not fail on macOS: a failure is only a number the sweep asks about.
        null,
        .{ error.RunFailed, .{ .call = .{ .what = .make_root, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_out, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_home, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_tmp, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_canary, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .make_parent, .index = 0, .errno = io() } } },
        .{ error.InputUnusable, .{ .input = .{ .index = 0, .errno = io() } } },
        .{ error.InputUnusable, .{ .input = .{ .index = 1, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .link_out, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .open_null, .errno = io() } } },
    } ++ [_]?struct { E, D }{.{ error.RunFailed, .{ .call = .{ .what = .pipe, .errno = io() } } }} ** 9 ++ [_]?struct { E, D }{
        .{ error.RunFailed, .{ .call = .{ .what = .kqueue, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .watch_logs, .errno = io() } } },
        .{ error.RunFailed, .{ .call = .{ .what = .fork, .errno = io() } } },
    };
    try t.expectEqual(fork_index + 1, want.len);
    for (want, 0..) |w, k| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.fail_at = k;
        const o = runOn(arena.allocator(), &f, base());
        try t.expectEqual(@as(usize, 0), f.open.items.len);
        const e = w orelse {
            try t.expect(o.result != null);
            continue;
        };
        try expectFailure(@as(anyerror, e[0]), o);
        try t.expectEqual(e[1], o.diag);
    }
}

test "macos: a directory above an input or the outputs link that cannot be made is named; one already there is used" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var s = base();
    // Two inputs below /lib, and the outputs below /o: /lib is made once and found there the second time.
    s.inputs = &.{ tool, .{ .path = "/lib/a", .source = "/w/file", .kind = .file }, .{ .path = "/lib/b", .source = "/w/file", .kind = .file } };
    s.out_path = "/o/out";
    var f = newFake();
    defer f.deinit();
    try t.expect(runOn(arena.allocator(), &f, s).result != null);
    var lib_made: usize = 0;
    for (f.made.items) |d| lib_made += @intFromBool(std.mem.eql(u8, d, "/w/sb/root/lib"));
    try t.expectEqual(@as(usize, 1), lib_made);
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, f.paths.items, "/w/sb/root/lib\n"));
    try t.expect(std.mem.indexOf(u8, f.paths.items, "/w/sb/root/o\n/w/sb/out -> /w/sb/root/o/out\n") != null);
    // The mkdir of /o, the last one, fails.
    var g = newFake();
    defer g.deinit();
    g.fail_fn = .mkdir;
    g.fail_nth = 9;
    const o = runOn(arena.allocator(), &g, s);
    try expectFailure(error.RunFailed, o);
    try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .make_parent, .index = 3, .errno = io() } }, o.diag);
}

test "macos: each call of the runner after the fork that fails is named, kills the sandbox and reaps it" {
    // The kevents: 0 watches the pipes, 1 the child, 2 is the first wait. One round reads stdout, stderr and the report in turn.
    const cases = [_]struct { sys.MacFn, usize, sandbox.Call, bool }{
        .{ .clock, 0, .clock, true },
        .{ .clock, 1, .clock, true },
        .{ .kevent, 1, .watch, false },
        .{ .kevent, 2, .poll, false },
        .{ .read, 0, .read_log, false },
        .{ .read, 1, .read_log, false },
        .{ .read, 2, .read_report, false },
        .{ .list_pids, 0, .sweep, false },
        .{ .waitpid, 0, .wait, false },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.stdout = &.{"x"};
        f.fail_fn = c[0];
        f.fail_nth = c[1];
        var s = base();
        if (c[3]) s.timeout_ns = 100;
        const o = runOn(arena.allocator(), &f, s);
        try expectFailure(error.RunFailed, o);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = c[2], .errno = io() } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.open.items.len);
        try t.expectEqual([2]usize{ 4242, m.SIGKILL }, f.killed.items[0]);
        try t.expect(f.count(.waitpid) >= 1);
    }
}

test "macos: a sweep that fails when the child had already ended, or when the timeout passes, is the run's failure" {
    {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.watch_rc = m.err(.SRCH);
        f.fail_fn = .list_pids;
        const o = runOn(arena.allocator(), &f, base());
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .sweep, .errno = io() } }, o.diag);
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.timeout_ns = 1;
    f.clock = &.{ 0, 1 };
    f.fail_fn = .list_pids;
    const o = runOn(arena.allocator(), &f, s);
    try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .sweep, .errno = io() } }, o.diag);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
}

test "macos: a process list that fills its buffer is refused, not read in part" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.answer_fn = .list_pids;
    f.answer_rc = sandbox.max_pids * @sizeOf(i32);
    const o = runOn(arena.allocator(), &f, base());
    try expectFailure(error.RunFailed, o);
    try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .sweep, .errno = @intFromEnum(m.E.NOBUFS) } }, o.diag);
}

test "macos: a failure to read the outputs directory is the run's failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    // The second open: the first is /dev/null.
    f.fail_fn = .open;
    f.fail_nth = 1;
    const o = runOn(arena.allocator(), &f, base());
    try expectFailure(error.RunFailed, o);
    try t.expectEqual(sandbox.Diagnostic{ .output = .{ .what = .open_out_dir, .errno = io() } }, o.diag);
}

test "macos: a failed step is returned with its step, index and errno, in one read or several" {
    const record = sandbox.encodeFailure(.cwd, 0, @intFromEnum(m.E.NOENT));
    for ([_][]const []const u8{ &.{&record}, &.{ record[0..2], record[2..] } }) |chunks| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.report = chunks;
        const o = runOn(arena.allocator(), &f, base());
        try expectFailure(error.SetupFailed, o);
        try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .cwd, .index = 0, .errno = @intFromEnum(m.E.NOENT) } }, o.diag);
    }
}

test "macos: a report that is too long or not a record is the runner's failure, and a step it does not know is the exec" {
    const unknown = [_]u8{ 'F', 200, 0, 0, 1, 0 };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.report = &.{&unknown};
    const o = runOn(arena.allocator(), &f, base());
    try t.expectEqual(sandbox.Diagnostic{ .setup = .{ .step = .exec, .index = 0, .errno = 1 } }, o.diag);
    for ([_][]const u8{ "F1234567", "S1234", "G12345" }) |bad| {
        var g = newFake();
        defer g.deinit();
        g.report = &.{bad};
        const q = runOn(arena.allocator(), &g, base());
        try expectFailure(error.RunFailed, q);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .read_report, .errno = io() } }, q.diag);
    }
}

/// `base()` with the outputs directory below the input /src, started from /w/start.
fn placed() spec.Spec {
    var s = base();
    s.out_path = "/src/pkg/a";
    s.out_start = "/w/start";
    s.cwd = "/src/pkg/a";
    return s;
}

/// The directories `placed()` needs, beside `tree`; and the outputs directory where it is once the run is over, which the fake does not
/// move, holding what the command left.
const placed_tree = tree ++ [_]Node{
    .{ .path = "/w/src/pkg", .mode = m.S_IFDIR | 0o755 },
    .{ .path = "/w/src/pkg/a", .mode = m.S_IFDIR | 0o755 },
    .{ .path = "/w/start", .mode = m.S_IFDIR | 0o700 },
    .{ .path = "/w/sb/out", .mode = m.S_IFDIR | 0o700 },
    .{ .path = "/w/sb/out/built", .mode = m.S_IFREG | 0o644 },
};

/// The moves of `placed()`: the start to the outputs directory, the input's directory away, the outputs directory in and back out.
const start_move = "/w/start -> /w/sb/out\n";
const cover_moves = "/w/src -> /w/sb/root/src\n/w/sb/root/src/pkg/a -> /w/sb/covered\n/w/sb/out -> /w/sb/root/src/pkg/a\n";
const back_move = "/w/sb/root/src/pkg/a -> /w/sb/out\n";

test "macos: the start of the outputs directory is moved into its place, and an outputs directory below an input is moved over its copy for the run, then back, where its outputs are judged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.tree = &placed_tree;
    var s = placed();
    s.outputs = &.{.{ .path = "built", .kind = .file }};
    const r = try success(runOn(arena.allocator(), &f, s));
    try t.expectEqualSlices(spec.OutputState, &.{.present}, r.outputs);
    try t.expect(std.mem.startsWith(u8, f.paths.items, "/w/sb\n/w/sb/root\n" ++ start_move ++ "/w/sb/out/.home\n/w/sb/out/.tmp\n"));
    try t.expect(std.mem.endsWith(u8, f.paths.items, cover_moves ++ back_move));
    try t.expectEqual(@as(usize, 0), f.count(.symlink));
}

test "macos: over an input the command starts in the outputs directory itself, and its HOME, TMPDIR and the profile's one writable directory are there" {
    var f = newFake();
    defer f.deinit();
    f.tree = &placed_tree;
    try runChild(&f, placed());
    const want = try sandbox.profile(t.allocator, "/w/sb", "/w/sb/root/src/pkg/a");
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, f.applied.?);
    const line = "(allow file-read* file-write* file-link file-clone file-map-executable process-exec (subpath \"/w/sb/root/src/pkg/a\"))\n";
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, want, line));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, want, "file-write* "));
    try t.expect(std.mem.endsWith(u8, f.paths.items, cover_moves ++ "/w/sb/root/src/pkg/a\n" ++ back_move));
    try t.expectEqualStrings("HOME=/w/sb/root/src/pkg/a/.home\nTMPDIR=/w/sb/root/src/pkg/a/.tmp\n", f.environment.items);
}

test "macos: an outputs directory below an input that holds no directory there, or a link or a file on the way, is refused before anything is made" {
    const noent = @intFromEnum(m.E.NOENT);
    const cases = [_]struct { []const Node, u16 }{
        .{ &.{}, noent },
        .{ &.{.{ .path = "/w/src/pkg", .mode = m.S_IFDIR | 0o755 }}, noent },
        .{ &.{.{ .path = "/w/src/pkg", .mode = m.S_IFLNK | 0o777, .link = "x" }}, 0 },
        .{ &.{ .{ .path = "/w/src/pkg", .mode = m.S_IFDIR | 0o755 }, .{ .path = "/w/src/pkg/a", .mode = m.S_IFLNK | 0o777, .link = "x" } }, 0 },
        .{ &.{ .{ .path = "/w/src/pkg", .mode = m.S_IFDIR | 0o755 }, .{ .path = "/w/src/pkg/a", .mode = m.S_IFREG | 0o644 } }, 0 },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.tree = try std.mem.concat(arena.allocator(), Node, &.{ &tree, c[0] });
        const o = runOn(arena.allocator(), &f, placed());
        try expectFailure(error.InputUnusable, o);
        try t.expectEqual(sandbox.Diagnostic{ .out_path = .{ .index = 1, .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdir) + f.count(.rename));
    }
}

test "macos: an outputs directory below an input at a path the profile cannot hold is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.tree = &(tree ++ [_]Node{.{ .path = "/w/src/a\"b", .mode = m.S_IFDIR | 0o755 }});
    var s = base();
    s.out_path = "/src/a\"b";
    const o = runOn(arena.allocator(), &f, s);
    try expectFailure(error.Unsupported, o);
    try t.expectEqual(sandbox.Diagnostic{ .unsupported = .out_path }, o.diag);
    try t.expectEqual(@as(usize, 0), f.count(.mkdir));
}

test "macos: a start of the outputs directory that is missing, a file or a link is refused before anything is made" {
    for ([_]struct { []const u8, u16 }{ .{ "/w/none", @intFromEnum(m.E.NOENT) }, .{ "/w/file", 0 }, .{ "/w/link", 0 } }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        var s = base();
        s.out_start = c[0];
        const o = runOn(arena.allocator(), &f, s);
        try expectFailure(error.InputUnusable, o);
        try t.expectEqual(sandbox.Diagnostic{ .out_start = .{ .errno = c[1] } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.count(.mkdir));
    }
}

test "macos: each move of the outputs directory that fails is named, and a run that fails is still followed by the move back" {
    for ([_]sandbox.Call{ .make_out, .cover_input, .cover_input, .uncover_out }, 0..) |want, k| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.tree = &placed_tree;
        f.fail_fn = .rename;
        f.fail_nth = k;
        const o = runOn(arena.allocator(), &f, placed());
        try expectFailure(error.RunFailed, o);
        try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = want, .errno = io() } }, o.diag);
        try t.expectEqual(@as(usize, 0), f.open.items.len);
        // The command runs only once the outputs directory is in place.
        try t.expectEqual(@as(usize, @intFromBool(want == .uncover_out)), f.count(.fork));
    }
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = newFake();
    defer f.deinit();
    f.tree = &placed_tree;
    f.fail_fn = .kqueue;
    const o = runOn(arena.allocator(), &f, placed());
    try expectFailure(error.RunFailed, o);
    try t.expectEqual(sandbox.Diagnostic{ .call = .{ .what = .kqueue, .errno = io() } }, o.diag);
    try t.expect(std.mem.endsWith(u8, f.paths.items, cover_moves ++ back_move));
}

/// The set-up's calls, in order, with the step and index each one's failure is reported as (null: the exec, which reports its own).
fn setupCalls(list: *std.ArrayList(struct { Step, u16 })) !void {
    const a = t.allocator;
    try list.appendSlice(a, &.{ .{ .stdin, 0 }, .{ .stdout, 0 }, .{ .stderr, 0 }, .{ .close_fds, 0 } });
    // The descriptors the fake lists above 2: /dev/null, the pipes but the report's write end, the kqueue.
    for ([_]u16{ 1000, 1001, 1003, 1004, 1005, 1006, 1007 }) |fd| try list.append(a, .{ .close_fds, fd });
    try list.append(a, .{ .rlimit, 0 });
    for (1..m.NSIG) |sig| {
        if (sig == m.SIGKILL or sig == m.SIGSTOP) continue;
        try list.append(a, .{ .signals, @intCast(sig) });
    }
    for ([_]Step{ .signal_mask, .setsid, .cwd, .apply_profile, .exec }) |s| try list.append(a, .{ s, 0 });
}

/// Runs `s` as the child, as the fake's fork answers 0.
fn runChild(f: *Fake, s: spec.Spec) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    f.forks = &.{0};
    const o = runOn(arena.allocator(), f, s);
    try expectFailure(error.ExitReturned, o);
    try t.expectEqual(@as(?usize, sandbox.setup_exit_code), f.exit_code);
}

test "macos: the set-up sets the descriptors, limits and signals, enters the root, applies the profile and reaches the exec, whose failure it reports" {
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.cwd = "/src";
    try runChild(&f, s);
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(m.E.NOENT)), f.reported.items);
    try t.expectEqualSlices(i32, &.{ 1000, 1001, 1003, 1004, 1005, 1006, 1007 }, f.cloexec.items[6..]);
    try t.expectEqualSlices([2]u64, &.{.{ m.RLIMIT_NPROC, 64 }}, f.limits.items);
    try t.expect(std.mem.endsWith(u8, f.paths.items, "/w/sb/root/src\n"));
    const want = try sandbox.profile(t.allocator, "/w/sb", "/w/sb/out");
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, f.applied.?);
    try t.expectEqual(@as(usize, 29), f.count(.default_signal));
}

test "macos: an exec that returns without an error is reported as ENOEXEC" {
    var f = newFake();
    defer f.deinit();
    f.exec_rc = 0;
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.exec, 0, @intFromEnum(m.E.NOEXEC)), f.reported.items);
}

test "macos: each call of the set-up that fails is reported with its step and index, and the process exits" {
    var list: std.ArrayList(struct { Step, u16 }) = .empty;
    defer list.deinit(t.allocator);
    try setupCalls(&list);
    for (list.items, 0..) |want, k| {
        var f = newFake();
        defer f.deinit();
        f.fail_at = fork_index + 1 + k;
        try runChild(&f, base());
        try t.expectEqualSlices(u8, &sandbox.encodeFailure(want[0], want[1], io()), f.reported.items);
    }
    // The exec is the last call of the set-up: the report and the exit follow it.
    var f = newFake();
    defer f.deinit();
    try runChild(&f, base());
    const after = fork_index + 1 + list.items.len;
    try t.expectEqual(sys.MacFn.execve, f.calls.items[after - 1]);
    try t.expectEqual(sys.MacFn.write, f.calls.items[after]);
    try t.expectEqual(sys.MacFn.exit, f.calls.items[after + 1]);
}

test "macos: a descriptor list that fills its buffer is refused, not read in part" {
    var f = newFake();
    defer f.deinit();
    f.answer_fn = .list_fds;
    f.answer_rc = sandbox.max_fds * m.fd_info_len;
    try runChild(&f, base());
    try t.expectEqualSlices(u8, &sandbox.encodeFailure(.close_fds, 0, @intFromEnum(m.E.NOBUFS)), f.reported.items);
}

test "macos: a descriptor already at its place has its close-on-exec flag cleared instead of a dup2" {
    var f = newFake();
    defer f.deinit();
    // Call 16 is the open of /dev/null: it answers 0, which is stdin's place.
    f.answer_at = 16;
    f.answer_rc = 0;
    try runChild(&f, base());
    try t.expectEqualSlices(i32, &.{0}, f.kept.items);
    try t.expectEqual(@as(usize, 2), f.count(.dup2));
}

test "macos: every limit of the spec but the address space is set" {
    var f = newFake();
    defer f.deinit();
    var s = base();
    s.limits = .{ .file_size = 2, .processes = 3 };
    try runChild(&f, s);
    try t.expectEqualSlices([2]u64, &.{ .{ m.RLIMIT_FSIZE, 2 }, .{ m.RLIMIT_NPROC, 3 } }, f.limits.items);
}

test "macos: the profile denies by default, allows the root and the outputs by their real paths, and ends with its denies" {
    const p = try sandbox.profile(t.allocator, "/w/me/sb", "/w/me/sb/out");
    defer t.allocator.free(p);
    try t.expect(std.mem.startsWith(u8, p, "(version 1)\n(deny default)\n"));
    try t.expect(std.mem.endsWith(u8, p, "(deny network*)\n(deny file-write-setugid)\n"));
    const want = [_][]const u8{
        "(allow file-read-metadata (literal \"/\") (literal \"/w\") (literal \"/w/me\") (literal \"/w/me/sb\"))\n",
        "(allow file-read* file-map-executable process-exec (subpath \"/w/me/sb/root\"))\n",
        "(allow file-read* file-write* file-link file-clone file-map-executable process-exec (subpath \"/w/me/sb/out\"))\n",
    };
    for (want) |w| try t.expectEqual(@as(usize, 1), std.mem.count(u8, p, w));
    // Nothing else names a path of the run, and no rule allows the network or a mach service.
    try t.expectEqual(@as(usize, 4), std.mem.count(u8, p, "/w/me"));
    try t.expectEqual(@as(usize, 0), std.mem.count(u8, p, "(allow network"));
    try t.expectEqual(@as(usize, 0), std.mem.count(u8, p, "(allow mach"));
    const top = try sandbox.profile(t.allocator, "/sb", "/sb/out");
    defer t.allocator.free(top);
    try t.expect(std.mem.indexOf(u8, top, "(allow file-read-metadata (literal \"/\") (literal \"/sb\"))\n") != null);
}

test "macos: a run out of memory at any allocation fails with OutOfMemory and nothing else" {
    var s = placed();
    s.env = &.{.{ .name = "A", .value = "1" }};
    s.outputs = &.{.{ .path = "o", .kind = .file }};
    s.limits = .{ .file_size = 2, .processes = 3 };
    // How many allocations a whole run makes, each run on a fresh arena so the number is the same every time: the loop fails each of
    // them once.
    var whole_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer whole_arena.deinit();
    var counting = t.FailingAllocator.init(whole_arena.allocator(), .{});
    var whole = newFake();
    defer whole.deinit();
    whole.tree = &placed_tree;
    whole.stdout = &.{ "a", "b", "c", "d", "e" };
    try t.expect(runOn(counting.allocator(), &whole, s).result != null);
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f = newFake();
        defer f.deinit();
        f.tree = &placed_tree;
        f.stdout = &.{ "a", "b", "c", "d", "e" };
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const o = runOn(failing.allocator(), &f, s);
        if (o.err) |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expectEqual(@as(usize, 0), f.open.items.len);
            continue;
        }
        try t.expectEqualStrings("abcde", (try success(o)).stdout);
        break;
    }
    try t.expectEqual(counting.alloc_index, i);
}

test "macos: a profile out of memory fails with OutOfMemory, and it makes one allocation" {
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, sandbox.profile(failing.allocator(), "/w/me/sb", "/w/me/sb/out"));
    var counting = t.FailingAllocator.init(t.allocator, .{});
    const p = try sandbox.profile(counting.allocator(), "/w/me/sb", "/w/me/sb/out");
    defer t.allocator.free(p);
    try t.expectEqual(@as(usize, 1), counting.allocations);
}
