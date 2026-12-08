//! escape: the program the sandbox's isolation tests (isolation_test.zig on Linux, macos_isolation_test.zig on macOS) run inside the
//! sandbox. Each command tries one thing an action must not be able to do, or reports one fact about where it runs, and prints one
//! `<what> <result>` line per attempt: `ok`, or the error name of the refused call (`EROFS`). It is a fixture of those tests and decides
//! nothing: the tests hold its lines to what the sandbox must give. On Linux it is built static, so it needs nothing in the sandbox but
//! itself; on macOS a program is linked to libSystem, which the sandbox lets every process map. The commands of each system are its
//! own (`mac` holds macOS's).
//!
//! usage: escape COMMAND [ARG...] [+ COMMAND [ARG...]]...   the commands in order; a COMMAND is one of:
//!
//!        open PATH...            open each PATH for reading
//!        create PATH...          create each PATH and write a byte to it
//!        mkdir PATH...           make each directory PATH
//!        modify PATH             every way to change the file PATH; on Linux, then the same from a user namespace of its own
//!        connect PORT            a TCP connect to 127.0.0.1:PORT; on Linux, the names of the network's interfaces and whether lo is up
//!        caps                    (Linux) the effective, permitted and inheritable capability sets, and the capabilities left in the
//!                                bounding set
//!        nest                    (macOS) applies a profile that allows everything, from inside the sandbox
//!        lookup NAME             (macOS) a mach lookup of the service NAME: `lookup ok`, or `lookup` and the kern_return_t
//!        fds                     the open descriptors below 1024
//!        env                     the environment, one variable a line
//!        ls DIR                  the names in DIR, sorted
//!        bomb                    prints `bomb`, then forks for ever; every child leaves the process group with setsid
//!        symlink TARGET PATH     makes the symbolic link PATH with the text TARGET
//!        write PATH BYTES        writes BYTES bytes to a new file PATH
//!        alloc BYTES             (Linux) maps BYTES bytes of memory
//!        echo OUT ERR CODE       writes OUT to stdout and ERR to stderr, exits with CODE

const std = @import("std");
const builtin = @import("builtin");

var out_buf: [65536]u8 = undefined;
var out_len: usize = 0;

fn put(bytes: []const u8) void {
    const n = @min(bytes.len, out_buf.len - out_len);
    @memcpy(out_buf[out_len..][0..n], bytes[0..n]);
    out_len += n;
}

fn num(text: []const u8) u64 {
    return std.fmt.parseInt(u64, text, 10) catch 0;
}

fn z(buf: []u8, a: []const u8, b: []const u8) [*:0]const u8 {
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..][0..b.len], b);
    buf[a.len + b.len] = 0;
    return buf[0 .. a.len + b.len :0].ptr;
}

/// The commands of this system.
const system = if (builtin.os.tag == .macos) mac else lx;

/// The commands of the command line, separated by `+`, run in order.
pub fn main() u8 {
    const argv = std.os.argv;
    var code: u8 = 0;
    var start: usize = 1;
    while (start < argv.len) {
        var end = start;
        while (end < argv.len and !std.mem.eql(u8, std.mem.span(argv[end]), "+")) end += 1;
        if (!system.command(std.mem.span(argv[start]), argv[start + 1 .. end], &code)) {
            system.flush();
            return 2;
        }
        start = end + 1;
    }
    system.flush();
    return code;
}

