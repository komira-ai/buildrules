//! The supervisor through `gate mojo` (M1-M6, D1-D6, C1, and the deliberate
//! changes of the gate runner's design section 3): the memory cap, the
//! test time limit, the coverage run's limit, signals, the tether, and that
//! no process group id is reused. Each test names the defect it catches.

const std = @import("std");
const posix = std.posix;
const kit = @import("testkit.zig");
const sys = @import("sys.zig");
const supervise = @import("supervise.zig");
const proctab = @import("proctab.zig");

const label = "//x:y";
const banner137 = "GATED TEST FAILED: //x:y (exit 137)\n";

const Env = struct {
    arena: std.heap.ArenaAllocator,
    a: std.mem.Allocator,
    dir: []const u8,
    bb: []const u8,

    fn init() !*Env {
        const e = try std.heap.page_allocator.create(Env);
        e.arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        e.a = e.arena.allocator();
        e.dir = try kit.tempDir(e.a);
        e.bb = try kit.busybox(e.a);
        return e;
    }

    fn deinit(e: *Env) void {
        e.arena.deinit();
        std.heap.page_allocator.destroy(e);
    }

    fn args(e: *Env, what: []const u8, extra: []const []const u8) ![]const []const u8 {
        var l = std.ArrayList([]const u8).empty;
        try l.appendSlice(e.a, &.{ "mojo", "--busybox", e.bb, "--runtime-lib", "rt/lib", "--label", label, "--test" });
        try l.append(e.a, try std.fmt.allocPrint(e.a, "root/bin/{s}", .{what}));
        try l.appendSlice(e.a, &.{ "--marker", "passed" });
        try l.appendSlice(e.a, extra);
        return l.items;
    }

    fn pidFile(e: *Env, name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(e.a, "{s}/{s}", .{ e.dir, name });
    }
};

fn contains(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

fn before(hay: []const u8, first: []const u8, second: []const u8) bool {
    const i = std.mem.indexOf(u8, hay, first) orelse return false;
    const j = std.mem.indexOf(u8, hay, second) orelse return false;
    return i < j;
}

// The MiB that the MEMORY CAP line reports, null when there is none.
fn cappedMib(err: []const u8) ?u64 {
    const key = "MEMORY CAP: killed //x:y at ";
    const i = std.mem.indexOf(u8, err, key) orelse return null;
    const rest = err[i + key.len ..];
    const sp = std.mem.indexOfScalar(u8, rest, ' ') orelse return null;
    return std.fmt.parseInt(u64, rest[0..sp], 10) catch null;
}

// How many supervisor readings a run may take before a fixture that only the
// supervisor should end is released anyway (kit.release_at): a defect that
// keeps the supervisor from ending the run then shows as the wrong status.
const reading_guard = 200;

// A hog that touches all 64 MiB at once, and one that touches one MiB per
// byte the supervisor releases at each reading, eight per reading (a loaded
// host's slow touching, with no clock in it): the cap kills it in the middle
// of its touching.
fn hogAtOnce() void {
    kit.release_at = reading_guard;
    supervise.plat.read_table = kit.countingTable;
}

fn hogPaced() void {
    kit.release_at = reading_guard;
    kit.pace_per_tick = 8;
    supervise.plat.read_table = kit.countingTable;
}

// M3 for a hog of 64 MiB under a cap of 32 MiB. The cap may kill the hog at
// any reading once it is over 32 MiB, which may be before it has touched all
// 64, so the only line of the hog's that the test relies on is the one it
// prints before it touches anything. The hog holds its pages until released:
// only the cap ends it (the guard release of `reading_guard` readings ends it
// with status 0 where the cap does not act).
fn capKillsHog(paced: bool) !void {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("hog", &.{ "--mem-cap-mib", "32", "--arg", "64", "--arg", if (paced) "1" else "0" }), .{ .setup = if (paced) hogPaced else hogAtOnce });
    try std.testing.expectEqual(@as(u8, 137), r.status);
    // The banner, then the log's tail (the hog's first line), then the cap's line.
    try std.testing.expect(before(r.err, banner137, "hog touches 64 MiB\n"));
    try std.testing.expect(before(r.err, "hog touches 64 MiB\n", "MEMORY CAP: killed //x:y at "));
    try std.testing.expect(contains(r.err, " MiB resident, over its cap of 32 MiB\n"));
    // The reading is the hog's own memory: over the cap, as resident.
    const mib = cappedMib(r.err) orelse return error.NoCapReading;
    try std.testing.expect(mib >= 32);
    try std.testing.expect(!kit.exists(try e.pidFile("passed")));
}

// M2, M3. Defect caught: `>=` for `>` (not caught here: the sums are far from
// the cap; see the boundary test below), spare C (the single-process hog
// survives its cap: exit 0 after 30 s), or print the cap's line before
// the banner.
test "M3 cap: a hog over its cap is killed (137), the banner first, then the MEMORY CAP line" {
    try capKillsHog(false);
}

