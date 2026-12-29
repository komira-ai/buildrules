//! An `ObjectStore` over HTTP: an S3 front (path-style, one bucket), such as tierstore's (docs/manifest-and-head.md, "The object store").
//!
//! It does `get` (GET), `get_range` (GET with `Range: bytes=a-b`, answered 206) and `put_create_only` (PUT with `If-None-Match: *`; 412 is
//! `error.Exists`). It does not do `put_replace` (`error.Unsupported`, no request sent): tierstore's S3 front takes no conditional replace (a
//! put with `If-Match` is refused there), so the head pointer cannot move through it; until it can, the head lives in a store that replaces.
//!
//! With credentials every request carries an AWS Signature Version 4 `Authorization` header (service `s3`, the payload's SHA-256 signed); the
//! front checks it. Without them requests go unsigned (a front that allows anonymous reads). The time in a signature comes from `clock`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");

/// `BadEndpoint`: an endpoint that is not `http://host[:port]` or `https://host[:port]`, or a bucket that is not a valid name.
/// `BadCredentials`: a region that is not a valid name, or a key id or secret longer than `max_credential_len`. `RangeIgnored`:
/// a ranged GET answered 200 (the whole object). `UnexpectedStatus`: any other answer the operation does not expect
/// (`HttpStore.unexpected_status` is its status). `TruncatedBody`: the connection ended inside the body.
pub const HttpError = error{ BadEndpoint, BadCredentials, RangeIgnored, UnexpectedStatus, TruncatedBody };

/// The longest access key id and secret access key.
pub const max_credential_len = 128;

pub const Credentials = struct {
    access_key_id: []const u8,
    secret_access_key: []const u8,
    region: []const u8 = "us-east-1",
};

/// Seconds since the Unix epoch, for `x-amz-date`.
pub const Clock = struct {
    ctx: ?*anyopaque = null,
    nowFn: *const fn (ctx: ?*anyopaque) i64 = systemNow,

    fn systemNow(_: ?*anyopaque) i64 {
        return std.time.timestamp();
    }
};

pub const Config = struct {
    /// `http://host[:port]` or `https://host[:port]`: no path, query or user. Borrowed: it must outlive the store.
    endpoint: []const u8,
    /// One key segment (`manifest.validName`). Borrowed.
    bucket: []const u8,
    credentials: ?Credentials = null,
    clock: Clock = .{},
};

