//! toy-nfs: an NFS version 3 server that holds one read-only file, the service of the black-box test that mounts NFS on a Mac (rules/blackbox/tests,
//! `loopback_nfs`; its driver is nfs_driver.zig). It speaks ONC RPC, MOUNT and NFS itself (nfs_proto.zig), over TCP on 127.0.0.1 and over UDP on the same
//! port, which is the pair `mount_nfs` of a Mac wants:
//!
//!   toy-nfs SOCKET
//!
//! It binds a TCP listener on `127.0.0.1` port 0 and a UDP socket on the port the system chose (the system picks the TCP port alone, so its UDP twin may be
//! taken by another program: then the next pick is tried, at most 16 in all), and then listens on the Unix socket SOCKET, a path as the process's working
//! directory resolves it (the driver gives a relative name, because a Unix socket path is at most 104 bytes on a Mac and the root a job runs in is deep).
//! A job that was not given Unix sockets (the platform property `kbf-network=loopback`) fails there, with `EPERM`: toy-nfs says so on stderr and exits 1,
//! which is what the red-by-design test shows. When it listens it says `serving greeting.txt on 127.0.0.1:PORT (tcp and udp)` on stdout, and serves each
//! TCP connection on a thread of its own and the datagrams on one more.
//!
//! The main thread takes ONE control connection on the Unix socket, writes the port in decimal and a newline, and reads until the peer writes `stop\n` or
//! closes; then it removes the socket file and exits 0. A fixture of the tests: it is not measured (rules/blackbox/BUCK).

const std = @import("std");
const posix = std.posix;
const proto = @import("nfs_proto.zig");

const loopback = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, 0);

/// The most ports `bindBoth` takes from the system before it gives up.
const PORT_PICKS = 16;

/// The memory the serving threads use; they share it, and it is safe for that.
const heap = std.heap.page_allocator;

const Bound = struct { listener: std.net.Server, port: u16, udp: posix.socket_t };

/// A TCP listener on a port of 127.0.0.1 the system chose, and a UDP socket on the same port.
fn bindBoth() !Bound {
    var last: anyerror = error.AddressInUse;
    for (0..PORT_PICKS) |_| {
        var listener = try loopback.listen(.{});
        const port = listener.listen_address.getPort();
        const udp = try posix.socket(posix.AF.INET, posix.SOCK.DGRAM, 0);
        const at = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
        posix.bind(udp, &at.any, at.getOsSockLen()) catch |e| {
            last = e;
            posix.close(udp);
            listener.deinit();
            continue;
        };
        return .{ .listener = listener, .port = port, .udp = udp };
    }
    return last;
}

/// Answers the calls of one TCP connection until the peer closes it.
fn serveConnection(stream: std.net.Stream) void {
    defer stream.close();
    while (true) {
        const call = (proto.readRecord(heap, stream, proto.MAX_RECORD) catch return) orelse return;
        defer heap.free(call);
        const reply = (proto.answer(heap, call) catch return) orelse return;
        defer heap.free(reply);
        const framed = proto.frame(heap, reply) catch return;
        defer heap.free(framed);
        stream.writeAll(framed) catch return;
    }
}

fn acceptLoop(listener: *std.net.Server) void {
    while (true) {
        const conn = listener.accept() catch return;
        const t = std.Thread.spawn(.{}, serveConnection, .{conn.stream}) catch {
            conn.stream.close();
            continue;
        };
        t.detach();
    }
}

/// Answers the datagrams of `udp`, one call each.
fn serveDatagrams(udp: posix.socket_t) void {
    const buf = heap.alloc(u8, 65_536) catch return;
    defer heap.free(buf);
    while (true) {
        var from: posix.sockaddr.storage = undefined;
        var from_len: posix.socklen_t = @sizeOf(posix.sockaddr.storage);
        const n = posix.recvfrom(udp, buf, 0, @ptrCast(&from), &from_len) catch return;
        const reply = (proto.answer(heap, buf[0..n]) catch return) orelse continue;
        defer heap.free(reply);
        _ = posix.sendto(udp, reply, 0, @ptrCast(&from), from_len) catch {};
    }
}

fn say(out: std.fs.File, comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    out.writeAll(line) catch {};
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(heap);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    if (argv.len != 2) {
        say(std.fs.File.stderr(), "usage: toy-nfs SOCKET", .{});
        return 2;
    }
    const socket_path = argv[1];

    var bound = bindBoth() catch |e| {
        say(std.fs.File.stderr(), "toy-nfs: cannot bind 127.0.0.1 (tcp and udp): {s}", .{@errorName(e)});
        return 1;
    };
    const address = std.net.Address.initUnix(socket_path) catch |e| {
        say(std.fs.File.stderr(), "toy-nfs: cannot listen on the Unix socket {s}: {s}", .{ socket_path, @errorName(e) });
        return 1;
    };
    var control = address.listen(.{}) catch |e| {
        say(std.fs.File.stderr(), "toy-nfs: cannot listen on the Unix socket {s}: {s}", .{ socket_path, @errorName(e) });
        return 1;
    };
    say(std.fs.File.stdout(), "toy-nfs: serving {s} on 127.0.0.1:{d} (tcp and udp)", .{ proto.FILE_NAME, bound.port });

    const accepting = std.Thread.spawn(.{}, acceptLoop, .{&bound.listener}) catch return 1;
    accepting.detach();
    const datagrams = std.Thread.spawn(.{}, serveDatagrams, .{bound.udp}) catch return 1;
    datagrams.detach();

    const peer = control.accept() catch |e| {
        say(std.fs.File.stderr(), "toy-nfs: cannot take the control connection: {s}", .{@errorName(e)});
        return 1;
    };
    var port_line: [16]u8 = undefined;
    peer.stream.writeAll(std.fmt.bufPrint(&port_line, "{d}\n", .{bound.port}) catch return 1) catch return 1;
    var seen: [64]u8 = undefined;
    var len: usize = 0;
    while (std.mem.indexOf(u8, seen[0..len], "stop\n") == null) {
        if (len == seen.len) {
            // Keep the tail: `stop\n` may straddle the end of what is held.
            std.mem.copyForwards(u8, seen[0..4], seen[len - 4 .. len]);
            len = 4;
        }
        const n = peer.stream.read(seen[len..]) catch break;
        if (n == 0) break;
        len += n;
    }
    peer.stream.close();
    control.deinit();
    std.fs.cwd().deleteFile(socket_path) catch {};
    return 0;
}