// M3 on a loaded host: the hog's pages come slowly (a MiB per byte the
// supervisor releases), so the cap kills it in the middle of its touching,
// before it could print "hog holds". The run must read the same as when the
// hog is quick. Defect caught: a test (or a supervisor) that only works when
// the hog has finished growing before the first reading over the cap.
// Defects caught: those of the test above.
test "M3 cap: a hog killed while its pages are still being touched reads the same" {
    try capKillsHog(true);
}

// The hog under its cap lives for three supervisor readings (all under the
// cap), is then released and exits 0.
fn threeReadings() void {
    kit.release_at = 3;
    supervise.plat.read_table = kit.countingTable;
}

test "M3 cap: a test under its cap passes" {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("hog", &.{ "--mem-cap-mib", "64", "--arg", "16" }), .{ .setup = threeReadings });
    try std.testing.expectEqual(@as(u8, 0), r.status);
    try std.testing.expectEqualStrings("", r.err);
}

// M2: the cap counts the test and every descendant. Neither process is over
// the cap alone (16 and 24 MiB under 32); together they are. Defect caught: sum
// the test's own memory only (`rss(pids[0..1])`), or take the largest
// process instead of the sum (both runs end by the guard release, status 0).
test "M2 cap: a test whose child pushes the tree's total over the cap is killed (137) with the MEMORY CAP line" {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("treehog", &.{ "--mem-cap-mib", "32", "--arg", "16", "--arg", "24" }), .{ .setup = hogAtOnce });
    try std.testing.expectEqual(@as(u8, 137), r.status);
    try std.testing.expect(before(r.err, banner137, "MEMORY CAP: killed //x:y at "));
    try std.testing.expect(contains(r.err, " MiB resident, over its cap of 32 MiB\n"));
    try std.testing.expect(!kit.exists(try e.pidFile("passed")));
}

var boundary_kib: u64 = 0;
fn tableAtCap(alloc: std.mem.Allocator) ?proctab.Table {
    const t = proctab.read(alloc) orelse return null;
    kit.tick();
    // Every process of the run reads as the cap exactly: the sum is over the
    // cap only by more than the cap.
    for (t.procs) |*p| p.rss_kib = 0;
    var c: i32 = 0;
    for (t.procs) |p| {
        if (p.ppid == sys.getpid()) c = @max(c, p.pid);
    }
    for (t.procs) |*p| {
        if (p.pid == c) p.rss_kib = boundary_kib;
    }
    return t;
}

// M3: strictly over. Defect caught: `>=` (a test exactly at its cap is killed). The
// test at its cap is released after three readings, all of them at the cap,
// so it has been looked at three times and not killed; the one a KiB over is
// killed at its first.
test "M3 cap: a test exactly at its cap is not over it" {
    const e = try Env.init();
    defer e.deinit();
    const setup = struct {
        fn f() void {
            boundary_kib = 32 * 1024;
            kit.release_at = 3;
            supervise.plat.read_table = tableAtCap;
        }
    }.f;
    const r = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--mem-cap-mib", "32" }), .{ .setup = setup });
    try std.testing.expectEqual(@as(u8, 0), r.status);
    const setup2 = struct {
        fn f() void {
            boundary_kib = 32 * 1024 + 1;
            kit.release_at = reading_guard;
            supervise.plat.read_table = tableAtCap;
        }
    }.f;
    const r2 = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--mem-cap-mib", "32" }), .{ .setup = setup2 });
    try std.testing.expectEqual(@as(u8, 137), r2.status);
    try std.testing.expect(contains(r2.err, "MEMORY CAP: killed //x:y at 32 MiB resident, over its cap of 32 MiB\n"));
}

// M5: after C exits, its group is killed. Defect caught: no group kill after the
// exit (the daemonized child lives on).
test "M5 a child left in the group by a passing test is killed when the test exits" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("daemon.pids");
    const r = try kit.runGate(e.a, e.dir, try e.args("daemon", &.{ "--mem-cap-mib", "512", "--arg", f, "--arg", "hog" }), .{});
    try std.testing.expectEqual(@as(u8, 0), r.status);
    const pids = try kit.pidsFrom(e.a, f, 1);
    try kit.expectKilled(r, pids);
}

var fail_reads: u32 = 0;
var reads: u32 = 0;
var report_first: bool = false;
fn flakyTable(alloc: std.mem.Allocator) ?proctab.Table {
    // A fixture that reports its pid is waited for before the first reading,
    // so that the pid is in its file when the third failure kills it.
    if (reads == 0 and report_first) kit.waitReady(1);
    reads += 1;
    kit.tick();
    if (reads <= fail_reads) return null;
    return proctab.read(alloc);
}
fn blindTable(alloc: std.mem.Allocator) ?proctab.Table {
    kit.tick();
    const t = proctab.read(alloc) orelse return null;
    var out = std.ArrayList(proctab.Proc).empty;
    for (t.procs) |p| {
        if (p.pid != sys.getpid()) out.append(alloc, p) catch return null;
    }
    return .{ .procs = out.items };
}

