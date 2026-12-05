//! server.zig with a raw HTTP/2 client (testkit.zig) on a real loopback socket: a unary call through it, several connections, the stop with connections open,
//! and a connection that breaks the protocol. Waits are for bytes and for the end of a stream, never for a time.

const std = @import("std");
const h2 = @import("h2.zig");
const kit = @import("testkit.zig");
const server = @import("server.zig");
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
