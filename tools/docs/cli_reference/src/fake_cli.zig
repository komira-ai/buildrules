// SPDX-License-Identifier: Apache-2.0
//! fake_cli: a program with helps laid out as clap prints them, for the tests of cli_reference; it is not shipped. Each command answers
//! `--help` the way one kind of real program does, good or bad:
//!
//! | words | its help |
//! |---|---|
//! | (none) | lists `remote` and clap's `help` in a `Commands:` block |
//! | `remote` | lists `add` (its description wrapped onto a second line), `list` and `help` |
//! | `remote add`, `remote list` | a help with no commands |
//! | `time` | holds the time of the run and its process id, so no two runs print the same bytes |
//! | `escape` | holds a terminal colour code |
//! | `exit2` | a help, and exit status 2 |
//! | `hex` | holds 40 hex digits (a commit) |
//! | `path` | holds an absolute path |
//! | `stderr` | a help, and a warning on stderr |
//! | `sandbox` | says what it was run with: its environment, whether its working directory is empty, whether its stdin is closed |
//! | `fence` | holds a fenced code block |
//! | `long` | ignores SIGTERM and prints one byte more than cli_reference reads |
//! | `kill` | is ended by SIGKILL |
//!
//! Any other words are refused on stderr with exit 2, as clap does, and so is a run whose last argument is not `--help`. `answer` is the
//! whole behaviour, given what `main` finds out about the run (the `Probe`); fake_cli_test.zig holds it.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What the program finds out about its run before it answers.
pub const Probe = struct {
    /// The time and the process id, as text.
    stamp: []const u8 = "",
    /// Its environment, `NAME=value` sorted by name, one space apart.
    env: []const u8 = "",
    cwd_empty: bool = true,
    stdin_closed: bool = true,
};

/// What the program prints, writes to stderr and exits with, or that it ends itself by SIGKILL.
pub const Answer = struct { stdout: []const u8 = "", stderr: []const u8 = "", code: u8 = 0, kill: bool = false, ignore_term: bool = false };

/// One byte more than cli_reference reads of a stream (reference.max_output).
pub const long_len = (1 << 20) + 1;

pub const root_help =
    \\A demo of a command-line program
    \\
    \\Usage: demo [OPTIONS] <COMMAND>
    \\
    \\Commands:
    \\  remote  Manage the remotes of the repository
    \\  help    Print this message or the help of the given subcommand(s)
    \\
    \\Options:
    \\  -v, --verbose  Print more
    \\  -h, --help     Print help
    \\
;

pub const remote_help =
    \\Manage the remotes of the repository
    \\
    \\Usage: demo remote <COMMAND>
    \\
    \\Commands:
    \\  add   Add a remote by its name and the address it is fetched from, which
    \\        may be given again to replace it
    \\  list  List the remotes [aliases: ls]
    \\  help  Print this message or the help of the given subcommand(s)
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const add_help =
    \\Add a remote by its name and the address it is fetched from
    \\
    \\Usage: demo remote add <NAME> <ADDRESS>
    \\
    \\Arguments:
    \\  <NAME>     The name of the remote
    \\  <ADDRESS>  Where it is fetched from
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

pub const list_help =
    \\List the remotes
    \\
    \\Usage: demo remote list
    \\
    \\Options:
    \\  -h, --help  Print help
    \\
;

fn is(words: []const []const u8, want: []const []const u8) bool {
    if (words.len != want.len) return false;
    for (words, want) |a, b| {
        if (!std.mem.eql(u8, a, b)) return false;
    }
    return true;
}

