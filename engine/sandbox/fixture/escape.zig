//! escape: the program the sandbox's farm tests (isolation_test.zig) run inside the sandbox. Each command tries one thing an action must
//! not be able to do, or reports one fact about where it runs, and prints one `<what> <result>` line per attempt: `ok`, or the error
//! name of the refused call (`EROFS`). It is a fixture of those tests, built static so it needs nothing in the sandbox but itself, and it
//! decides nothing: the tests hold its lines to what the sandbox must give.
//!
//! usage: escape COMMAND [ARG...] [+ COMMAND [ARG...]]...   the commands in order; a COMMAND is one of:
//!
//!        open PATH...            open each PATH for reading
//!        create PATH...          create each PATH and write a byte to it
//!        mkdir PATH...           make each directory PATH
//!        modify PATH             every way to change the file PATH, then the same from a user namespace of its own
//!        connect PORT            a TCP connect to 127.0.0.1:PORT; the names of the network's interfaces; whether lo is up
//!        caps                    the effective, permitted and inheritable capability sets, and the capabilities left in the bounding set
//!        fds                     the open descriptors below 1024
//!        env                     the environment, one variable a line
//!        ls DIR                  the names in DIR, sorted
//!        bomb                    prints `bomb`, then forks for ever; every child leaves the process group with setsid
//!        symlink TARGET PATH     makes the symbolic link PATH with the text TARGET
//!        write PATH BYTES        writes BYTES bytes to a new file PATH
//!        alloc BYTES             maps BYTES bytes of memory
//!        echo OUT ERR CODE       writes OUT to stdout and ERR to stderr, exits with CODE

const std = @import("std");
const linux = std.os.linux;

var out_buf: [65536]u8 = undefined;
var out_len: usize = 0;

fn put(bytes: []const u8) void {
    const n = @min(bytes.len, out_buf.len - out_len);
    @memcpy(out_buf[out_len..][0..n], bytes[0..n]);
    out_len += n;
}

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

fn num(text: []const u8) u64 {
    return std.fmt.parseInt(u64, text, 10) catch 0;
}

fn z(buf: []u8, a: []const u8, b: []const u8) [*:0]const u8 {
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..][0..b.len], b);
    buf[a.len + b.len] = 0;
    return buf[0 .. a.len + b.len :0].ptr;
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

/// The commands of the command line, separated by `+`, run in order.
pub fn main() u8 {
    const argv = std.os.argv;
    var code: u8 = 0;
    var start: usize = 1;
    while (start < argv.len) {
        var end = start;
        while (end < argv.len and !std.mem.eql(u8, std.mem.span(argv[end]), "+")) end += 1;
        if (!command(std.mem.span(argv[start]), argv[start + 1 .. end], &code)) {
            flush();
            return 2;
        }
        start = end + 1;
    }
    flush();
    return code;
}