// M4. Defect caught: accept a reading that does not show the tool's own pid (the
// blind case runs uncapped and ends by the guard release, status 0), or kill
// at the second failed reading (the run with two failures ends 2, not 0).
test "M4 unreadable: three failed readings kill the group and exit 2; two do not; a blind one counts" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("m4.pids");
    const three = struct {
        fn s() void {
            fail_reads = 1000;
            report_first = true;
            kit.release_at = reading_guard;
            supervise.plat.read_table = flakyTable;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("pid", &.{ "--mem-cap-mib", "512", "--arg", f, "--arg", "held" }), .{ .setup = three });
    try std.testing.expectEqual(@as(u8, 2), r.status);
    try std.testing.expect(contains(r.err, "mem_cap: cannot read the process tree of //x:y from /proc; killed it rather than run it uncapped\n"));
    try kit.waitGone(try kit.pidsFrom(e.a, f, 1));

    // Two failures, then readings that work: the run lives to its fourth
    // reading, where it is released and exits 0.
    const two = struct {
        fn s() void {
            fail_reads = 2;
            kit.release_at = 4;
            supervise.plat.read_table = flakyTable;
        }
    }.s;
    const r2 = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--mem-cap-mib", "512" }), .{ .setup = two });
    try std.testing.expectEqual(@as(u8, 0), r2.status);

    const blind = struct {
        fn s() void {
            kit.release_at = reading_guard;
            supervise.plat.read_table = blindTable;
        }
    }.s;
    const r3 = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--mem-cap-mib", "512" }), .{ .setup = blind });
    try std.testing.expectEqual(@as(u8, 2), r3.status);
    try std.testing.expect(contains(r3.err, "mem_cap: cannot read the process tree"));
}

// D2. Defect caught: waiting for the limit before returning the status (a run starts on a clock
// that stays at the start, so the limit never comes: the run ends by the clock guard, status
// 251).
test "D2 prompt exit: exit 7 under a 30 s limit is the run's status, and the limit has not fired" {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--deadline-s", "30", "--runner-timeout-s", "90", "--arg", "7" }), .{});
    try std.testing.expectEqual(@as(u8, 7), r.status);
    try std.testing.expect(!contains(r.err, "TEST TIME LIMIT"));
}

// D3: the limit passes between the readings 1999 and 2000 of a 2 s limit,
// once both processes of the fixture exist: nothing is killed at 1999, and
// the tree is stopped (SIGSTOP) at 2000.
const d3_clock = [_]u64{ 0, 1999, 2000 };

fn d3Setup() void {
    kit.useClock(&d3_clock, 2);
    supervise.plat.kill = kit.loggingKill;
}

// D3 (change 2: everything below the tool, C included, is killed). Defect caught:
// spare C (the status is not 137), print the line first, or fire at 1999 (or
// at any reading) instead of at the limit.
test "D3 deadline: a sleeper past its limit is killed (137), the banner, then the TEST TIME LIMIT line" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("d3.pids");
    const r = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--deadline-s", "2", "--runner-timeout-s", "62", "--arg", f }), .{ .setup = d3Setup });
    try std.testing.expectEqual(@as(u8, 137), r.status);
    try std.testing.expect(before(r.err, banner137, "TEST TIME LIMIT: killed //x:y after 2 s, under the test runner's timeout of 62 s (buildrules.test_timeout_s)\n"));
    try std.testing.expect(contains(r.err, try kit.killLine(e.a, posix.SIG.STOP, false, 2000)));
    try std.testing.expect(!contains(r.err, "at clock 1999"));
    try kit.expectKilled(r, try kit.pidsFrom(e.a, f, 2));
}

var c_pid: i32 = 0;
fn sparingKill(pid: sys.pid_t, sig: u8) void {
    // The tree kill's signals to C itself are lost (as if C were stopped
    // where they cannot reach it); a group kill still arrives.
    if (pid > 0 and (sig == posix.SIG.KILL or sig == posix.SIG.STOP)) {
        if (c_pid == 0) c_pid = pid;
        if (pid == c_pid) return;
    }
    kit.loggingKill(pid, sig);
}

// D4: a 1 s limit; the tree kill at the reading 1000 misses C, so the group
// kill must come when the grace period after it has passed: not at the
// reading a millisecond before, at the one that is the grace after.
const d4_clock = [_]u64{ 0, 1000, 1000 + supervise.deadline_grace_ms - 1, 1000 + supervise.deadline_grace_ms };

