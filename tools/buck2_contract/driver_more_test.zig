//! driver.zig, the cases of what goes wrong: the calls of the system that fail (a file or directory that cannot be made, a descriptor that cannot be had, a thread
//! that cannot be started, a `poll` that fails, a pipe that cannot be read), memory that runs out at each allocation of a function, and a writer that is full
//! at each length of the verdict. The cases of what goes right are in driver_test.zig, whose helpers these use (the program that stands for buck2 among them).

const std = @import("std");
const driver = @import("driver.zig");
const reapi = @import("reapi.zig");
const kit = @import("testkit.zig");
const base = @import("driver_test.zig");
const posix = std.posix;
const Allocator = std.mem.Allocator;
const t = std.testing;

// ---- a writer and a reader that fail, and calls of `poll` that do not do what is asked -------------------------------------------------------------

fn failingDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// A writer that takes what fits in `buffer` and fails when it has to give any of it on.
fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .vtable = &.{ .drain = failingDrain }, .buffer = buffer };
}

fn failingStream(_: *std.Io.Reader, _: *std.Io.Writer, _: std.Io.Limit) std.Io.Reader.StreamError!usize {
    return error.ReadFailed;
}

fn pollFails(_: []posix.pollfd, _: i32) posix.PollError!usize {
    return error.SystemResources;
}

/// Says the wake descriptor (the third) is readable and nothing else is; a call for one descriptor is the system's.
fn pollWakeOnly(fds: []posix.pollfd, timeout: i32) posix.PollError!usize {
    if (fds.len != 3) return posix.poll(fds, timeout);
    fds[2].revents = posix.POLL.IN;
    return 1;
}

fn pipePair() ![2]posix.fd_t {
    return posix.pipe2(.{ .CLOEXEC = true });
}

fn writeAllTo(fd: posix.fd_t, bytes: []const u8) !void {
    try t.expectEqual(bytes.len, try posix.write(fd, bytes));
}

// ---- the project and the work directory ---------------------------------------------------------------------------------------------------------

fn writeProjectOom(a: Allocator, dir: std.fs.Dir) !void {
    try driver.writeProject(a, dir, 4321);
}

test "writeProject, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try t.checkAllAllocationFailures(t.allocator, writeProjectOom, .{tmp.dir});
}

test "a project directory in which one of its four files is a directory is the error of that file" {
    inline for (.{ ".buckconfig", "defs.bzl", "BUCK", "roots.pem" }) |name| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.makeDir(name);
        try t.expectError(error.IsDir, driver.writeProject(t.allocator, tmp.dir, 1));
    }
}

test "a root whose var is a file is no place for a run's directory, and a name too long for a directory is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "var", .data = "a file where the directory should be" });
    const root = try tmp.dir.realpathAlloc(a, ".");
    try t.expectError(error.NotDir, driver.makeLayout(t.allocator, root, "run-a"));

    var other = t.tmpDir(.{});
    defer other.cleanup();
    const other_root = try other.dir.realpathAlloc(a, ".");
    const long = [_]u8{'n'} ** 300;
    try t.expectError(error.NameTooLong, driver.makeLayout(t.allocator, other_root, &long));
}

test "a run's directory that is made without write permission (a umask of 0277) has no room for home, tmp and project: AccessDenied" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(arena.allocator(), ".");
    // The umask is the process's: it is put back before anything else can make a file.
    const old = std.os.linux.syscall1(.umask, 0o277);
    const made = driver.makeLayout(t.allocator, root, "run-a");
    _ = std.os.linux.syscall1(.umask, old);
    try t.expectError(error.AccessDenied, made);
}

test "makeSubdirs makes home, tmp and project, and refuses a directory in which one of them is" {
    {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try driver.makeSubdirs(tmp.dir);
        for ([_][]const u8{ "home", "tmp", "project" }) |sub| {
            var d = try tmp.dir.openDir(sub, .{});
            d.close();
        }
        try t.expectError(error.PathAlreadyExists, driver.makeSubdirs(tmp.dir));
    }
    inline for (.{ "home", "tmp", "project" }) |taken| {
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(.{ .sub_path = taken, .data = "" });
        try t.expectError(error.PathAlreadyExists, driver.makeSubdirs(tmp.dir));
    }
}

fn layoutPathsOom(a: Allocator) !void {
    const layout = try driver.layoutPaths(a, "/the/root", "run-x");
    layout.deinit(a);
}

test "layoutPaths, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    try t.checkAllAllocationFailures(t.allocator, layoutPathsOom, .{});
}

