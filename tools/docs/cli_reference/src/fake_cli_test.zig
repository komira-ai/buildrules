// SPDX-License-Identifier: Apache-2.0
//! fake_cli.zig: the answer of each command of the table in its header, given a probe written here; a run without `--help` last and a
//! command it does not have, refused as clap does; and allocations that fail.

const std = @import("std");
const fake = @import("fake_cli.zig");
const t = std.testing;

fn answer(a: std.mem.Allocator, args: []const []const u8) !fake.Answer {
    return fake.answer(a, args, .{ .stamp = "12.34", .env = "LC_ALL=C NO_COLOR=1", .cwd_empty = false, .stdin_closed = false });
}

test "the helps of the program and its commands" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(fake.root_help, (try answer(a, &.{"--help"})).stdout);
    try t.expectEqualStrings(fake.remote_help, (try answer(a, &.{ "remote", "--help" })).stdout);
    try t.expectEqualStrings(fake.add_help, (try answer(a, &.{ "remote", "add", "--help" })).stdout);
    try t.expectEqualStrings(fake.list_help, (try answer(a, &.{ "remote", "list", "--help" })).stdout);
    try t.expectEqualStrings("Usage: demo time\n\nRun at 12.34\n", (try answer(a, &.{ "time", "--help" })).stdout);
    try t.expectEqualStrings("\x1b[1mUsage:\x1b[0m demo escape\n", (try answer(a, &.{ "escape", "--help" })).stdout);
    const exit2 = try answer(a, &.{ "exit2", "--help" });
    try t.expectEqual(@as(u8, 2), exit2.code);
    try t.expectEqualStrings("Usage: demo exit2\n", exit2.stdout);
    try t.expect(std.mem.endsWith(u8, (try answer(a, &.{ "hex", "--help" })).stdout, " 0123456789abcdef0123456789abcdef01234567\n"));
    try t.expect(std.mem.endsWith(u8, (try answer(a, &.{ "path", "--help" })).stdout, "[default: /opt/demo/demo.toml]\n"));
    const stderr = try answer(a, &.{ "stderr", "--help" });
    try t.expectEqualStrings("warning: stderr is deprecated\n", stderr.stderr);
    try t.expectEqual(@as(u8, 0), stderr.code);
    try t.expectEqualStrings("Usage: demo sandbox\n\nenv: LC_ALL=C NO_COLOR=1\ncwd: not empty\nstdin: open\n", (try answer(a, &.{ "sandbox", "--help" })).stdout);
    const sandboxed = try fake.answer(a, &.{ "sandbox", "--help" }, .{});
    try t.expectEqualStrings("Usage: demo sandbox\n\nenv: \ncwd: empty\nstdin: closed\n", sandboxed.stdout);
    try t.expect(std.mem.indexOf(u8, (try answer(a, &.{ "fence", "--help" })).stdout, "\n```sh\n") != null);
    const long = try answer(a, &.{ "long", "--help" });
    try t.expectEqual(fake.long_len, long.stdout.len);
    try t.expect(long.ignore_term);
    try t.expect((try answer(a, &.{ "kill", "--help" })).kill);
}

test "a run without --help last, and a command it does not have, are refused on stderr with exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try answer(a, &.{});
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expectEqualStrings("error: this program only answers --help\n", none.stderr);
    try t.expectEqual(@as(u8, 2), (try answer(a, &.{ "--help", "remote" })).code);
    const nope = try answer(a, &.{ "nope", "x", "--help" });
    try t.expectEqual(@as(u8, 2), nope.code);
    try t.expectEqualStrings("", nope.stdout);
    try t.expectEqualStrings("error: unrecognized subcommand 'nope'\n", nope.stderr);
}

test "every allocation that fails is returned as OutOfMemory" {
    const runs = [_][]const []const u8{ &.{ "time", "--help" }, &.{ "sandbox", "--help" }, &.{ "long", "--help" }, &.{ "nope", "--help" } };
    for (runs) |args| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
            if (answer(failing.allocator(), args)) |_| break else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