// D4. Defect caught: no group-kill fallback (the clock stays at its last
// reading until the clock guard ends the run, status 251), or take it at
// the limit or a millisecond early (the group kill is logged at the wrong
// reading).
test "D4 deadline: a test the tree kill misses dies by the group kill when the grace has passed, and is reported" {
    const e = try Env.init();
    defer e.deinit();
    const setup = struct {
        fn s() void {
            c_pid = 0;
            kit.useClock(&d4_clock, 0);
            supervise.plat.kill = sparingKill;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--deadline-s", "1", "--runner-timeout-s", "61" }), .{ .setup = setup });
    try std.testing.expectEqual(@as(u8, 137), r.status);
    try std.testing.expect(before(r.err, banner137, "TEST TIME LIMIT: killed //x:y after 1 s"));
    try std.testing.expect(contains(r.err, try kit.killLine(e.a, posix.SIG.KILL, true, 1000 + supervise.deadline_grace_ms)));
    try std.testing.expect(!contains(r.err, try kit.killLine(e.a, posix.SIG.KILL, true, 1000)));
    try std.testing.expect(!contains(r.err, try kit.killLine(e.a, posix.SIG.KILL, true, 1000 + supervise.deadline_grace_ms - 1)));
}

var clock_calls: u32 = 0;
fn failingClock() ?u64 {
    clock_calls += 1;
    kit.tick();
    if (clock_calls > 1) return null;
    return sys.monotonicMs();
}
fn deadClock() ?u64 {
    return null;
}

// D5. Defect caught: ignore the clock's failure (the test runs without its limit
// and ends by the guard release, status 0).
test "D5 timer: a clock that fails gives exit 2 and the D5 message" {
    const e = try Env.init();
    defer e.deinit();
    const later = struct {
        fn s() void {
            clock_calls = 0;
            kit.release_at = reading_guard;
            supervise.plat.now_ms = failingClock;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--deadline-s", "30", "--runner-timeout-s", "90" }), .{ .setup = later });
    try std.testing.expectEqual(@as(u8, 2), r.status);
    try std.testing.expectEqualStrings("test_deadline: the timer of //x:y failed, so the test ran without its limit of 30 s\n", r.err);
    const at_start = struct {
        fn s() void {
            supervise.plat.now_ms = deadClock;
        }
    }.s;
    const r2 = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--deadline-s", "30", "--runner-timeout-s", "90", "--arg", "0" }), .{ .setup = at_start });
    try std.testing.expectEqual(@as(u8, 2), r2.status);
}

// M5, D6. Defect caught: exit 0 on a signal (or leave the session running).
test "M5 D6 signals: SIGTERM and SIGINT kill the session and exit 143 and 130" {
    const e = try Env.init();
    defer e.deinit();
    for ([_][2]u8{ .{ posix.SIG.TERM, 143 }, .{ posix.SIG.INT, 130 }, .{ posix.SIG.HUP, 129 } }) |sr| {
        const f = try std.fmt.allocPrint(e.a, "{s}/sig{d}.pids", .{ e.dir, sr[0] });
        const r = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--mem-cap-mib", "512", "--arg", f }), .{ .signal = .{ .sig = sr[0], .after_ready = 2 } });
        try std.testing.expectEqual(sr[1], r.status);
        try kit.expectKilled(r, try kit.pidsFrom(e.a, f, 2));
        try std.testing.expect(!kit.exists(try e.pidFile("passed")));
    }
}

// M6. Defect caught: the tether inside C's session (the tree kill or the group
// kill reaches it), or no tether.
test "M6 tether: SIGKILL to the tool ends the session" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("m6.pids");
    const r = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--arg", f }), .{ .signal = .{ .sig = posix.SIG.KILL, .after_ready = 2, .tether_pids = f } });
    try std.testing.expectEqual(@as(u8, 137), r.status);
    try kit.expectKilled(r, try kit.pidsFrom(e.a, f, 2));
}

var zombie_seen: u8 = 0;
var exit_seen_pid: i32 = 0;
fn recordingKill(pid: sys.pid_t, sig: u8) void {
    if (pid < 0 and sig == posix.SIG.KILL and zombie_seen == 0) {
        var buf: [64]u8 = undefined;
        const p = std.fmt.bufPrint(&buf, "/proc/{d}/stat", .{-pid}) catch "";
        var b: [512]u8 = undefined;
        if (std.fs.cwd().openFile(p, .{})) |file| {
            defer file.close();
            const n = file.readAll(&b) catch 0;
            if (proctab.parseStat(b[0..n])) |s| zombie_seen = s.state;
        } else |_| zombie_seen = '-';
        const out = std.fmt.bufPrint(&buf, "group kill: C was {c}\n", .{zombie_seen}) catch "";
        sys.writeAll(2, out);
    }
    sys.kill(pid, sig);
}

// 2.1 step 4. Defect caught: reap C before its group is killed (its /proc entry is
// gone, so its group id could already be another process's). Linux only:
// macOS has no waitid(WNOWAIT), so there C is reaped (waitpid) and its group
// killed right after (supervise.zig, `exited`).
test "no pid reuse: C is still a zombie when its group is killed" {
    if (!sys.is_linux) return error.SkipZigTest;
    const e = try Env.init();
    defer e.deinit();
    const setup = struct {
        fn s() void {
            zombie_seen = 0;
            supervise.plat.kill = recordingKill;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--arg", "5" }), .{ .setup = setup });
    try std.testing.expectEqual(@as(u8, 5), r.status);
    try std.testing.expect(contains(r.err, "group kill: C was Z\n"));
}

// C1: the limit of 2 s passes between the readings 1999 and 2000, once both
// processes of the fixture exist. The group kill waits for the group to be
// gone (kit.settlingKill), so the scan for survivors sees the kill's effect.
const c1_clock = [_]u64{ 0, 1999, 2000 };

fn c1Setup() void {
    kit.useClock(&c1_clock, 2);
    supervise.plat.kill = kit.settlingKill;
}

// C1. Defect caught: kill the leader only (the daemonized sleeper survives, and
// the scan reports it), or kill the group at 1999.
test "C1 coverage limit: the whole group is killed, exit 1, the log tail and the COVERAGE RUN FAILED text" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("c1.pids");
    const r = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--limit-s", "2", "--limit-report", "coverage", "--arg", f }), .{ .setup = c1Setup });
    try std.testing.expectEqual(@as(u8, 1), r.status);
    try std.testing.expect(!contains(r.err, "survived the kill"));
    try std.testing.expect(contains(r.err, "------------------------------------------------------------------ output (last 200 lines)\n"));
    try std.testing.expect(contains(r.err, "==================================================================\nCOVERAGE RUN FAILED: //x:y\nThe test left processes running or did not finish within 2 s under kcov, and every process of the run was killed: kcov waits for every process the test started, where the release gate waits for the test alone. A test must wait for (or kill) every child it starts.\n==================================================================\n"));
    try std.testing.expect(!contains(r.err, "GATED TEST FAILED"));
    try std.testing.expect(contains(r.err, try kit.killLine(e.a, posix.SIG.KILL, true, 2000)));
    try std.testing.expect(!contains(r.err, "at clock 1999"));
    try kit.expectKilled(r, try kit.pidsFrom(e.a, f, 2));
}

// The coverage run's limit of 1 s passes at the second reading, 1000.
const c1_short_clock = [_]u64{ 0, 1000 };

fn sleepCount(err: []const u8, ms: u64, e: *Env) !usize {
    const line = try std.fmt.allocPrint(e.a, "slept {d} ms\n", .{ms});
    return std.mem.count(u8, err, line);
}

fn fakeSurvivor(alloc: std.mem.Allocator, pgid: i32) ?[]proctab.Member {
    _ = pgid;
    const m = alloc.alloc(proctab.Member, 1) catch return null;
    m[0] = .{ .pid = 4242, .state = 'S', .comm = "stuck" };
    return m;
}
fn blindSelf() [2]i64 {
    return .{ 1, sys.getpid() };
}

// The scan for survivors looks, sleeps `survivor_poll_ms` on the fake sleeper
// (which moves the clock), and gives up when `survivor_wait_ms` has passed on
// that clock: so it sleeps exactly wait / poll times, however long the real
// host takes. Defects caught: a wait of another length, or a sleep of another
// length between looks (the sleeps read back from the fake sleeper differ).
test "C1 coverage limit: a survivor of the kill and a blind /proc are each refused" {
    const e = try Env.init();
    defer e.deinit();
    const surv = struct {
        fn s() void {
            kit.useClock(&c1_short_clock, 0);
            supervise.plat.group_members = fakeSurvivor;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--limit-s", "1", "--limit-report", "coverage" }), .{ .setup = surv });
    try std.testing.expectEqual(@as(u8, 1), r.status);
    try std.testing.expect(contains(r.err, "After the time limit (1 s), processes of the coverage run survived the kill of its process group "));
    try std.testing.expect(contains(r.err, "(pid state comm: 4242 S stuck;)"));
    const looks = supervise.survivor_wait_ms / supervise.survivor_poll_ms;
    try std.testing.expectEqual(@as(usize, looks), try sleepCount(r.err, supervise.survivor_poll_ms, e));
    try std.testing.expectEqual(@as(usize, looks), std.mem.count(u8, r.err, "slept "));
    const blind = struct {
        fn s() void {
            kit.useClock(&c1_short_clock, 0);
            supervise.plat.self_seen = blindSelf;
        }
    }.s;
    const r2 = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--limit-s", "1", "--limit-report", "coverage" }), .{ .setup = blind });
    try std.testing.expectEqual(@as(u8, 1), r2.status);
    try std.testing.expect(contains(r2.err, "/proc is not readable as this run's own"));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, r2.err, "slept "));
}

fn noProc(alloc: std.mem.Allocator) ?proctab.Table {
    _ = alloc;
    return null;
}

fn setupNoProc() void {
    supervise.plat.has_proc = false;
    supervise.plat.read_table = noProc;
}

// A platform with no process table (neither /proc nor libproc), through
// the platform interface. Defect caught: run a capped test uncapped where there is
// no table.
test "no process table: a cap is refused with exit 2; the deadline group-kills and still prints the banner" {
    const e = try Env.init();
    defer e.deinit();
    const setup = setupNoProc;
    const r = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--mem-cap-mib", "32", "--arg", "0" }), .{ .setup = setup });
    try std.testing.expectEqual(@as(u8, 2), r.status);
    try std.testing.expectEqualStrings("mem_cap: REFUSING: no /proc here to read resident memory from; //x:y would run uncapped\n", r.err);
    try std.testing.expect(!kit.exists(try e.pidFile("passed")));
    const f = try e.pidFile("noproc.pids");
    const with_clock = struct {
        fn s() void {
            setupNoProc();
            kit.useClock(&c1_short_clock, 2);
        }
    }.s;
    const r2 = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--deadline-s", "1", "--runner-timeout-s", "61", "--arg", f }), .{ .setup = with_clock });
    try std.testing.expectEqual(@as(u8, 137), r2.status);
    try std.testing.expect(before(r2.err, banner137, "TEST TIME LIMIT: killed //x:y after 1 s"));
    try kit.expectKilled(r2, try kit.pidsFrom(e.a, f, 2));
}

// The real table of this platform (/proc on Linux, libproc on macOS), read
// as the cap reads it: a forked child holding 32 MiB of touched memory is
// below this process, the tree's sum counts it, and once it has exited
// (unreaped) it is a zombie with no tree. Variants (macOS): the parent pid
// read from the wrong field (the child is not below this process), the
// virtual size for the resident one (the sum is gigabytes), or a zombie
// read as alive.
test "the process table of this platform: a child's pages count toward its parent's tree; an exited child is a zombie" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const go = try posix.pipe();
    // The child holds still by reading `hold`, which this process never writes: it ends only when killed.
    const hold = try posix.pipe();
    const pid = try posix.fork();
    if (pid == 0) {
        posix.close(go[0]);
        posix.close(hold[1]);
        const mem = std.heap.page_allocator.alloc(u8, 32 << 20) catch posix.exit(99);
        var i: usize = 0;
        while (i < mem.len) : (i += 4096) mem[i] = 1;
        sys.writeAll(go[1], "r");
        var held: [1]u8 = undefined;
        _ = sys.readFull(hold[0], &held);
        posix.exit(0);
    }
    posix.close(go[1]);
    posix.close(hold[0]);
    defer posix.close(hold[1]);
    var b: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), sys.readFull(go[0], &b));
    const me = sys.getpid();
    const t = proctab.read(a).?;
    try std.testing.expect(t.has(me));
    try std.testing.expectEqual(me, t.find(pid).?.ppid);
    const tree = t.tree(a, me).?;
    try std.testing.expect(std.mem.indexOfScalar(i32, tree, pid) != null);
    const child_kib = t.rss(&.{pid});
    try std.testing.expect(child_kib >= 32 * 1024);
    // Resident, not virtual: well under a gigabyte for a 32 MiB hog.
    try std.testing.expect(child_kib < 1024 * 1024);
    try std.testing.expect(t.rss(tree) >= child_kib);
    try std.testing.expect(kit.alive(pid));

    // Killed and exited (the exit is waited for, not polled for), but not
    // reaped: a zombie.
    sys.kill(pid, posix.SIG.KILL);
    try kit.waitZombie(pid);
    const t2 = proctab.read(a).?;
    const gone = if (t2.find(pid)) |p| p.state == 'Z' else true;
    try std.testing.expect(gone);
    try std.testing.expect(!kit.alive(pid));
    try std.testing.expectEqual(@as(?[]i32, null), proctab.read(a).?.tree(a, pid));
    const seen = proctab.selfSeen();
    try std.testing.expectEqual(@as(i64, me), seen[0]);
    try std.testing.expectEqual(@as(i64, me), seen[1]);
    try std.testing.expectEqual(@as(?u8, 137), sys.waitpid(pid, false));
}

// C's exit that its parent is not shown yet (a tracer holds it back; the pidfd says it is gone). The test stands
// in for the tracer with an exit probe that shows nothing for its first calls.
var probe_calls: u32 = 0;
var probe_raise: bool = false;
const probe_quiet_calls = 6;

fn quietProbe(pid: sys.pid_t) ?u8 {
    probe_calls += 1;
    if (probe_raise and probe_calls == 1) posix.raise(posix.SIG.TERM) catch {};
    if (probe_calls <= probe_quiet_calls) return null;
    return sys.exitedNoReap(pid);
}

const hold_clock = [_]u64{ 0, 1000 };

fn holdLimitSetup() void {
    kit.useClock(&hold_clock, 0);
    supervise.plat.kill = kit.loggingKill;
    supervise.plat.exited_now = quietProbe;
}

fn holdSignalSetup() void {
    probe_raise = true;
    supervise.plat.exited_now = quietProbe;
}

// Defect caught: a supervisor that waits for the exit that is not shown yet (the limit never fires and the group is
// never killed while C's exit is held back).
test "D7 exit not shown yet: the limit still passes and the group is still killed while C's exit is held back" {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--deadline-s", "1", "--runner-timeout-s", "61", "--arg", "0" }), .{ .setup = holdLimitSetup });
    try std.testing.expect(contains(r.err, "at clock 1000"));
}

// Defect caught: a supervisor that waits for the exit that is not shown yet (a signal waits for it).
test "D7 exit not shown yet: a signal that arrives meanwhile is still handled" {
    const e = try Env.init();
    defer e.deinit();
    const r = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--mem-cap-mib", "512", "--arg", "0" }), .{ .setup = holdSignalSetup });
    try std.testing.expectEqual(@as(u8, 143), r.status);
}

// ---- H1-H3: the hang limit of a welded test (`--hang-limit-s`, docs/contract.md section 12.8) ------------------------------------------------
//
// The limit is a number of seconds and no test below waits for one to pass: the supervisor's clock reads a script (kit.useClock), and the fixtures block
// until they are killed.

const banner125 = "GATED TEST FAILED: //x:y (exit 125)\n";
const hang_line_2 = "hang limit: //x:y did not finish within 2 s and was stopped; a test never waits on time, so this means it hung (an event that never came)\n";
const hang_line_1 = "hang limit: //x:y did not finish within 1 s and was stopped; a test never waits on time, so this means it hung (an event that never came)\n";

// The limit of 2 s passes between the readings 1999 and 2000, once both processes of the fixture exist; the group kill waits for the group to be gone so
// the scan for survivors sees its effect.
const h_clock = [_]u64{ 0, 1999, 2000 };

fn hSetup() void {
    kit.useClock(&h_clock, 2);
    supervise.plat.kill = kit.settlingKill;
}

// H1, H2, H3. Defect caught: kill the program alone (the child it started survives; the pids are read back), kill at 1999 or at any reading but the limit's,
// leave the status as the kill's 137, write the marker, say the hang line twice or before the banner, or say the test was slow.
test "H1-H3 hang limit: the whole group is killed at the limit, exit 125, no marker, the banner, then the one hang line" {
    const e = try Env.init();
    defer e.deinit();
    const f = try e.pidFile("h1.pids");
    const r = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--hang-limit-s", "2", "--arg", f }), .{ .setup = hSetup });
    try std.testing.expectEqual(@as(u8, 125), r.status);
    try std.testing.expect(before(r.err, banner125, hang_line_2));
    try std.testing.expect(std.mem.endsWith(u8, r.err, hang_line_2));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.err, "hang limit:"));
    try std.testing.expect(!contains(r.err, "slow"));
    try std.testing.expect(!contains(r.err, "survived the kill"));
    try std.testing.expect(!contains(r.err, "TEST TIME LIMIT"));
    try std.testing.expect(!contains(r.err, "COVERAGE RUN FAILED"));
    try std.testing.expect(contains(r.err, try kit.killLine(e.a, posix.SIG.KILL, true, 2000)));
    try std.testing.expect(!contains(r.err, "at clock 1999"));
    try kit.expectKilled(r, try kit.pidsFrom(e.a, f, 2));
    try std.testing.expect(!kit.exists(try e.pidFile("passed")));
}

