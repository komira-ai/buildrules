//! The one seam between the sandbox and the kernel. `Os.call` makes one raw Linux system call: `kernel` passes it to the kernel, and the
//! tests pass a fake that answers each call from a script (fake_test.zig), so every outcome of every step of linux.zig and outputs.zig is
//! driven by a unit test. The functions below are the typed calls the sandbox makes. Each is one system call and returns the kernel's raw
//! result: a value, or a negative errno held in the usize (`failed`, `errno`).
//!
//! The seam is a value with a function pointer, not a comptime parameter: the sandbox's code is compiled once, so the farm tests that run it
//! on the kernel and the unit tests that run it on the fake count the same blocks (rules/coverage/README.md: one block per instantiation).

const std = @import("std");
/// The kernel's names (system call numbers, flags, structures), for the sandbox's other files: this file is the one of the sandbox that
/// names the standard library's part that reaches the operating system (ci/engine_names_check.zig).
pub const linux = std.os.linux;

pub const Os = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, nr: linux.SYS, args: [6]usize) usize,
};

fn kernelCall(_: *anyopaque, nr: linux.SYS, a: [6]usize) usize {
    return linux.syscall6(nr, a[0], a[1], a[2], a[3], a[4], a[5]);
}

var kernel_ctx: u8 = 0;

/// The kernel itself.
pub const kernel = Os{ .ctx = &kernel_ctx, .call = kernelCall };

/// Whether a raw result is an error.
pub fn failed(rc: usize) bool {
    return linux.E.init(rc) != .SUCCESS;
}

/// The errno of a raw result (0 when it is not an error).
pub fn errno(rc: usize) u16 {
    return @intFromEnum(linux.E.init(rc));
}

/// The raw result of a call that failed with `e`.
pub fn errRc(e: linux.E) usize {
    return @bitCast(-@as(isize, @intFromEnum(e)));
}

fn int(v: anytype) usize {
    return @bitCast(@as(isize, v));
}

fn ptr(p: anytype) usize {
    return @intFromPtr(p);
}

fn call(os: Os, nr: linux.SYS, a: [6]usize) usize {
    return os.call(os.ctx, nr, a);
}

/// `O_*` flags as the number the kernel reads.
pub fn oflags(o: linux.O) usize {
    return @as(u32, @bitCast(o));
}

/// clone3's argument (linux/sched.h, CLONE_ARGS_SIZE_VER2).
pub const CloneArgs = extern struct {
    flags: u64 = 0,
    pidfd: u64 = 0,
    child_tid: u64 = 0,
    parent_tid: u64 = 0,
    exit_signal: u64 = 0,
    stack: u64 = 0,
    stack_size: u64 = 0,
    tls: u64 = 0,
    set_tid: u64 = 0,
    set_tid_size: u64 = 0,
    cgroup: u64 = 0,
};

/// openat2's argument (linux/openat2.h).
pub const OpenHow = extern struct {
    flags: u64 = 0,
    mode: u64 = 0,
    resolve: u64 = 0,
};

pub const RESOLVE_NO_MAGICLINKS: u64 = 0x02;
pub const RESOLVE_NO_SYMLINKS: u64 = 0x04;
pub const RESOLVE_BENEATH: u64 = 0x08;

pub const CLOSE_RANGE_CLOEXEC: usize = 1 << 2;

/// `struct statfs` of the 64-bit kernel ABI (asm-generic/statfs.h with a 64-bit word), the layout x86_64 and aarch64 share.
pub const Statfs = extern struct {
    type: i64 = 0,
    bsize: i64 = 0,
    blocks: u64 = 0,
    bfree: u64 = 0,
    bavail: u64 = 0,
    files: u64 = 0,
    ffree: u64 = 0,
    fsid: [2]i32 = .{ 0, 0 },
    namelen: i64 = 0,
    frsize: i64 = 0,
    flags: i64 = 0,
    spare: [4]i64 = .{ 0, 0, 0, 0 },
};

