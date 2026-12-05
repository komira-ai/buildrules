//! proxy.zig on real loopback sockets. Every wait is for an event: a connection accepted, bytes received, an end or a reset seen. Nothing sleeps and nothing
//! has a time limit; a case that goes wrong blocks until the test runner's own limit. Ports are the system's (port 0).

const std = @import("std");
const proxy = @import("proxy.zig");
const posix = std.posix;
const net = std.net;
const t = std.testing;

fn loopback(port: u16) net.Address {
    return net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
}

fn sendAll(fd: posix.fd_t, bytes: []const u8) !void {
    var sent: usize = 0;
    while (sent < bytes.len) sent += try posix.send(fd, bytes[sent..], posix.MSG.NOSIGNAL);
}

/// Reads exactly `n` bytes, or fails with `EndOfStream` when the connection ended first.
fn recvExact(a: std.mem.Allocator, fd: posix.fd_t, n: usize) ![]u8 {
    const out = try a.alloc(u8, n);
    var got: usize = 0;
    while (got < n) {
        const k = try posix.recv(fd, out[got..], 0);
        if (k == 0) return error.EndOfStream;
        got += k;
    }
    return out;
}

const Ending = enum { eof, reset };

const Received = struct { data: []u8, ending: Ending };

/// Reads until the connection ends, and says how: an end of stream, or a reset.
fn recvUntilEnd(a: std.mem.Allocator, fd: posix.fd_t) !Received {
    var all: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = posix.recv(fd, &buf, 0) catch |e| switch (e) {
            error.ConnectionResetByPeer => return .{ .data = try all.toOwnedSlice(a), .ending = .reset },
            else => return e,
        };
        if (n == 0) return .{ .data = try all.toOwnedSlice(a), .ending = .eof };
        try all.appendSlice(a, buf[0..n]);
    }
}

/// A connection through the proxy: the client's socket, and the upstream's end of it.
const Conn = struct {
    client: posix.fd_t,
    upstream: posix.fd_t,
    /// The port of the proxy's upstream socket, as the upstream sees its peer.
    up_port: u16,

    fn closeClient(self: *Conn) void {
        if (self.client >= 0) posix.close(self.client);
        self.client = -1;
    }

    fn closeUpstream(self: *Conn) void {
        if (self.upstream >= 0) posix.close(self.upstream);
        self.upstream = -1;
    }

    fn close(self: *Conn) void {
        self.closeClient();
        self.closeUpstream();
    }
};

/// An upstream listener of the test and a proxy in front of it.
const Rig = struct {
    server: net.Server,
    proxy: *proxy.Proxy,
    accepted: usize = 0,
    stopped: bool = false,

    fn init() !Rig {
        var server = try loopback(0).listen(.{});
        errdefer server.deinit();
        const p = try proxy.Proxy.start(t.allocator, server.listen_address);
        return .{ .server = server, .proxy = p };
    }

    fn deinit(self: *Rig) void {
        if (!self.stopped) self.proxy.stop();
        self.server.deinit();
    }

    fn stop(self: *Rig) void {
        self.proxy.stop();
        self.stopped = true;
    }

    /// A client connects to the proxy and the upstream accepts the proxy's connection; returns once the proxy has the pair in its table.
    fn connect(self: *Rig) !Conn {
        const c = try net.tcpConnectToAddress(loopback(self.proxy.port()));
        errdefer posix.close(c.handle);
        const acc = try self.server.accept();
        errdefer posix.close(acc.stream.handle);
        self.accepted += 1;
        self.proxy.waitForPairs(self.accepted);
        var peer: net.Address = undefined;
        var len: posix.socklen_t = @sizeOf(net.Address);
        try posix.getpeername(acc.stream.handle, &peer.any, &len);
        return .{ .client = c.handle, .upstream = acc.stream.handle, .up_port = peer.getPort() };
    }
};

fn expectWouldBlock(fd: posix.fd_t) !void {
    var b: [1]u8 = undefined;
    try t.expectError(error.WouldBlock, posix.recv(fd, &b, posix.MSG.DONTWAIT));
}

// ---- forwarding ------------------------------------------------------------------------------------------------------------------------------

test "bytes go both ways, in order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try sendAll(c.client, "hello");
    try t.expectEqualStrings("hello", try recvExact(a, c.upstream, 5));
    try sendAll(c.upstream, "world");
    try t.expectEqualStrings("world", try recvExact(a, c.client, 5));
    try sendAll(c.client, "a");
    try sendAll(c.client, "b");
    try sendAll(c.client, "c");
    try t.expectEqualStrings("abc", try recvExact(a, c.upstream, 3));
}