fn buildEnvOom(a: Allocator, layout: driver.Layout) !void {
    var env = try driver.buildEnv(a, layout);
    env.deinit();
}

test "buildEnv, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    const layout = try driver.layoutPaths(t.allocator, "/the/root", "run-x");
    defer layout.deinit(t.allocator);
    try t.checkAllAllocationFailures(t.allocator, buildEnvOom, .{layout});
}

// ---- the zstd file and buck2 --------------------------------------------------------------------------------------------------------------------

fn decompressOom(a: Allocator, frame: []const u8) !void {
    var buf: [2048]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    _ = try driver.decompress(a, frame, &out, 1 << 20, 8);
}

test "decompress, with the allocation of its window failing, returns OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.checkAllAllocationFailures(t.allocator, decompressOom, .{try base.elfFrame(arena.allocator())});
}

test "decompress names the error of a writer that cannot take the output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var buf: [4]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    try t.expectError(error.WriteFailed, driver.decompress(t.allocator, try base.elfFrame(arena.allocator()), &out, 1 << 20, 8));
}

test "decompress gives an output of more than one chunk whole, and one that is shorter than the magic is not an executable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = std.Io.Writer.Allocating.init(a);
    const big = try base.frameOf(a, 0x50, &.{ try base.rawBlock(a, false, "\x7fELF"), try base.rleBlock(a, true, 'y', 100_000) });
    try t.expectEqual(@as(u64, 100_004), try driver.decompress(t.allocator, big, &out.writer, 1 << 20, 8));
    try t.expectEqual(@as(usize, 100_004), out.written().len);
    try t.expectEqualStrings("\x7fELFyyyy", out.written()[0..8]);
    try t.expectEqual(@as(u8, 'y'), out.written()[100_003]);

    var small = std.Io.Writer.Allocating.init(a);
    const two = try base.frameOf(a, 0x50, &.{try base.rawBlock(a, true, "ab")});
    try t.expectError(error.NotAnExecutable, driver.decompress(t.allocator, two, &small.writer, 1 << 20, 1));
}

test "an input that fails with no reason of the decoder's is ReadFailed" {
    var buf: [16]u8 = undefined;
    var input: std.Io.Reader = .{ .vtable = &.{ .stream = failingStream }, .buffer = &buf, .seek = 0, .end = 0 };
    var sink: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&sink);
    try t.expectError(error.ReadFailed, driver.decompressReader(t.allocator, &input, &out, 1 << 20, 8));
}

test "writeExecutable names the error of a file that cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "held", .data = "" });
    var read_only = try tmp.dir.openFile("held", .{});
    defer read_only.close();
    try t.expectError(error.WriteFailed, driver.writeExecutable(t.allocator, try base.elfFrame(a), read_only, 1 << 20, 8));
}

test "extractBuck2 names the error of a destination that is a directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("root/usr/lib/buck2-contract");
    try tmp.dir.makePath("work/buck2");
    var root = try tmp.dir.openDir("root", .{});
    defer root.close();
    var work = try tmp.dir.openDir("work", .{});
    defer work.close();
    try root.writeFile(.{ .sub_path = driver.zst_path, .data = try base.elfFrame(a) });
    const dest = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "work"), "buck2" });
    try t.expectError(error.IsDir, driver.extractBuck2(t.allocator, root, dest, 1 << 20, 8));
}

fn extractOom(a: Allocator, root: std.fs.Dir, dest: []const u8) !void {
    try driver.extractBuck2(a, root, dest, 1 << 20, 8);
}

test "extractBuck2, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("root/usr/lib/buck2-contract");
    try tmp.dir.makePath("work");
    var root = try tmp.dir.openDir("root", .{});
    defer root.close();
    var work = try tmp.dir.openDir("work", .{});
    defer work.close();
    try root.writeFile(.{ .sub_path = driver.zst_path, .data = try base.elfFrame(arena.allocator()) });
    const dest = try std.fs.path.join(arena.allocator(), &.{ try tmp.dir.realpathAlloc(arena.allocator(), "work"), "buck2" });
    try t.checkAllAllocationFailures(t.allocator, extractOom, .{ root, dest });
}

// ---- how a process ends, and the output of the reader of its pipes -------------------------------------------------------------------------------

