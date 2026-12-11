// SPDX-License-Identifier: Apache-2.0
//! fake_child: the command a call of protomcp's tests runs in place of a repository's command line; it is not shipped. Its first word
//! (the test's `--call-arg`) says what it does; the words after it are the rest of the command line protomcp built.
//!
//! | words | what it does |
//! |---|---|
//! | `echo ...` | reads its stdin to the end and prints what it was given as one JSON object (`said`), exit 0 |
//! | `print TEXT ...` | prints TEXT, exit 0 |
//! | `exit N ...` | exits with status N at once, without reading its stdin |
//! | `flood ...` | prints `x` without end |
//! | `hang FD ...` | writes `started` and a newline to the file descriptor FD, then sleeps without end (SIGTERM ends it) |
//! | `shut FD ...` | closes its stdout, then does what `hang FD` does |
//! | `fill FD ...` | reads nothing of its stdin and waits until the pipe is full (the bytes in it reach the pipe's size), then does what `hang FD` does |
//! | `stubborn FD ...` | the same, but SIGTERM does not end it: each one writes `TERM` and a newline to FD |
//! | `leave FD ...` | starts a `hang FD` of its own that keeps its stdout, prints `{}` and exits 0 |
//! | `signal ...` | ends itself with SIGKILL |
//!
//! A word it does not know is exit 100, so a test that builds the wrong command line does not pass by chance.

const std = @import("std");
const posix = std.posix;
const Allocator = std.mem.Allocator;

/// What `echo` prints: the words after its own (`argv` without the program and `echo`), its stdin as a string, and its environment as
/// `NAME=value` strings sorted, one JSON object on one line.
pub fn said(a: Allocator, words: []const []const u8, stdin: []const u8, env: *const std.process.EnvMap) Allocator.Error![]const u8 {
    var pairs: std.ArrayList([]const u8) = .empty;
    var it = env.iterator();
    while (it.next()) |e| try pairs.append(a, try std.fmt.allocPrint(a, "{s}={s}", .{ e.key_ptr.*, e.value_ptr.* }));
    std.mem.sort([]const u8, pairs.items, {}, lessThan);
    return std.fmt.allocPrint(a, "{f}\n", .{std.json.fmt(.{ .argv = words, .stdin = stdin, .env = pairs.items }, .{})});
}

fn lessThan(_: void, p: []const u8, q: []const u8) bool {
    return std.mem.lessThan(u8, p, q);
}

/// The file descriptor a word names, or null.
pub fn fd(word: []const u8) ?posix.fd_t {
    return std.fmt.parseInt(posix.fd_t, word, 10) catch null;
}

var term_fd: posix.fd_t = -1;

fn onTerm(_: i32) callconv(.c) void {
    _ = posix.system.write(term_fd, "TERM\n", 5);
}

fn started(to: posix.fd_t) void {
    _ = posix.write(to, "started\n") catch {};
}

/// Waits, reading nothing, until the pipe `pipe` holds as many bytes as it can (Linux: `F_GETPIPE_SZ`, `FIONREAD`).
fn waitFull(pipe: posix.fd_t) !void {
    const linux = std.os.linux;
    const get_pipe_size = 1032; // F_GETPIPE_SZ
    const size = try posix.fcntl(pipe, get_pipe_size, 0);
    while (true) {
        var held: c_int = 0;
        if (linux.E.init(linux.ioctl(pipe, linux.T.FIONREAD, @intFromPtr(&held))) != .SUCCESS) return error.Unexpected;
        if (held >= size) return;
        std.Thread.sleep(std.time.ns_per_ms);
    }
}

fn sleepForever() noreturn {
    while (true) std.Thread.sleep(std.time.ns_per_s);
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 101;
    if (argv.len < 2) return 100;
    const mode = argv[1];
    const rest = argv[2..];
    const out = std.fs.File.stdout();
    if (std.mem.eql(u8, mode, "echo")) {
        const stdin = std.fs.File.stdin().readToEndAlloc(a, 1 << 20) catch return 101;
        var env = std.process.getEnvMap(a) catch return 101;
        const words = a.alloc([]const u8, rest.len) catch return 101;
        for (rest, words) |r, *w| w.* = r;
        out.writeAll(said(a, words, stdin, &env) catch return 101) catch return 101;
        return 0;
    }
    if (std.mem.eql(u8, mode, "print") and rest.len > 0) {
        out.writeAll(rest[0]) catch return 101;
        return 0;
    }
    if (std.mem.eql(u8, mode, "exit") and rest.len > 0) return std.fmt.parseInt(u8, rest[0], 10) catch 100;
    if (std.mem.eql(u8, mode, "flood")) {
        const block = [_]u8{'x'} ** 4096;
        while (true) out.writeAll(&block) catch return 0;
    }
    if (std.mem.eql(u8, mode, "signal")) {
        posix.raise(posix.SIG.KILL) catch return 101;
        return 101;
    }
    const to = (if (rest.len > 0) fd(rest[0]) else null) orelse return 100;
    if (std.mem.eql(u8, mode, "hang")) {
        started(to);
        sleepForever();
    }
    if (std.mem.eql(u8, mode, "shut")) {
        posix.close(posix.STDOUT_FILENO);
        started(to);
        sleepForever();
    }
    if (std.mem.eql(u8, mode, "fill")) {
        waitFull(posix.STDIN_FILENO) catch return 101;
        started(to);
        sleepForever();
    }
    if (std.mem.eql(u8, mode, "stubborn")) {
        term_fd = to;
        const act: posix.Sigaction = .{ .handler = .{ .handler = onTerm }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(posix.SIG.TERM, &act, null);
        started(to);
        sleepForever();
    }
    if (std.mem.eql(u8, mode, "leave")) {
        const self = std.fs.selfExePathAlloc(a) catch return 101;
        var child = std.process.Child.init(&.{ self, "hang", rest[0] }, a);
        child.stdin_behavior = .Ignore;
        child.spawn() catch return 101;
        out.writeAll("{}\n") catch return 101;
        return 0;
    }
    return 100;
}
