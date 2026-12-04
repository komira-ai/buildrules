// SPDX-License-Identifier: Apache-2.0
//! The runner of reference.zig that runs `<exe> <words> --help` as a process, apart from the machine it runs on:
//!
//! - its environment is `LC_ALL=C` and `NO_COLOR=1` and nothing else (no `HOME`, `PATH`, `TERM` or `USER`);
//! - its working directory is a new, empty directory of its own, `<scratch>/<n>` for its run `n` (from 1), made for it and never reused,
//!   so the two runs of one help start in different directories;
//! - its stdin is closed, and its stdout and stderr are pipes, each read up to `reference.max_output` bytes (past it the process is
//!   killed with SIGKILL and the run is `too_long`).
//!
//! A run that cannot be started (the program is not executable, the directory of the run cannot be made, say) is `error.CannotRun`, the
//! reason kept in `why`; an allocation that fails is `error.OutOfMemory`.

const std = @import("std");
const reference = @import("reference.zig");
const Allocator = std.mem.Allocator;

pub const Sandbox = struct {
    /// The program, by an absolute path: the run starts in another directory.
    exe: []const u8,
    /// Where the directory of each run is made.
    scratch: std.fs.Dir,
    /// The runs made so far.
    runs: usize = 0,
    /// Why the last run that could not be started could not: the name of the error.
    why: []const u8 = "",

    /// A new directory `name` under `scratch`, opened: one that is there already is `error.PathAlreadyExists`.
    fn newDir(scratch: std.fs.Dir, name: []const u8) !std.fs.Dir {
        try scratch.makeDir(name);
        return scratch.openDir(name, .{});
    }

    pub fn runner(self: *Sandbox) reference.Runner {
        return .{ .ctx = self, .run = erased };
    }

    fn erased(ctx: *anyopaque, alloc: Allocator, words: []const []const u8) reference.RunError!reference.Ran {
        const self: *Sandbox = @ptrCast(@alignCast(ctx));
        return self.run(alloc, words);
    }

    fn fail(self: *Sandbox, e: anyerror) reference.RunError {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        self.why = @errorName(e);
        return error.CannotRun;
    }

    /// Runs `<exe> <words> --help` once.
    pub fn run(self: *Sandbox, alloc: Allocator, words: []const []const u8) reference.RunError!reference.Ran {
        self.runs += 1;
        const name = try std.fmt.allocPrint(alloc, "{d}", .{self.runs});
        var cwd = newDir(self.scratch, name) catch |e| return self.fail(e);
        defer cwd.close();
        var env = std.process.EnvMap.init(alloc);
        try env.put("LC_ALL", "C");
        try env.put("NO_COLOR", "1");
        const argv = try std.mem.concat(alloc, []const u8, &.{ &.{self.exe}, words, &.{"--help"} });

        var child = std.process.Child.init(argv, alloc);
        child.stdin_behavior = .Close;
        child.stdout_behavior = .Pipe;
        child.stderr_behavior = .Pipe;
        child.cwd_dir = cwd;
        child.env_map = &env;
        child.spawn() catch |e| return self.fail(e);
        var stdout: std.ArrayList(u8) = .empty;
        var stderr: std.ArrayList(u8) = .empty;
        // Past the bound, or on a failure while reading, the process is killed with SIGKILL (a program may ignore SIGTERM) and waited
        // for; the one wait below also reports a program that could not be started.
        var long = false;
        var failed: ?anyerror = null;
        child.collectOutput(alloc, &stdout, &stderr, reference.max_output) catch |e| switch (e) {
            error.StdoutStreamTooLong, error.StderrStreamTooLong => long = true,
            else => failed = e,
        };
        if (long or failed != null) _ = std.os.linux.kill(child.id, std.os.linux.SIG.KILL);
        const term = child.wait() catch |e| return self.fail(e);
        if (failed) |e| return self.fail(e);
        if (long) return .{ .end = .too_long };
        return switch (term) {
            .Exited => |code| .{ .end = .exited, .status = code, .stdout = stdout.items, .stderr = stderr.items },
            .Signal, .Stopped, .Unknown => |n| .{ .end = .signal, .status = n, .stdout = stdout.items, .stderr = stderr.items },
        };
    }
};