fn writeAll(fd: posix.fd_t, bytes: []const u8) void {
    sendAll(fd, bytes) catch |e| std.debug.panic("send failed: {s}", .{@errorName(e)});
}

test "a megabyte each way at once arrives whole and in order, through buffers much smaller than it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    const size = 1 << 20;
    const up = try a.alloc(u8, size);
    const down = try a.alloc(u8, size);
    for (up, down, 0..) |*u, *d, i| {
        u.* = @truncate(i *% 31);
        d.* = @truncate(i *% 17 +% 5);
    }
    const w1 = try std.Thread.spawn(.{}, writeAll, .{ c.client, up });
    const w2 = try std.Thread.spawn(.{}, writeAll, .{ c.upstream, down });
    const got_up = try recvExact(a, c.upstream, size);
    const got_down = try recvExact(a, c.client, size);
    w1.join();
    w2.join();
    try t.expectEqualSlices(u8, up, got_up);
    try t.expectEqualSlices(u8, down, got_down);
}

test "a half close is passed on, and the other direction goes on working until it ends too" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try sendAll(c.client, "request");
    try posix.shutdown(c.client, .send);
    const at_upstream = try recvUntilEnd(a, c.upstream);
    try t.expectEqualStrings("request", at_upstream.data);
    try t.expectEqual(Ending.eof, at_upstream.ending);
    try sendAll(c.upstream, "late answer");
    try t.expectEqualStrings("late answer", try recvExact(a, c.client, 11));
    c.closeUpstream();
    const at_client = try recvUntilEnd(a, c.client);
    try t.expectEqual(@as(usize, 0), at_client.data.len);
    try t.expectEqual(Ending.eof, at_client.ending);
    // A fault of a pair that has ended (or is ending) has nothing to wait for.
    try t.expectEqual(@as(u32, 1), rig.proxy.fault(.reset));
}

test "a peer that resets resets the other end of its pair" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    proxy.closeReset(c.client);
    c.client = -1;
    const at_upstream = try recvUntilEnd(a, c.upstream);
    try t.expectEqual(Ending.reset, at_upstream.ending);
    try t.expectEqual(@as(usize, 0), at_upstream.data.len);
}

test "a client is reset when the upstream cannot be reached" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The address of a listener that has been closed again: nothing is there.
    var gone = try loopback(0).listen(.{});
    const address = gone.listen_address;
    gone.deinit();
    const p = try proxy.Proxy.start(t.allocator, address);
    defer p.stop();
    const client = try net.tcpConnectToAddress(loopback(p.port()));
    defer posix.close(client.handle);
    const got = try recvUntilEnd(a, client.handle);
    try t.expectEqual(Ending.reset, got.ending);
    try t.expectEqual(@as(usize, 0), got.data.len);
}

test "a proxy that has no connection starts and stops" {
    const p = try proxy.Proxy.start(t.allocator, loopback(1));
    try t.expect(p.port() != 0);
    try t.expectEqual(@as(u32, 0), p.generationNow());
    try t.expectEqual(@as(?u32, null), p.generationOf(0));
    p.stop();
}

// ---- the faults ----------------------------------------------------------------------------------------------------------------------------

test "reset: what was sent before the fault arrives, then both ends read a reset" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try sendAll(c.client, "req");
    try sendAll(c.upstream, "ops");
    try t.expectEqual(@as(u32, 1), rig.proxy.fault(.reset));
    const at_client = try recvUntilEnd(a, c.client);
    try t.expectEqualStrings("ops", at_client.data);
    try t.expectEqual(Ending.reset, at_client.ending);
    const at_upstream = try recvUntilEnd(a, c.upstream);
    try t.expectEqualStrings("req", at_upstream.data);
    try t.expectEqual(Ending.reset, at_upstream.ending);
}

test "reset: an answer longer than one buffer, written before the fault, arrives whole before the reset" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    const answer = try a.alloc(u8, 40_000);
    for (answer, 0..) |*b, i| b.* = @truncate(i *% 7);
    try sendAll(c.upstream, answer);
    _ = rig.proxy.fault(.reset);
    const at_client = try recvUntilEnd(a, c.client);
    try t.expectEqualSlices(u8, answer, at_client.data);
    try t.expectEqual(Ending.reset, at_client.ending);
}

