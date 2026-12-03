// SPDX-License-Identifier: Apache-2.0
//! The kernel of sandbox.zig, and the spawner `docblocks run` uses. Each method of `Kernel` is one Linux system call with its raw
//! result and no decision of its own; every decision is in sandbox.zig, whose tests (sandbox_test.zig) drive each outcome through a fake.
//! This file is left out of the package's coverage `expect` (BUCK says why); os_test.zig runs it for real, with the fixture runner, in
//! the integration target `run_integration`.

const std = @import("std");
const linux = std.os.linux;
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
    pub fn exit(_: Kernel, status: u8) void {
        linux.exit_group(status);
    }
};

/// What `docblocks run` needs of the machine (cli.zig): the absolute path of the working directory, and `spawn`, which runs a block
/// under the contract with the kernel (run.zig calls it).
pub const Host = struct {
    cwd: []const u8,

    pub fn spawn(_: Host, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        return sandbox.run(alloc, Kernel{}, spec);
    }
};
