//! toy-nfs (nfs.zig) as a process, the program a Mac black-box test packages: started in a directory of the case's own with a relative socket name, it
//! gives the port on the control socket and answers an RPC NULL call over TCP and a MOUNT `MNT` of `/` over UDP on that port; it stops on `stop\n`
//! having removed the socket file. And the failure the test without the loopback property shows: a socket name it cannot bind is exit status 1 with
//! one line saying so. Nothing here asserts a time: the test blocks on toy-nfs's `serving` line, which it prints once its control socket listens, then
//! connects once, and each side blocks on the stream it is reading.

const std = @import("std");
const posix = std.posix;
const proto = @import("nfs_proto.zig");
const t = std.testing;

fn tool(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const v = std.process.getEnvVarOwned(a, name) catch {
        std.debug.print("the test target does not pass {s} (env_tools), so that program cannot be run\n", .{name});
        return error.TestToolMissing;
    };
    return std.fs.cwd().realpathAlloc(a, v);
}

fn words(a: std.mem.Allocator, ws: []const u32) ![]u8 {
    const out = try a.alloc(u8, ws.len * 4);
    for (ws, 0..) |w, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], w, .big);
    return out;
}

/// The control socket's relative name, from the test's working directory: `std.testing.tmpDir` makes its directory at `.zig-cache/tmp/<sub_path>`
/// below the working directory. Relative, because a Unix socket's absolute path in a build's sandbox can pass the 108 bytes the kernel takes.
fn controlPath(a: std.mem.Allocator, tmp: *const std.testing.TmpDir) ![]u8 {
    return std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/toy-nfs.sock", .{tmp.sub_path});
}

test "toy-nfs gives its port, answers NULL over TCP and MNT over UDP, and stops on stop" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var child = std.process.Child.init(&.{ try tool(a, "TOY_NFS"), "toy-nfs.sock" }, a);
    child.cwd_dir = tmp.dir;
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Pipe;
    try child.spawn();
    errdefer _ = child.kill() catch {};

    // What it says on stdout once its sockets listen, the control socket among them; read before anything else, so nothing waits for a time. An end
    // of the stream before the line is toy-nfs ending before it listened.
    var said: [128]u8 = undefined;
    var m: usize = 0;
    while (m < said.len) {
        const got = try child.stdout.?.read(said[m .. m + 1]);
        if (got == 0) return error.ToyNfsEndedBeforeItListened;
        if (said[m] == '\n') break;
        m += 1;
    }

    const stream = try std.net.connectUnixSocket(try controlPath(a, &tmp));
    defer stream.close();

    var line: [32]u8 = undefined;
    var n: usize = 0;
    while (n < line.len) {
        const got = try stream.read(line[n .. n + 1]);
        if (got == 0 or line[n] == '\n') break;
        n += 1;
    }
    const port = try std.fmt.parseInt(u16, line[0..n], 10);
    try t.expect(port != 0);

    const want_said = try std.fmt.allocPrint(a, "toy-nfs: serving greeting.txt on 127.0.0.1:{d} (tcp and udp)", .{port});
    try t.expectEqualStrings(want_said, said[0..m]);

    // NULL of NFS over TCP, one record each way.
    const null_call = try words(a, &.{ 0x42, 0, 2, proto.NFS_PROGRAM, 3, 0, 0, 0, 0, 0 });
    const addr = std.net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
    const tcp = try std.net.tcpConnectToAddress(addr);
    defer tcp.close();
    try tcp.writeAll(try proto.frame(a, null_call));
    const tcp_reply = (try proto.readRecord(a, tcp, proto.MAX_RECORD)).?;
    try t.expectEqualSlices(u8, try words(a, &.{ 0x42, 1, 0, 0, 0, proto.SUCCESS }), tcp_reply);

    // MNT of "/" over UDP on the same port.
    const mnt_call = try std.mem.concat(a, u8, &.{ try words(a, &.{ 0x43, 0, 2, proto.MOUNT_PROGRAM, 3, proto.MNT, 0, 0, 0, 0 }), try words(a, &.{ 1 }), "/\x00\x00\x00" });
    const udp = try posix.socket(posix.AF.INET, posix.SOCK.DGRAM, 0);
    defer posix.close(udp);
    _ = try posix.sendto(udp, mnt_call, 0, &addr.any, addr.getOsSockLen());
    var datagram: [512]u8 = undefined;
    const got = try posix.recvfrom(udp, &datagram, 0, null, null);
    try t.expectEqualSlices(u8, try std.mem.concat(a, u8, &.{ try words(a, &.{ 0x43, 1, 0, 0, 0, proto.SUCCESS }), try words(a, &.{ 0, 8, 0, 1, 1, 1 }) }), datagram[0..got]);

    try stream.writeAll("stop\n");
    const term = try child.wait();
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, term);
    try t.expectError(error.FileNotFound, tmp.dir.statFile("toy-nfs.sock"));
}

test "a socket name in a directory that does not exist is exit status 1 and one line saying so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const result = try std.process.Child.run(.{
        .allocator = a,
        .argv = &.{ try tool(a, "TOY_NFS"), "missing/toy-nfs.sock" },
        .cwd_dir = tmp.dir,
    });
    try t.expectEqual(std.process.Child.Term{ .Exited = 1 }, result.term);
    try t.expectEqualStrings("toy-nfs: cannot listen on the Unix socket missing/toy-nfs.sock: FileNotFound\n", result.stderr);
    try t.expectEqualStrings("", result.stdout);
}
