//! server.zig with a raw HTTP/2 client (testkit.zig) on a real loopback socket: a unary call through it, several connections, the stop with connections open,
//! and a connection that breaks the protocol. Waits are for bytes and for the end of a stream, never for a time.

const std = @import("std");
const h2 = @import("h2.zig");
const kit = @import("testkit.zig");
const proxy = @import("proxy.zig");
const server = @import("server.zig");
const posix = std.posix;
const net = std.net;
const t = std.testing;

/// A handler that answers each call with its request, and status 0 with the path as the message; it keeps the peer port of the last call.
const Echo = struct {
    peer_port: std.atomic.Value(u32) = .init(0),
    calls: std.atomic.Value(u32) = .init(0),

    fn handler(self: *Echo) h2.Handler {
        return .{ .ctx = self, .call = handle };
    }

    fn handle(ctx: *anyopaque, call: *h2.Call, path: []const u8, request: []const u8) void {
        const self: *Echo = @ptrCast(@alignCast(ctx));
        self.peer_port.store(call.peer_port, .release);
        _ = self.calls.fetchAdd(1, .acq_rel);
        call.send(request) catch return;
        call.finish(0, path) catch return;
    }
};

fn expectEchoed(reply: kit.Reply, msg: []const u8, path: []const u8) !void {
    try kit.Reply.expectField(reply.headers, ":status", "200");
    try kit.Reply.expectField(reply.headers, "content-type", "application/grpc");
    try reply.expectStatus(0);
    try kit.Reply.expectField(reply.trailers, "grpc-message", path);
    try t.expectEqual(@as(usize, 1), reply.messages.len);
    try t.expectEqualSlices(u8, msg, reply.messages[0]);
}

test "a unary call is answered with its request, and the handler is given the path and the client's port" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    defer s.stop();
    try t.expect(s.port() != 0);
    var c = try kit.Client.connect(s.port());
    defer c.close();
    try expectEchoed(try c.call(a, 1, "/x.Y/Z", "ping"), "ping", "/x.Y/Z");
    try t.expectEqual(@as(u32, c.port), echo.peer_port.load(.acquire));
    // A second call on the same connection, on the next stream.
    try expectEchoed(try c.call(a, 3, "/x.Y/Again", "pong pong"), "pong pong", "/x.Y/Again");
    try t.expectEqual(@as(u32, 2), echo.calls.load(.acquire));
}

test "connections are served side by side, each with its own port" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    defer s.stop();
    var one = try kit.Client.connect(s.port());
    defer one.close();
    var two = try kit.Client.connect(s.port());
    defer two.close();
    try expectEchoed(try one.call(a, 1, "/a/One", "first"), "first", "/a/One");
    try t.expectEqual(@as(u32, one.port), echo.peer_port.load(.acquire));
    try expectEchoed(try two.call(a, 1, "/a/Two", "second"), "second", "/a/Two");
    try t.expectEqual(@as(u32, two.port), echo.peer_port.load(.acquire));
    try t.expect(one.port != two.port);
}

test "stop ends connections that are waiting for their peer, and a connection the peer closed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    var idle = try kit.Client.connect(s.port());
    defer idle.close();
    var gone = try kit.Client.connect(s.port());
    // Each has made a call, so the server has accepted it and a thread waits for its next frame; the second one then closes.
    try expectEchoed(try idle.call(a, 1, "/a/Idle", "x"), "x", "/a/Idle");
    try expectEchoed(try gone.call(a, 1, "/a/Gone", "y"), "y", "/a/Gone");
    gone.close();
    s.stop();
    // The idle connection is ended by the server's stop, and nothing more was owed on it.
    const rest = try kit.readToEnd(a, idle.fd);
    try t.expectEqual(@as(usize, 0), rest.len);
}

test "a connection that does not begin with the preface is ended" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    defer s.stop();
    var c = try kit.Client.connect(s.port());
    defer c.close();
    try kit.sendAll(c.fd, "this is not an HTTP/2 preface at all");
    // The server may say GOAWAY; then the connection ends, and no call was made.
    _ = try kit.readToEnd(a, c.fd);
    try t.expectEqual(@as(u32, 0), echo.calls.load(.acquire));
}

test "settle returns once what was written on each connection has been acknowledged, and the connections go on serving" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    defer s.stop();
    var one = try kit.Client.connect(s.port());
    defer one.close();
    var two = try kit.Client.connect(s.port());
    defer two.close();
    try expectEchoed(try one.call(a, 1, "/a/One", "first"), "first", "/a/One");
    try expectEchoed(try two.call(a, 1, "/a/Two", "second"), "second", "/a/Two");
    s.settle();
    try expectEchoed(try one.call(a, 3, "/a/After", "third"), "third", "/a/After");
}

test "a server with no connection starts and stops" {
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    s.stop();
}

// ---- system calls made to fail -------------------------------------------------------------------------------------------------------------------

/// Two connected sockets: `a` is the connecting end, `b` the accepted one.
const Tcp = struct { a: posix.fd_t, b: posix.fd_t };

fn tcpPair() !Tcp {
    var listener = try kit.loopback(0).listen(.{});
    defer listener.deinit();
    const c = try net.tcpConnectToAddress(listener.listen_address);
    const acc = try listener.accept();
    return .{ .a = c.handle, .b = acc.stream.handle };
}

