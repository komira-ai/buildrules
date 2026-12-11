// SPDX-License-Identifier: Apache-2.0
//! Runs one program for the gate, apart from the machine it runs on: an empty environment (the programs the gate runs read none), the
//! working directory it is given, stdin at its end, and stdout and stderr each read up to `max_output` bytes (a program that prints
//! more fails the run).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The most a program may print on stdout, and on stderr.
pub const max_output = 1 << 20;

/// How a program ended: its exit status, or null when a signal ended it; and what it printed.
pub const Ran = struct { status: ?u8, stdout: []const u8, stderr: []const u8 };

/// A run, or why the program did not start or did not end as one (said for a person, without the program's path).
pub const Result = union(enum) { ran: Ran, failed: []const u8 };

/// Runs `argv` (its first word an absolute path) in the directory `cwd`.
pub fn run(alloc: Allocator, argv: []const []const u8, cwd: []const u8) Allocator.Error!Result {
    const env = std.process.EnvMap.init(alloc);
    const got = std.process.Child.run(.{ .allocator = alloc, .argv = argv, .cwd = cwd, .env_map = &env, .max_output_bytes = max_output }) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try std.fmt.allocPrint(alloc, "did not run to its end: {s}", .{@errorName(e)}) },
    };
    return .{ .ran = .{
        .status = switch (got.term) {
            .Exited => |code| code,
            .Signal, .Stopped, .Unknown => null,
        },
        .stdout = got.stdout,
        .stderr = got.stderr,
    } };
}