test "termText prints each way a process ends into a writer that is full as an error" {
    const terms = [_]std.process.Child.Term{ .{ .Exited = 3 }, .{ .Signal = 9 }, .{ .Stopped = 19 }, .{ .Unknown = 7 } };
    for (terms) |term| {
        var none: [0]u8 = undefined;
        var w: std.Io.Writer = .fixed(&none);
        try t.expectError(error.WriteFailed, w.print("{f}", .{driver.termText(term)}));
    }
}

test "a process group that is not there is not killed, and a watch whose bound passes with none to kill does not say it killed" {
    try t.expect(!driver.killGroup(std.math.maxInt(posix.pid_t)));
    var watch: driver.Watch = .{ .pid = std.math.maxInt(posix.pid_t), .bound_ns = 1 };
    watch.run();
    try t.expect(!watch.timed_out.load(.acquire));
}

test "a watch whose process has ended before the bound does not kill" {
    var watch: driver.Watch = .{ .pid = std.math.maxInt(posix.pid_t), .bound_ns = 3600 * std.time.ns_per_s };
    watch.done.set();
    watch.run();
    try t.expect(!watch.timed_out.load(.acquire));
}

test "a watch whose bound passes kills the process group and says so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    var child = std.process.Child.init(&.{ toolbox, "sleep", "3600" }, a);
    child.pgid = 0;
    try child.spawn();
    // Past its exec the process is in its group of its own.
    try child.waitForSpawn();
    var watch: driver.Watch = .{ .pid = child.id, .bound_ns = 1 };
    watch.run();
    try t.expect(watch.timed_out.load(.acquire));
    const term = try child.wait();
    try t.expectEqual(@as(u32, posix.SIG.KILL), term.Signal);
}

test "a waiter that cannot write to its wake descriptor still has the process's status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    var child = std.process.Child.init(&.{ toolbox, "echo" }, a);
    child.stdout_behavior = .Ignore;
    try child.spawn();
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    // The read end cannot be written to.
    var waiter: driver.Waiter = .{ .child = &child, .wake = wake[0] };
    waiter.run();
    try t.expectEqual(@as(u8, 0), (try waiter.result).Exited);
}

test "pump collects what both pipes hold, echoes it, and stops when the process has ended" {
    const out = try pipePair();
    defer posix.close(out[0]);
    defer posix.close(out[1]);
    const err = try pipePair();
    defer posix.close(err[0]);
    defer posix.close(err[1]);
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    try writeAllTo(out[1], "to stdout");
    try writeAllTo(err[1], "to stderr");
    try writeAllTo(wake[1], "x");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(t.allocator);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(t.allocator);
    var echo = std.Io.Writer.Allocating.init(t.allocator);
    defer echo.deinit();
    try driver.pump(t.allocator, &out_list, &err_list, out[0], err[0], wake[0], &echo.writer, posix.poll);
    try t.expectEqualStrings("to stdout", out_list.items);
    try t.expectEqualStrings("to stderr", err_list.items);
    try t.expectEqualStrings("to stdoutto stderr", echo.written());
}

test "pump collects what is left in a pipe after the process has ended, more than one read of it" {
    const out = try pipePair();
    defer posix.close(out[0]);
    defer posix.close(out[1]);
    const err = try pipePair();
    defer posix.close(err[0]);
    defer posix.close(err[1]);
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    var big: [40_000]u8 = undefined;
    for (&big, 0..) |*b, i| b.* = @truncate(i *% 7);
    try writeAllTo(out[1], &big);
    try writeAllTo(wake[1], "x");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(t.allocator);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(t.allocator);
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    try driver.pump(t.allocator, &out_list, &err_list, out[0], err[0], wake[0], &echo.writer, posix.poll);
    try t.expectEqualSlices(u8, &big, out_list.items);
    try t.expectEqualStrings("", err_list.items);
}

test "pump counts a pipe at its end as ended, and does not read it again" {
    const out = try pipePair();
    defer posix.close(out[0]);
    const err = try pipePair();
    defer posix.close(err[0]);
    defer posix.close(err[1]);
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    posix.close(out[1]);
    try writeAllTo(err[1], "e");
    try writeAllTo(wake[1], "x");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(t.allocator);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(t.allocator);
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    try driver.pump(t.allocator, &out_list, &err_list, out[0], err[0], wake[0], &echo.writer, posix.poll);
    try t.expectEqualStrings("", out_list.items);
    try t.expectEqualStrings("e", err_list.items);
}

