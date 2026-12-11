//! proc.zig with the fixture runner of docblocks (FIXTURE_RUNNER, `exec_tools` in the BUCK file: how the build rule hands a test a
//! program, not a setting of the gate): a run's status, stdout and stderr, an empty environment, a signal, output past the bound, a
//! program that is not there, and every allocation failing.

const std = @import("std");
const proc = @import("proc.zig");
const t = std.testing;

const Fixture = struct {
    tmp: std.testing.TmpDir,
    dir: []const u8,
    runner: []const u8,

    /// A directory holding `script` as `s.txt`, for the fixture runner to run.
    fn init(a: std.mem.Allocator, script: []const u8) !Fixture {
        var tmp = std.testing.tmpDir(.{});
        try tmp.dir.writeFile(.{ .sub_path = "s.txt", .data = script });
        return .{ .tmp = tmp, .dir = try tmp.dir.realpathAlloc(a, "."), .runner = try std.process.getEnvVarOwned(a, "FIXTURE_RUNNER") };
    }

    fn run(f: *Fixture, a: std.mem.Allocator) !proc.Result {
        return proc.run(a, &.{ f.runner, "s.txt" }, f.dir);
    }
};

test "a run's status, stdout and stderr, in the directory given" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = try Fixture.init(a, "out hi\nerr oops\nexit 3\n");
    defer f.tmp.cleanup();
    const got = (try f.run(a)).ran;
    try t.expectEqual(@as(?u8, 3), got.status);
    try t.expectEqualStrings("hi\n", got.stdout);
    try t.expectEqualStrings("oops\n", got.stderr);
}

test "the environment of a run is empty" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = try Fixture.init(a, "env\n");
    defer f.tmp.cleanup();
    const got = (try f.run(a)).ran;
    try t.expectEqual(@as(?u8, 0), got.status);
    try t.expectEqualStrings("", got.stdout);
}

test "a run a signal ends has no status" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = try Fixture.init(a, "out before\nsignal 15\n");
    defer f.tmp.cleanup();
    const got = (try f.run(a)).ran;
    try t.expectEqual(@as(?u8, null), got.status);
    try t.expectEqualStrings("before\n", got.stdout);
}

test "output past the bound fails the run, and so does a program that is not there" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = try Fixture.init(a, std.fmt.comptimePrint("flood {d}\n", .{proc.max_output + 1}));
    defer f.tmp.cleanup();
    try t.expectEqualStrings("did not run to its end: StdoutStreamTooLong", (try f.run(a)).failed);
    const gone = try std.fs.path.join(a, &.{ f.dir, "no-such-program" });
    try t.expectEqualStrings("did not run to its end: FileNotFound", (try proc.run(a, &.{gone}, f.dir)).failed);
}

test "run fails cleanly on every allocation that fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f = try Fixture.init(arena.allocator(), "out hi\n");
    defer f.tmp.cleanup();
    const gone = try std.fs.path.join(arena.allocator(), &.{ f.dir, "no-such-program" });
    for ([_][]const []const u8{ &.{ f.runner, "s.txt" }, &.{gone} }) |argv| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var each = std.heap.ArenaAllocator.init(t.allocator);
            defer each.deinit();
            var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = n });
            if (proc.run(failing.allocator(), argv, f.dir)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
