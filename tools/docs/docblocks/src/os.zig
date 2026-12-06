// SPDX-License-Identifier: Apache-2.0
//! The kernel of sandbox.zig, and the spawner `docblocks run` uses. Each method of `Kernel` is one Linux system call with its raw
//! result and no decision of its own; every decision is in sandbox.zig, whose tests (sandbox_test.zig) drive each outcome through a fake.
//! This file is left out of the package's coverage `expect` (BUCK says why); os_test.zig runs it for real, with the fixture runner, in
//! the integration target `run_integration`.
//!
//! The contract needs Linux: Landlock and seccomp, or a user, mount and network namespace. docblocks is also built for macOS (a release
//! target, BUCK `_CROSS`), where every block that would run is `refused` with `sandbox: macos is not linux` and no system call is
//! made; which spawner a build has is chosen when it is compiled, so a macOS build never reaches `Kernel`.

const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const run = @import("run.zig");
const sandbox = @import("sandbox.zig");

pub const Kernel = struct {
    pub fn getuid(_: Kernel) u32 {
        return linux.getuid();
    }
    pub fn getgid(_: Kernel) u32 {
        return linux.getgid();
    }
    pub fn pipe(_: Kernel, fds: *[2]i32) usize {
        return linux.pipe2(fds, .{ .CLOEXEC = true });
    }
    pub fn fork(_: Kernel) usize {
        return linux.fork();
    }
    pub fn close(_: Kernel, fd: i32) usize {
        return linux.close(fd);
    }
    pub fn read(_: Kernel, fd: i32, buf: []u8) usize {
        return linux.read(fd, buf.ptr, buf.len);
    }
    pub fn write(_: Kernel, fd: i32, bytes: []const u8) usize {
        return linux.write(fd, bytes.ptr, bytes.len);
    }
    pub fn open(_: Kernel, path: [*:0]const u8, flags: linux.O, mode: linux.mode_t) usize {
        return linux.open(path, flags, mode);
    }
    pub fn poll(_: Kernel, fds: []linux.pollfd, timeout_ms: i32) usize {
        return linux.poll(fds.ptr, @intCast(fds.len), timeout_ms);
    }
    pub fn kill(_: Kernel, pid: i32, sig: u32) usize {
        return linux.kill(pid, @intCast(sig));
    }
    pub fn wait(_: Kernel, pid: i32, status: *u32, flags: u32) usize {
        return linux.wait4(pid, status, flags, null);
    }
    /// The monotonic clock in nanoseconds.
    pub fn now(_: Kernel) u64 {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(u64, @intCast(ts.sec)) * std.time.ns_per_s + @as(u64, @intCast(ts.nsec));
    }
    pub fn setpgid(_: Kernel) usize {
        return linux.setpgid(0, 0);
    }
    pub fn unshare(_: Kernel, flags: usize) usize {
        return linux.unshare(flags);
    }
    pub fn mount(_: Kernel, source: ?[*:0]const u8, dir: [*:0]const u8, flags: u32) usize {
        return linux.mount(source, dir, null, flags, 0);
    }
    pub fn dup2(_: Kernel, old: i32, new: i32) usize {
        return linux.dup2(old, new);
    }
    pub fn chdir(_: Kernel, path: [*:0]const u8) usize {
        return linux.chdir(path);
    }
    pub fn getcwd(_: Kernel, buf: []u8) usize {
        return linux.getcwd(buf.ptr, buf.len);
    }
    pub fn execve(_: Kernel, path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) usize {
        return linux.execve(path, argv, envp);
    }
    pub fn noNewPrivs(_: Kernel) usize {
        return linux.prctl(@intFromEnum(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0);
    }
    pub fn seccomp(_: Kernel, prog: *const sandbox.Program) usize {
        return linux.seccomp(linux.SECCOMP.SET_MODE_FILTER, 0, prog);
    }
    /// The Landlock ABI version (landlock_create_ruleset with LANDLOCK_CREATE_RULESET_VERSION), or the error of a kernel without one.
    pub fn landlockAbi(_: Kernel) usize {
        return linux.syscall3(.landlock_create_ruleset, 0, 0, 1);
    }
    /// A ruleset that handles the filesystem rights `fs` (struct landlock_ruleset_attr, its first field: every ABI takes it).
    pub fn landlockRuleset(_: Kernel, fs: u64) usize {
        const attr: extern struct { handled_access_fs: u64 } = .{ .handled_access_fs = fs };
        return linux.syscall3(.landlock_create_ruleset, @intFromPtr(&attr), @sizeOf(@TypeOf(attr)), 0);
    }
    /// The rule that grants `fs` beneath the directory `dir` (LANDLOCK_RULE_PATH_BENEATH, its packed attribute of 12 bytes).
    pub fn landlockAllow(_: Kernel, ruleset: i32, dir: i32, fs: u64) usize {
        const beneath: extern struct { allowed_access: u64 align(1), parent_fd: i32 align(1) } = .{ .allowed_access = fs, .parent_fd = dir };
        return linux.syscall4(.landlock_add_rule, @intCast(ruleset), 1, @intFromPtr(&beneath), 0);
    }
    pub fn landlockRestrict(_: Kernel, ruleset: i32) usize {
        return linux.syscall2(.landlock_restrict_self, @intCast(ruleset), 0);
    }
    pub fn exit(_: Kernel, status: u8) void {
        linux.exit_group(status);
    }
};

fn spawnKernel(_: ?*anyopaque, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
    return sandbox.run(alloc, Kernel{}, spec);
}

/// The refusal of every block on a kernel that is not Linux: no system call, nothing started.
const not_linux = "sandbox: " ++ @tagName(builtin.os.tag) ++ " is not linux";

fn spawnNone(_: ?*anyopaque, _: std.mem.Allocator, _: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
    return .{ .class = .refused, .refused = not_linux };
}

/// What `docblocks run` needs of the machine (cli.zig): the absolute path of the working directory, and the spawner that runs a block
/// under the contract with the kernel (run.zig calls it), or, on another kernel, the one that refuses every block.
pub const Host = struct {
    cwd: []const u8,

    pub fn spawner(_: Host) run.Spawner {
        return .{ .ctx = null, .spawn = if (builtin.os.tag == .linux) spawnKernel else spawnNone };
    }
};