test "reset: every pair that exists is cut, and one accepted afterwards is forwarded in the new generation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var conns: [6]Conn = undefined;
    for (&conns) |*c| c.* = try rig.connect();
    defer for (&conns) |*c| c.close();
    for (conns) |c| try t.expectEqual(@as(?u32, 0), rig.proxy.generationOf(c.up_port));
    try t.expectEqual(@as(u32, 1), rig.proxy.fault(.reset));
    for (&conns) |*c| {
        try t.expectEqual(Ending.reset, (try recvUntilEnd(a, c.client)).ending);
        try t.expectEqual(Ending.reset, (try recvUntilEnd(a, c.upstream)).ending);
    }
    var after = try rig.connect();
    defer after.close();
    try t.expectEqual(@as(?u32, 1), rig.proxy.generationOf(after.up_port));
    try t.expectEqual(@as(u32, 1), rig.proxy.generationNow());
    try sendAll(after.client, "ping");
    try t.expectEqualStrings("ping", try recvExact(a, after.upstream, 4));
    try sendAll(after.upstream, "pong");
    try t.expectEqualStrings("pong", try recvExact(a, after.client, 4));
}

test "blackhole: nothing is forwarded after it, no end is seen, and the sockets are closed by the stop" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try sendAll(c.client, "before");
    try t.expectEqualStrings("before", try recvExact(a, c.upstream, 6));
    try sendAll(c.upstream, "ops");
    try t.expectEqualStrings("ops", try recvExact(a, c.client, 3));
    try t.expectEqual(@as(u32, 1), rig.proxy.fault(.blackhole));
    try sendAll(c.client, "after from the client");
    try sendAll(c.upstream, "after from the upstream");
    // Neither end has anything to read, and neither was told of an end.
    try expectWouldBlock(c.client);
    try expectWouldBlock(c.upstream);
    // The stop closes the proxy's sockets; what each side wrote after the fault was never forwarded.
    rig.stop();
    const at_upstream = try recvUntilEnd(a, c.upstream);
    try t.expectEqual(@as(usize, 0), at_upstream.data.len);
    const at_client = try recvUntilEnd(a, c.client);
    try t.expectEqual(@as(usize, 0), at_client.data.len);
}

test "blackhole: what was written before it is forwarded first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try sendAll(c.upstream, "operation names");
    try sendAll(c.client, "request");
    _ = rig.proxy.fault(.blackhole);
    // These were in the proxy's sockets when the fault was made, so they arrive though nothing does after it.
    try t.expectEqualStrings("operation names", try recvExact(a, c.client, 15));
    try t.expectEqualStrings("request", try recvExact(a, c.upstream, 7));
    try expectWouldBlock(c.client);
    try expectWouldBlock(c.upstream);
}

test "blackhole: a connection accepted after it is forwarded, and a later reset cuts the blackholed pair too" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var first = try rig.connect();
    defer first.close();
    try t.expectEqual(@as(u32, 1), rig.proxy.fault(.blackhole));
    // A second blackhole of the same pair is acknowledged too.
    try t.expectEqual(@as(u32, 2), rig.proxy.fault(.blackhole));
    var second = try rig.connect();
    defer second.close();
    try t.expectEqual(@as(?u32, 0), rig.proxy.generationOf(first.up_port));
    try t.expectEqual(@as(?u32, 2), rig.proxy.generationOf(second.up_port));
    try sendAll(second.client, "ping");
    try t.expectEqualStrings("ping", try recvExact(a, second.upstream, 4));
    try sendAll(second.upstream, "pong");
    try t.expectEqualStrings("pong", try recvExact(a, second.client, 4));
    try t.expectEqual(@as(u32, 3), rig.proxy.fault(.reset));
    for ([_]*Conn{ &first, &second }) |c| {
        try t.expectEqual(Ending.reset, (try recvUntilEnd(a, c.client)).ending);
        try t.expectEqual(Ending.reset, (try recvUntilEnd(a, c.upstream)).ending);
    }
}

test "the generation of a port is that of its pair, and a port that belongs to no pair has none" {
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    try t.expectEqual(@as(?u32, null), rig.proxy.generationOf(0));
    try t.expectEqual(@as(?u32, 0), rig.proxy.generationOf(c.up_port));
}

// ---- one direction of a pair -----------------------------------------------------------------------------------------------------------------

const Tcp = struct { a: posix.fd_t, b: posix.fd_t };

/// Two connected sockets.
fn tcpPair() !Tcp {
    var server = try loopback(0).listen(.{});
    defer server.deinit();
    const c = try net.tcpConnectToAddress(server.listen_address);
    const acc = try server.accept();
    return .{ .a = c.handle, .b = acc.stream.handle };
}

