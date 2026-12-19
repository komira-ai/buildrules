//! `Client`, the real `Http` (fetch.zig, "The network"), against a server on loopback: a body with and without its length, a chunked one, a
//! redirect followed and a loop of them stopped, a status that is not 200, an answer in an encoding it did not ask for, bodies longer than
//! the cap and shorter than their length, a connection reset in the middle of a body, a URL that is not one, a port nobody listens on, a
//! request the server cuts off while it is being sent, and a sink that fails. The sink counts what it was handed, so a test sees how much
//! of a body was read.
const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A sink that keeps what it is handed, or fails with `fail`.
const Keep = struct {
    a: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    fail: ?anyerror = null,

    fn sink(k: *Keep) fetch.Sink {
        return .{ .ctx = k, .write_fn = write };
    }

    fn write(ctx: *anyopaque, bytes: []const u8) anyerror!void {
        const k: *Keep = @ptrCast(@alignCast(ctx));
        if (k.fail) |e| return e;
        try k.bytes.appendSlice(k.a, bytes);
    }
};

/// GET `path` on `s` with the cap `max`: the body kept in `k`, the status of the last answer in `status`.
fn get(a: Allocator, s: *kit.Server, path: []const u8, max: u64, k: *Keep, status: *u16) !void {
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    return c.interface().get(try s.url(a, path), max, k.sink(), status);
}

test "client: a body with its length, one with none, and a chunked one are handed on whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try a.alloc(u8, 200 * 1024);
    for (big, 0..) |*b, i| b.* = @truncate(i *% 31);
    const routes = [_]kit.Server.Route{
        .{ .path = "/length", .answer = .{ .raw = try kit.ok(a, big) } },
        .{ .path = "/close", .answer = .{ .raw = try kit.okUntilClose(a, big) } },
        .{ .path = "/chunked", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n" } },
        .{ .path = "/empty", .answer = .{ .raw = try kit.ok(a, "") } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    for ([_][]const u8{ "/length", "/close" }) |path| {
        var k: Keep = .{ .a = a };
        var status: u16 = 0;
        try get(a, s, path, big.len, &k, &status);
        try t.expectEqual(@as(u16, 200), status);
        try t.expectEqualSlices(u8, big, k.bytes.items);
    }
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try get(a, s, "/chunked", 100, &k, &status);
    try t.expectEqualStrings("hello world", k.bytes.items);
    var e: Keep = .{ .a = a };
    try get(a, s, "/empty", 100, &e, &status);
    try t.expectEqual(@as(usize, 0), e.bytes.items.len);
}

test "client: a relative redirect is followed to the body" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{
        .{ .path = "/old", .answer = .{ .raw = try kit.redirect(a, "/new") } },
        .{ .path = "/new", .answer = .{ .raw = try kit.ok(a, "moved") } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try get(a, s, "/old", 100, &k, &status);
    try t.expectEqualStrings("moved", k.bytes.items);
    try t.expectEqual(@as(usize, 2), s.count());
}

test "client: redirect loop bounded: a server that redirects forever is asked max_redirects + 1 times, then refused (defect: an unbounded or uncounted redirect loop)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/loop", .answer = .{ .raw = try kit.redirect(a, "/loop") } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try t.expectError(error.TooManyRedirects, c.interface().get(try s.url(a, "/loop"), 100, k.sink(), &status));
    try t.expectEqual(@as(usize, c.max_redirects) + 1, s.count());
    try t.expectEqual(@as(usize, 0), k.bytes.items.len);
}

test "client: an answer that is not 200 is refused with its status, and its body is not handed on" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/gone", .answer = .{ .raw = "HTTP/1.1 410 Gone\r\nContent-Length: 4\r\nConnection: close\r\n\r\ngone" } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try t.expectError(error.HttpStatus, get(a, s, "/gone", 100, &k, &status));
    try t.expectEqual(@as(u16, 410), status);
    try t.expectEqual(@as(usize, 0), k.bytes.items.len);
    // A path the server does not have.
    try t.expectError(error.HttpStatus, get(a, s, "/nothing", 100, &k, &status));
    try t.expectEqual(@as(u16, 404), status);
}

test "client: a compressed answer is refused, since the bytes hashed must be the bytes served" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/gz", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 3\r\nConnection: close\r\n\r\nabc" } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try t.expectError(error.HttpContentEncodingUnsupported, get(a, s, "/gz", 100, &k, &status));
    try t.expectEqual(@as(usize, 0), k.bytes.items.len);
}

