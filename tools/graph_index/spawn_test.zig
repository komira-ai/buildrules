//! The real runner (spawn.zig): a program is started in the working directory of the test with an empty stdin, its stdout, stderr and exit status are
//! read back, and a program that cannot be started is said not to have been, with the reason. The programs are the toolbox (`TOOLBOX`, from `env_tools`).

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const spawn = @import("spawn.zig");

fn toolbox(c: *kit.Case) ![]const u8 {
    const v = std.process.getEnvVarOwned(c.a(), "TOOLBOX") catch {
        std.debug.print("the test target does not pass TOOLBOX (env_tools), so the programs the cases start are missing\n", .{});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(c.a(), v);
}

fn ended(o: spawn.Outcome) !spawn.Ended {
    return switch (o) {
        .ended => |e| e,
        .not_started => |reason| {
            std.debug.print("the program was not started: {s}\n", .{reason});
            return error.NotStarted;
        },
    };
}

test "a program's stdout and exit status 0 are read back" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try ended(try spawn.system.run(c.a(), &.{ try toolbox(&c), "echo", "read x" }));
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("read x\n", r.stdout);
    try t.expectEqualStrings("", r.stderr);
}

test "a program's exit status and stderr are read back" {
    var c = kit.Case.init();
    defer c.deinit();
    const failed = try ended(try spawn.system.run(c.a(), &.{ try toolbox(&c), "false" }));
    try t.expectEqual(@as(u8, 1), failed.status);
    try t.expectEqualStrings("", failed.stdout);
    const noisy = try ended(try spawn.system.run(c.a(), &.{ try toolbox(&c), "cat", "no/such/file" }));
    try t.expectEqual(@as(u8, 1), noisy.status);
    try t.expect(noisy.stderr.len > 0);
}

test "a program that cannot be started is not started, with the reason" {
    var c = kit.Case.init();
    defer c.deinit();
    switch (try spawn.system.run(c.a(), &.{"/no/such/program"})) {
        .not_started => |reason| try t.expectEqualStrings("FileNotFound", reason),
        .ended => return error.Started,
    }
    try c.put("plain", "not a program");
    const plain = try c.tmp.dir.realpathAlloc(c.a(), "plain");
    switch (try spawn.system.run(c.a(), &.{plain})) {
        .not_started => |reason| try t.expectEqualStrings("AccessDenied", reason),
        .ended => return error.Started,
    }
}

test "an allocation that fails while starting a program is out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, spawn.system.run(failing.allocator(), &.{ try toolbox(&c), "true" }));
}

test "the exit status of a child that was killed by a signal is 128 and the signal, and any other end is 255" {
    try t.expectEqual(@as(u8, 0), spawn.statusOf(.{ .Exited = 0 }));
    try t.expectEqual(@as(u8, 42), spawn.statusOf(.{ .Exited = 42 }));
    try t.expectEqual(@as(u8, 137), spawn.statusOf(.{ .Signal = 9 }));
    try t.expectEqual(@as(u8, 139), spawn.statusOf(.{ .Signal = 11 }));
    try t.expectEqual(@as(u8, 255), spawn.statusOf(.{ .Stopped = 19 }));
    try t.expectEqual(@as(u8, 255), spawn.statusOf(.{ .Unknown = 5 }));
}
