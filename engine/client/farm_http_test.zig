//! The farm's transport over HTTP (farm_http.zig) against a server on the loopback interface, port 0: a GET with its query, a POST with
//! its JSON body, the bearer token on each; the endpoints and tokens refused; an answer too long, cut short or cut in a chunk, and one
//! whole in chunks; a connection closed before any answer; an allocator that fails; and a port nothing listens on.
const std = @import("std");
const http = @import("farm_http.zig");
const kit = @import("farm_kit_test.zig");
const t = std.testing;

/// A client of `s`; its endpoint text is a copy, so the buffer it was printed in may go.
fn client(s: *kit.Server, max: usize) !http.Client {
    var buf: [64]u8 = undefined;
    const c = try http.Client.init(t.allocator, .{ .endpoint = try s.endpoint(&buf), .token = "tok-1", .max_answer = max });
    @memset(&buf, 'z');
    return c;
}

test "farm http: a GET keeps its path and query, a POST sends its body as JSON, and each carries the bearer token (defect: a call the gateway cannot authenticate or route)" {
    const s = try kit.Server.start(null);
    defer s.stop();
    var c = try client(s, 1 << 20);
    defer c.deinit();
    const tr = c.transport();
    const got = try tr.call(t.allocator, .GET, "/v1/jobs?labels%5Bclass%5D=target&pageSize=2", null);
    defer t.allocator.free(got.body);
    try t.expectEqual(@as(u16, 200), got.status);
    try t.expectEqualStrings("/v1/jobs?labels%5Bclass%5D=target&pageSize=2", s.target);
    try t.expectEqualStrings("Bearer tok-1", s.authorization);
    try t.expectEqualStrings("", s.content_type);
    const posted = try tr.call(t.allocator, .POST, "/v1/jobs/x:cancel", "{}");
    defer t.allocator.free(posted.body);
    try t.expectEqualStrings("{}", posted.body);
    try t.expectEqualStrings("/v1/jobs/x:cancel", s.target);
    try t.expectEqualStrings("application/json", s.content_type);
}

test "farm http: an endpoint that is not a scheme and a host, and a token a header cannot carry, are refused (defect: a token sent to a path, or a header split)" {
    for ([_][]const u8{ "ftp://h", "http://h/v1", "http://u@h", "http://h?x=1", "not a uri", "http://", "http:///x", "http:x" }) |e| {
        try t.expectError(error.BadEndpoint, http.Client.init(t.allocator, .{ .endpoint = e, .token = "x" }));
    }
    try t.expectError(error.BadToken, http.Client.init(t.allocator, .{ .endpoint = "https://h:1", .token = "" }));
    try t.expectError(error.BadToken, http.Client.init(t.allocator, .{ .endpoint = "https://h:1", .token = "a b" }));
    try t.expectError(error.BadToken, http.Client.init(t.allocator, .{ .endpoint = "https://h:1", .token = "a\x7f" }));
    var ok = try http.Client.init(t.allocator, .{ .endpoint = "https://h:1", .token = "x" });
    ok.deinit();
}

test "farm http: an answer longer than the limit, one shorter than its length and one cut in a chunk are refused (defect: a cut answer read as whole)" {
    const s = try kit.Server.start(null);
    defer s.stop();
    var c = try client(s, 16);
    defer c.deinit();
    s.mode = .{ .big = 17 };
    try t.expectError(error.AnswerTooLarge, c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null));
    s.mode = .short;
    try t.expectError(error.TruncatedAnswer, c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null));
    s.mode = .chunk_cut;
    try t.expectError(error.TruncatedAnswer, c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null));
    s.mode = .{ .big = 16 };
    const full = try c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null);
    defer t.allocator.free(full.body);
    try t.expectEqual(@as(usize, 16), full.body.len);
    s.mode = .chunked;
    const chunks = try c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null);
    defer t.allocator.free(chunks.body);
    try t.expectEqualStrings("whole", chunks.body);
}

test "farm http: an allocator that fails is OutOfMemory, not a cut answer or a refused config (defect: a full memory read as a bad farm)" {
    var i: usize = 0;
    while (i < 2) : (i += 1) {
        var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        try t.expectError(error.OutOfMemory, http.Client.init(fa.allocator(), .{ .endpoint = "https://h:1", .token = "x" }));
    }
    const s = try kit.Server.start(null);
    defer s.stop();
    var c = try client(s, 1 << 20);
    defer c.deinit();
    s.mode = .{ .big = 64 };
    var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, c.transport().call(fa.allocator(), .GET, "/v1/jobs/x/result", null));
}

test "farm http: a port nothing listens on fails the call with the connection's error (defect: a refused connection answered as an empty body)" {
    const s = try kit.Server.start(null);
    var buf: [64]u8 = undefined;
    const endpoint = try s.endpoint(&buf);
    s.stop();
    var c = try http.Client.init(t.allocator, .{ .endpoint = endpoint, .token = "x" });
    defer c.deinit();
    try t.expectError(error.ConnectionRefused, c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null));
}

test "farm http: a connection closed before any answer fails the call, a GET and a POST too long to be taken (defect: a closed connection read as an empty answer)" {
    const s = try kit.Server.start(null);
    defer s.stop();
    var c = try client(s, 1 << 20);
    defer c.deinit();
    s.mode = .drop;
    if (c.transport().call(t.allocator, .GET, "/v1/jobs/x/result", null)) |r| {
        t.allocator.free(r.body);
        return error.TestUnexpectedResult;
    } else |_| {}
    // A body far past what the connection buffers: the server closes with it unread, so the send itself fails.
    const big = try t.allocator.alloc(u8, 16 << 20);
    defer t.allocator.free(big);
    @memset(big, ' ');
    if (c.transport().call(t.allocator, .POST, "/v1/jobs", big)) |r| {
        t.allocator.free(r.body);
        return error.TestUnexpectedResult;
    } else |_| {}
}