test "pump counts a pipe that cannot be read as ended, whether it is found in the wait or after it" {
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    // The write end of a pipe whose read end is closed is reported by `poll` and cannot be read.
    const unreadable = try pipePair();
    posix.close(unreadable[0]);
    defer posix.close(unreadable[1]);
    const quiet = try pipePair();
    defer posix.close(quiet[0]);
    defer posix.close(quiet[1]);
    try writeAllTo(wake[1], "x");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(t.allocator);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(t.allocator);
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    // In the wait.
    try driver.pump(t.allocator, &out_list, &err_list, unreadable[1], quiet[0], wake[0], &echo.writer, posix.poll);
    try t.expectEqualStrings("", out_list.items);
    // After it: the wait is told only of the wake descriptor.
    try driver.pump(t.allocator, &out_list, &err_list, unreadable[1], quiet[0], wake[0], &echo.writer, pollWakeOnly);
    try t.expectEqualStrings("", out_list.items);
    try t.expectEqualStrings("", err_list.items);
}

test "pump ends its wait, and its look at what is left, when poll fails, with nothing collected" {
    const out = try pipePair();
    defer posix.close(out[0]);
    defer posix.close(out[1]);
    const err = try pipePair();
    defer posix.close(err[0]);
    defer posix.close(err[1]);
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    try writeAllTo(out[1], "unread");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(t.allocator);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(t.allocator);
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    try driver.pump(t.allocator, &out_list, &err_list, out[0], err[0], wake[0], &echo.writer, pollFails);
    try t.expectEqualStrings("", out_list.items);
    try t.expectEqualStrings("", err_list.items);
}

fn pumpOom(a: Allocator) !void {
    const out = try pipePair();
    defer posix.close(out[0]);
    defer posix.close(out[1]);
    const err = try pipePair();
    defer posix.close(err[0]);
    defer posix.close(err[1]);
    const wake = try pipePair();
    defer posix.close(wake[0]);
    defer posix.close(wake[1]);
    var big: [40_000]u8 = undefined;
    @memset(&big, 'o');
    try writeAllTo(out[1], &big);
    try writeAllTo(err[1], "e");
    try writeAllTo(wake[1], "x");
    var out_list: std.ArrayList(u8) = .empty;
    defer out_list.deinit(a);
    var err_list: std.ArrayList(u8) = .empty;
    defer err_list.deinit(a);
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    try driver.pump(a, &out_list, &err_list, out[0], err[0], wake[0], &echo.writer, posix.poll);
}

test "pump, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    try t.checkAllAllocationFailures(t.allocator, pumpOom, .{});
}

test "take keeps what came when the echo cannot take it, and when it cannot give it on" {
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(t.allocator);
    var none: [0]u8 = undefined;
    var unbuffered = failingWriter(&none);
    try driver.take(t.allocator, &list, "abc", &unbuffered);
    var room: [16]u8 = undefined;
    var buffered = failingWriter(&room);
    try driver.take(t.allocator, &list, "def", &buffered);
    try t.expectEqualStrings("abcdef", list.items);
}

// ---- running a process --------------------------------------------------------------------------------------------------------------------------

fn spawnWaiterFails(w: *driver.Waiter) std.Thread.SpawnError!std.Thread {
    // Past its exec the process is in its group of its own, which the failure kills.
    w.child.waitForSpawn() catch {};
    return error.ThreadQuotaExceeded;
}

fn spawnWatchFails(_: *driver.Watch) std.Thread.SpawnError!std.Thread {
    return error.ThreadQuotaExceeded;
}

test "a process whose waiting thread cannot be started is killed and reaped, and the error is the thread's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    const p = try base.Proc.init(&.{});
    defer p.deinit();
    const spec: driver.BuildSpec = .{ .argv = &.{ toolbox, "sleep", "3600" }, .cwd = "/", .env = &p.env, .bound_ns = base.long_bound, .service = &p.svc, .port = 0 };
    try t.expectError(error.ThreadQuotaExceeded, driver.runProcessWith(t.allocator, &spec, &p.echo.writer, .{ .spawn_waiter = spawnWaiterFails }));
}

test "a process whose watching thread cannot be started is waited for, and the error is the thread's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    const p = try base.Proc.init(&.{});
    defer p.deinit();
    const spec: driver.BuildSpec = .{ .argv = &.{ toolbox, "echo", "short" }, .cwd = "/", .env = &p.env, .bound_ns = base.long_bound, .service = &p.svc, .port = 0 };
    try t.expectError(error.ThreadQuotaExceeded, driver.runProcessWith(t.allocator, &spec, &p.echo.writer, .{ .spawn_watch = spawnWatchFails }));
}

