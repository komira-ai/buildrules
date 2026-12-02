//! The real filesystem and processes, the `Sys` main.zig gives the runner (runner.zig). Paths are relative to the working directory or absolute.

const std = @import("std");
const runner = @import("runner.zig");

/// The most a file the runner reads may hold, and the most an interpreter may write on stdout or on stderr for one chunk.
const max_bytes = 16 << 20;

var no_state: u8 = 0;

pub fn real() runner.Sys {
    return .{ .ctx = &no_state, .readFile = readFile, .writeFile = writeFile, .runInterp = runInterp };
}

pub fn readFile(_: *anyopaque, a: runner.Alloc, path: []const u8) anyerror![]const u8 {
    return std.fs.cwd().readFileAlloc(a, path, max_bytes);
}

/// Writes `bytes` to `path`, making its directories first.
pub fn writeFile(_: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void {
    try std.fs.cwd().makePath(std.fs.path.dirname(path) orelse ".");
    return std.fs.cwd().writeFile(.{ .sub_path = path, .data = bytes });
}

/// Runs `argv` with the runner's own environment and working directory, its stdin empty, stdout and stderr read whole.
pub fn runInterp(_: *anyopaque, a: runner.Alloc, argv: []const []const u8) anyerror!runner.Outcome {
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .max_output_bytes = max_bytes });
    return .{ .exited = switch (r.term) {
        .Exited => |code| code,
        else => null,
    }, .stderr = r.stderr };
}