/// The answer to `args` (the arguments after the program's own name).
pub fn answer(alloc: Allocator, args: []const []const u8, probe: Probe) Allocator.Error!Answer {
    if (args.len == 0 or !std.mem.eql(u8, args[args.len - 1], "--help")) {
        return .{ .stderr = "error: this program only answers --help\n", .code = 2 };
    }
    const words = args[0 .. args.len - 1];
    if (is(words, &.{})) return .{ .stdout = root_help };
    if (is(words, &.{"remote"})) return .{ .stdout = remote_help };
    if (is(words, &.{ "remote", "add" })) return .{ .stdout = add_help };
    if (is(words, &.{ "remote", "list" })) return .{ .stdout = list_help };
    if (is(words, &.{"time"})) return .{ .stdout = try std.fmt.allocPrint(alloc, "Usage: demo time\n\nRun at {s}\n", .{probe.stamp}) };
    if (is(words, &.{"escape"})) return .{ .stdout = "\x1b[1mUsage:\x1b[0m demo escape\n" };
    if (is(words, &.{"exit2"})) return .{ .stdout = "Usage: demo exit2\n", .code = 2 };
    if (is(words, &.{"hex"})) return .{ .stdout = "Usage: demo hex\n\nBuilt from 0123456789abcdef0123456789abcdef01234567\n" };
    if (is(words, &.{"path"})) return .{ .stdout = "Usage: demo path [OPTIONS]\n\nOptions:\n  --config <FILE>  [default: /opt/demo/demo.toml]\n" };
    if (is(words, &.{"stderr"})) return .{ .stdout = "Usage: demo stderr\n", .stderr = "warning: stderr is deprecated\n" };
    if (is(words, &.{"sandbox"})) {
        return .{ .stdout = try std.fmt.allocPrint(alloc, "Usage: demo sandbox\n\nenv: {s}\ncwd: {s}\nstdin: {s}\n", .{
            probe.env,
            if (probe.cwd_empty) "empty" else "not empty",
            if (probe.stdin_closed) "closed" else "open",
        }) };
    }
    if (is(words, &.{"fence"})) return .{ .stdout = "Usage: demo fence\n\nExample:\n```sh\ndemo fence\n```\n" };
    if (is(words, &.{"long"})) {
        const bytes = try alloc.alloc(u8, long_len);
        @memset(bytes, 'a');
        return .{ .stdout = bytes, .ignore_term = true };
    }
    if (is(words, &.{"kill"})) return .{ .kill = true };
    return .{ .stderr = try std.fmt.allocPrint(alloc, "error: unrecognized subcommand '{s}'\n", .{words[0]}), .code = 2 };
}

fn nameBefore(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// What `main` finds out about the run. The environment is read to print it back (the `sandbox` command): this program is how the
/// tests see what cli_reference gives the programs it runs.
fn look(alloc: Allocator) !Probe {
    // First, before any file is opened: a closed stdin leaves descriptor 0 free, and the next file opened would take it.
    const rc = std.os.linux.fcntl(0, std.os.linux.F.GETFD, 0);
    const stamp = try std.fmt.allocPrint(alloc, "{d}.{d}", .{ std.time.nanoTimestamp(), std.os.linux.getpid() });
    var map = try std.process.getEnvMap(alloc);
    var pairs: std.ArrayList([]const u8) = .empty;
    var it = map.iterator();
    while (it.next()) |e| try pairs.append(alloc, try std.fmt.allocPrint(alloc, "{s}={s}", .{ e.key_ptr.*, e.value_ptr.* }));
    std.mem.sort([]const u8, pairs.items, {}, nameBefore);
    var cwd = try std.fs.cwd().openDir(".", .{ .iterate = true });
    defer cwd.close();
    var entries = cwd.iterate();
    return .{
        .stamp = stamp,
        .env = try std.mem.join(alloc, " ", pairs.items),
        .cwd_empty = (try entries.next()) == null,
        .stdin_closed = std.os.linux.E.init(rc) == .BADF,
    };
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const p = try look(alloc);
    const raw = try std.process.argsAlloc(alloc);
    const args = try alloc.alloc([]const u8, raw.len - 1);
    for (raw[1..], args) |r, *a| a.* = r;
    const got = try answer(alloc, args, p);
    if (got.kill) try std.posix.raise(std.posix.SIG.KILL);
    if (got.ignore_term) {
        const ignore = std.posix.Sigaction{ .handler = .{ .handler = std.posix.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 };
        std.posix.sigaction(std.posix.SIG.TERM, &ignore, null);
    }
    try std.fs.File.stdout().writeAll(got.stdout);
    try std.fs.File.stderr().writeAll(got.stderr);
    return got.code;
}