// H1. Defect caught: a test that exits by itself before its limit is given the hang verdict, or its marker is not written, or the limit's line is said anyway
// (the clock stays at the start, so the limit never comes; the run ends by the clock guard, status 251, if the test is waited for wrongly).
test "H1 hang limit: a test that finishes within it keeps its status and its marker, and the limit says nothing" {
    const e = try Env.init();
    defer e.deinit();
    const r7 = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--hang-limit-s", "1800", "--arg", "7" }), .{});
    try std.testing.expectEqual(@as(u8, 7), r7.status);
    try std.testing.expect(!contains(r7.err, "hang limit"));
    try std.testing.expect(contains(r7.err, "GATED TEST FAILED: //x:y (exit 7)\n"));
    try std.testing.expect(!kit.exists(try e.pidFile("passed")));
    const r0 = try kit.runGate(e.a, e.dir, try e.args("exit", &.{ "--hang-limit-s", "1800", "--arg", "0" }), .{});
    try std.testing.expectEqual(@as(u8, 0), r0.status);
    try std.testing.expectEqualStrings("", r0.err);
    try std.testing.expectEqualStrings("PASS //x:y\n", try kit.readFile(e.a, try e.pidFile("passed")));
}

// H1. Defect caught: the scan for survivors is not run for a hang (a process left in the group is not reported), or the report is the hang line again (two
// lines start with `hang limit:`), or it changes the status.
test "H1 hang limit: a process that survives the kill is named on a line of its own, and the verdict is still the one hang line, exit 125" {
    const e = try Env.init();
    defer e.deinit();
    const surv = struct {
        fn s() void {
            kit.useClock(&c1_short_clock, 0);
            supervise.plat.group_members = fakeSurvivor;
        }
    }.s;
    const r = try kit.runGate(e.a, e.dir, try e.args("held", &.{ "--hang-limit-s", "1" }), .{ .setup = surv });
    try std.testing.expectEqual(@as(u8, 125), r.status);
    try std.testing.expect(contains(r.err, "gate_runner: after the hang limit, processes of //x:y survived the kill of its process group "));
    try std.testing.expect(contains(r.err, "(pid state comm: 4242 S stuck;)"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.err, "hang limit:"));
    try std.testing.expect(std.mem.endsWith(u8, r.err, hang_line_1));
}

