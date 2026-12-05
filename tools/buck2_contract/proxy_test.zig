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

// ---- the pump's own steps, and system calls made to fail -------------------------------------------------------------------------------------

test "Flow: an end of stream whose sink has no connection is passed on as done, not as a failure" {
    const src = try tcpPair();
    defer posix.close(src.a);
    defer posix.close(src.b);
    const sink = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    defer posix.close(sink);
    var flow: proxy.Flow = .{};
    try posix.shutdown(src.a, .send);
    try t.expect(try flow.step(src.b, sink));
    try t.expect(flow.eof and flow.shut);
}

/// A byte of the pattern that the backpressure cases send: it tells a lost, repeated or reordered byte.
fn patternByte(i: usize) u8 {
    return @truncate(i % 251);
}

fn writePattern(fd: posix.fd_t, total: usize) void {
    var buf: [64 * 1024]u8 = undefined;
    var at: usize = 0;
    while (at < total) {
        const n = @min(buf.len, total - at);
        for (buf[0..n], 0..) |*b, k| b.* = patternByte(at + k);
        sendAll(fd, buf[0..n]) catch |e| std.debug.panic("send failed: {s}", .{@errorName(e)});
        at += n;
    }
}

fn expectPattern(fd: posix.fd_t, total: usize) !void {
    var buf: [64 * 1024]u8 = undefined;
    var at: usize = 0;
    while (at < total) {
        const n = try posix.recv(fd, &buf, 0);
        if (n == 0) return error.EndOfStream;
        for (buf[0..n], 0..) |b, k| try t.expectEqual(patternByte(at + k), b);
        at += n;
    }
}

/// More than the sockets and buffers of a path can hold between them, so that a writer that is not read blocks, whatever the system's buffer sizes.
const backlog_total: usize = 48 * 1024 * 1024;

test "backpressure: a client that is not read from is waited for, and every byte then arrives in order" {
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    // The upstream writes until the client's receive queue, the proxy's buffer and both send queues are full; it is only read once the writer is blocked.
    const writer = try std.Thread.spawn(.{}, writePattern, .{ c.upstream, backlog_total });
    try expectPattern(c.client, backlog_total);
    writer.join();
}

test "backpressure: an upstream that is not read from is waited for, and every byte then arrives in order" {
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    const writer = try std.Thread.spawn(.{}, writePattern, .{ c.client, backlog_total });
    try expectPattern(c.upstream, backlog_total);
    writer.join();
}

test "an upstream that resets resets the client of its pair" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rig = try Rig.init();
    defer rig.deinit();
    var c = try rig.connect();
    defer c.close();
    proxy.closeReset(c.upstream);
    c.upstream = -1;
    const at_client = try recvUntilEnd(a, c.client);
    try t.expectEqual(Ending.reset, at_client.ending);
    try t.expectEqual(@as(usize, 0), at_client.data.len);
}

/// A pump of the proxy's kind over two connections of the test, without a thread: the test calls its steps.
const Wired = struct {
    pair: proxy.Pair,
    client_peer: posix.fd_t,
    upstream_peer: posix.fd_t,

    fn init() !Wired {
        const c = try tcpPair();
        const u = try tcpPair();
        const wake = try posix.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
        return .{
            .pair = .{ .client = c.b, .upstream = u.a, .up_port = 0, .generation = 0, .wake = wake },
            .client_peer = c.a,
            .upstream_peer = u.b,
        };
    }

    fn deinit(self: *Wired) void {
        if (self.pair.client >= 0) posix.close(self.pair.client);
        if (self.pair.upstream >= 0) posix.close(self.pair.upstream);
        if (self.client_peer >= 0) posix.close(self.client_peer);
        if (self.upstream_peer >= 0) posix.close(self.upstream_peer);
        posix.close(self.pair.wake[0]);
        posix.close(self.pair.wake[1]);
    }
};