pub const AT_EMPTY_PATH: usize = 0x1000;
pub const AT_SYMLINK_NOFOLLOW: usize = 0x100;
pub const AT_FDCWD: usize = int(@as(i32, linux.AT.FDCWD));

pub fn openat(os: Os, dir: usize, path: [*:0]const u8, flags: linux.O, mode: usize) usize {
    return call(os, .openat, .{ dir, ptr(path), oflags(flags), mode, 0, 0 });
}

pub fn openat2(os: Os, dir: i32, path: [*:0]const u8, how: *const OpenHow) usize {
    return call(os, .openat2, .{ int(dir), ptr(path), ptr(how), @sizeOf(OpenHow), 0, 0 });
}

pub fn close(os: Os, fd: i32) usize {
    return call(os, .close, .{ int(fd), 0, 0, 0, 0, 0 });
}

pub fn read(os: Os, fd: i32, buf: []u8) usize {
    return call(os, .read, .{ int(fd), ptr(buf.ptr), buf.len, 0, 0, 0 });
}

pub fn write(os: Os, fd: i32, bytes: []const u8) usize {
    return call(os, .write, .{ int(fd), ptr(bytes.ptr), bytes.len, 0, 0, 0 });
}

pub fn pipe2(os: Os, fds: *[2]i32, flags: linux.O) usize {
    return call(os, .pipe2, .{ ptr(fds), oflags(flags), 0, 0, 0, 0 });
}

pub fn mkdirat(os: Os, dir: usize, path: [*:0]const u8, mode: usize) usize {
    return call(os, .mkdirat, .{ dir, ptr(path), mode, 0, 0, 0 });
}

pub fn mknodat(os: Os, dir: usize, path: [*:0]const u8, mode: usize) usize {
    return call(os, .mknodat, .{ dir, ptr(path), mode, 0, 0, 0 });
}

pub fn statx(os: Os, dir: usize, path: [*:0]const u8, flags: usize, out: *linux.Statx) usize {
    return call(os, .statx, .{ dir, ptr(path), flags, linux.STATX_TYPE | linux.STATX_MODE, ptr(out), 0 });
}

pub fn readlinkat(os: Os, dir: i32, path: [*:0]const u8, buf: []u8) usize {
    return call(os, .readlinkat, .{ int(dir), ptr(path), ptr(buf.ptr), buf.len, 0, 0 });
}

pub fn getdents64(os: Os, fd: i32, buf: []u8) usize {
    return call(os, .getdents64, .{ int(fd), ptr(buf.ptr), buf.len, 0, 0, 0 });
}

pub fn clone3(os: Os, args: *CloneArgs) usize {
    return call(os, .clone3, .{ ptr(args), @sizeOf(CloneArgs), 0, 0, 0, 0 });
}

pub fn ppoll(os: Os, fds: []linux.pollfd, timeout: ?*const linux.timespec) usize {
    return call(os, .ppoll, .{ ptr(fds.ptr), fds.len, if (timeout) |t| ptr(t) else 0, 0, 8, 0 });
}

pub fn clockMonotonic(os: Os, out: *linux.timespec) usize {
    return call(os, .clock_gettime, .{ @intFromEnum(linux.CLOCK.MONOTONIC), ptr(out), 0, 0, 0, 0 });
}

pub fn pidfdSendSignal(os: Os, pidfd: i32, sig: usize) usize {
    return call(os, .pidfd_send_signal, .{ int(pidfd), sig, 0, 0, 0, 0 });
}

pub fn wait4(os: Os, pid: i32, status: *u32) usize {
    return call(os, .wait4, .{ int(pid), ptr(status), 0, 0, 0, 0 });
}

pub fn getuid(os: Os) usize {
    return call(os, .getuid, .{ 0, 0, 0, 0, 0, 0 });
}

pub fn getgid(os: Os) usize {
    return call(os, .getgid, .{ 0, 0, 0, 0, 0, 0 });
}