// H2. Defect caught: the longer of the two limits runs (the test is stopped at 30 s and not at 2), or a tie goes to the hang limit, or the limit that did not run
// is reported. With both, the shorter one runs, and a tie is the time limit's.
test "hang limit and time limit: the shorter runs, and a tie is the time limit's" {
    const e = try Env.init();
    defer e.deinit();
    // The hang limit is the shorter: the group kill, 125, the hang line, and nothing of the time limit.
    const f1 = try e.pidFile("h2a.pids");
    const a = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--hang-limit-s", "2", "--deadline-s", "30", "--runner-timeout-s", "90", "--arg", f1 }), .{ .setup = hSetup });
    try std.testing.expectEqual(@as(u8, 125), a.status);
    try std.testing.expect(contains(a.err, hang_line_2));
    try std.testing.expect(!contains(a.err, "TEST TIME LIMIT"));
    try kit.expectKilled(a, try kit.pidsFrom(e.a, f1, 2));
    // The time limit is the shorter: the tree kill, 137, its line, and no hang line.
    const f2 = try e.pidFile("h2b.pids");
    const b = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--hang-limit-s", "30", "--deadline-s", "2", "--runner-timeout-s", "62", "--arg", f2 }), .{ .setup = d3Setup });
    try std.testing.expectEqual(@as(u8, 137), b.status);
    try std.testing.expect(contains(b.err, "TEST TIME LIMIT: killed //x:y after 2 s, under the test runner's timeout of 62 s (buildrules.test_timeout_s)\n"));
    try std.testing.expect(!contains(b.err, "hang limit"));
    try kit.expectKilled(b, try kit.pidsFrom(e.a, f2, 2));
    // The same limit twice: the time limit's.
    const f3 = try e.pidFile("h2c.pids");
    const c = try kit.runGate(e.a, e.dir, try e.args("spawnwait", &.{ "--hang-limit-s", "2", "--deadline-s", "2", "--runner-timeout-s", "62", "--arg", f3 }), .{ .setup = d3Setup });
    try std.testing.expectEqual(@as(u8, 137), c.status);
    try std.testing.expect(contains(c.err, "TEST TIME LIMIT: killed //x:y after 2 s"));
    try std.testing.expect(!contains(c.err, "hang limit"));
}