/// Blocks until `fd` has something to report (bytes, an end, or an error such as a reset).
fn waitReadable(fd: posix.fd_t) !void {
    var fds = [1]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
    _ = try posix.poll(&fds, -1);
}

test "a wake with nothing written to the pipe and nothing asked for does not end the pump" {
    var w = try Wired.init();
    defer w.deinit();
    try t.expect(!w.pair.control());
}

test "a fault asked for when the client's socket was reset resets the pair instead of forwarding" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = try Wired.init();
    defer w.deinit();
    proxy.closeReset(w.client_peer);
    w.client_peer = -1;
    try waitReadable(w.pair.client);
    w.pair.trigger(.blackhole);
    try t.expect(w.pair.control());
    try t.expectEqual(@as(posix.fd_t, -1), w.pair.client);
    try t.expectEqual(@as(posix.fd_t, -1), w.pair.upstream);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, w.upstream_peer)).ending);
}

test "a fault asked for when the upstream's socket was reset resets the pair instead of forwarding" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = try Wired.init();
    defer w.deinit();
    proxy.closeReset(w.upstream_peer);
    w.upstream_peer = -1;
    try waitReadable(w.pair.upstream);
    w.pair.trigger(.reset);
    try t.expect(w.pair.control());
    try t.expectEqual(@as(posix.fd_t, -1), w.pair.upstream);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, w.client_peer)).ending);
}

fn pollFails(_: []posix.pollfd, _: i32) posix.PollError!usize {
    return error.SystemResources;
}

test "a pump that cannot wait resets both sockets and ends" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = try Wired.init();
    defer w.deinit();
    w.pair.poll = pollFails;
    w.pair.serve();
    try t.expect(w.pair.ended);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, w.client_peer)).ending);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, w.upstream_peer)).ending);
}

/// Writes to a non-blocking pipe until it takes no more.
fn fillPipe(fd: posix.fd_t) !void {
    const block = [_]u8{0} ** 4096;
    while (true) {
        _ = posix.write(fd, &block) catch |e| switch (e) {
            error.WouldBlock => return,
            else => return e,
        };
    }
}

test "a fault and a stop asked for while the wake pipe is full are recorded, and need no byte of it" {
    var w = try Wired.init();
    defer w.deinit();
    try fillPipe(w.pair.wake[1]);
    w.pair.trigger(.reset);
    try t.expectEqual(@as(?proxy.FaultMode, .reset), w.pair.pending);
    w.pair.requestStop();
    try t.expect(w.pair.stopping);
}

test "a stop while the accept loop's wake pipe is full still stops the proxy" {
    var rig = try Rig.init();
    defer rig.deinit();
    // The first byte wakes the accept loop, which ends; the rest fills the pipe, so that the stop's own write is refused.
    try t.expectEqual(@as(usize, 1), try posix.write(rig.proxy.wake[1], "s"));
    try fillPipe(rig.proxy.wake[1]);
    rig.stop();
}

// ---- starting with a system call that fails ---------------------------------------------------------------------------------------------------

/// A lowered limit of a resource, put back by `restore`.
const Squeeze = struct {
    resource: posix.rlimit_resource,
    saved: posix.rlimit,

    fn restore(self: Squeeze) void {
        posix.setrlimit(self.resource, self.saved) catch |e| std.debug.panic("the limit could not be put back: {s}", .{@errorName(e)});
    }
};

/// Lowers the limit of descriptors so that exactly `count` more can be opened: the free numbers are taken lowest first, so the limit is the lowest free
/// number for none, and just above the `count`th lowest free number otherwise.
fn limitNewFds(count: usize) !Squeeze {
    const saved = try posix.getrlimit(.NOFILE);
    const lowest = try posix.socket(posix.AF.INET, posix.SOCK.STREAM | posix.SOCK.CLOEXEC, 0);
    var copies: [8]posix.fd_t = undefined;
    var last = lowest;
    for (copies[0..if (count == 0) 0 else count - 1]) |*c| {
        c.* = try posix.dup(lowest);
        last = c.*;
    }
    for (copies[0..if (count == 0) 0 else count - 1]) |c| posix.close(c);
    posix.close(lowest);
    const limit: posix.rlim_t = @intCast(if (count == 0) lowest else last + 1);
    try posix.setrlimit(.NOFILE, .{ .cur = limit, .max = saved.max });
    return .{ .resource = .NOFILE, .saved = saved };
}

