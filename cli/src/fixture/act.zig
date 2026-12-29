//! act: the program the sandbox bridge's tests (cli/src/sandbox_bridge_test.zig, sandbox_bridge_more_test.zig,
//! sandbox_bridge_fail_test.zig and sandbox_bridge_writable_test.zig, over sandbox_bridge_kit_test.zig) run inside the sandbox, and the child the local host's tests
//! (cli/src/local_host_test.zig) and the context's (cli/src/ctx_test.zig, a child a signal ends) start, in place of a shell and the
//! system's utilities. It does what its command line says and prints nothing of its own: the tests hold the files it writes and the status
//! it ends with to what the bridge must give. It is built static, so the sandbox needs nothing but it. It decides nothing.
//!
//! usage: act COMMAND [ARG...] [+ COMMAND [ARG...]]...   the commands in order; the first that fails ends the program with exit 1 and its
//!        error's name on stderr. A COMMAND is one of:
//!
//!        copy FROM TO          writes the bytes of the file FROM (a link followed) to the new file TO
//!        write PATH TEXT       writes TEXT to the new file PATH
//!        mkdir PATH            makes the directory PATH
//!        symlink TEXT PATH     makes the link PATH with the text TEXT
//!        chmod PATH OCTAL      sets the permissions of PATH
//!        cat PATH              writes the bytes of the file PATH to stdout
//!        ls PATH               writes the names in the directory PATH to stdout, one a line, sorted
//!        env                   writes the environment to stdout, one variable a line
//!        cwd                   writes the working directory to stdout
//!        echo OUT ERR CODE     writes OUT to stdout and ERR to stderr, and ends with exit CODE
//!        fill FD N             writes N zero bytes to the file descriptor FD (1 stdout, 2 stderr)
//!        exec NAME ARG...      becomes the program NAME, found through PATH, with ARG...: the last command, as nothing runs after it
//!        kill                  ends the program with SIGKILL
//!        hang                  waits for ever, on a pipe nothing writes to

const std = @import("std");
const builtin = @import("builtin");

pub fn main() u8 {
    const argv = std.os.argv;
    var start: usize = 1;
    while (start < argv.len) {
        var end = start;
        while (end < argv.len and !std.mem.eql(u8, std.mem.span(argv[end]), "+")) end += 1;
        const args = argv[start..end];
        run(args) catch |e| {
            stderr(@errorName(e));
            return 1;
        };
        start = end + 1;
    }
    return 0;
}

fn arg(args: []const [*:0]u8, i: usize) []const u8 {
    return if (i < args.len) std.mem.span(args[i]) else "";
}

fn stderr(text: []const u8) void {
    _ = std.posix.write(2, text) catch {};
}

fn stdout(text: []const u8) void {
    _ = std.posix.write(1, text) catch {};
}

fn run(args: []const [*:0]u8) !void {
    const cmd = arg(args, 0);
    var buf: [1 << 16]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const a = fba.allocator();
    const cwd = std.fs.cwd();
    if (std.mem.eql(u8, cmd, "copy")) {
        const bytes = try cwd.readFileAlloc(a, arg(args, 1), buf.len);
        try cwd.writeFile(.{ .sub_path = arg(args, 2), .data = bytes, .flags = .{ .exclusive = true } });
    } else if (std.mem.eql(u8, cmd, "write")) {
        try cwd.writeFile(.{ .sub_path = arg(args, 1), .data = arg(args, 2), .flags = .{ .exclusive = true } });
    } else if (std.mem.eql(u8, cmd, "mkdir")) {
        try cwd.makeDir(arg(args, 1));
    } else if (std.mem.eql(u8, cmd, "symlink")) {
        try cwd.symLink(arg(args, 1), arg(args, 2), .{});
    } else if (std.mem.eql(u8, cmd, "chmod")) {
        const mode = try std.fmt.parseInt(std.posix.mode_t, arg(args, 2), 8);
        try std.posix.fchmodat(std.posix.AT.FDCWD, arg(args, 1), mode, 0);
    } else if (std.mem.eql(u8, cmd, "cat")) {
        stdout(try cwd.readFileAlloc(a, arg(args, 1), buf.len));
    } else if (std.mem.eql(u8, cmd, "ls")) {
        var dir = try cwd.openDir(arg(args, 1), .{ .iterate = true });
        defer dir.close();
        var names: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
        std.mem.sort([]const u8, names.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        for (names.items) |n| {
            stdout(n);
            stdout("\n");
        }
    } else if (std.mem.eql(u8, cmd, "env")) {
        for (std.os.environ) |v| {
            stdout(std.mem.span(v));
            stdout("\n");
        }
    } else if (std.mem.eql(u8, cmd, "cwd")) {
        var path: [std.fs.max_path_bytes]u8 = undefined;
        stdout(try std.process.getCwd(&path));
        stdout("\n");
    } else if (std.mem.eql(u8, cmd, "echo")) {
        stdout(arg(args, 1));
        stderr(arg(args, 2));
        std.process.exit(try std.fmt.parseInt(u8, arg(args, 3), 10));
    } else if (std.mem.eql(u8, cmd, "fill")) {
        const fd = try std.fmt.parseInt(std.posix.fd_t, arg(args, 1), 10);
        var left = try std.fmt.parseInt(usize, arg(args, 2), 10);
        const zeros = [_]u8{0} ** 4096;
        while (left > 0) {
            const n = try std.posix.write(fd, zeros[0..@min(left, zeros.len)]);
            left -= n;
        }
    } else if (std.mem.eql(u8, cmd, "exec")) {
        const list = try a.alloc([]const u8, args.len - 1);
        for (args[1..], list) |s, *p| p.* = std.mem.span(s);
        if (list.len == 0) return error.UnknownCommand;
        return std.process.execv(a, list);
    } else if (std.mem.eql(u8, cmd, "kill")) {
        try std.posix.kill(if (builtin.os.tag == .linux) std.os.linux.getpid() else std.c.getpid(), std.posix.SIG.KILL);
    } else if (std.mem.eql(u8, cmd, "hang")) {
        const fds = try std.posix.pipe();
        var byte: [1]u8 = undefined;
        _ = try std.posix.read(fds[0], &byte);
    } else return error.UnknownCommand;
}