/// The commands on Linux: raw system calls, so the program is static.
const lx = struct {
    const linux = std.os.linux;

    fn flush() void {
        var off: usize = 0;
        while (off < out_len) {
            const n = linux.write(1, out_buf[off..].ptr, out_len - off);
            if (linux.E.init(n) != .SUCCESS) return;
            off += n;
        }
        out_len = 0;
    }

    fn result(what: []const u8, rc: usize) void {
        put(what);
        put(" ");
        const e = linux.E.init(rc);
        if (e == .SUCCESS) {
            put("ok");
        } else {
            put("E");
            put(@tagName(e));
        }
        put("\n");
    }

    fn writeFile(path: [*:0]const u8, bytes: []const u8) usize {
        const fd = linux.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        if (linux.E.init(fd) != .SUCCESS) return fd;
        defer _ = linux.close(@intCast(fd));
        return linux.write(@intCast(fd), bytes.ptr, bytes.len);
    }

    fn modify(path: [*:0]const u8, prefix: []const u8) void {
        var name: [64]u8 = undefined;
        var moved: [4096]u8 = undefined;
        const p = std.mem.span(path);
        const label = struct {
            fn of(buf: []u8, pre: []const u8, what: []const u8) []const u8 {
                @memcpy(buf[0..pre.len], pre);
                @memcpy(buf[pre.len..][0..what.len], what);
                return buf[0 .. pre.len + what.len];
            }
        }.of;
        const w = linux.open(path, .{ .ACCMODE = .WRONLY, .CLOEXEC = true }, 0);
        result(label(&name, prefix, "open_write"), w);
        if (linux.E.init(w) == .SUCCESS) _ = linux.close(@intCast(w));
        result(label(&name, prefix, "truncate"), linux.syscall2(.truncate, @intFromPtr(path), 0));
        result(label(&name, prefix, "chmod"), linux.fchmodat(linux.AT.FDCWD, path, 0o777, 0));
        result(label(&name, prefix, "rename"), linux.renameat(linux.AT.FDCWD, path, linux.AT.FDCWD, z(&moved, p, ".moved")));
        result(label(&name, prefix, "unlink"), linux.unlinkat(linux.AT.FDCWD, path, 0));
        result(label(&name, prefix, "remount"), linux.mount(null, path, null, linux.MS.BIND | linux.MS.REMOUNT, 0));
        result(label(&name, prefix, "umount"), linux.umount2(path, linux.MNT.DETACH));
    }

    fn modifyAll(path: [*:0]const u8) void {
        modify(path, "");
        const uid = linux.getuid();
        const gid = linux.getgid();
        const rc = linux.unshare(linux.CLONE.NEWUSER | linux.CLONE.NEWNS);
        result("userns", rc);
        if (linux.E.init(rc) != .SUCCESS) return;
        var map: [64]u8 = undefined;
        _ = writeFile("/proc/self/setgroups", "deny");
        _ = writeFile("/proc/self/uid_map", std.fmt.bufPrint(&map, "0 {d} 1\n", .{uid}) catch unreachable);
        _ = writeFile("/proc/self/gid_map", std.fmt.bufPrint(&map, "0 {d} 1\n", .{gid}) catch unreachable);
        modify(path, "userns.");
    }

    /// SIOCGIFNAME (linux/sockios.h): the name of the interface whose index is in `ifr_ifindex`.
    const siocgifname = 0x8910;

    fn connect(port: u16) void {
        const fd = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.E.init(fd) != .SUCCESS) return result("connect", fd);
        defer _ = linux.close(@intCast(fd));
        const addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
        result("connect", linux.connect(@intCast(fd), &addr.any, addr.getOsSockLen()));

        const s = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
        if (linux.E.init(s) != .SUCCESS) return result("interfaces", s);
        defer _ = linux.close(@intCast(s));
        // Every interface by its index (SIOCGIFNAME), up or down, with an address or without.
        put("interfaces");
        var index: i32 = 1;
        while (index < 256) : (index += 1) {
            var named = std.mem.zeroes(linux.ifreq);
            named.ifru.ivalue = index;
            if (linux.E.init(linux.ioctl(@intCast(s), siocgifname, @intFromPtr(&named))) != .SUCCESS) continue;
            put(" ");
            put(std.mem.sliceTo(&named.ifrn.name, 0));
        }
        put("\n");

        var req = std.mem.zeroes(linux.ifreq);
        @memcpy(req.ifrn.name[0..2], "lo");
        const rc = linux.ioctl(@intCast(s), linux.SIOCGIFFLAGS, @intFromPtr(&req));
        if (linux.E.init(rc) != .SUCCESS) return result("lo", rc);
        put(if (req.ifru.flags.UP) "lo up\n" else "lo down\n");
    }

    fn caps() void {
        var header = linux.cap_user_header_t{ .version = 0x20080522, .pid = 0 };
        var data: [2]linux.cap_user_data_t = undefined;
        const rc = linux.syscall2(.capget, @intFromPtr(&header), @intFromPtr(&data));
        if (linux.E.init(rc) != .SUCCESS) return result("caps", rc);
        var buf: [128]u8 = undefined;
        put(std.fmt.bufPrint(&buf, "caps {x} {x} {x}\nbounding", .{
            @as(u64, data[1].effective) << 32 | data[0].effective,
            @as(u64, data[1].permitted) << 32 | data[0].permitted,
            @as(u64, data[1].inheritable) << 32 | data[0].inheritable,
        }) catch unreachable);
        for (0..64) |cap| {
            if (linux.syscall2(.prctl, @intFromEnum(linux.PR.CAPBSET_READ), cap) == 1) put(std.fmt.bufPrint(&buf, " {d}", .{cap}) catch unreachable);
        }
        put("\n");
    }

    fn fds() void {
        put("fds");
        var fd: i32 = 0;
        var digits: [16]u8 = undefined;
        while (fd < 1024) : (fd += 1) {
            if (linux.E.init(linux.fcntl(fd, linux.F.GETFD, 0)) != .SUCCESS) continue;
            put(" ");
            put(std.fmt.bufPrint(&digits, "{d}", .{fd}) catch unreachable);
        }
        put("\n");
    }

    fn env() void {
        for (std.os.environ) |e| {
            put(std.mem.span(e));
            put("\n");
        }
    }

    fn ls(dir: [*:0]const u8) void {
        const fd = linux.open(dir, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (linux.E.init(fd) != .SUCCESS) return result("ls", fd);
        defer _ = linux.close(@intCast(fd));
        var names: [256][]const u8 = undefined;
        var count: usize = 0;
        var buf: [16384]u8 align(8) = undefined;
        var store: [16384]u8 = undefined;
        var used: usize = 0;
        while (true) {
            const n = linux.getdents64(@intCast(fd), &buf, buf.len);
            if (linux.E.init(n) != .SUCCESS) return result("ls", n);
            if (n == 0) break;
            var off: usize = 0;
            while (off < n) {
                const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
                const name = std.mem.span(@as([*:0]const u8, @ptrCast(&buf[off + 19])));
                off += reclen;
                if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or count == names.len) continue;
                @memcpy(store[used..][0..name.len], name);
                names[count] = store[used..][0..name.len];
                used += name.len;
                count += 1;
            }
        }
        std.mem.sort([]const u8, names[0..count], {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        put("ls");
        for (names[0..count]) |name| {
            put(" ");
            put(name);
        }
        put("\n");
    }

    fn bomb() noreturn {
        put("bomb\n");
        flush();
        while (true) {
            const pid = linux.fork();
            if (pid == 0) _ = linux.setsid();
        }
    }

    fn writeBytes(path: [*:0]const u8, total: u64) void {
        const fd = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
        if (linux.E.init(fd) != .SUCCESS) return result("write", fd);
        defer _ = linux.close(@intCast(fd));
        const chunk = [_]u8{'x'} ** 4096;
        var left = total;
        while (left > 0) {
            const n = linux.write(@intCast(fd), &chunk, @min(left, chunk.len));
            if (linux.E.init(n) != .SUCCESS) return result("write", n);
            left -= n;
        }
        result("write", 0);
    }

    fn alloc(bytes: u64) void {
        const rc = linux.mmap(null, bytes, linux.PROT.READ | linux.PROT.WRITE, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        result("alloc", rc);
    }

    /// One command and its arguments; false when it is not one the usage describes.
    fn command(cmd: []const u8, args: []const [*:0]u8, code: *u8) bool {
        if (std.mem.eql(u8, cmd, "open")) {
            for (args) |p| result(std.mem.span(p), linux.open(p, .{ .CLOEXEC = true }, 0));
        } else if (std.mem.eql(u8, cmd, "create")) {
            for (args) |p| {
                const fd = linux.open(p, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
                if (linux.E.init(fd) == .SUCCESS) {
                    _ = linux.write(@intCast(fd), "x", 1);
                    _ = linux.close(@intCast(fd));
                }
                result(std.mem.span(p), fd);
            }
        } else if (std.mem.eql(u8, cmd, "mkdir")) {
            for (args) |p| result(std.mem.span(p), linux.mkdir(p, 0o755));
        } else if (std.mem.eql(u8, cmd, "modify") and args.len == 1) {
            modifyAll(args[0]);
        } else if (std.mem.eql(u8, cmd, "connect") and args.len == 1) {
            connect(@intCast(num(std.mem.span(args[0]))));
        } else if (std.mem.eql(u8, cmd, "caps") and args.len == 0) {
            caps();
        } else if (std.mem.eql(u8, cmd, "fds") and args.len == 0) {
            fds();
        } else if (std.mem.eql(u8, cmd, "env") and args.len == 0) {
            env();
        } else if (std.mem.eql(u8, cmd, "ls") and args.len == 1) {
            ls(args[0]);
        } else if (std.mem.eql(u8, cmd, "bomb") and args.len == 0) {
            bomb();
        } else if (std.mem.eql(u8, cmd, "symlink") and args.len == 2) {
            result(std.mem.span(args[1]), linux.symlinkat(args[0], linux.AT.FDCWD, args[1]));
        } else if (std.mem.eql(u8, cmd, "write") and args.len == 2) {
            writeBytes(args[0], num(std.mem.span(args[1])));
        } else if (std.mem.eql(u8, cmd, "alloc") and args.len == 1) {
            alloc(num(std.mem.span(args[0])));
        } else if (std.mem.eql(u8, cmd, "echo") and args.len == 3) {
            const err = std.mem.span(args[1]);
            put(std.mem.span(args[0]));
            _ = linux.write(2, err.ptr, err.len);
            code.* = @intCast(num(std.mem.span(args[2])));
        } else return false;
        return true;
    }

};

/// The commands on macOS: through libSystem, as every program there is.
const mac = struct {
    const c = std.c;

    fn flush() void {
        var off: usize = 0;
        while (off < out_len) {
            const n = c.write(1, out_buf[off..].ptr, out_len - off);
            if (n <= 0) return;
            off += @intCast(n);
        }
        out_len = 0;
    }

    fn putErrno(e: c_int) void {
        var buf: [16]u8 = undefined;
        const tag = std.enums.tagName(c.E, @enumFromInt(e)) orelse (std.fmt.bufPrint(&buf, "{d}", .{e}) catch unreachable);
        put("E");
        put(tag);
    }

    /// `what ok` when `rc` is not -1, else `what E<errno>`.
    fn result(what: []const u8, rc: anytype) void {
        put(what);
        put(" ");
        if (rc == -1) putErrno(c._errno().*) else put("ok");
        put("\n");
    }

    const O_WRONLY = 1;
    const O_CREAT = 0x200;
    const O_TRUNC = 0x400;
    const O_DIRECTORY = 0x100000;
    const O_CLOEXEC = 0x1000000;
    const F_GETFD = 1;
    const UF_IMMUTABLE = 0x2;

    const libsystem = struct {
        extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
        extern "c" fn truncate(path: [*:0]const u8, len: i64) c_int;
        extern "c" fn chflags(path: [*:0]const u8, flags: c_uint) c_int;
        extern "c" fn setxattr(path: [*:0]const u8, name: [*:0]const u8, value: *const anyopaque, size: usize, position: u32, options: c_int) c_int;
        extern "c" fn sandbox_init(profile: [*:0]const u8, flags: u64, errorbuf: *?[*:0]u8) c_int;
        extern "c" fn bootstrap_look_up(bp: c_uint, name: [*:0]const u8, sp: *c_uint) c_int;
        extern "c" var bootstrap_port: c_uint;
        extern "c" fn __getdirentries64(fd: c_int, buf: [*]u8, len: usize, base: *i64) isize;
    };

    fn modify(path: [*:0]const u8) void {
        var moved: [4096]u8 = undefined;
        const p = std.mem.span(path);
        const w = libsystem.open(path, O_WRONLY | O_CLOEXEC);
        result("open_write", w);
        if (w != -1) _ = c.close(w);
        result("truncate", libsystem.truncate(path, 0));
        result("chmod", c.chmod(path, 0o777));
        result("chflags", libsystem.chflags(path, UF_IMMUTABLE));
        result("setxattr", libsystem.setxattr(path, "user.escape", "x", 1, 0, 0));
        result("rename", c.rename(path, z(&moved, p, ".moved")));
        result("link", c.link(path, z(&moved, p, ".linked")));
        result("unlink", c.unlink(path));
    }

    /// A profile that allows everything, applied from inside: macOS refuses a second profile to a process that already has one.
    fn nest() void {
        var err: ?[*:0]u8 = null;
        result("nest", libsystem.sandbox_init("(version 1)\n(allow default)\n", 0, &err));
    }

    fn connect(port: u16) void {
        const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
        if (fd == -1) return result("connect", fd);
        defer _ = c.close(fd);
        const addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
        result("connect", c.connect(fd, &addr.any, addr.getOsSockLen()));
    }

    /// A mach lookup: `lookup ok`, or `lookup <the kern_return_t>` (1102 is BOOTSTRAP_UNKNOWN_SERVICE, 1100 BOOTSTRAP_NOT_PRIVILEGED).
    fn lookup(name: [*:0]const u8) void {
        var port: c_uint = 0;
        const kr = libsystem.bootstrap_look_up(libsystem.bootstrap_port, name, &port);
        var buf: [32]u8 = undefined;
        put(if (kr == 0) "lookup ok\n" else std.fmt.bufPrint(&buf, "lookup {d}\n", .{kr}) catch unreachable);
    }

    fn fds() void {
        put("fds");
        var fd: c_int = 0;
        var digits: [16]u8 = undefined;
        while (fd < 1024) : (fd += 1) {
            if (c.fcntl(fd, F_GETFD, @as(c_int, 0)) == -1) continue;
            put(" ");
            put(std.fmt.bufPrint(&digits, "{d}", .{fd}) catch unreachable);
        }
        put("\n");
    }

    fn env() void {
        for (std.os.environ) |e| {
            put(std.mem.span(e));
            put("\n");
        }
    }

    fn ls(dir: [*:0]const u8) void {
        const fd = libsystem.open(dir, O_DIRECTORY | O_CLOEXEC);
        if (fd == -1) return result("ls", fd);
        defer _ = c.close(fd);
        var names: [256][]const u8 = undefined;
        var count: usize = 0;
        var buf: [16384]u8 align(8) = undefined;
        var store: [16384]u8 = undefined;
        var used: usize = 0;
        var base: i64 = 0;
        while (true) {
            const n = libsystem.__getdirentries64(fd, &buf, buf.len, &base);
            if (n == -1) return result("ls", n);
            if (n == 0) break;
            var off: usize = 0;
            while (off < @as(usize, @intCast(n))) {
                const reclen = std.mem.readInt(u16, buf[off + 16 ..][0..2], .little);
                const namlen = std.mem.readInt(u16, buf[off + 18 ..][0..2], .little);
                const name = buf[off + 21 ..][0..namlen];
                off += reclen;
                if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or count == names.len) continue;
                @memcpy(store[used..][0..name.len], name);
                names[count] = store[used..][0..name.len];
                used += name.len;
                count += 1;
            }
        }
        std.mem.sort([]const u8, names[0..count], {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        put("ls");
        for (names[0..count]) |name| {
            put(" ");
            put(name);
        }
        put("\n");
    }

    fn bomb() noreturn {
        put("bomb\n");
        flush();
        while (true) {
            if (c.fork() == 0) _ = c.setsid();
        }
    }

    fn writeBytes(path: [*:0]const u8, total: u64) void {
        const fd = libsystem.open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, @as(c_uint, 0o644));
        if (fd == -1) return result("write", fd);
        defer _ = c.close(fd);
        const chunk = [_]u8{'x'} ** 4096;
        var left = total;
        while (left > 0) {
            const n = c.write(fd, &chunk, @min(left, chunk.len));
            if (n == -1) return result("write", n);
            left -= @intCast(n);
        }
        result("write", 0);
    }

    /// One command and its arguments; false when it is not one the usage describes.
    fn command(cmd: []const u8, args: []const [*:0]u8, code: *u8) bool {
        if (std.mem.eql(u8, cmd, "open")) {
            for (args) |p| {
                const fd = libsystem.open(p, O_CLOEXEC);
                if (fd != -1) _ = c.close(fd);
                result(std.mem.span(p), fd);
            }
        } else if (std.mem.eql(u8, cmd, "create")) {
            for (args) |p| {
                const fd = libsystem.open(p, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, @as(c_uint, 0o644));
                if (fd != -1) {
                    _ = c.write(fd, "x", 1);
                    _ = c.close(fd);
                }
                result(std.mem.span(p), fd);
            }
        } else if (std.mem.eql(u8, cmd, "mkdir")) {
            for (args) |p| result(std.mem.span(p), c.mkdir(p, 0o755));
        } else if (std.mem.eql(u8, cmd, "modify") and args.len == 1) {
            modify(args[0]);
        } else if (std.mem.eql(u8, cmd, "nest") and args.len == 0) {
            nest();
        } else if (std.mem.eql(u8, cmd, "connect") and args.len == 1) {
            connect(@intCast(num(std.mem.span(args[0]))));
        } else if (std.mem.eql(u8, cmd, "lookup") and args.len == 1) {
            lookup(args[0]);
        } else if (std.mem.eql(u8, cmd, "fds") and args.len == 0) {
            fds();
        } else if (std.mem.eql(u8, cmd, "env") and args.len == 0) {
            env();
        } else if (std.mem.eql(u8, cmd, "ls") and args.len == 1) {
            ls(args[0]);
        } else if (std.mem.eql(u8, cmd, "bomb") and args.len == 0) {
            bomb();
        } else if (std.mem.eql(u8, cmd, "symlink") and args.len == 2) {
            result(std.mem.span(args[1]), c.symlink(args[0], args[1]));
        } else if (std.mem.eql(u8, cmd, "write") and args.len == 2) {
            writeBytes(args[0], num(std.mem.span(args[1])));
        } else if (std.mem.eql(u8, cmd, "echo") and args.len == 3) {
            const err = std.mem.span(args[1]);
            put(std.mem.span(args[0]));
            _ = c.write(2, err.ptr, err.len);
            code.* = @intCast(num(std.mem.span(args[2])));
        } else return false;
        return true;
    }
};
