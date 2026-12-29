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

/// Moves `from` to `to`, both from the working directory.
pub fn rename(os: Os, from: [*:0]const u8, to: [*:0]const u8) usize {
    return call(os, .renameat2, .{ AT_FDCWD, ptr(from), AT_FDCWD, ptr(to), 0, 0 });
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

// ---- macOS ----

/// The seam of the macOS sandbox (macos.zig, macos_outputs.zig), the counterpart of `Os`: `Mac.call` makes one call of libSystem, the
/// only way a program reaches the macOS kernel. `darwin` passes it to libSystem, and the tests pass a fake (macos_fake_test.zig), so every
/// outcome of every step is driven by a unit test, on Linux too. A call returns a value, or a negative errno (`mac.failed`, `mac.errno`).
///
/// `darwin` and the declarations it calls are compiled only for macOS, where nothing else refers to them: on Linux no test compiles them,
/// so they are not in the Linux coverage figures; the macOS tests run them on a Mac (engine/sandbox/BUCK, `unit_macos`). Each case of
/// `darwinCall` is one call and the conversion of its result, and nothing else.
pub const Mac = struct {
    ctx: *anyopaque,
    call: *const fn (ctx: *anyopaque, f: MacFn, args: [6]usize) isize,
};

/// The calls of libSystem the macOS sandbox makes.
pub const MacFn = enum {
    open,
    openat,
    close,
    read,
    write,
    mkdir,
    rename,
    symlink,
    clonefile,
    realpath,
    mode,
    readlinkat,
    getdirentries,
    pipe,
    set_cloexec,
    dup2,
    list_fds,
    fork,
    execve,
    exit,
    kqueue,
    kevent,
    waitpid,
    kill,
    clock,
    getpid,
    getuid,
    list_pids,
    proc_info,
    sandboxed,
    sandbox_allows,
    sandbox_init,
    setrlimit,
    default_signal,
    clear_signal_mask,
    setsid,
    chdir,
};

/// The typed calls of the macOS seam, and macOS's names and numbers they take (from the system's headers; they differ from Linux's).
pub const mac = struct {
    pub const O_RDONLY: u32 = 0x0;
    pub const O_WRONLY: u32 = 0x1;
    pub const O_NOFOLLOW: u32 = 0x100;
    pub const O_DIRECTORY: u32 = 0x100000;
    pub const O_CLOEXEC: u32 = 0x1000000;
    pub const AT_FDCWD: isize = -2;

    pub const S_IFMT: u32 = 0o170000;
    pub const S_IFIFO: u32 = 0o010000;
    pub const S_IFDIR: u32 = 0o040000;
    pub const S_IFREG: u32 = 0o100000;
    pub const S_IFLNK: u32 = 0o120000;

    pub const SIGKILL: usize = 9;
    pub const SIGSTOP: usize = 17;
    /// One past the last signal.
    pub const NSIG: usize = 32;
    pub const RLIMIT_FSIZE: usize = 1;
    pub const RLIMIT_NPROC: usize = 7;

    pub const EVFILT_READ: i16 = -1;
    pub const EVFILT_PROC: i16 = -5;
    pub const EV_ADD: u16 = 0x1;
    pub const NOTE_EXIT: u32 = 0x80000000;

    /// `struct kevent` of the 64-bit ABI.
    pub const Kevent = extern struct {
        ident: usize = 0,
        filter: i16 = 0,
        flags: u16 = 0,
        fflags: u32 = 0,
        data: isize = 0,
        udata: usize = 0,
    };

    pub const Timespec = extern struct { sec: i64 = 0, nsec: i64 = 0 };

    /// `struct proc_bsdinfo` (sys/proc_info.h), of which the sandbox reads `pbi_status` (at byte 4): `SSTOP` is a process stopped by a
    /// signal, `SZOMB` one that has ended and is not reaped yet.
    pub const proc_info_len = 136;
    pub const SSTOP: u32 = 4;
    pub const SZOMB: u32 = 5;
    /// The size of one `struct proc_fdinfo` (`proc_fd` i32, then `proc_fdtype` u32).
    pub const fd_info_len = 8;
    /// PATH_MAX.
    pub const path_max = 1024;

    /// The errnos the sandbox names (sys/errno.h).
    pub const E = enum(u16) {
        PERM = 1,
        NOENT = 2,
        SRCH = 3,
        INTR = 4,
        IO = 5,
        NOEXEC = 8,
        BADF = 9,
        CHILD = 10,
        EXIST = 17,
        NOTDIR = 20,
        INVAL = 22,
        NOBUFS = 55,
        LOOP = 62,
        NAMETOOLONG = 63,
        _,
    };

    pub fn failed(rc: isize) bool {
        return rc < 0;
    }

    /// The errno of a raw result (0 when it is not an error).
    pub fn errno(rc: isize) u16 {
        return if (rc < 0) @intCast(@min(-rc, std.math.maxInt(u16))) else 0;
    }

    pub fn is(rc: isize, e: E) bool {
        return rc == err(e);
    }

    /// The raw result of a call that failed with `e`.
    pub fn err(e: E) isize {
        return -@as(isize, @intFromEnum(e));
    }

    fn c(m: Mac, f: MacFn, a: [6]usize) isize {
        return m.call(m.ctx, f, a);
    }

    fn p(x: anytype) usize {
        return @intFromPtr(x);
    }

    fn i(x: anytype) usize {
        return @bitCast(@as(isize, x));
    }

    pub fn open(m: Mac, path: [*:0]const u8, flags: u32, mode_bits: u32) isize {
        return c(m, .open, .{ p(path), flags, mode_bits, 0, 0, 0 });
    }

    pub fn openat(m: Mac, dir: i32, path: [*:0]const u8, flags: u32) isize {
        return c(m, .openat, .{ i(dir), p(path), flags, 0, 0, 0 });
    }

    pub fn close(m: Mac, fd: i32) isize {
        return c(m, .close, .{ i(fd), 0, 0, 0, 0, 0 });
    }

    pub fn read(m: Mac, fd: i32, buf: []u8) isize {
        return c(m, .read, .{ i(fd), p(buf.ptr), buf.len, 0, 0, 0 });
    }

    pub fn write(m: Mac, fd: i32, bytes: []const u8) isize {
        return c(m, .write, .{ i(fd), p(bytes.ptr), bytes.len, 0, 0, 0 });
    }

    pub fn mkdir(m: Mac, path: [*:0]const u8, mode_bits: u32) isize {
        return c(m, .mkdir, .{ p(path), mode_bits, 0, 0, 0, 0 });
    }

    /// Moves `from` to `to`.
    pub fn rename(m: Mac, from: [*:0]const u8, to: [*:0]const u8) isize {
        return c(m, .rename, .{ p(from), p(to), 0, 0, 0, 0 });
    }

    /// Makes the symbolic link `at` with the text `target`.
    pub fn symlink(m: Mac, target: [*:0]const u8, at: [*:0]const u8) isize {
        return c(m, .symlink, .{ p(target), p(at), 0, 0, 0, 0 });
    }

    /// A copy-on-write copy of the file or directory tree `source` at `at`, which must not exist; links are copied as links, and the
    /// copies are owned by this process's user.
    pub fn clonefile(m: Mac, source: [*:0]const u8, at: [*:0]const u8) isize {
        return c(m, .clonefile, .{ p(source), p(at), 0, 0, 0, 0 });
    }

    /// The real path of `path` (no symbolic link, `.` or `..` in it), NUL-terminated in `out`; its length.
    pub fn realpath(m: Mac, path: [*:0]const u8, out: *[path_max]u8) isize {
        return c(m, .realpath, .{ p(path), p(out), 0, 0, 0, 0 });
    }

    /// The `st_mode` of `path` below the directory `dir` (`AT_FDCWD`: the working directory), of the link itself when `follow` is false.
    pub fn mode(m: Mac, dir: isize, path: [*:0]const u8, follow: bool) isize {
        return c(m, .mode, .{ @bitCast(dir), p(path), @intFromBool(follow), 0, 0, 0 });
    }

    pub fn readlinkat(m: Mac, dir: i32, path: [*:0]const u8, buf: []u8) isize {
        return c(m, .readlinkat, .{ i(dir), p(path), p(buf.ptr), buf.len, 0, 0 });
    }

    /// The next entries of the directory open at `fd`, as `struct dirent`s; 0 at its end.
    pub fn getdirentries(m: Mac, fd: i32, buf: []u8) isize {
        return c(m, .getdirentries, .{ i(fd), p(buf.ptr), buf.len, 0, 0, 0 });
    }

    pub fn pipe(m: Mac, fds: *[2]i32) isize {
        return c(m, .pipe, .{ p(fds), 0, 0, 0, 0, 0 });
    }

    /// Sets or clears FD_CLOEXEC of `fd`.
    pub fn setCloexec(m: Mac, fd: i32, on: bool) isize {
        return c(m, .set_cloexec, .{ i(fd), @intFromBool(on), 0, 0, 0, 0 });
    }

    pub fn dup2(m: Mac, from: i32, to: i32) isize {
        return c(m, .dup2, .{ i(from), i(to), 0, 0, 0, 0 });
    }

    /// The descriptors this process has open, as `struct proc_fdinfo`s in `buf`; the bytes written.
    pub fn listFds(m: Mac, buf: []u8) isize {
        return c(m, .list_fds, .{ p(buf.ptr), buf.len, 0, 0, 0, 0 });
    }

    pub fn fork(m: Mac) isize {
        return c(m, .fork, .{ 0, 0, 0, 0, 0, 0 });
    }

    pub fn execve(m: Mac, path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) isize {
        return c(m, .execve, .{ p(path), p(argv), p(envp), 0, 0, 0 });
    }

    /// Ends the process (`_exit`). libSystem's never returns; a fake's does, and the caller returns after it.
    pub fn exit(m: Mac, code: u8) void {
        _ = c(m, .exit, .{ code, 0, 0, 0, 0, 0 });
    }

    pub fn kqueue(m: Mac) isize {
        return c(m, .kqueue, .{ 0, 0, 0, 0, 0, 0 });
    }

    pub fn kevent(m: Mac, kq: i32, changes: []const Kevent, events: []Kevent, timeout: ?*const Timespec) isize {
        // An empty list is passed as a null pointer: the pointer of an empty slice is not a valid address.
        return c(m, .kevent, .{ i(kq), if (changes.len == 0) 0 else p(changes.ptr), changes.len, if (events.len == 0) 0 else p(events.ptr), events.len, if (timeout) |t| p(t) else 0 });
    }

    pub fn waitpid(m: Mac, pid: i32, status: *u32) isize {
        return c(m, .waitpid, .{ i(pid), p(status), 0, 0, 0, 0 });
    }

    pub fn kill(m: Mac, pid: i32, sig: usize) isize {
        return c(m, .kill, .{ i(pid), sig, 0, 0, 0, 0 });
    }

    /// The monotonic clock into `out`.
    pub fn clock(m: Mac, out: *Timespec) isize {
        return c(m, .clock, .{ p(out), 0, 0, 0, 0, 0 });
    }

    pub fn getpid(m: Mac) isize {
        return c(m, .getpid, .{ 0, 0, 0, 0, 0, 0 });
    }

    pub fn getuid(m: Mac) isize {
        return c(m, .getuid, .{ 0, 0, 0, 0, 0, 0 });
    }

    /// The processes of the user `uid`, as process ids in `buf`; the bytes written.
    pub fn listPids(m: Mac, uid: usize, buf: []i32) isize {
        return c(m, .list_pids, .{ uid, p(buf.ptr), buf.len * @sizeOf(i32), 0, 0, 0 });
    }

    /// `struct proc_bsdinfo` of `pid` into `buf`; the bytes written.
    pub fn procInfo(m: Mac, pid: i32, buf: *[proc_info_len]u8) isize {
        return c(m, .proc_info, .{ i(pid), p(buf), 0, 0, 0, 0 });
    }

    /// 1 when `pid` runs under a sandbox profile, 0 when it does not.
    pub fn sandboxed(m: Mac, pid: i32) isize {
        return c(m, .sandboxed, .{ i(pid), 0, 0, 0, 0, 0 });
    }

    /// 0 when the profile of `pid` allows the operation `op` on `path`, 1 when it denies it. Asked without the denial being logged.
    pub fn sandboxAllows(m: Mac, pid: i32, op: [*:0]const u8, path: [*:0]const u8) isize {
        return c(m, .sandbox_allows, .{ i(pid), p(op), p(path), 0, 0, 0 });
    }

    /// Applies the profile `text` to this process, for good: it and every process it starts.
    pub fn sandboxInit(m: Mac, text: [*:0]const u8) isize {
        return c(m, .sandbox_init, .{ p(text), 0, 0, 0, 0, 0 });
    }

    pub fn setrlimit(m: Mac, resource: usize, value: u64) isize {
        return c(m, .setrlimit, .{ resource, value, 0, 0, 0, 0 });
    }

    pub fn defaultSignal(m: Mac, sig: usize) isize {
        return c(m, .default_signal, .{ sig, 0, 0, 0, 0, 0 });
    }

    pub fn clearSignalMask(m: Mac) isize {
        return c(m, .clear_signal_mask, .{ 0, 0, 0, 0, 0, 0 });
    }

    pub fn setsid(m: Mac) isize {
        return c(m, .setsid, .{ 0, 0, 0, 0, 0, 0 });
    }

    pub fn chdir(m: Mac, path: [*:0]const u8) isize {
        return c(m, .chdir, .{ p(path), 0, 0, 0, 0, 0 });
    }
};

/// libSystem's functions, as the system's headers declare them. Referred to by `darwinCall` alone.
const libsystem = struct {
    const Rlimit = extern struct { cur: u64, max: u64 };
    const Sigaction = extern struct { handler: usize = 0, mask: u32 = 0, flags: c_int = 0 };
    extern "c" fn __error() *c_int;
    extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
    extern "c" fn openat(fd: c_int, path: [*:0]const u8, flags: c_int, ...) c_int;
    extern "c" fn close(fd: c_int) c_int;
    extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
    extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;
    extern "c" fn mkdir(path: [*:0]const u8, mode: u16) c_int;
    extern "c" fn rename(from: [*:0]const u8, to: [*:0]const u8) c_int;
    extern "c" fn symlink(target: [*:0]const u8, at: [*:0]const u8) c_int;
    extern "c" fn clonefile(source: [*:0]const u8, at: [*:0]const u8, flags: u32) c_int;
    extern "c" fn realpath(path: [*:0]const u8, out: [*]u8) ?[*:0]u8;
    extern "c" fn fstatat(fd: c_int, path: [*:0]const u8, buf: *[144]u8, flags: c_int) c_int;
    extern "c" fn readlinkat(fd: c_int, path: [*:0]const u8, buf: [*]u8, n: usize) isize;
    extern "c" fn __getdirentries64(fd: c_int, buf: [*]u8, n: usize, basep: *i64) isize;
    extern "c" fn pipe(fds: *[2]c_int) c_int;
    extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
    extern "c" fn dup2(from: c_int, to: c_int) c_int;
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buf: [*]u8, size: c_int) c_int;
    extern "c" fn proc_listpids(kind: u32, info: u32, buf: [*]i32, size: c_int) c_int;
    extern "c" fn fork() c_int;
    extern "c" fn execve(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;
    extern "c" fn _exit(code: c_int) noreturn;
    extern "c" fn kqueue() c_int;
    extern "c" fn kevent(kq: c_int, changes: ?[*]const mac.Kevent, n_changes: c_int, events: ?[*]mac.Kevent, n_events: c_int, timeout: ?*const mac.Timespec) c_int;
    extern "c" fn waitpid(pid: c_int, status: *c_int, options: c_int) c_int;
    extern "c" fn kill(pid: c_int, sig: c_int) c_int;
    extern "c" fn clock_gettime(clock: c_int, out: *mac.Timespec) c_int;
    extern "c" fn getpid() c_int;
    extern "c" fn getuid() u32;
    extern "c" fn sandbox_check(pid: c_int, op: ?[*:0]const u8, kind: c_int, ...) c_int;
    extern "c" fn sandbox_init(profile: [*:0]const u8, flags: u64, errorbuf: *?[*:0]u8) c_int;
    extern "c" fn setrlimit(resource: c_int, limit: *const Rlimit) c_int;
    extern "c" fn sigaction(sig: c_int, action: *const Sigaction, old: ?*Sigaction) c_int;
    extern "c" fn sigprocmask(how: c_int, set: *const u32, old: ?*u32) c_int;
    extern "c" fn setsid() c_int;
    extern "c" fn chdir(path: [*:0]const u8) c_int;
};

/// A libSystem result in the seam's form: -1 is the negated errno.
fn sysRc(rc: anytype) isize {
    return if (rc == -1) -@as(isize, libsystem.__error().*) else @intCast(rc);
}

fn darwinCall(_: *anyopaque, f: MacFn, a: [6]usize) isize {
    const s = libsystem;
    const ci = struct {
        fn of(x: usize) c_int {
            return @truncate(@as(isize, @bitCast(x)));
        }
    }.of;
    const z = struct {
        fn of(x: usize) [*:0]const u8 {
            return @ptrFromInt(x);
        }
    }.of;
    return switch (f) {
        .open => sysRc(s.open(z(a[0]), ci(a[1]), @as(c_uint, @intCast(a[2])))),
        .openat => sysRc(s.openat(ci(a[0]), z(a[1]), ci(a[2]))),
        .close => sysRc(s.close(ci(a[0]))),
        .read => sysRc(s.read(ci(a[0]), @ptrFromInt(a[1]), a[2])),
        .write => sysRc(s.write(ci(a[0]), @ptrFromInt(a[1]), a[2])),
        .mkdir => sysRc(s.mkdir(z(a[0]), @intCast(a[1]))),
        .rename => sysRc(s.rename(z(a[0]), z(a[1]))),
        .symlink => sysRc(s.symlink(z(a[0]), z(a[1]))),
        // CLONE_NOFOLLOW (1) | CLONE_NOOWNERCOPY (2).
        .clonefile => sysRc(s.clonefile(z(a[0]), z(a[1]), 1 | 2)),
        .realpath => if (s.realpath(z(a[0]), @ptrFromInt(a[1]))) |r| @intCast(std.mem.len(r)) else sysRc(@as(c_int, -1)),
        .mode => {
            var st: [144]u8 align(8) = undefined;
            const rc = sysRc(s.fstatat(ci(a[0]), z(a[1]), &st, if (a[2] == 0) 0x20 else 0));
            return if (rc < 0) rc else std.mem.readInt(u16, st[4..6], .little);
        },
        .readlinkat => sysRc(s.readlinkat(ci(a[0]), z(a[1]), @ptrFromInt(a[2]), a[3])),
        .getdirentries => {
            var base: i64 = 0;
            return sysRc(s.__getdirentries64(ci(a[0]), @ptrFromInt(a[1]), a[2], &base));
        },
        .pipe => sysRc(s.pipe(@ptrFromInt(a[0]))),
        // F_SETFD (2) with FD_CLOEXEC (1) or 0.
        .set_cloexec => sysRc(s.fcntl(ci(a[0]), 2, @as(c_int, @intCast(a[1])))),
        .dup2 => sysRc(s.dup2(ci(a[0]), ci(a[1]))),
        // PROC_PIDLISTFDS (1). The call answers 0 and sets errno when it fails.
        .list_fds => {
            const n = s.proc_pidinfo(s.getpid(), 1, 0, @ptrFromInt(a[0]), @intCast(a[1]));
            return if (n <= 0) sysRc(@as(c_int, -1)) else n;
        },
        .fork => sysRc(s.fork()),
        .execve => sysRc(s.execve(z(a[0]), @ptrFromInt(a[1]), @ptrFromInt(a[2]))),
        .exit => s._exit(ci(a[0])),
        .kqueue => sysRc(s.kqueue()),
        .kevent => sysRc(s.kevent(ci(a[0]), @ptrFromInt(a[1]), @intCast(a[2]), @ptrFromInt(a[3]), @intCast(a[4]), @ptrFromInt(a[5]))),
        .waitpid => sysRc(s.waitpid(ci(a[0]), @ptrFromInt(a[1]), 0)),
        .kill => sysRc(s.kill(ci(a[0]), ci(a[1]))),
        // CLOCK_MONOTONIC (6).
        .clock => sysRc(s.clock_gettime(6, @ptrFromInt(a[0]))),
        .getpid => s.getpid(),
        .getuid => s.getuid(),
        // PROC_UID_ONLY (4).
        .list_pids => {
            const n = s.proc_listpids(4, @intCast(a[0]), @ptrFromInt(a[1]), @intCast(a[2]));
            return if (n < 0) sysRc(@as(c_int, -1)) else n;
        },
        // PROC_PIDTBSDINFO (3).
        .proc_info => {
            const n = s.proc_pidinfo(ci(a[0]), 3, 0, @ptrFromInt(a[1]), mac.proc_info_len);
            return if (n <= 0) sysRc(@as(c_int, -1)) else n;
        },
        // SANDBOX_FILTER_NONE (0).
        .sandboxed => sysRc(s.sandbox_check(ci(a[0]), null, 0)),
        // SANDBOX_FILTER_PATH (1) with SANDBOX_CHECK_NO_REPORT (0x40000000).
        .sandbox_allows => sysRc(s.sandbox_check(ci(a[0]), z(a[1]), 1 | 0x40000000, z(a[2]))),
        .sandbox_init => {
            var message: ?[*:0]u8 = null;
            return sysRc(s.sandbox_init(z(a[0]), 0, &message));
        },
        .setrlimit => sysRc(s.setrlimit(ci(a[0]), &.{ .cur = a[1], .max = a[1] })),
        .default_signal => sysRc(s.sigaction(ci(a[0]), &.{}, null)),
        // SIG_SETMASK (3).
        .clear_signal_mask => sysRc(s.sigprocmask(3, &@as(u32, 0), null)),
        .setsid => sysRc(s.setsid()),
        .chdir => sysRc(s.chdir(z(a[0]))),
    };
}

var darwin_ctx: u8 = 0;

/// libSystem itself. Compiled only for macOS (see `Mac`).
pub const darwin = Mac{ .ctx = &darwin_ctx, .call = darwinCall };
