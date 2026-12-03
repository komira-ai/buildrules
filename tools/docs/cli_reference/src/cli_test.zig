// SPDX-License-Identifier: Apache-2.0
//! cli.zig against fake_cli (fake_cli.zig), run as a process in the sandbox: fake_prints_time_fails_double_run,
//! fake_prints_escape_fails, fake_exit_2_fails, fake_prints_40_hex_fails, fake_prints_path_fails, stderr_nonempty_fails,
//! explicit_command_list_overrides_discover, discover_writes_the_page (the page of the fake's commands against testdata/discovered.page,
//! written by hand, and each help run twice), the flag grammar and its refusals, a program that cannot be found or run, a scratch
//! directory or page that cannot be made, and every allocation failing.
//!
//! The fake is the environment variable FAKE_CLI of the test action (`exec_tools` in the BUCK file): an absolute path. That variable is
//! how the build rule hands a test a built program (rules/zig/zig.bzl), not a setting of cli_reference, which reads no environment
//! variable.

const std = @import("std");
const cli = @import("cli.zig");
const t = std.testing;

const usage_line = "usage: cli_reference --exe FILE --name NAME --scratch DIR --out FILE [--command WORDS]...\n";

/// `cli_reference --exe <fake> --name demo --scratch s --out out.md <args>` in `dir`.
fn reference(a: std.mem.Allocator, dir: std.fs.Dir, args: []const []const u8) !cli.Outcome {
    const fake = try std.process.getEnvVarOwned(a, "FAKE_CLI");
    const head: []const []const u8 = &.{ "cli_reference", "--exe", fake, "--name", "demo", "--scratch", "s", "--out", "out.md" };
    return cli.run(a, dir, try std.mem.concat(a, []const u8, &.{ head, args }));
}

/// The fake's command `words` refused with `want` printed, exit 1, and no page written.
fn refusedHelp(words: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try reference(arena.allocator(), tmp.dir, &.{ "--command", words });
    try t.expectEqualStrings(want, got.stdout);
    try t.expectEqual(@as(u8, 1), got.code);
    try t.expectError(error.FileNotFound, tmp.dir.access("out.md", .{}));
}

test "fake_prints_time_fails_double_run" {
    try refusedHelp("time", "demo time --help: help-differs: the second run printed other bytes than the first, from line 3\n");
}

test "fake_prints_escape_fails" {
    try refusedHelp("escape", "demo escape --help: help-escape: line 1, column 1: an escape byte (a colour or a cursor move of a terminal)\n");
}

test "fake_exit_2_fails" {
    try refusedHelp("exit2", "demo exit2 --help: help-exit: exited 2; a help exits 0\n");
}

test "fake_prints_40_hex_fails" {
    try refusedHelp("hex", "demo hex --help: help-hex: line 3, column 12: 40 hex digits or more (a commit or a hash)\n");
}

test "fake_prints_path_fails" {
    try refusedHelp("path", "demo path --help: help-path: line 4, column 30: an absolute path\n");
}

test "stderr_nonempty_fails" {
    try refusedHelp("stderr", "demo stderr --help: help-stderr: wrote 30 bytes to stderr; a help writes only to stdout\n");
}

test "a help past the bound, a help ended by a signal and a command the program does not have are refused" {
    try refusedHelp("long", "demo long --help: help-long: printed more than 1048576 bytes to stdout or stderr\n");
    try refusedHelp("kill", "demo kill --help: help-exit: was ended by signal 9; a help exits 0\ndemo kill --help: help-empty: printed nothing\n");
    try refusedHelp("nope", "demo nope --help: help-exit: exited 2; a help exits 0\n" ++
        "demo nope --help: help-stderr: wrote 38 bytes to stderr; a help writes only to stdout\n" ++
        "demo nope --help: help-empty: printed nothing\n");
}

test "discover_writes_the_page: the fake's commands found from its help, each help run twice in a directory of its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try reference(a, tmp.dir, &.{});
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings(@embedFile("testdata/discovered.page"), try tmp.dir.readFileAlloc(a, "out.md", 1 << 20));
    // Four commands, two runs each: the directories 1 to 8, and no ninth.
    try tmp.dir.access("s/8", .{});
    try t.expectError(error.FileNotFound, tmp.dir.access("s/9", .{}));
}

test "explicit_command_list_overrides_discover" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // The program's own help lists `remote`, and discovery would run it and its commands; the list runs only these two, in this order.
    const got = try reference(a, tmp.dir, &.{ "--command", "remote list", "--command=" });
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
    try t.expectEqualStrings(@embedFile("testdata/explicit.page"), try tmp.dir.readFileAlloc(a, "out.md", 1 << 20));
    try tmp.dir.access("s/4", .{});
    try t.expectError(error.FileNotFound, tmp.dir.access("s/5", .{}));
}

test "the sandbox: an environment of LC_ALL and NO_COLOR alone, an empty working directory, a closed stdin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const got = try reference(a, tmp.dir, &.{ "--command", "sandbox" });
    try t.expectEqual(@as(u8, 0), got.code);
    const page = try tmp.dir.readFileAlloc(a, "out.md", 1 << 20);
    try t.expect(std.mem.endsWith(u8, page, "```text\nUsage: demo sandbox\n\nenv: LC_ALL=C NO_COLOR=1\ncwd: empty\nstdin: closed\n```\n"));
}

