//! The transport of the farm runner (farm.zig): one call of jobscheduler's HTTP gateway (jobscheduler's docs/http-gateway.md) and its
//! answer, the status and the body. The runner speaks through `Transport`, so its tests answer it from memory; `Client` is the one that
//! sends each call over HTTP to the gateway's endpoint, with the bearer token the caller read (from a file its command line names).
//!
//! A call is one request on its own connection: no call is retried here (the runner retries a submit, and nothing else), and an answer is
//! read whole, at most `Config.max_answer` bytes.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The methods the gateway's routes take.
pub const Method = enum { GET, POST };

/// An answer: its HTTP status and its body, allocated from the allocator the call was handed.
pub const Response = struct { status: u16, body: []const u8 };

/// Sends one call: `method` on `path` (`/v1/...`, with its query), with `body` (JSON) for a POST.
pub const Transport = struct {
    ctx: *anyopaque,
    call_fn: *const fn (ctx: *anyopaque, a: Allocator, method: Method, path: []const u8, body: ?[]const u8) anyerror!Response,

    /// Sends the call and reads its answer; an error is the connection's (or `error.AnswerTooLarge`, `error.TruncatedAnswer`).
    pub fn call(t: Transport, a: Allocator, method: Method, path: []const u8, body: ?[]const u8) anyerror!Response {
        return t.call_fn(t.ctx, a, method, path, body);
    }
};

/// Why `Client.init` refuses its config.
pub const Error = error{
    /// The endpoint is not `http://host[:port]` or `https://host[:port]`, with no path, query or user.
    BadEndpoint,
    /// The token is empty or holds a byte a header cannot carry.
    BadToken,
} || Allocator.Error;

/// The gateway's endpoint and the bearer token of who runs the requests.
pub const Config = struct {
    endpoint: []const u8,
    token: []const u8,
    /// The most bytes of an answer read; a longer one is `error.AnswerTooLarge`.
    max_answer: usize = 4 << 20,
};

/// Calls of the gateway over HTTP, one connection each.
pub const Client = struct {
    http: std.http.Client,
    /// The endpoint, a copy `uri` points into.
    endpoint: []const u8,
    uri: std.Uri,
    authorization: []const u8,
    max_answer: usize,

    /// A client of the endpoint, with copies of the endpoint and the token allocated from `gpa` (`deinit` frees them).
    pub fn init(gpa: Allocator, config: Config) Error!Client {
        if (config.token.len == 0) return error.BadToken;
        for (config.token) |c| if (c <= ' ' or c == 0x7f) return error.BadToken;
        const endpoint = try gpa.dupe(u8, config.endpoint);
        errdefer gpa.free(endpoint);
        const uri = std.Uri.parse(endpoint) catch return error.BadEndpoint;
        if (uri.host == null) return error.BadEndpoint;
        const scheme_ok = std.mem.eql(u8, uri.scheme, "http") or std.mem.eql(u8, uri.scheme, "https");
        if (!scheme_ok or uri.user != null or uri.query != null or !uri.path.isEmpty()) return error.BadEndpoint;
        return .{
            .http = .{ .allocator = gpa },
            .endpoint = endpoint,
            .uri = uri,
            .authorization = try std.mem.concat(gpa, u8, &.{ "Bearer ", config.token }),
            .max_answer = config.max_answer,
        };
    }

    /// Frees what `init` allocated.
    pub fn deinit(c: *Client) void {
        c.http.allocator.free(c.authorization);
        c.http.allocator.free(c.endpoint);
        c.http.deinit();
    }

    /// This client as the runner's transport; `c` must not move while it is used.
    pub fn transport(c: *Client) Transport {
        return .{ .ctx = c, .call_fn = call };
    }

    fn call(ctx: *anyopaque, a: Allocator, method: Method, path: []const u8, body: ?[]const u8) anyerror!Response {
        const c: *Client = @ptrCast(@alignCast(ctx));
        var uri = c.uri;
        const q = std.mem.indexOfScalar(u8, path, '?');
        uri.path = .{ .percent_encoded = if (q) |i| path[0..i] else path };
        uri.query = if (q) |i| .{ .percent_encoded = path[i + 1 ..] } else null;
        var req = try c.http.request(switch (method) {
            .GET => .GET,
            .POST => .POST,
        }, uri, .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .authorization = .{ .override = c.authorization },
                .accept_encoding = .{ .override = "identity" },
                .user_agent = .{ .override = "buildrules" },
                .content_type = if (body != null) .{ .override = "application/json" } else .omit,
            },
        });
        defer req.deinit();
        if (body) |b| try req.sendBodyComplete(@constCast(b)) else try req.sendBodiless();
        var resp = try req.receiveHead(&.{});
        const status: u16 = @intFromEnum(resp.head.status);
        // Read before the body: the reader invalidates the head's strings. A connection cut before the announced length ends the body
        // early, so the length is compared.
        const announced = resp.head.content_length;
        var transfer: [64]u8 = undefined;
        // The limit is reached by an answer of `max_answer + 1` bytes: one of `max_answer` is read whole.
        const got = resp.reader(&transfer).allocRemaining(a, .limited(c.max_answer +| 1)) catch |e| return switch (e) {
            error.OutOfMemory => e,
            error.StreamTooLong => error.AnswerTooLarge,
            else => error.TruncatedAnswer,
        };
        if (announced) |n| if (n != got.len) {
            a.free(got);
            return error.TruncatedAnswer;
        };
        return .{ .status = status, .body = got };
    }
};