// `Spec.on_limit`, the caller's look at the processes a limit found. Defect caught: the hook runs after the kill (the caller then reads only dead
// processes), or not at all, or more than once, or is given another pid than C's; or a run that ends within its limit calls it.
const OnLimitSeen = struct {
    calls: u32 = 0,
    fn call(ctx: *anyopaque, c: sys.pid_t) void {
        const self: *OnLimitSeen = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        var buf: [64]u8 = undefined;
        sys.writeAll(2, std.fmt.bufPrint(&buf, "on_limit: {d}\n", .{c}) catch "on_limit: ?\n");
    }
};

/// Runs `argv` under `supervise.run` with a group limit of 1 s, the manual clock `clock` and `on_limit`, in a forked process whose stderr is `err`; that process
/// writes `pid <C> calls <n> hit <0|1>` to `err` after the run and exits with the run's status.
fn runOnLimit(e: *Env, argv: []const []const u8, clock: []const u64, err: []const u8) !u8 {
    const h = try posix.fork();
    if (h == 0) {
        const fd = posix.open(err, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) catch posix.exit(250);
        posix.dup2(fd, 2) catch posix.exit(250);
        kit.useClock(clock, 0);
        supervise.plat.kill = kit.loggingKill;
        const z = e.a.allocSentinel(?[*:0]const u8, argv.len, null) catch posix.exit(250);
        for (argv, 0..) |x, i| z[i] = (e.a.dupeZ(u8, x) catch posix.exit(250)).ptr;
        const envp = e.a.allocSentinel(?[*:0]const u8, 0, null) catch posix.exit(250);
        var seen = OnLimitSeen{};
        const path = e.a.dupeZ(u8, e.bb) catch posix.exit(250);
        const o = supervise.run(e.a, .{
            .path = path.ptr,
            .argv = z.ptr,
            .envp = envp.ptr,
            .stdout_fd = 1,
            .stderr_fd = 2,
            .limit = .{ .group_ms = 1000 },
            .on_limit = .{ .ctx = &seen, .call = OnLimitSeen.call },
        }) catch posix.exit(249);
        var buf: [96]u8 = undefined;
        sys.writeAll(2, std.fmt.bufPrint(&buf, "pid {d} calls {d} hit {d}\n", .{ o.pid, seen.calls, @intFromBool(o.limit_hit) }) catch "");
        posix.exit(o.status);
    }
    return sys.waitpid(h, false) orelse error.NoStatus;
}