test "a poll that fails ends the reading of the output, and the process still has its status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    const p = try base.Proc.init(&.{});
    defer p.deinit();
    const spec: driver.BuildSpec = .{ .argv = &.{ toolbox, "echo", "short" }, .cwd = "/", .env = &p.env, .bound_ns = base.long_bound, .service = &p.svc, .port = 0 };
    const out = try driver.runProcessWith(t.allocator, &spec, &p.echo.writer, .{ .poll = pollFails });
    defer out.deinit(t.allocator);
    try t.expect(out.exitedZero());
    try t.expectEqualStrings("", out.stdout);
}

/// Lowers the limit of open descriptors so that the lowest `keep` free ones can still be had and no other; returns what to restore.
fn lowerDescriptorLimit(keep: usize) !posix.rlimit {
    const saved = try posix.getrlimit(.NOFILE);
    var held: [4]posix.fd_t = undefined;
    const n = @max(keep, 1);
    for (held[0..n]) |*fd| fd.* = try posix.dup(0);
    for (held[0..n]) |fd| posix.close(fd);
    const cur: posix.rlim_t = if (keep == 0) @intCast(held[0]) else @intCast(held[n - 1] + 1);
    try posix.setrlimit(.NOFILE, .{ .cur = cur, .max = saved.max });
    return saved;
}

test "a process that cannot be given a wake pipe, or its own pipes, is the system's error, and nothing is left open" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const toolbox = try base.tool(a, "TOOLBOX");
    const p = try base.Proc.init(&.{});
    defer p.deinit();
    const spec: driver.BuildSpec = .{ .argv = &.{ toolbox, "echo", "short" }, .cwd = "/", .env = &p.env, .bound_ns = base.long_bound, .service = &p.svc, .port = 0 };
    // No descriptor for the wake pipe.
    var saved = try lowerDescriptorLimit(0);
    const no_wake = driver.runProcess(t.allocator, &spec, &p.echo.writer);
    try posix.setrlimit(.NOFILE, saved);
    try t.expectError(error.ProcessFdQuotaExceeded, no_wake);
    // The wake pipe, and none for the process's own.
    saved = try lowerDescriptorLimit(2);
    const no_pipes = driver.runProcess(t.allocator, &spec, &p.echo.writer);
    try posix.setrlimit(.NOFILE, saved);
    try t.expectError(error.ProcessFdQuotaExceeded, no_pipes);
    // With the limit as it was, the same run is made.
    const out = try driver.runProcess(t.allocator, &spec, &p.echo.writer);
    defer out.deinit(t.allocator);
    try t.expect(out.exitedZero());
}

fn runProcessOom(a: Allocator, argv: []const []const u8, env: *const std.process.EnvMap) !void {
    var svc = reapi.Service.init(t.allocator, .healthy, 4);
    defer svc.deinit();
    var nobuf: [0]u8 = undefined;
    var echo = std.Io.Writer.Discarding.init(&nobuf);
    const spec: driver.BuildSpec = .{ .argv = argv, .cwd = "/", .env = env, .bound_ns = base.long_bound, .service = &svc, .port = 0 };
    const out = try driver.runProcess(a, &spec, &echo.writer);
    out.deinit(a);
}

test "runProcess, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const toolbox = try base.tool(arena.allocator(), "TOOLBOX");
    var env = std.process.EnvMap.init(arena.allocator());
    // One that writes to stdout, and one that writes to stderr.
    try t.checkAllAllocationFailures(t.allocator, runProcessOom, .{ &[_][]const u8{ toolbox, "echo", "short" }, &env });
    try t.checkAllAllocationFailures(t.allocator, runProcessOom, .{ &[_][]const u8{ toolbox, "cat", "/no/such/file/here" }, &env });
}

// ---- the stand-in services ----------------------------------------------------------------------------------------------------------------------

fn rigOom(a: Allocator) !void {
    const rig = try driver.Rig.start(a, .reset);
    rig.stop();
}

test "Rig.start, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    try t.checkAllAllocationFailures(t.allocator, rigOom, .{});
}

// ---- the checks ---------------------------------------------------------------------------------------------------------------------------------