pub const HttpStore = struct {
    client: std.http.Client,
    uri: std.Uri,
    authority: []const u8,
    config: Config,
    /// The status of the last answer that was `error.UnexpectedStatus`; null before one. A 401 or 403 is the front refusing the signature.
    unexpected_status: ?u16 = null,

    pub fn init(gpa: Allocator, config: Config) HttpError!HttpStore {
        const uri = std.Uri.parse(config.endpoint) catch return error.BadEndpoint;
        const plain = std.mem.eql(u8, uri.scheme, "http");
        if (!(plain or std.mem.eql(u8, uri.scheme, "https"))) return error.BadEndpoint;
        const host = uri.host orelse return error.BadEndpoint;
        if (host.isEmpty() or uri.user != null or uri.query != null or !uri.path.isEmpty()) return error.BadEndpoint;
        if (!mf.validName(config.bucket)) return error.BadEndpoint;
        if (config.credentials) |c| {
            if (!mf.validName(c.region) or c.access_key_id.len > max_credential_len or c.secret_access_key.len > max_credential_len)
                return error.BadCredentials;
        }
        const authority = config.endpoint[uri.scheme.len + 3 ..];
        return .{ .client = .{ .allocator = gpa }, .uri = uri, .authority = authority, .config = config };
    }

    pub fn deinit(h: *HttpStore) void {
        h.client.deinit();
    }

    pub fn store(h: *HttpStore) os.ObjectStore {
        return .{ .ctx = h, .vtable = &vtable };
    }

    const vtable = os.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn fromCtx(ctx: *anyopaque) *HttpStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn unexpected(h: *HttpStore, status: std.http.Status) HttpError {
        h.unexpected_status = @intFromEnum(status);
        return error.UnexpectedStatus;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const h = fromCtx(ctx);
        var path_buf: [path_room]u8 = undefined;
        var ex: Exchange = undefined;
        try h.exchange(&ex, .GET, try h.path(&path_buf, key), .{});
        defer ex.req.deinit();
        switch (ex.head.status) {
            .ok => {},
            .not_found => return error.NotFound,
            else => |status| return h.unexpected(status),
        }
        // Read before the body: `reader` invalidates the head's strings. A connection that ends before the announced length is not a short
        // object: the body reader takes the end of the stream as the end of the body, so the length is compared here.
        const announced = ex.head.content_length;
        var transfer: [64]u8 = undefined;
        const body = ex.body(&transfer).allocRemaining(gpa, .unlimited) catch |e|
            return if (e == error.OutOfMemory) e else error.TruncatedBody;
        // A chunked body has no length to compare: its reader fails on a cut itself.
        if (announced) |n| if (n != body.len) {
            gpa.free(body);
            return error.TruncatedBody;
        };
        return body;
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const h = fromCtx(ctx);
        var path_buf: [path_room]u8 = undefined;
        const p = try h.path(&path_buf, key);
        if (out.len == 0) return;
        var range_buf: [64]u8 = undefined;
        var ex: Exchange = undefined;
        try h.exchange(&ex, .GET, p, .{ .range = rangeHeader(&range_buf, offset, out.len) });
        defer ex.req.deinit();
        switch (ex.head.status) {
            .partial_content => {},
            .ok => return error.RangeIgnored,
            .not_found => return error.NotFound,
            .range_not_satisfiable => return error.ShortRead,
            else => |status| return h.unexpected(status),
        }
        // A range that runs past the end of the object is answered with the part that exists (a 206 with no length is not one of the range).
        if (!std.meta.eql(ex.head.content_length, @as(?u64, out.len))) return error.ShortRead;
        var transfer: [64]u8 = undefined;
        ex.body(&transfer).readSliceAll(out) catch return error.TruncatedBody;
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const h = fromCtx(ctx);
        var path_buf: [path_room]u8 = undefined;
        var ex: Exchange = undefined;
        try h.exchange(&ex, .PUT, try h.path(&path_buf, key), .{ .create_only = true, .body = bytes });
        defer ex.req.deinit();
        switch (ex.head.status) {
            .ok => {},
            .precondition_failed => return error.Exists,
            else => |status| return h.unexpected(status),
        }
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: os.Tag) anyerror!void {
        _ = .{ ctx, key, bytes, if_match };
        return error.Unsupported;
    }

    const path_room = 2 + mf.max_name_len + os.max_key_len;

    /// `/<bucket>/<key>` in `buf`. Keys are made of characters a path carries as they are, so it is also the canonical URI of a signature.
    fn path(h: *const HttpStore, buf: *[path_room]u8, key: []const u8) os.StoreError![]const u8 {
        try os.checkKey(key);
        return mf.concat(buf, &.{ "/", h.config.bucket, "/", key });
    }

    const Extra = struct { range: ?[]const u8 = null, create_only: bool = false, body: ?[]const u8 = null };

    /// A request and the head of its answer. The caller owns `req` (`req.deinit()`) once `exchange` has returned without an error.
    const Exchange = struct {
        req: std.http.Client.Request,
        head: std.http.Client.Response.Head,

        /// The answer's body. The head's strings are no longer valid after this call.
        fn body(ex: *Exchange, transfer: []u8) *std.Io.Reader {
            var resp: std.http.Client.Response = .{ .request = &ex.req, .head = ex.head };
            return resp.reader(transfer);
        }
    };

    /// Sends the request (head and body) and receives the head of the answer, into `ex`: every operation goes through this one place, so a
    /// connection that fails at any step fails here alike.
    fn exchange(h: *HttpStore, ex: *Exchange, method: std.http.Method, p: []const u8, x: Extra) anyerror!void {
        var uri = h.uri;
        uri.path = .{ .percent_encoded = p };
        const body = x.body orelse "";
        var sig: Signed = undefined;
        var headers: [4]std.http.Header = undefined;
        var n: usize = 0;
        if (x.create_only) {
            headers[n] = .{ .name = "If-None-Match", .value = "*" };
            n += 1;
        }
        if (x.range) |r| {
            headers[n] = .{ .name = "Range", .value = r };
            n += 1;
        }
        var auth: std.http.Client.Request.Headers.Value = .omit;
        if (h.config.credentials) |c| {
            sign(&sig, c, h.config.clock.nowFn(h.config.clock.ctx), @tagName(method), h.authority, p, x.range, x.create_only, body);
            headers[n] = .{ .name = "x-amz-content-sha256", .value = &sig.payload_hash };
            headers[n + 1] = .{ .name = "x-amz-date", .value = &sig.amz_date };
            n += 2;
            auth = .{ .override = sig.authorization() };
        }
        ex.req = try h.client.request(method, uri, .{
            .redirect_behavior = .unhandled,
            .keep_alive = false,
            .headers = .{
                .host = .{ .override = h.authority },
                .authorization = auth,
                .accept_encoding = .{ .override = "identity" },
                .user_agent = .{ .override = "graphstore" },
            },
            .extra_headers = headers[0..n],
        });
        errdefer ex.req.deinit();
        // The client only reads the body (it is the buffer of the body writer, already full).
        try (if (x.body != null) ex.req.sendBodyComplete(@constCast(body)) else ex.req.sendBodiless());
        ex.head = (try ex.req.receiveHead(&.{})).head;
    }
};