test "writeFn on a connection whose peer reset is an error, not a signal" {
    const p = try tcpPair();
    defer posix.close(p.b);
    // `closeReset` closes the connecting end.
    proxy.closeReset(p.a);
    // The reset is seen first, so that what follows is a write to a connection that is gone.
    var buf: [1]u8 = undefined;
    try t.expectError(error.ConnectionResetByPeer, posix.recv(p.b, &buf, 0));
    var entry: server.Entry = .{ .fd = p.b, .conn = undefined };
    try t.expect(std.meta.isError(server.writeFn(&entry, "late")));
}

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

test "start with no memory for the server is OutOfMemory and keeps nothing" {
    var echo: Echo = .{};
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, server.Server.start(failing.allocator(), echo.handler()));
}

test "start with no descriptor for the listener is an error and keeps nothing" {
    var echo: Echo = .{};
    const squeeze = try limitNewFds(0);
    const result = server.Server.start(t.allocator, echo.handler());
    squeeze.restore();
    try t.expectError(error.ProcessFdQuotaExceeded, result);
}

test "start with a descriptor for the listener but none for the wake pipe is an error and keeps nothing" {
    var echo: Echo = .{};
    const squeeze = try limitNewFds(1);
    const result = server.Server.start(t.allocator, echo.handler());
    squeeze.restore();
    try t.expectError(error.ProcessFdQuotaExceeded, result);
}

test "start that cannot start the accept thread is an error and keeps nothing" {
    var echo: Echo = .{};
    refuse_spawn.store(true, .release);
    const result = server.Server.startWith(t.allocator, echo.handler(), .{ .spawn = spawnUnlessRefused });
    refuse_spawn.store(false, .release);
    try t.expectError(error.SystemResources, result);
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

test "a stop while the accept loop's wake pipe is full still stops the server" {
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    // The first byte wakes the accept loop, which ends; the rest fills the pipe, so that the stop's own write is refused.
    try t.expectEqual(@as(usize, 1), try posix.write(s.wake[1], "s"));
    try fillPipe(s.wake[1]);
    s.stop();
}

fn pollFails(_: []posix.pollfd, _: i32) posix.PollError!usize {
    return error.SystemResources;
}

test "a server whose accept loop cannot wait ends it, and the stop still returns" {
    var echo: Echo = .{};
    const s = try server.Server.startWith(t.allocator, echo.handler(), .{ .poll = pollFails });
    s.stop();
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

test "a connection whose accept was aborted is skipped, and the next one is served" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    accept_calls.store(0, .release);
    var echo: Echo = .{};
    const s = try server.Server.startWith(t.allocator, echo.handler(), .{ .accept = acceptAbortedOnce });
    defer s.stop();
    var c = try kit.Client.connect(s.port());
    defer c.close();
    try expectEchoed(try c.call(a, 1, "/x.Y/Z", "ping"), "ping", "/x.Y/Z");
    try t.expect(accept_calls.load(.acquire) >= 2);
}

test "an accept that fails for good ends the accept loop, and the stop still returns" {
    accept_refused.reset();
    var echo: Echo = .{};
    const s = try server.Server.startWith(t.allocator, echo.handler(), .{ .accept = acceptRefused });
    var c = try kit.Client.connect(s.port());
    defer c.close();
    // Only once the accept has been refused is the server stopped: the loop is past it then.
    accept_refused.wait();
    s.stop();
}

test "a connection that cannot be allocated for is closed, and the client sees its end" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    // Allocation 0 is the server itself, 1 the connection's entry.
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 1 });
    const s = try server.Server.start(failing.allocator(), echo.handler());
    defer s.stop();
    var c = try kit.Client.connect(s.port());
    defer c.close();
    const rest = try kit.readToEnd(a, c.fd);
    try t.expectEqual(@as(usize, 0), rest.len);
    try t.expect(failing.has_induced_failure);
    try t.expectEqual(@as(usize, 0), s.entries.items.len);
}

test "admit of a descriptor that is not a socket is an error, and nothing is kept" {
    var echo: Echo = .{};
    const s = try server.Server.start(t.allocator, echo.handler());
    defer s.stop();
    const pipe = try posix.pipe();
    defer posix.close(pipe[0]);
    defer posix.close(pipe[1]);
    try t.expectError(error.FileDescriptorNotASocket, s.admit(pipe[0]));
    try t.expectEqual(@as(usize, 0), s.entries.items.len);
}

var admit_handler: Echo = .{};

fn admitOnce(a: std.mem.Allocator) !void {
    const s = try server.Server.start(a, admit_handler.handler());
    defer s.stop();
    const p = try tcpPair();
    defer posix.close(p.a);
    // After a success the server owns the accepted socket; after an error the caller does.
    s.admit(p.b) catch |e| {
        posix.close(p.b);
        return e;
    };
}

test "an allocation that fails at any point of admit leaves nothing allocated and returns OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, admitOnce, .{});
}

test "a connection whose thread cannot start is ended toward its peer, stays in the table, and is freed by the stop" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var echo: Echo = .{};
    const s = try server.Server.startWith(t.allocator, echo.handler(), .{ .spawn = spawnUnlessRefused });
    const p = try tcpPair();
    defer posix.close(p.a);
    refuse_spawn.store(true, .release);
    const result = s.admit(p.b);
    refuse_spawn.store(false, .release);
    try result;
    try t.expectEqual(@as(usize, 1), s.entries.items.len);
    try t.expectEqual(@as(?std.Thread, null), s.entries.items[0].thread);
    const rest = try kit.readToEnd(a, p.a);
    try t.expectEqual(@as(usize, 0), rest.len);
    s.stop();
}