test "a wait is a re-attach only when it was answered done, for that operation, on a connection of the fault's generation or later" {
    const log = [_]reapi.Event{
        .{ .kind = .execute, .op = 1, .generation = 1, .answered_done = true },
        .{ .kind = .wait_execution, .op = 2, .generation = 1, .answered_done = true },
        .{ .kind = .wait_execution, .op = 1, .generation = 1, .answered_done = false },
        .{ .kind = .wait_execution, .op = 1, .generation = 0, .answered_done = true },
    };
    // The execute, the wait for another operation, the wait not answered done, and the wait on a connection from before the fault.
    try t.expect(!driver.reattachedOn(&log, 1, 1));
    // No fault: nothing is a re-attach.
    try t.expect(!driver.reattachedOn(&log, 1, 0));
    try t.expect(!driver.reattachedOn(&.{}, 1, 1));
    try t.expect(driver.reattachedOn(&log, 2, 1));
    const later = log ++ [_]reapi.Event{.{ .kind = .wait_execution, .op = 1, .generation = 2, .answered_done = true }};
    try t.expect(driver.reattachedOn(&later, 1, 1));
    try t.expect(driver.reattachedOn(&later, 1, 2));
    try t.expect(!driver.reattachedOn(&later, 1, 3));
}

/// A rig with the service in `mode`, and what the program that stands for buck2 made of it.
const Rigged = struct {
    rig: *driver.Rig,
    outcome: driver.Outcome,

    fn deinit(self: Rigged) void {
        self.outcome.deinit(t.allocator);
        self.rig.stop();
    }
};

fn rigged(a: Allocator, tmp: *t.TmpDir, mode: driver.Mode, variant: base.Variant) !Rigged {
    try tmp.dir.makePath("project");
    var project = try tmp.dir.openDir("project", .{});
    defer project.close();
    const rig = try driver.Rig.start(t.allocator, mode);
    errdefer rig.stop();
    try driver.writeProject(t.allocator, project, rig.port());
    var env = std.process.EnvMap.init(a);
    var script: base.Script = .{ .mode = mode, .variant = variant };
    const spec: driver.BuildSpec = .{ .argv = &.{ "buck2", "build" }, .cwd = try tmp.dir.realpathAlloc(a, "project"), .env = &env, .bound_ns = 1, .service = &rig.svc, .port = rig.port() };
    return .{ .rig = rig, .outcome = try script.scripted(t.allocator, &spec) };
}

const bound: u64 = 480 * std.time.ns_per_s;

/// The verdict is written whole into a writer of exactly its length, and into one of each shorter length it is the writer's error.
fn expectVerdictFailsAtEveryLength(a: Allocator, rig: *driver.Rig, mode: driver.Mode, outcome: driver.Outcome) !void {
    var full = std.Io.Writer.Allocating.init(a);
    _ = try driver.evaluate(t.allocator, &full.writer, &rig.svc, mode, outcome, bound);
    const text = full.written();
    const buf = try a.alloc(u8, text.len);
    for (0..text.len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, driver.evaluate(t.allocator, &w, &rig.svc, mode, outcome, bound));
    }
    var w: std.Io.Writer = .fixed(buf);
    _ = try driver.evaluate(t.allocator, &w, &rig.svc, mode, outcome, bound);
    try t.expectEqualStrings(text, w.buffered());
}

test "the verdict of a healthy run, of a killed one, and of one that failed with a channel error, is a writer's error at each length that does not fit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try rigged(a, &tmp, .healthy, .ok);
    defer r.deinit();
    try expectVerdictFailsAtEveryLength(a, r.rig, .healthy, r.outcome);
    var killed = r.outcome;
    killed.timed_out = true;
    try expectVerdictFailsAtEveryLength(a, r.rig, .healthy, killed);
    var failed = r.outcome;
    failed.term = .{ .Exited = 1 };
    failed.stderr = "RE channel error: broken pipe\n";
    try expectVerdictFailsAtEveryLength(a, r.rig, .healthy, failed);
    // A fault that was not made, though the scenario is one that makes it.
    try expectVerdictFailsAtEveryLength(a, r.rig, .reset, r.outcome);
}

test "the verdict of a run with a fault, and of a killed one, is a writer's error at each length that does not fit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try rigged(a, &tmp, .reset, .ok);
    defer r.deinit();
    try expectVerdictFailsAtEveryLength(a, r.rig, .reset, r.outcome);
    var killed = r.outcome;
    killed.timed_out = true;
    try expectVerdictFailsAtEveryLength(a, r.rig, .reset, killed);
    // A fault that was made, though the scenario is one that makes none.
    try expectVerdictFailsAtEveryLength(a, r.rig, .healthy, r.outcome);
}

test "the verdict on a service that was asked for nothing says so, and is a writer's error at each length that does not fit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rig = try driver.Rig.start(t.allocator, .healthy);
    defer rig.stop();
    const nothing: driver.Outcome = .{ .term = .{ .Exited = 0 }, .timed_out = false, .stdout = "", .stderr = "" };
    try expectVerdictFailsAtEveryLength(a, rig, .healthy, nothing);
}