test "on_limit: called once with C's pid when the limit passes, before the group is killed; a run within its limit never calls it" {
    const e = try Env.init();
    defer e.deinit();
    const err = try e.pidFile("on_limit.err");
    // busybox sleep never ends by itself here; the manual clock passes the 1 s limit at its second reading.
    _ = try runOnLimit(e, &.{ "sleep", "100000" }, &c1_short_clock, err);
    const text = try kit.readFile(e.a, err);
    const tail = std.mem.lastIndexOf(u8, text, "pid ") orelse return error.NoSummary;
    var it = std.mem.tokenizeScalar(u8, text[tail..], ' ');
    _ = it.next();
    const pid = try std.fmt.parseInt(i32, it.next().?, 10);
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(e.a, "pid {d} calls 1 hit 1\n", .{pid}), text[tail..]);
    const hook = try std.fmt.allocPrint(e.a, "on_limit: {d}\n", .{pid});
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, hook));
    try std.testing.expect(before(text, hook, try kit.killLine(e.a, posix.SIG.KILL, true, 1000)));

    // The clock never reaches the limit: C (busybox false) exits 1 by itself, and the hook is not called.
    const st = try runOnLimit(e, &.{"false"}, &.{0}, err);
    try std.testing.expectEqual(@as(u8, 1), st);
    const quiet = try kit.readFile(e.a, err);
    try std.testing.expect(!contains(quiet, "on_limit:"));
    try std.testing.expect(std.mem.endsWith(u8, quiet, " calls 0 hit 0\n"));
}