test "Flow: moves what is there, reports nothing moved when there is nothing, and passes on an end of stream once" {
    const src = try tcpPair();
    const dst = try tcpPair();
    defer posix.close(src.a);
    defer posix.close(src.b);
    defer posix.close(dst.a);
    defer posix.close(dst.b);
    var flow: proxy.Flow = .{};
    // src.a is written by the test, src.b is read by the flow, dst.a is written by the flow, dst.b is read by the test.
    try t.expect(!try flow.step(src.b, dst.a));
    try sendAll(src.a, "abc");
    try t.expect(try flow.step(src.b, dst.a));
    var buf: [8]u8 = undefined;
    try t.expectEqual(@as(usize, 3), try posix.recv(dst.b, &buf, 0));
    try t.expectEqualStrings("abc", buf[0..3]);
    try t.expect(flow.empty());
    try t.expect(!try flow.step(src.b, dst.a));
    try posix.shutdown(src.a, .send);
    try t.expect(try flow.step(src.b, dst.a));
    try t.expect(flow.eof and flow.shut);
    try t.expectEqual(@as(usize, 0), try posix.recv(dst.b, &buf, 0));
    // Once passed on, it is not passed on again, and nothing more is read.
    try t.expect(!try flow.step(src.b, dst.a));
}

test "Flow: a source that was reset, and a sink that has gone, are Broken" {
    const src = try tcpPair();
    const dst = try tcpPair();
    const live = try tcpPair();
    defer posix.close(src.b);
    defer posix.close(dst.a);
    defer posix.close(live.a);
    defer posix.close(live.b);
    var reset_flow: proxy.Flow = .{};
    proxy.closeReset(src.a);
    try t.expectError(error.Broken, reset_flow.step(src.b, dst.a));
    // The sink's peer reset: the sink's socket has the error already, so the first write to it fails.
    proxy.closeReset(dst.b);
    var gone: proxy.Flow = .{};
    try sendAll(live.a, "x");
    try t.expectError(error.Broken, gone.step(live.b, dst.a));
}

// ---- waiting for the peer's acknowledgement --------------------------------------------------------------------------------------------------

/// Reads one socket to its end on a thread of its own, and keeps what it got and how it ended.
const Drainer = struct {
    fd: posix.fd_t,
    got: usize = 0,
    ending: ?Ending = null,

    fn run(self: *Drainer) void {
        var buf: [64 * 1024]u8 = undefined;
        while (true) {
            const n = posix.recv(self.fd, &buf, 0) catch |e| {
                self.ending = if (e == error.ConnectionResetByPeer) .reset else null;
                return;
            };
            if (n == 0) {
                self.ending = .eof;
                return;
            }
            self.got += n;
        }
    }
};

test "waitAcked: with the send buffer full it returns once the reader has taken every byte, so a reset afterwards loses none of them" {
    const p = try tcpPair();
    defer posix.close(p.b);
    // Written until the kernel takes no more: much of it is queued on the sender, not yet acknowledged.
    var chunk: [64 * 1024]u8 = undefined;
    @memset(&chunk, 'z');
    var written: usize = 0;
    while (true) {
        const n = posix.send(p.a, &chunk, posix.MSG.NOSIGNAL | posix.MSG.DONTWAIT) catch |e| switch (e) {
            error.WouldBlock => break,
            else => return e,
        };
        written += n;
    }
    try t.expect(written > 0);
    var drainer: Drainer = .{ .fd = p.b };
    const th = try std.Thread.spawn(.{}, Drainer.run, .{&drainer});
    proxy.waitAcked(p.a);
    // A reset drops what is still queued to be sent; after waitAcked nothing is, and the reader has every byte before it reads the reset.
    proxy.closeReset(p.a);
    th.join();
    try t.expectEqual(written, drainer.got);
    try t.expectEqual(@as(?Ending, .reset), drainer.ending);
}

test "waitAcked: returns at once for a socket with nothing unacknowledged, and for a descriptor that is not a socket" {
    const p = try tcpPair();
    defer posix.close(p.a);
    defer posix.close(p.b);
    proxy.waitAcked(p.a);
    const pipe = try posix.pipe();
    defer posix.close(pipe[0]);
    defer posix.close(pipe[1]);
    try t.expectEqual(@as(usize, 1), try posix.write(pipe[1], "x"));
    proxy.waitAcked(pipe[1]);
}
