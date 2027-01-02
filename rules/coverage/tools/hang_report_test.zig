//! hang_report.zig: the report zig_cover prints when a run under kcov passes its limit. The process table is read from a directory the test
//! writes in the layout of /proc, never from the system's.
const std = @import("std");
const H = @import("hang_report.zig");
const t = std.testing;

const kcov_status = "Name:\tkcov\nUmask:\t0022\nState:\tS (sleeping)\nTgid:\t100\nPid:\t100\nPPid:\t1\nTracerPid:\t0\n";

test "parseStatus: the pid, parent, state as the kernel writes it, tracer and name; no Pid line is no process" {
    const p = H.parseStatus(kcov_status).?;
    try t.expectEqual(@as(i32, 100), p.pid);
    try t.expectEqual(@as(i32, 1), p.ppid);
    try t.expectEqualStrings("S (sleeping)", p.state);
    try t.expectEqual(@as(i32, 0), p.tracer);
    try t.expectEqualStrings("kcov", p.name);
    try t.expectEqualStrings("?", p.wchan);
    const traced = H.parseStatus("Name:\ttest\nState:\tt (tracing stop)\nPid:\t101\nPPid:\t100\nTracerPid:\t100\n").?;
    try t.expectEqual(@as(i32, 100), traced.tracer);
    try t.expectEqualStrings("t (tracing stop)", traced.state);
    try t.expect(H.parseStatus("Name:\tx\nPPid:\t1\n") == null);
    try t.expect(H.parseStatus("Pid:\tnot a number\n") == null);
    // Lines without a colon, and unparsable parent and tracer, do not lose the process.
    const odd = H.parseStatus("garbage\nPid:\t7\nPPid:\t?\nTracerPid:\t?\n").?;
    try t.expectEqual(@as(i32, 7), odd.pid);
    try t.expectEqual(@as(i32, 0), odd.ppid);
    try t.expectEqual(@as(i32, 0), odd.tracer);
}

fn proc(dir: std.fs.Dir, pid: []const u8, status: []const u8, wchan: ?[]const u8) !void {
    try dir.makeDir(pid);
    var sub = try dir.openDir(pid, .{});
    defer sub.close();
    try sub.writeFile(.{ .sub_path = "status", .data = status });
    if (wchan) |w| try sub.writeFile(.{ .sub_path = "wchan", .data = w });
}

fn byPid(ps: []const H.Proc, pid: i32) ?H.Proc {
    for (ps) |p| if (p.pid == pid) return p;
    return null;
}

test "readProcs: every pid directory with its wchan; a wchan that is missing or empty is ?, a directory that is no pid or has no status is left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try proc(tmp.dir, "100", kcov_status, "do_wait\n");
    try proc(tmp.dir, "101", "Name:\ttest\nState:\tt (tracing stop)\nPid:\t101\nPPid:\t100\nTracerPid:\t100\n", "ptrace_stop");
    try proc(tmp.dir, "102", "Name:\tact\nState:\tR (running)\nPid:\t102\nPPid:\t101\nTracerPid:\t0\n", "");
    try proc(tmp.dir, "103", "Name:\tgone\nState:\tZ (zombie)\nPid:\t103\nPPid:\t101\nTracerPid:\t0\n", null);
    try tmp.dir.makeDir("104"); // exited between the listing and the read: no status
    try proc(tmp.dir, "self", kcov_status, "x");
    try tmp.dir.writeFile(.{ .sub_path = "105", .data = "a file, not a directory" });
    const ps = try H.readProcs(a, tmp.dir);
    try t.expectEqual(@as(usize, 4), ps.len);
    try t.expectEqualStrings("do_wait", byPid(ps, 100).?.wchan);
    try t.expectEqualStrings("ptrace_stop", byPid(ps, 101).?.wchan);
    try t.expectEqualStrings("?", byPid(ps, 102).?.wchan);
    try t.expectEqualStrings("?", byPid(ps, 103).?.wchan);
}

fn mk(pid: i32, ppid: i32) H.Proc {
    return .{ .pid = pid, .ppid = ppid, .state = "S (sleeping)", .tracer = 0, .wchan = "0", .name = "x" };
}

