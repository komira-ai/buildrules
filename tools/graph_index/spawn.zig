//! Starting a program: the interface the driver starts the indexer through, and the real implementation of it. The tests of the driver pass a
//! runner of their own, so no process is started in them.

const std = @import("std");
const common = @import("common.zig");
const Alloc = common.Alloc;

/// How a started program ended: what it printed on stdout and stderr and its exit status (a signal is 128 and the signal, as a shell reports it).
pub const Ended = struct {
    status: u8,
    stdout: []const u8,
    stderr: []const u8,
};

pub const Outcome = union(enum) {
    /// The program could not be started; the reason (an error name).
    not_started: []const u8,
    ended: Ended,
};

pub const Runner = struct {
    context: ?*anyopaque,
    start: *const fn (context: ?*anyopaque, a: Alloc, argv: []const []const u8) Alloc.Error!Outcome,

    /// Starts `argv` (the program first) in the working directory of this process and waits for it.
    pub fn run(r: Runner, a: Alloc, argv: []const []const u8) Alloc.Error!Outcome {
        return r.start(r.context, a, argv);
    }
};

/// The exit status of a child that ended as `term`: its own status, 128 and the signal for one killed by a signal, 255 for anything else.
pub fn statusOf(term: std.process.Child.Term) u8 {
    return switch (term) {
        .Exited => |c| c,
        .Signal => |s| @intCast(128 + (s & 0x7f)),
        else => 255,
    };
}

fn systemStart(_: ?*anyopaque, a: Alloc, argv: []const []const u8) Alloc.Error!Outcome {
    const r = std.process.Child.run(.{ .allocator = a, .argv = argv, .max_output_bytes = common.max_file }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .not_started = @errorName(e) },
    };
    return .{ .ended = .{ .status = statusOf(r.term), .stdout = r.stdout, .stderr = r.stderr } };
}

/// The real runner: a child process with the working directory and the environment of this one, empty stdin, its stdout and stderr captured.
pub const system: Runner = .{ .context = null, .start = systemStart };