test "a wait that was answered with no fault made is red for a healthy run, and for a run that was to make a fault" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rig = try driver.Rig.start(t.allocator, .healthy);
    defer rig.stop();
    var client = try kit.Client.connect(rig.port());
    defer client.close();
    const one = try base.Script.prepare(a, 'a');
    try (try client.call(a, 1, reapi.path_batch_update, one.upload)).expectStatus(0);
    const executed = try client.call(a, 3, reapi.path_execute, one.execute);
    const op = try base.operation(executed.messages[0]);
    const waited = try client.call(a, 5, reapi.path_wait_execution, try base.Script.waitFor(a, op.name));
    try waited.expectStatus(0);
    const nothing: driver.Outcome = .{ .term = .{ .Exited = 0 }, .timed_out = false, .stdout = "", .stderr = "" };
    var log = std.Io.Writer.Allocating.init(a);
    try t.expect(!try driver.evaluate(t.allocator, &log.writer, &rig.svc, .healthy, nothing, bound));
    try base.expectHas(log.written(), "driver: FAIL no fault was made and no WaitExecution was needed (0 faults, 1 waits)\n");
    var faulting = std.Io.Writer.Allocating.init(a);
    try t.expect(!try driver.evaluate(t.allocator, &faulting.writer, &rig.svc, .reset, nothing, bound));
    try base.expectHas(faulting.written(), "driver: FAIL the stand-in made the fault once (0 faults)\n");
    try base.expectHas(faulting.written(), "driver: FAIL operations/1: a WaitExecution came on a connection made after the fault and was answered done\n");
}

fn evaluateOom(a: Allocator, rig: *driver.Rig, mode: driver.Mode, outcome: driver.Outcome) !void {
    var w = std.Io.Writer.Allocating.init(a);
    defer w.deinit();
    // The writer fails only for want of memory.
    _ = driver.evaluate(a, &w.writer, &rig.svc, mode, outcome, bound) catch |e| return if (e == error.WriteFailed) error.OutOfMemory else e;
}

test "evaluate, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try rigged(a, &tmp, .reset, .ok);
    defer r.deinit();
    try t.checkAllAllocationFailures(t.allocator, evaluateOom, .{ r.rig, driver.Mode.reset, r.outcome });
}

// ---- the whole run ------------------------------------------------------------------------------------------------------------------------------

/// A program that stands for buck2 and does nothing: no output, exit status 0; `fail_kill` is for one whose `buck2 kill` cannot be run, `fail_build` for one
/// whose build cannot.
const Idle = struct {
    fail_kill: bool = false,
    fail_build: bool = false,

    fn run(ctx: ?*anyopaque, _: Allocator, spec: *const driver.BuildSpec, _: *std.Io.Writer) anyerror!driver.Outcome {
        const self: *Idle = @ptrCast(@alignCast(ctx.?));
        const killing = std.mem.eql(u8, spec.argv[1], "kill");
        if (killing and self.fail_kill) return error.NoKill;
        if (!killing and self.fail_build) return error.NoBuild;
        return .{ .term = .{ .Exited = 0 }, .timed_out = false, .stdout = &.{}, .stderr = &.{} };
    }
};

fn putPackage(tmp: *t.TmpDir) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try tmp.dir.makePath("usr/lib/buck2-contract");
    try tmp.dir.writeFile(.{ .sub_path = driver.zst_path, .data = try base.elfFrame(arena.allocator()) });
}

fn idleOptions(idle: *Idle) driver.Options {
    return .{ .window_len = 1 << 20, .min_size = 8, .build = .{ .ctx = idle, .run = Idle.run } };
}

fn runWithOom(a: Allocator) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try putPackage(&tmp);
    const root = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(root);
    var idle: Idle = .{};
    var log = std.Io.Writer.Allocating.init(t.allocator);
    defer log.deinit();
    _ = try driver.runWith(a, root, "run-1", .healthy, idleOptions(&idle), &log.writer);
}

test "runWith, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    try t.checkAllAllocationFailures(t.allocator, runWithOom, .{});
}

