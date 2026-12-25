//! npm_run's entry point: it hands its arguments, TMPDIR (the scratch directory the sandbox makes for each run) and its working
//! directory to `run.main` (run.zig), and exits with what that gives. An error of the operating system is one line on stderr and exit 1.
const std = @import("std");
const run = @import("run.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [4096]u8 = undefined;
    var stderr = std.fs.File.stderr().writer(&buf);
    const w = &stderr.interface;
    defer w.flush() catch {};
    const code = go(a, w) catch |e| blk: {
        w.print("npm_run: {s}\n", .{@errorName(e)}) catch {};
        break :blk 1;
    };
    return code;
}

fn go(a: std.mem.Allocator, w: *std.Io.Writer) !u8 {
    const given = try std.process.argsAlloc(a);
    const args = try a.alloc([]const u8, given.len);
    for (given, args) |g, *x| x.* = g;
    const tmpdir = std.process.getEnvVarOwned(a, "TMPDIR") catch |e| switch (e) {
        error.EnvironmentVariableNotFound => null,
        else => return e,
    };
    const cwd = try std.process.getCwdAlloc(a);
    var io: run.Io = .{};
    return run.main(a, args[1..], tmpdir, cwd, &io, w);
}