/// `bytes=<first>-<last>` in `buf`.
fn rangeHeader(buf: *[64]u8, offset: u64, len: usize) []const u8 {
    var a: [20]u8 = undefined;
    var b: [20]u8 = undefined;
    const first = a[0..std.fmt.printInt(&a, offset, 10, .lower, .{})];
    const last = b[0..std.fmt.printInt(&b, offset + len - 1, 10, .lower, .{})];
    return mf.concat(buf, &.{ "bytes=", first, "-", last });
}

/// A signature and the headers it signs.
pub const Signed = struct {
    payload_hash: [64]u8,
    amz_date: [16]u8,
    auth_buf: [512]u8,
    auth_len: usize,

    pub fn authorization(s: *const Signed) []const u8 {
        return s.auth_buf[0..s.auth_len];
    }
};

/// `YYYYMMDDTHHMMSSZ` of `secs` (UTC; a time before the epoch is the epoch).
pub fn amzDate(secs: i64) [16]u8 {
    const es = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(secs, 0)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    var out: [16]u8 = undefined;
    const parts = [_]struct { at: usize, v: u32, w: usize }{
        .{ .at = 0, .v = yd.year, .w = 4 },
        .{ .at = 4, .v = md.month.numeric(), .w = 2 },
        .{ .at = 6, .v = @as(u32, md.day_index) + 1, .w = 2 },
        .{ .at = 9, .v = ds.getHoursIntoDay(), .w = 2 },
        .{ .at = 11, .v = ds.getMinutesIntoHour(), .w = 2 },
        .{ .at = 13, .v = ds.getSecondsIntoMinute(), .w = 2 },
    };
    for (parts) |p| {
        var v = p.v;
        var i = p.w;
        while (i > 0) : (i -= 1) {
            out[p.at + i - 1] = '0' + @as(u8, @intCast(v % 10));
            v /= 10;
        }
    }
    out[8] = 'T';
    out[15] = 'Z';
    return out;
}

fn hmac(out: *[HmacSha256.mac_length]u8, key: []const u8, msg: []const u8) void {
    HmacSha256.create(out, msg, key);
}

/// Signs a request with AWS Signature Version 4 for service `s3`. Signed headers: `host`, `if-none-match` (a create-only put), `range` (a
/// ranged get), `x-amz-content-sha256` (the hex SHA-256 of `body`) and `x-amz-date`. The query string is empty and `path` is already canonical.
/// The credentials are within the bounds `HttpStore.init` checks.
pub fn sign(out: *Signed, c: Credentials, now: i64, method: []const u8, host: []const u8, path: []const u8, range: ?[]const u8, create_only: bool, body: []const u8) void {
    var ph: [32]u8 = undefined;
    Sha256.hash(body, &ph, .{});
    out.payload_hash = std.fmt.bytesToHex(ph, .lower);
    out.amz_date = amzDate(now);
    const day = out.amz_date[0..8];
    const signed_headers = if (create_only) "host;if-none-match;x-amz-content-sha256;x-amz-date" else if (range != null) "host;range;x-amz-content-sha256;x-amz-date" else "host;x-amz-content-sha256;x-amz-date";

    // The canonical request, hashed as it is written.
    var cr = Sha256.init(.{});
    for ([_][]const u8{ method, "\n", path, "\n\nhost:", host, "\n" }) |p| cr.update(p);
    if (create_only) cr.update("if-none-match:*\n");
    if (range) |r| for ([_][]const u8{ "range:", r, "\n" }) |p| cr.update(p);
    for ([_][]const u8{ "x-amz-content-sha256:", &out.payload_hash, "\nx-amz-date:", &out.amz_date, "\n\n", signed_headers, "\n", &out.payload_hash }) |p| cr.update(p);
    const cr_hex = std.fmt.bytesToHex(cr.finalResult(), .lower);

    var scope_buf: [8 + 1 + mf.max_name_len + 20]u8 = undefined;
    const scope = mf.concat(&scope_buf, &.{ day, "/", c.region, "/s3/aws4_request" });
    var sts_buf: [17 + 17 + scope_buf.len + 1 + 64]u8 = undefined;
    const sts = mf.concat(&sts_buf, &.{ "AWS4-HMAC-SHA256\n", &out.amz_date, "\n", scope, "\n", &cr_hex });

    var key_buf: [4 + max_credential_len]u8 = undefined;
    var k: [32]u8 = undefined;
    hmac(&k, mf.concat(&key_buf, &.{ "AWS4", c.secret_access_key }), day);
    hmac(&k, &k, c.region);
    hmac(&k, &k, "s3");
    hmac(&k, &k, "aws4_request");
    var s: [32]u8 = undefined;
    hmac(&s, &k, sts);
    const sig_hex = std.fmt.bytesToHex(s, .lower);
    const auth = mf.concat(&out.auth_buf, &.{ "AWS4-HMAC-SHA256 Credential=", c.access_key_id, "/", scope, ", SignedHeaders=", signed_headers, ", Signature=", &sig_hex });
    out.auth_len = auth.len;
}