test "a build that cannot be run is the run's error, and a buck2 kill that cannot be run is told and the run is still judged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try putPackage(&tmp);
    const root = try tmp.dir.realpathAlloc(a, ".");
    var no_build: Idle = .{ .fail_build = true };
    var log = std.Io.Writer.Allocating.init(a);
    try t.expectError(error.NoBuild, driver.runWith(t.allocator, root, "no-build", .healthy, idleOptions(&no_build), &log.writer));
    var no_kill: Idle = .{ .fail_kill = true };
    try t.expect(!try driver.runWith(t.allocator, root, "no-kill", .healthy, idleOptions(&no_kill), &log.writer));
    try base.expectHas(log.written(), "driver: buck2 kill could not be run: NoKill\n");
    try base.expectHas(log.written(), "driver: FAIL the stand-in was asked to Execute 0 times (expected 4)\n");
}

test "a log that cannot be written to is the run's error, at the refusal of a package, at the kill, and at the verdict" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realpathAlloc(a, ".");
    var idle: Idle = .{};
    var none: [0]u8 = undefined;
    // No package: the refusal is told first, and cannot be.
    var full = failingWriter(&none);
    try t.expectError(error.WriteFailed, driver.runWith(t.allocator, root, "refused-1", .healthy, idleOptions(&idle), &full));
    // The refusal is held in the buffer, and cannot be given on.
    var room: [4096]u8 = undefined;
    var held = failingWriter(&room);
    try t.expectError(error.WriteFailed, driver.runWith(t.allocator, root, "refused-2", .healthy, idleOptions(&idle), &held));
    try putPackage(&tmp);
    // A kill that fails, told into a log with no room.
    var no_kill: Idle = .{ .fail_kill = true };
    var closed = failingWriter(&none);
    try t.expectError(error.WriteFailed, driver.runWith(t.allocator, root, "kill", .healthy, idleOptions(&no_kill), &closed));
    // The verdict is held in the buffer, and cannot be given on.
    var room2: [8192]u8 = undefined;
    var held2 = failingWriter(&room2);
    try t.expectError(error.WriteFailed, driver.runWith(t.allocator, root, "verdict", .healthy, idleOptions(&idle), &held2));
}

test "a driver run with the real program in place of the stand-in is made, and a buck2 that cannot be executed is the run's error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try putPackage(&tmp);
    const root = try tmp.dir.realpathAlloc(a, ".");
    var log = std.Io.Writer.Allocating.init(a);
    // What the package holds is a frame of bytes that begin as an executable and are not one.
    const result = driver.runWith(t.allocator, root, "real", .healthy, .{ .window_len = 1 << 20, .min_size = 8 }, &log.writer);
    try t.expect(std.meta.isError(result));
}

test "the stand-in's generation of a call that did not come through the proxy is the first" {
    const rig = try driver.Rig.start(t.allocator, .healthy);
    defer rig.stop();
    try t.expectEqual(@as(u32, 0), driver.generationOf(rig.prox, 1));
}

test "printedPaths leaves out a line that ends in a space, and one whose last word is not an absolute path" {
    const text = "root//:a /abs/one\nroot//:b relative/two\nending in a space \nno-space-at-all\n\r\nroot//:c /abs/three\r\n";
    const got = try driver.printedPaths(t.allocator, text);
    defer t.allocator.free(got);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("/abs/one", got[0]);
    try t.expectEqualStrings("/abs/three", got[1]);
}

fn printedPathsOom(a: Allocator) !void {
    const got = try driver.printedPaths(a, "root//:a /abs/one\nroot//:b /abs/two\nroot//:c /abs/three\n");
    a.free(got);
}

test "printedPaths, with an allocation that fails at any point, returns OutOfMemory and leaves nothing allocated" {
    try t.checkAllAllocationFailures(t.allocator, printedPathsOom, .{});
}

test "finish says nothing of an error it cannot write, and still gives the status" {
    var none: [0]u8 = undefined;
    var unbuffered = failingWriter(&none);
    try t.expectEqual(@as(u8, 1), driver.finish(error.WorkDirExists, &unbuffered));
    var room: [256]u8 = undefined;
    var buffered = failingWriter(&room);
    try t.expectEqual(@as(u8, 1), driver.finish(error.WorkDirExists, &buffered));
    // Something is waiting in the buffer, and cannot be given on.
    var held = failingWriter(&room);
    try held.writeAll("pending");
    try t.expectEqual(@as(u8, 0), driver.finish(true, &held));
    try t.expectEqual(@as(u8, 1), driver.finish(false, &held));
}

test "a driver executable with a root that is not there is a run that could not be made, with exit status 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const absent = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), "absent" });
    try t.expectEqual(@as(u8, 1), driver.start(.reset, absent, null));
}
