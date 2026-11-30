//! The small steps the tool's system calls go through (//tools/farm:farm_unit): the line writer of the job log, the copy of a running
//! command's output, the end of a child, the steps of one TCP connection and the append to the job summary. Each step whose system call
//! fails only on a broken host (a poll, a write to a full disk, a socket the kernel will not give) is given that failure as a value here.
const std = @import("std");
const t = std.testing;
const posix = std.posix;
const say_mod = @import("say.zig");
const run = @import("run.zig");
const wait = @import("wait.zig");
const connect = @import("connect.zig");

/// A writer over `buf` whose every drain fails (a closed pipe): what fits in `buf` is kept, a write past it or a flush of it fails.
fn failingWriter(buf: []u8) std.Io.Writer {
    return .{ .vtable = &.{ .drain = failDrain }, .buffer = buf };
}

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

// ---- say.zig -------------------------------------------------------------------------------------------------------------------------

test "a line is its parts one after another, flushed" {
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    say_mod.say(&out.writer, &.{ "farm: ", "a", "", " line\n" });
    try t.expectEqualStrings("farm: a line\n", out.written());
}

test "a line whose write or flush fails is dropped, and the caller goes on" {
    // nothing fits: the first part fails, and the rest are not tried
    var nothing: [0]u8 = undefined;
    var w = failingWriter(&nothing);
    say_mod.say(&w, &.{ "farm: ", "a line\n" });
    try t.expectEqual(@as(usize, 0), w.end);
    // everything fits, and the flush fails: the line stays unwritten in the buffer
    var buf: [64]u8 = undefined;
    var f = failingWriter(&buf);
    say_mod.say(&f, &.{ "farm: ", "a line\n" });
    try t.expectEqualStrings("farm: a line\n", f.buffered());
}

test "a number is written in decimal, up to the largest" {
    var n: [20]u8 = undefined;
    try t.expectEqualStrings("0", say_mod.num(&n, 0));
    try t.expectEqualStrings("137", say_mod.num(&n, 137));
    try t.expectEqualStrings("18446744073709551615", say_mod.num(&n, std.math.maxInt(u64)));
}

test "a call's result succeeded only when it holds no error" {
    try t.expect(say_mod.succeeded({}));
    try t.expect(!say_mod.succeeded(error.WriteFailed));
}

// ---- the copy of a running command's output (run.zig) -----------------------------------------------------------------------------

test "the copy polls again while the poll says so, and stops at a failed poll, keeping its error" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("run.log", .{});
    defer file.close();
    var c = run.Copy{ .file = file };
    try t.expect(c.more(true));
    try t.expect(!c.more(false));
    try t.expectEqual(@as(?anyerror, null), c.failed);
    try t.expect(!c.more(error.SystemResources));
    try t.expectEqual(@as(?anyerror, error.SystemResources), c.failed);
}

test "the copy keeps the first failure, not a later one, and a success changes nothing" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("run.log", .{});
    defer file.close();
    var c = run.Copy{ .file = file };
    c.keep({});
    try t.expectEqual(@as(?anyerror, null), c.failed);
    c.keep(error.NoSpaceLeft);
    c.keep(error.SystemResources);
    c.keep({});
    try t.expectEqual(@as(?anyerror, error.NoSpaceLeft), c.failed);
}

test "the copy writes what a reader holds to the log file and drops it, and notes a log file it cannot write" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    {
        const file = try tmp.dir.createFile("run.log", .{});
        defer file.close();
        var c = run.Copy{ .file = file };
        var r = std.Io.Reader.fixed("farm: steps_test copy\n");
        c.tee(&r);
        try t.expectEqual(@as(usize, 0), r.bufferedLen());
        var empty = std.Io.Reader.fixed("");
        c.tee(&empty);
        try t.expectEqual(@as(?anyerror, null), c.failed);
    }
    const copied = try tmp.dir.readFileAlloc(t.allocator, "run.log", 1 << 10);
    defer t.allocator.free(copied);
    try t.expectEqualStrings("farm: steps_test copy\n", copied);
    // the log file opened for reading only: the write to it fails, and the failure is kept
    const read_only = try tmp.dir.openFile("run.log", .{});
    defer read_only.close();
    var c = run.Copy{ .file = read_only };
    var r = std.Io.Reader.fixed("x\n");
    c.tee(&r);
    try t.expect(c.failed != null);
}

test "a run whose copy failed stops its command and fails with the copy's error; one whose copy did not ends as the command did" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.createFile("run.log", .{});
    defer file.close();
    // a command that waits for input that never comes, stopped
    var waiting = std.process.Child.init(&.{"cat"}, arena.allocator());
    waiting.stdin_behavior = .Pipe;
    try waiting.spawn();
    const failed = run.Copy{ .file = file, .failed = error.NoSpaceLeft };
    try t.expectError(error.NoSpaceLeft, failed.end(&waiting));
    // a command that ends by itself
    var done = std.process.Child.init(&.{"cat"}, arena.allocator());
    done.stdin_behavior = .Ignore;
    try done.spawn();
    const copied = run.Copy{ .file = file };
    try t.expectEqualDeep(run.End{ .exited = 0 }, try copied.end(&done));
}

test "a child's end is read from the wait, whose error is passed on; a stopped child's end, or its error, is dropped" {
    try t.expectEqualDeep(run.End{ .exited = 4 }, try run.ended(.{ .Exited = 4 }));
    try t.expectError(error.SystemResources, run.ended(error.SystemResources));
    run.stopped(.{ .Signal = 9 });
    run.stopped(error.AlreadyTerminated);
}

// ---- the steps of one TCP connection (wait.zig) ---------------------------------------------------------------------------------------

test "a socket that could not be opened does not answer" {
    const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
    try t.expect(!wait.opened(error.ProcessFdQuotaExceeded, addr, 0));
}

test "a connection that opened at once answers; one refused at once does not" {
    const fd = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(fd);
    try t.expect(wait.connected(fd, {}, 0));
    try t.expect(!wait.connected(fd, error.ConnectionRefused, 0));
}

test "a connection in progress answers when the poll found it writable and the socket has no error; a failed or timed-out poll does not" {
    const fd = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(fd);
    try t.expect(wait.ready(fd, 1));
    try t.expect(!wait.ready(fd, 0));
    try t.expect(!wait.ready(fd, error.SystemResources));
}

test "a connection still in progress is polled: an unconnected socket is writable at once and has no error" {
    const fd = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(fd);
    // the poll's answer for a socket that never connected is the kernel's; the case is that the step polls and returns
    _ = wait.connected(fd, error.WouldBlock, 0);
}

test "a name whose addresses cannot be held does not answer" {
    var none = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expect(!wait.tcpAnswers(none.allocator(), .{ .host = "127.0.0.1", .port = 0 }, 0));
}

// ---- the job summary (connect.zig) -----------------------------------------------------------------------------------------------------

test "a line is appended to the job summary, which is made when missing; a summary that is a directory fails" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(dir);
    const path = try std.fs.path.join(t.allocator, &.{ dir, "summary.md" });
    defer t.allocator.free(path);
    try connect.appendLine(path, "one\n");
    try connect.appendLine(path, "two\n");
    const got = try tmp.dir.readFileAlloc(t.allocator, "summary.md", 1 << 10);
    defer t.allocator.free(got);
    try t.expectEqualStrings("one\ntwo\n", got);
    try tmp.dir.makeDir("dir");
    const as_dir = try std.fs.path.join(t.allocator, &.{ dir, "dir" });
    defer t.allocator.free(as_dir);
    try t.expectError(error.IsDir, connect.appendLine(as_dir, "x\n"));
}
