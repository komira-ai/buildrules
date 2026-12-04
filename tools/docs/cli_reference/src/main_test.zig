// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/cli_reference:cli_reference_driver: the built program end to end, as the build runs it, against the built fake_cli:
//! discovery writes the page of testdata/discovered.page (written by hand) and exits 0 with nothing printed; a refused help is exit 1, its
//! line printed and no page; bad usage is exit 2 with the usage.
//!
//! The programs are the environment variables CLI_REFERENCE and FAKE_CLI of the test action (`exec_tools` in the BUCK file), and the
//! writable directory is BUILDRULES_TEST_WORK (set by the launcher, rules/zig/zig_launch.zig): that is how the build rule hands a test its
//! inputs (`zig_test` runs the test binary with no arguments of its own), not settings of the tool, which reads no environment variable.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

/// cli_reference run with `args` in the directory `cwd`.
fn cliReference(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const tool = try std.process.getEnvVarOwned(a, "CLI_REFERENCE");
    const argv = try std.mem.concat(a, []const u8, &.{ &.{tool}, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

/// A new directory under the test's writable one.
fn workDir(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    const dir = try std.fs.path.join(a, &.{ work, name });
    try std.fs.cwd().makeDir(dir);
    return dir;
}

test "discovery writes the page of the fake's commands and exits 0 with nothing printed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try workDir(a, "discover");
    const fake = try std.process.getEnvVarOwned(a, "FAKE_CLI");
    const got = try cliReference(a, dir, &.{ "--exe", fake, "--name", "demo", "--scratch", "runs", "--out", "cli.md" });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try t.expectEqualStrings(@embedFile("testdata/discovered.page"), try d.readFileAlloc(a, "cli.md", 1 << 20));
}

test "a refused help is exit 1 with its line, and no page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try workDir(a, "refused");
    const fake = try std.process.getEnvVarOwned(a, "FAKE_CLI");
    const got = try cliReference(a, dir, &.{ "--exe", fake, "--name", "demo", "--scratch", "runs", "--out", "cli.md", "--command", "time" });
    try t.expectEqualStrings("demo time --help: help-differs: the second run printed other bytes than the first, from line 3\n", got.stdout);
    try t.expectEqual(@as(u8, 1), got.code);
    var d = try std.fs.cwd().openDir(dir, .{});
    defer d.close();
    try t.expectError(error.FileNotFound, d.access("cli.md", .{}));
}

test "bad usage is exit 2 with the usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try workDir(a, "usage");
    const got = try cliReference(a, dir, &.{ "--bogus", "x" });
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("cli_reference: unknown flag --bogus\n" ++
        "usage: cli_reference --exe FILE --name NAME --scratch DIR --out FILE [--command WORDS]...\n", got.stdout);
}