/// `args` (after the program's name) refused with exit 2 and `want` printed; and with the n-th allocation failing, for every n until the
/// run ends, each failure returned as `error.OutOfMemory` and the run that ends exit 2.
fn refusedRun(dir: std.fs.Dir, args: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.mem.concat(a, []const u8, &.{ &.{"cli_reference"}, args });
    const got = try cli.run(a, dir, argv);
    try t.expectEqualStrings(want, got.stdout);
    try t.expectEqual(@as(u8, 2), got.code);
    var n: usize = 0;
    while (true) : (n += 1) {
        var round = std.heap.ArenaAllocator.init(t.allocator);
        defer round.deinit();
        var failing = t.FailingAllocator.init(round.allocator(), .{ .fail_index = n, .resize_fail_index = 0 });
        if (cli.run(failing.allocator(), dir, argv)) |again| {
            try t.expectEqual(@as(u8, 2), again.code);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "the flag grammar: each refusal is exit 2 with its reason and the usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const cases = [_]struct { args: []const []const u8, why: []const u8 }{
        .{ .args = &.{}, .why = "--exe is required" },
        .{ .args = &.{ "--exe", "x" }, .why = "--name is required" },
        .{ .args = &.{ "--exe", "x", "--name", "demo" }, .why = "--scratch is required" },
        .{ .args = &.{ "--exe", "x", "--name", "demo", "--scratch", "s" }, .why = "--out is required" },
        .{ .args = &.{ "--exe", "x", "--exe=y" }, .why = "--exe given twice" },
        .{ .args = &.{"--exe="}, .why = "--exe is empty" },
        .{ .args = &.{ "--name", "" }, .why = "--name is empty" },
        .{ .args = &.{"--out"}, .why = "--out needs a value" },
        .{ .args = &.{ "--bogus", "x" }, .why = "unknown flag --bogus" },
        .{ .args = &.{ "build", "x" }, .why = "unknown flag build" },
        .{ .args = &.{ "--command", "a", "--command=a" }, .why = "--command \"a\" given twice" },
        .{ .args = &.{ "--command", "a  b" }, .why = "--command \"a  b\" is not words of letters, digits, - and _ one space apart" },
        .{ .args = &.{ "--command", " a" }, .why = "--command \" a\" is not words of letters, digits, - and _ one space apart" },
        .{ .args = &.{ "--command", "a/b" }, .why = "--command \"a/b\" is not words of letters, digits, - and _ one space apart" },
        .{ .args = &.{ "--exe", "x", "--name", "-demo", "--scratch", "s", "--out", "o" }, .why = "--name -demo is not 1 to 64 letters, digits, - and _" },
    };
    for (cases) |c| try refusedRun(tmp.dir, c.args, try std.fmt.allocPrint(arena.allocator(), "cli_reference: {s}\n{s}", .{ c.why, usage_line }));
}

test "a program that cannot be found or run, a scratch directory that cannot be made, a page that cannot be written: exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const d = tmp.dir;
    const fake = try std.process.getEnvVarOwned(a, "FAKE_CLI");
    try d.writeFile(.{ .sub_path = "plain", .data = "not a program\n" });
    try refusedRun(d, &.{ "--exe", "missing", "--name", "demo", "--scratch", "s1", "--out", "o" }, "cli_reference: cannot find --exe missing: FileNotFound\n");
    try refusedRun(d, &.{ "--exe", "plain", "--name", "demo", "--scratch", "s2", "--out", "o" }, "cli_reference: cannot run plain: AccessDenied\n");
    try refusedRun(d, &.{ "--exe", fake, "--name", "demo", "--scratch", "plain", "--out", "o" }, "cli_reference: cannot make --scratch plain: NotDir\n");
    try refusedRun(d, &.{ "--exe", fake, "--name", "demo", "--scratch", "s3", "--out", "no/o.md", "--command=" }, "cli_reference: cannot write --out no/o.md: FileNotFound\n");
    // A run's directory is made new; one already there is not used.
    try d.makePath("s4/1");
    const why = try std.fmt.allocPrint(a, "cli_reference: cannot run {s}: PathAlreadyExists\n", .{fake});
    try refusedRun(d, &.{ "--exe", fake, "--name", "demo", "--scratch", "s4", "--out", "o" }, why);
    try t.expectError(error.FileNotFound, d.access("o", .{}));
}

/// `args` with the n-th allocation failing, for every n until the run ends: each failure is returned as `error.OutOfMemory`, and the run
/// that ends exits `code`. Each round gets a scratch directory of its own.
fn everyAllocationFails(args: []const []const u8, code: u8) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const fake = try std.process.getEnvVarOwned(a, "FAKE_CLI");
        const scratch = try std.fmt.allocPrint(a, "s{d}", .{n});
        const head: []const []const u8 = &.{ "cli_reference", "--exe", fake, "--name", "demo", "--scratch", scratch, "--out", "out.md" };
        const argv = try std.mem.concat(a, []const u8, &.{ head, args });
        var failing = t.FailingAllocator.init(a, .{ .fail_index = n, .resize_fail_index = 0 });
        if (cli.run(failing.allocator(), tmp.dir, argv)) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    try everyAllocationFails(&.{ "--command", "remote add", "--command", "exit2" }, 1);
    try everyAllocationFails(&.{ "--command", "a b", "--command", "a b" }, 2);
}
