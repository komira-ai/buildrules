//! ctx.zig: what every command runs in. The real child-process seams (`spawn`, `execReal`) are run here against the pinned busybox's applets, which the test
//! action puts on PATH, and against the test program `act` (src/fixture/act.zig, at BUILDRULES_TEST_WORK/act) for a child that a signal ends; every other
//! test gives the commands a fake. A seam that runs the child in the wrong directory, loses its output or reports
//! its exit code wrong makes `sync` run cargo somewhere else or call a failed cargo a success.

const std = @import("std");
const builtin = @import("builtin");
const ctxm = @import("ctx.zig");
const kit = @import("testkit.zig");
const t = std.testing;

/// The command line of the test program `act` with `args`.
fn act(a: std.mem.Allocator, args: []const []const u8) ![]const []const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const path = try std.fs.cwd().realpathAlloc(a, try std.fs.path.join(a, &.{ work, "act" }));
    return std.mem.concat(a, []const u8, &.{ &.{path}, args });
}

test "execReal: the child runs in the context's directory, with the added variables on top of the inherited ones, and its stdout is captured whole" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.tmp.dir.makePath("work");
    var ctx = try h.ctx.into("work");
    defer ctx.dir.close();
    const here = try ctx.dir.realpathAlloc(h.a(), ".");
    const pwd = try ctxm.execReal(&ctx, .{ .argv = &.{"pwd"}, .capture = true });
    try t.expectEqual(@as(u8, 0), pwd.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "{s}\n", .{here}), pwd.stdout);
    const env = try ctxm.execReal(&ctx, .{ .argv = &.{"env"}, .env = &.{ .{ "BUILDRULES_CTX_PROBE", "1" }, .{ "BUILDRULES_CTX_OTHER", "two words" } }, .capture = true });
    try t.expect(kit.contains(env.stdout, "\nBUILDRULES_CTX_PROBE=1\n") or std.mem.startsWith(u8, env.stdout, "BUILDRULES_CTX_PROBE=1\n"));
    try t.expect(kit.contains(env.stdout, "BUILDRULES_CTX_OTHER=two words\n"));
    // The inherited environment is there too: PATH is how the applet was found.
    try t.expect(kit.contains(env.stdout, "PATH="));
    // More output than the reader's buffer holds.
    const long = try h.a().alloc(u8, 10000);
    @memset(long, 'x');
    const echo = try ctxm.execReal(&ctx, .{ .argv = &.{ "echo", long }, .capture = true });
    try t.expectEqual(@as(usize, 10001), echo.stdout.len);
    // Not captured: the output goes where the program's does, and the result holds none.
    const quiet = try ctxm.execReal(&ctx, .{ .argv = &.{ "true" } });
    try t.expectEqual(@as(u8, 0), quiet.code);
    try t.expectEqualStrings("", quiet.stdout);
}

test "execReal: a child that exits non-zero is that code, and one that cannot be started is an error, captured or not, and no child left unwaited (defect: the forked child that reported the error left a zombie)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const failed = try ctxm.execReal(&h.ctx, .{ .argv = &.{"false"}, .capture = true });
    try t.expectEqual(@as(u8, 1), failed.code);
    try t.expectError(error.FileNotFound, ctxm.execReal(&h.ctx, .{ .argv = &.{"buildrules-no-such-program"}, .capture = true }));
    try expectNoChild();
    try t.expectError(error.FileNotFound, ctxm.execReal(&h.ctx, .{ .argv = &.{"buildrules-no-such-program"} }));
    try expectNoChild();
}

test "spawn: the exit code of the child is returned, and the context's streams are flushed first; a program that cannot be started is an error and leaves no child (defect: a zombie per program not found)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try t.expectEqual(@as(u8, 0), try ctxm.spawn(&h.ctx, &.{"true"}));
    try t.expectEqual(@as(u8, 1), try ctxm.spawn(&h.ctx, &.{"false"}));
    try t.expectError(error.FileNotFound, ctxm.spawn(&h.ctx, &.{"buildrules-no-such-program"}));
    try expectNoChild();
}

