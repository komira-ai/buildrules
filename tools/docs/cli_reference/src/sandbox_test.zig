// SPDX-License-Identifier: Apache-2.0
//! sandbox.zig against fake_cli run as a process (the environment variable FAKE_CLI of the test action, as in cli_test.zig): the
//! environment, the working directory and the stdin a run gets; a new directory per run, numbered from 1; how a run ends (an exit status,
//! a signal, output past the bound); and a run that cannot start, with why.

const std = @import("std");
const reference = @import("reference.zig");
const sandbox = @import("sandbox.zig");
const t = std.testing;

const Box = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    box: sandbox.Sandbox,

    fn init(self: *Box) !void {
        self.arena = std.heap.ArenaAllocator.init(t.allocator);
        self.tmp = t.tmpDir(.{});
        const fake = try std.process.getEnvVarOwned(self.arena.allocator(), "FAKE_CLI");
        self.box = .{ .exe = fake, .scratch = self.tmp.dir };
    }

    fn deinit(self: *Box) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }

    fn run(self: *Box, words: []const []const u8) !reference.Ran {
        return self.box.run(self.arena.allocator(), words);
    }
};

test "a run gets LC_ALL=C and NO_COLOR=1 alone, an empty directory of its own, and a closed stdin" {
    var b: Box = undefined;
    try b.init();
    defer b.deinit();
    const got = try b.run(&.{"sandbox"});
    try t.expectEqual(reference.End.exited, got.end);
    try t.expectEqual(@as(u32, 0), got.status);
    try t.expectEqualStrings("Usage: demo sandbox\n\nenv: LC_ALL=C NO_COLOR=1\ncwd: empty\nstdin: closed\n", got.stdout);
    try t.expectEqualStrings("", got.stderr);
}

test "each run is made a new directory, numbered from 1, and the words come before --help" {
    var b: Box = undefined;
    try b.init();
    defer b.deinit();
    const first = try b.run(&.{ "remote", "list" });
    try t.expectEqualStrings("List the remotes\n", first.stdout[0..17]);
    const second = try b.run(&.{"nope"});
    try t.expectEqual(reference.End.exited, second.end);
    try t.expectEqual(@as(u32, 2), second.status);
    try t.expectEqualStrings("error: unrecognized subcommand 'nope'\n", second.stderr);
    try t.expectEqual(@as(usize, 2), b.box.runs);
    try b.tmp.dir.access("1", .{});
    try b.tmp.dir.access("2", .{});
    try t.expectError(error.FileNotFound, b.tmp.dir.access("3", .{}));
}

test "a run ended by a signal gives its number, and one past the bound (a program that ignores SIGTERM) is too_long with nothing kept" {
    var b: Box = undefined;
    try b.init();
    defer b.deinit();
    const killed = try b.run(&.{"kill"});
    try t.expectEqual(reference.End.signal, killed.end);
    try t.expectEqual(@as(u32, 9), killed.status);
    const long = try b.run(&.{"long"});
    try t.expectEqual(reference.End.too_long, long.end);
    try t.expectEqualStrings("", long.stdout);
}

test "a run that cannot start is CannotRun, and why is kept" {
    var b: Box = undefined;
    try b.init();
    defer b.deinit();
    // A file that is not a program.
    try b.tmp.dir.writeFile(.{ .sub_path = "plain", .data = "text\n" });
    b.box.exe = try b.tmp.dir.realpathAlloc(b.arena.allocator(), "plain");
    try t.expectError(error.CannotRun, b.run(&.{}));
    try t.expectEqualStrings("AccessDenied", b.box.why);
    // The directory of the next run is there already.
    try b.tmp.dir.makeDir("2");
    try t.expectError(error.CannotRun, b.run(&.{}));
    try t.expectEqualStrings("PathAlreadyExists", b.box.why);
}

test "every allocation that fails is returned as OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var b: Box = undefined;
        try b.init();
        defer b.deinit();
        var failing = t.FailingAllocator.init(b.arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (b.box.run(failing.allocator(), &.{ "remote", "add" })) |got| {
            try t.expectEqual(reference.End.exited, got.end);
            break;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