pub fn mount(os: Os, source: ?[*:0]const u8, target: [*:0]const u8, fstype: ?[*:0]const u8, flags: usize, data: ?[*:0]const u8) usize {
    return call(os, .mount, .{ if (source) |s| ptr(s) else 0, ptr(target), if (fstype) |f| ptr(f) else 0, flags, if (data) |d| ptr(d) else 0, 0 });
}

pub fn umount2(os: Os, target: [*:0]const u8, flags: usize) usize {
    return call(os, .umount2, .{ ptr(target), flags, 0, 0, 0, 0 });
}

pub fn statfs(os: Os, path: [*:0]const u8, out: *Statfs) usize {
    return call(os, .statfs, .{ ptr(path), ptr(out), 0, 0, 0, 0 });
}

pub fn chdir(os: Os, path: [*:0]const u8) usize {
    return call(os, .chdir, .{ ptr(path), 0, 0, 0, 0, 0 });
}

pub fn pivotRoot(os: Os, new_root: [*:0]const u8, put_old: [*:0]const u8) usize {
    return call(os, .pivot_root, .{ ptr(new_root), ptr(put_old), 0, 0, 0, 0 });
}

pub fn dup3(os: Os, old: i32, new: i32) usize {
    return call(os, .dup3, .{ int(old), int(new), 0, 0, 0, 0 });
}

/// Clears FD_CLOEXEC of `fd`.
pub fn keepOnExec(os: Os, fd: i32) usize {
    return call(os, .fcntl, .{ int(fd), linux.F.SETFD, 0, 0, 0, 0 });
}

pub fn closeRange(os: Os, first: usize, last: usize, flags: usize) usize {
    return call(os, .close_range, .{ first, last, flags, 0, 0, 0 });
}

pub fn setrlimit(os: Os, resource: linux.rlimit_resource, value: u64) usize {
    const lim = linux.rlimit{ .cur = value, .max = value };
    return call(os, .prlimit64, .{ 0, int(@as(i32, @intFromEnum(resource))), ptr(&lim), 0, 0, 0 });
}

/// Sets the disposition of `sig` to the default (a zeroed kernel `struct sigaction`: SIG_DFL, no flags, an empty mask).
pub fn defaultSignal(os: Os, sig: usize) usize {
    const action = [4]usize{ 0, 0, 0, 0 };
    return call(os, .rt_sigaction, .{ sig, ptr(&action), 0, 8, 0, 0 });
}

/// Unblocks every signal.
pub fn clearSignalMask(os: Os) usize {
    const empty: u64 = 0;
    return call(os, .rt_sigprocmask, .{ linux.SIG.SETMASK, ptr(&empty), 0, 8, 0, 0 });
}

pub fn prctl(os: Os, option: linux.PR, arg: usize) usize {
    return call(os, .prctl, .{ @as(usize, @intCast(@intFromEnum(option))), arg, 0, 0, 0, 0 });
}

/// Empties the effective, permitted and inheritable capability sets of the calling thread (and with them its ambient set).
pub fn clearCapabilities(os: Os) usize {
    var header = linux.cap_user_header_t{ .version = 0x20080522, .pid = 0 };
    const none = [2]linux.cap_user_data_t{ .{ .effective = 0, .permitted = 0, .inheritable = 0 }, .{ .effective = 0, .permitted = 0, .inheritable = 0 } };
    return call(os, .capset, .{ ptr(&header), ptr(&none), 0, 0, 0, 0 });
}

pub fn setsid(os: Os) usize {
    return call(os, .setsid, .{ 0, 0, 0, 0, 0, 0 });
}

pub fn execve(os: Os, path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) usize {
    return call(os, .execve, .{ ptr(path), ptr(argv), ptr(envp), 0, 0, 0 });
}

/// Ends the process. The kernel's never returns; a fake's does, and the caller returns after it.
pub fn exitGroup(os: Os, code: u8) void {
    _ = call(os, .exit_group, .{ code, 0, 0, 0, 0, 0 });
}