test "client: response larger than the pin size refused after reading at most the cap: one that announces more is refused before a byte, one that does not after the cap (defect: an unbounded read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try a.alloc(u8, 100 * 1024);
    @memset(big, 'x');
    const routes = [_]kit.Server.Route{
        .{ .path = "/announced", .answer = .{ .raw = try kit.ok(a, big) } },
        .{ .path = "/unannounced", .answer = .{ .raw = try kit.okUntilClose(a, big) } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    const cap: u64 = 70 * 1024;
    var announced: Keep = .{ .a = a };
    var status: u16 = 0;
    try t.expectError(error.TooLarge, get(a, s, "/announced", cap, &announced, &status));
    try t.expectEqual(@as(usize, 0), announced.bytes.items.len);
    var unannounced: Keep = .{ .a = a };
    try t.expectError(error.TooLarge, get(a, s, "/unannounced", cap, &unannounced, &status));
    try t.expect(unannounced.bytes.items.len <= cap);
    // A body exactly at the cap is taken.
    var exact: Keep = .{ .a = a };
    try get(a, s, "/unannounced", big.len, &exact, &status);
    try t.expectEqual(big.len, exact.bytes.items.len);
}

test "client: a truncated body refused: one shorter than its length, and a chunked one cut in a chunk (defect: a short body taken as whole)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{
        .{ .path = "/short", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\nonly this" } },
        .{ .path = "/cut", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n64\r\nonly this" } },
        .{ .path = "/bad", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhelloXX0\r\n\r\n" } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    try t.expectError(error.Truncated, get(a, s, "/short", 1000, &k, &status));
    try t.expectEqualStrings("only this", k.bytes.items);
    var cut: Keep = .{ .a = a };
    try t.expectError(error.Truncated, get(a, s, "/cut", 1000, &cut, &status));
    // A chunk not followed by its line end is the body reader's own error.
    var bad: Keep = .{ .a = a };
    try t.expectError(error.HttpChunkInvalid, get(a, s, "/bad", 1000, &bad, &status));
}

test "client: a connection reset in the middle of a body is the read's error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/reset", .answer = .{ .reset = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\npart" } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;
    const got = get(a, s, "/reset", 1000, &k, &status);
    // Whether the reset is met reading the head or the body, the read fails and nothing more is handed on.
    try t.expectError(error.ReadFailed, got);
}

test "client: the errors of the network and of the sink are given unchanged, and nothing is handed on" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{
        .{ .path = "/body", .answer = .{ .raw = try kit.ok(a, "body") } },
        .{ .path = "/silent", .answer = .{ .raw = "" } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var k: Keep = .{ .a = a };
    var status: u16 = 0;

    // Not a URL.
    try t.expectError(error.UnexpectedCharacter, c.interface().get("registry.example/p.tgz", 100, k.sink(), &status));
    // A server that closes without answering.
    try t.expectError(error.HttpConnectionClosing, c.interface().get(try s.url(a, "/silent"), 100, k.sink(), &status));
    // A sink that fails; the GET after a server that closed without answering has a connection of its own (defect: the dead
    // connection handed to it from the pool).
    var failing: Keep = .{ .a = a, .fail = error.OutOfMemory };
    try t.expectError(error.OutOfMemory, c.interface().get(try s.url(a, "/body"), 100, failing.sink(), &status));

    // A port nobody listens on: a listener is opened and closed to find one.
    const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
    var l = try addr.listen(.{});
    const port = l.listen_address.getPort();
    l.deinit();
    try t.expectError(error.ConnectionRefused, c.interface().get(try std.fmt.allocPrint(a, "http://127.0.0.1:{d}/p.tgz", .{port}), 100, k.sink(), &status));

    // A request the server closes unread while it is still being sent: a path far longer than the sockets' buffers hold.
    const long = try a.alloc(u8, 32 << 20);
    @memset(long, 'p');
    long[0] = '/';
    try t.expectError(error.WriteFailed, c.interface().get(try s.url(a, long), 100, k.sink(), &status));
    try t.expectEqual(@as(usize, 0), k.bytes.items.len);
}