test "the helpers: missingLines, sha256Hex, flagValue, readOpt, write and into" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const a = h.a();
    const missing = try ctxm.missingLines(a, "a\n b \r\nc", &.{ "a", "b", "d", "c", "e" });
    try t.expectEqual(@as(usize, 2), missing.len);
    try t.expectEqualStrings("d", missing[0]);
    try t.expectEqualStrings("e", missing[1]);
    try t.expectEqual(@as(usize, 0), (try ctxm.missingLines(a, "", &.{})).len);
    try t.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", try ctxm.sha256Hex(a, "abc"));
    const args = [_][]const u8{ "--flag", "value", "last" };
    var i: usize = 0;
    try t.expectEqualStrings("value", ctxm.flagValue(&args, &i).?);
    try t.expectEqual(@as(usize, 1), i);
    i = 2;
    try t.expect(ctxm.flagValue(&args, &i) == null);
    try t.expectEqual(@as(usize, 2), i);
    // readOpt: a file, no file, and something that is not readable as one (a directory) is the error and not "no file".
    try h.put("f.txt", "data");
    try t.expectEqualStrings("data", (try h.ctx.readOpt("f.txt")).?);
    try t.expect((try h.ctx.readOpt("nope.txt")) == null);
    try h.tmp.dir.makePath("adir");
    try t.expectError(error.IsDir, h.ctx.readOpt("adir"));
    // write: makes the parents, leaves no temporary file, replaces what is there.
    try h.ctx.write("x/y/z.txt", "one");
    try h.ctx.write("x/y/z.txt", "two");
    try h.ctx.write("top.txt", "t");
    try t.expectEqualStrings("two", h.read("x/y/z.txt"));
    try t.expect(!h.has("x/y/z.txt.buildrules-tmp"));
    try t.expect(!h.has("top.txt.buildrules-tmp"));
    try t.expect(h.ctx.exists("top.txt"));
    try t.expect(!h.ctx.exists("nothing"));
    // into: a subdirectory is a context of its own, a missing one is an error.
    var sub = try h.ctx.into("x");
    defer sub.dir.close();
    try t.expect(sub.exists("y/z.txt"));
    try t.expectError(error.FileNotFound, h.ctx.into("absent"));
    // exit codes and the printers
    try t.expectEqual(ctxm.exit_fail, h.ctx.fail("a {s}", .{"failure"}));
    try t.expectEqual(ctxm.exit_usage, h.ctx.usage("a {s}", .{"usage"}));
    h.ctx.say("said {d}", .{1});
}

test "write: a parent that is a file, a temporary name that is a directory and a destination that is a directory are each an error, and the destination is not damaged" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("afile", "x");
    try t.expectError(error.NotDir, h.ctx.write("afile/inside.txt", "data"));
    try h.tmp.dir.makePath("blocked.txt.buildrules-tmp");
    try t.expectError(error.IsDir, h.ctx.write("blocked.txt", "data"));
    try t.expect(!h.has("blocked.txt"));
    try h.put("full/dir/file", "x");
    if (h.ctx.write("full", "data")) |_| return error.WroteOverADirectory else |_| {}
    // The directory is as it was.
    try t.expectEqualStrings("x", h.read("full/dir/file"));
}

test "spawn and execReal: a child that a signal ends is exit 1, not a success and not an error (defect: a killed cargo called a success)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const argv = try act(h.a(), &.{"kill"});
    try t.expectEqual(@as(u8, 1), try ctxm.spawn(&h.ctx, argv));
    const killed = try ctxm.execReal(&h.ctx, .{ .argv = argv, .capture = true });
    try t.expectEqual(@as(u8, 1), killed.code);
    try t.expectEqualStrings("", killed.stdout);
}

/// No child of this process is left, ended or running: a wait for any child is ECHILD at once, where a child left behind is waited for and
/// given. Linux only, where the test reads the system call's answer; elsewhere the sweep holds the error alone.
fn expectNoChild() !void {
    if (builtin.os.tag != .linux) return;
    var status: u32 = 0;
    const rc = std.os.linux.wait4(-1, &status, 0, null);
    // The raw system call answers -errno in its word, libc linked or not.
    const answer: isize = @bitCast(rc);
    if (answer != -@as(isize, @intFromEnum(std.os.linux.E.CHILD))) return error.AChildWasLeftUnwaited;
}