test "tree: the root, then depth first each process followed by its children in pid order; processes outside it are left out; a missing root is empty" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ps = [_]H.Proc{ mk(9, 1), mk(30, 10), mk(12, 10), mk(10, 9), mk(20, 12), mk(11, 9), mk(50, 2), mk(40, 11) };
    const rows = try H.tree(a, &ps, 9);
    const want = [_][2]i32{ .{ 9, 0 }, .{ 10, 1 }, .{ 12, 2 }, .{ 20, 3 }, .{ 30, 2 }, .{ 11, 1 }, .{ 40, 2 } };
    try t.expectEqual(want.len, rows.len);
    for (want, rows) |w, r| {
        try t.expectEqual(w[0], r.proc.pid);
        try t.expectEqual(@as(usize, @intCast(w[1])), r.depth);
    }
    try t.expectEqual(@as(usize, 0), (try H.tree(a, &ps, 77)).len);
    // A torn reading with a parent loop (and a process that is its own parent) lists each pid once.
    const loop = [_]H.Proc{ mk(5, 6), mk(6, 5), mk(7, 7) };
    const lr = try H.tree(a, &loop, 5);
    try t.expectEqual(@as(usize, 2), lr.len);
    try t.expectEqual(@as(usize, 1), (try H.tree(a, &loop, 7)).len);
}

test "currentTest: the test announced last and not ended is running; one that ended names the run between tests; no announcement is none" {
    try t.expectEqualStrings("cli.sandbox: runs", H.currentTest("1/3 cli.a...OK\n2/3 cli.sandbox: runs...").running);
    // The test's own output after the announcement, on the same line and the next ones, does not end it.
    try t.expectEqualStrings("b", H.currentTest("1/2 a...OK\n2/2 b...spawned 4 ...\nmore output\n").running);
    try t.expectEqualStrings("b", H.currentTest("1/2 a...OK\n2/2 b...some output\nOK\n").after);
    try t.expectEqualStrings("a", H.currentTest("1/2 a...SKIP\n").after);
    try t.expectEqualStrings("a", H.currentTest("1/2 a...FAIL (TestUnexpectedResult)\n").after);
    // A case the coverage rule leaves out ended too (zig_cov_runner.zig `--skip`).
    try t.expectEqualStrings("a", H.currentTest("1/2 a...NOT UNDER KCOV\n").after);
    try t.expect(H.currentTest("") == .none);
    try t.expect(H.currentTest("kcov: starting\n") == .none);
    // Lines that only look like an announcement.
    try t.expect(H.currentTest("12 a...\n/3 a...\n1/ a...\n1/3a...\n1/3 no dots\nx1/3 a...\n1/3") == .none);
    // An announcement cut off at the very end of the output (no room for a verdict).
    try t.expectEqualStrings("a", H.currentTest("1/1 a...").running);
}

test "render: the hang line, the running test, the indented tree with state, tracer and wchan, then the last output; every case of the test and the tree is said" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kcov = H.Proc{ .pid = 100, .ppid = 1, .state = "S (sleeping)", .tracer = 0, .wchan = "do_wait", .name = "kcov" };
    const tst = H.Proc{ .pid = 101, .ppid = 100, .state = "t (tracing stop)", .tracer = 100, .wchan = "ptrace_stop", .name = "test" };
    const rows = [_]H.Row{ .{ .depth = 0, .proc = kcov }, .{ .depth = 1, .proc = tst } };
    try t.expectEqualStrings(
        "hang limit: //x:coverage (y) ...\n" ++
            "zig_cover: the test running at the limit: y.case\n" ++
            "zig_cover: the processes of the run at the limit, below the one zig_cover started (pid ppid state tracer wchan name):\n" ++
            "zig_cover:   100 1 S (sleeping) tracer 0 wchan do_wait kcov\n" ++
            "zig_cover:     101 100 t (tracing stop) tracer 100 wchan ptrace_stop test\n" ++
            "zig_cover: the last output of the run:\n" ++
            "1/1 y.case...\n",
        try H.render(a, "hang limit: //x:coverage (y) ...\n", &rows, "1/1 y.case..."),
    );
    try t.expectEqualStrings(
        "h\n" ++
            "zig_cover: no test was running at the limit; the last to end was: y.case\n" ++
            "zig_cover: the processes of the run could not be read: the one zig_cover started is not in /proc\n" ++
            "zig_cover: the last output of the run:\n" ++
            "1/1 y.case...OK\n",
        try H.render(a, "h\n", &.{}, "1/1 y.case...OK\n"),
    );
    try t.expectEqualStrings(
        "h\nzig_cover: no test had started at the limit\n" ++
            "zig_cover: the processes of the run could not be read: the one zig_cover started is not in /proc\n" ++
            "zig_cover: the last output of the run:\n",
        try H.render(a, "h\n", &.{}, ""),
    );
    // Only the last `tail_bytes` of a long output.
    const long = try a.alloc(u8, H.tail_bytes + 10);
    @memset(long, 'x');
    @memcpy(long[0..10], "0123456789");
    const r = try H.render(a, "h\n", &.{}, long);
    try t.expect(std.mem.indexOf(u8, r, "0123456789") == null);
    try t.expect(std.mem.endsWith(u8, r, "\n"));
    try t.expect(std.mem.endsWith(u8, r[0 .. r.len - 1], long[10..]));
}