/// Whether `spawnUnlessRefused` fails: a case sets it around the call that starts a thread.
var refuse_spawn: std.atomic.Value(bool) = .init(false);

fn spawnUnlessRefused(f: *const fn (*anyopaque) void, ctx: *anyopaque) std.Thread.SpawnError!std.Thread {
    if (refuse_spawn.load(.acquire)) return error.SystemResources;
    return proxy.spawnThread(f, ctx);
}

test "start with no memory for the proxy is OutOfMemory and keeps nothing" {
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, proxy.Proxy.start(failing.allocator(), loopback(1)));
}

test "start with no descriptor for the listener is an error and keeps nothing" {
    const squeeze = try limitNewFds(0);
    const result = proxy.Proxy.start(t.allocator, loopback(1));
    squeeze.restore();
    try t.expectError(error.ProcessFdQuotaExceeded, result);
}

test "start with a descriptor for the listener but none for the wake pipe is an error and keeps nothing" {
    const squeeze = try limitNewFds(1);
    const result = proxy.Proxy.start(t.allocator, loopback(1));
    squeeze.restore();
    try t.expectError(error.ProcessFdQuotaExceeded, result);
}

test "start that cannot start the accept thread is an error and keeps nothing" {
    refuse_spawn.store(true, .release);
    const result = proxy.Proxy.startWith(t.allocator, loopback(1), .{ .spawn = spawnUnlessRefused });
    refuse_spawn.store(false, .release);
    try t.expectError(error.SystemResources, result);
}

test "a proxy whose accept loop cannot wait ends it, and the stop still returns" {
    const p = try proxy.Proxy.startWith(t.allocator, loopback(1), .{ .poll = pollFails });
    p.stop();
}

var accept_calls: std.atomic.Value(u32) = .init(0);
var accept_refused: std.Thread.ResetEvent = .{};

fn acceptAbortedOnce(sock: posix.socket_t, addr: ?*posix.sockaddr, len: ?*posix.socklen_t, flags: u32) posix.AcceptError!posix.socket_t {
    if (accept_calls.fetchAdd(1, .acq_rel) == 0) return error.ConnectionAborted;
    return posix.accept(sock, addr, len, flags);
}

fn acceptRefused(_: posix.socket_t, _: ?*posix.sockaddr, _: ?*posix.socklen_t, _: u32) posix.AcceptError!posix.socket_t {
    accept_refused.set();
    return error.ProcessFdQuotaExceeded;
}

test "a connection whose accept was aborted is skipped, and the next one is forwarded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    accept_calls.store(0, .release);
    var server = try loopback(0).listen(.{});
    defer server.deinit();
    const p = try proxy.Proxy.startWith(t.allocator, server.listen_address, .{ .accept = acceptAbortedOnce });
    defer p.stop();
    const client = try net.tcpConnectToAddress(loopback(p.port()));
    defer posix.close(client.handle);
    const upstream = try server.accept();
    defer posix.close(upstream.stream.handle);
    p.waitForPairs(1);
    try sendAll(client.handle, "ping");
    try t.expectEqualStrings("ping", try recvExact(a, upstream.stream.handle, 4));
    try t.expect(accept_calls.load(.acquire) >= 2);
}

test "an accept that fails for good ends the accept loop, and the stop still returns" {
    accept_refused.reset();
    var server = try loopback(0).listen(.{});
    defer server.deinit();
    const p = try proxy.Proxy.startWith(t.allocator, server.listen_address, .{ .accept = acceptRefused });
    const client = try net.tcpConnectToAddress(loopback(p.port()));
    defer posix.close(client.handle);
    // Only once the accept has been refused is the proxy stopped: the loop is past it then.
    accept_refused.wait();
    p.stop();
}