test "execReal: an allocation that fails while the environment is copied, a variable added or the output read is the error OutOfMemory, no result and no child left unwaited (defect: a child's output cut short called whole, or a child left a zombie)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var failures: usize = 0;
    var i: usize = 0;
    while (i < 10_000) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var c = h.ctx;
        c.a = fa.allocator();
        const got = ctxm.execReal(&c, .{ .argv = &.{ "echo", "captured" }, .env = &.{.{ "BUILDRULES_CTX_PROBE", "1" }}, .capture = true });
        if (!fa.has_induced_failure) {
            try t.expectEqualStrings("captured\n", (try got).stdout);
            break;
        }
        failures += 1;
        try t.expectError(error.OutOfMemory, got);
        try expectNoChild();
    } else return error.SweepDidNotEnd;
    // The environment's copy, the added variable, the child's argument list and the capture each allocate.
    try t.expect(failures >= 3);
}

/// The drain of a stream that cannot be written: every write and flush of it fails.
fn refuseDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "the printers, spawn and execReal: streams that hold bytes and cannot be written are passed over; the exit code is still returned and the child still runs (defect: a failed write of a message ending the command, or a child not run for want of a flush)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    var out_buf: [4]u8 = undefined;
    var err_buf: [4]u8 = undefined;
    var out: std.Io.Writer = .{ .vtable = &.{ .drain = refuseDrain }, .buffer = &out_buf };
    var err: std.Io.Writer = .{ .vtable = &.{ .drain = refuseDrain }, .buffer = &err_buf };
    var c = h.ctx;
    c.out = &out;
    c.err = &err;
    // Each message is longer than the buffer, so its write reaches the drain and fails. The arguments are those of the test of the
    // helpers above, so these are the same printers.
    try t.expectEqual(ctxm.exit_fail, c.fail("a {s}", .{"failure"}));
    try t.expectEqual(ctxm.exit_usage, c.usage("a {s}", .{"usage"}));
    c.say("said {d}", .{1});
    // Bytes held in each buffer: the flush before a child starts fails, and the child runs.
    out.end = 3;
    err.end = 3;
    try t.expectEqual(@as(u8, 0), try ctxm.spawn(&c, try act(h.a(), &.{})));
    out.end = 3;
    err.end = 3;
    const ran = try ctxm.execReal(&c, .{ .argv = try act(h.a(), &.{}), .capture = true });
    try t.expectEqual(@as(u8, 0), ran.code);
}

test "execReal: with capture_stderr the child's standard error and standard output are each captured whole, more of both than a pipe holds, and its exit code is kept (defect: a child blocked on a full pipe while the other is read)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const said = try ctxm.execReal(&h.ctx, .{ .argv = try act(h.a(), &.{ "echo", "out text", "err text", "4" }), .capture_stderr = true });
    try t.expectEqual(@as(u8, 4), said.code);
    try t.expectEqualStrings("out text", said.stdout);
    try t.expectEqualStrings("err text", said.stderr);
    // 200000 bytes to standard error first and then to standard output: a reader that waited for either stream to end before reading the other would never end.
    const both = try ctxm.execReal(&h.ctx, .{ .argv = try act(h.a(), &.{ "fill", "2", "200000", "+", "fill", "1", "200000" }), .capture_stderr = true });
    try t.expectEqual(@as(u8, 0), both.code);
    try t.expectEqual(@as(usize, 200000), both.stderr.len);
    try t.expectEqual(@as(usize, 200000), both.stdout.len);
    // A child that a signal ends is exit 1.
    const signalled = try ctxm.execReal(&h.ctx, .{ .argv = try act(h.a(), &.{"kill"}), .capture_stderr = true });
    try t.expectEqual(@as(u8, 1), signalled.code);
    try expectNoChild();
}

test "execReal: with capture_stderr, an allocation that fails while the outputs are read is the error OutOfMemory and no child is left unwaited" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const argv = try act(h.a(), &.{ "echo", "captured", "refused", "0" });
    var failures: usize = 0;
    var i: usize = 0;
    while (i < 10_000) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        var c = h.ctx;
        c.a = fa.allocator();
        const got = ctxm.execReal(&c, .{ .argv = argv, .capture_stderr = true });
        if (!fa.has_induced_failure) {
            const r = try got;
            try t.expectEqualStrings("captured", r.stdout);
            try t.expectEqualStrings("refused", r.stderr);
            break;
        }
        failures += 1;
        try t.expectError(error.OutOfMemory, got);
        try expectNoChild();
    } else return error.SweepDidNotEnd;
    try t.expect(failures >= 3);
}