/// The client of a proxy whose `fail_index`th allocation fails is reset: it was accepted, but the pair could not be entered.
fn expectClientResetWhenAllocationFails(fail_index: usize) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try loopback(0).listen(.{});
    defer server.deinit();
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
    const p = try proxy.Proxy.start(failing.allocator(), server.listen_address);
    defer p.stop();
    const client = try net.tcpConnectToAddress(loopback(p.port()));
    defer posix.close(client.handle);
    const got = try recvUntilEnd(a, client.handle);
    try t.expectEqual(Ending.reset, got.ending);
    try t.expectEqual(@as(usize, 0), got.data.len);
    try t.expect(failing.has_induced_failure);
    try t.expectEqual(@as(usize, 0), p.pairs.items.len);
}

test "a client is reset when the pair cannot be allocated" {
    // Allocation 0 is the proxy itself, 1 the pair.
    try expectClientResetWhenAllocationFails(1);
}

test "a client is reset when the pair cannot be entered in the table" {
    // Allocation 2 is the table's growth.
    try expectClientResetWhenAllocationFails(2);
}

// ---- entering a pair --------------------------------------------------------------------------------------------------------------------------

test "register of a descriptor that is not a socket is an error, and the table stays empty" {
    const p = try proxy.Proxy.start(t.allocator, loopback(1));
    defer p.stop();
    const pipe = try posix.pipe();
    defer posix.close(pipe[0]);
    defer posix.close(pipe[1]);
    const peer = try tcpPair();
    defer posix.close(peer.a);
    defer posix.close(peer.b);
    try t.expectError(error.FileDescriptorNotASocket, p.register(peer.b, pipe[0]));
    try t.expectEqual(@as(usize, 0), p.pairs.items.len);
}

test "register with no descriptor left for the pump's pipe is an error, and the table stays empty" {
    const p = try proxy.Proxy.start(t.allocator, loopback(1));
    defer p.stop();
    const one = try tcpPair();
    defer posix.close(one.a);
    defer posix.close(one.b);
    const two = try tcpPair();
    defer posix.close(two.a);
    defer posix.close(two.b);
    const squeeze = try limitNewFds(0);
    const result = p.register(one.b, two.a);
    squeeze.restore();
    try t.expectError(error.ProcessFdQuotaExceeded, result);
    try t.expectEqual(@as(usize, 0), p.pairs.items.len);
}

fn registerOnce(a: std.mem.Allocator) !void {
    const p = try proxy.Proxy.start(a, loopback(1));
    defer p.stop();
    const one = try tcpPair();
    defer posix.close(one.a);
    const two = try tcpPair();
    defer posix.close(two.b);
    // After a success the proxy owns the two sockets; after an error the caller does.
    p.register(one.b, two.a) catch |e| {
        posix.close(one.b);
        posix.close(two.a);
        return e;
    };
}

test "an allocation that fails at any point of register leaves nothing allocated and returns OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, registerOnce, .{});
}

test "a pair whose pump cannot start is closed with a reset, stays in the table, and is freed by the stop" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try proxy.Proxy.startWith(t.allocator, loopback(1), .{ .spawn = spawnUnlessRefused });
    const one = try tcpPair();
    defer posix.close(one.a);
    const two = try tcpPair();
    defer posix.close(two.b);
    refuse_spawn.store(true, .release);
    const result = p.register(one.b, two.a);
    refuse_spawn.store(false, .release);
    try result;
    try t.expectEqual(@as(usize, 1), p.pairs.items.len);
    try t.expectEqual(@as(?std.Thread, null), p.pairs.items[0].thread);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, one.a)).ending);
    try t.expectEqual(Ending.reset, (try recvUntilEnd(a, two.b)).ending);
    p.stop();
}
