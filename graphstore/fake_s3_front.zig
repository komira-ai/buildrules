//! A fake S3 front for tests: one bucket in memory, served by a thread of the test on loopback, port 0. It holds the HTTP store's own tests
//! (http_store_test.zig) and those of the programs that open one (`buildrules job-build`). It answers GET (whole, or a range with 206) and
//! PUT (`If-None-Match: *` on a key it holds is 412), signs each signed request again with its own credentials and compares, and, when told
//! to require a signature, refuses a request without a good one with 403. `Mode` shapes answers no good front gives.
//!
//! `Front(hs)` takes the HTTP store's file as a parameter, so this file imports nothing of the package: a program whose modules already hold
//! http_store.zig passes that one.
const std = @import("std");

pub const Mode = union(enum) { normal, ignore_range, status: u16, truncate, hang_up, chunked, chunked_cut, close_unread };

/// The last request the front received.
pub const Seen = struct {
    method: []const u8 = "",
    target: []const u8 = "",
    host: ?[]const u8 = null,
    authorization: ?[]const u8 = null,
    amz_date: ?[]const u8 = null,
    content_sha: ?[]const u8 = null,
    range: ?[]const u8 = null,
    if_none_match: ?[]const u8 = null,
    body: []const u8 = "",
    /// Whether it was signed as the front signs it.
    sig_ok: bool = false,
};

pub fn Front(comptime hs: type) type {
    return struct {
        const Self = @This();

        pub const Options = struct {
            creds: hs.Credentials,
            /// The time the front signs at; null: the time the request says (`x-amz-date`).
            secs: ?i64 = null,
            /// Whether a request that is not signed with `creds` is refused with 403.
            require_signature: bool = false,
        };

        options: Options,
        server: std.net.Server,
        thread: std.Thread = undefined,
        stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        port: u16,
        mutex: std.Thread.Mutex = .{},
        objects: std.StringHashMapUnmanaged([]const u8) = .empty,
        mode: Mode = .normal,
        requests: usize = 0,
        /// The PUTs without `If-None-Match`: none from a store that only creates.
        plain_puts: usize = 0,
        last: Seen = .{},

        // What the front allocates lives until the process ends: a test reads what it saw after the next request, and after `stop`.
        const gpa = std.heap.smp_allocator;

        pub fn start(options: Options) !*Self {
            const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
            const f = try gpa.create(Self);
            f.* = .{ .options = options, .server = try addr.listen(.{ .reuse_address = true }), .port = 0 };
            f.port = f.server.listen_address.getPort();
            f.thread = try std.Thread.spawn(.{}, serve, .{f});
            return f;
        }

        pub fn stop(f: *Self) void {
            f.stopping.store(true, .release);
            if (std.net.tcpConnectToAddress(f.server.listen_address)) |s| s.close() else |_| {}
            f.thread.join();
            f.server.deinit();
        }

        pub fn endpoint(f: *Self, buf: []u8) ![]const u8 {
            return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{f.port});
        }

        pub fn setMode(f: *Self, m: Mode) void {
            f.mutex.lock();
            defer f.mutex.unlock();
            f.mode = m;
        }

        pub fn seen(f: *Self) Seen {
            f.mutex.lock();
            defer f.mutex.unlock();
            return f.last;
        }

        pub fn count(f: *Self) usize {
            f.mutex.lock();
            defer f.mutex.unlock();
            return f.requests;
        }

        /// Puts `bytes` under `target` (`/<bucket>/<key>`), whatever is there, without a request. Borrowed: they must outlive the front.
        pub fn put(f: *Self, target: []const u8, bytes: []const u8) !void {
            f.mutex.lock();
            defer f.mutex.unlock();
            try f.objects.put(gpa, target, bytes);
        }

        /// The bytes under `target`, or null.
        pub fn object(f: *Self, target: []const u8) ?[]const u8 {
            f.mutex.lock();
            defer f.mutex.unlock();
            return f.objects.get(target);
        }

        /// How many objects have a target that starts with `prefix`.
        pub fn countUnder(f: *Self, prefix: []const u8) usize {
            f.mutex.lock();
            defer f.mutex.unlock();
            var n: usize = 0;
            var it = f.objects.keyIterator();
            while (it.next()) |k| n += @intFromBool(std.mem.startsWith(u8, k.*, prefix));
            return n;
        }

        fn serve(f: *Self) void {
            while (!f.stopping.load(.acquire)) {
                const conn = f.server.accept() catch continue;
                defer conn.stream.close();
                if (f.stopping.load(.acquire)) return;
                f.handle(conn) catch {};
            }
        }

        fn handle(f: *Self, conn: std.net.Server.Connection) !void {
            var rbuf: [8192]u8 = undefined;
            var wbuf: [1024]u8 = undefined;
            var reader = conn.stream.reader(&rbuf);
            var writer = conn.stream.writer(&wbuf);
            const w = &writer.interface;
            f.mutex.lock();
            const unread = f.mode == .close_unread;
            f.mutex.unlock();
            // Closed with the request unread: the client's write of a large body fails.
            if (unread) return;
            var srv = std.http.Server.init(reader.interface(), w);
            var req = try srv.receiveHead();
            var s = Seen{ .method = try gpa.dupe(u8, @tagName(req.head.method)), .target = try gpa.dupe(u8, req.head.target) };
            var it = req.iterateHeaders();
            while (it.next()) |h| {
                const v = try gpa.dupe(u8, h.value);
                if (std.ascii.eqlIgnoreCase(h.name, "host")) s.host = v;
                if (std.ascii.eqlIgnoreCase(h.name, "authorization")) s.authorization = v;
                if (std.ascii.eqlIgnoreCase(h.name, "x-amz-date")) s.amz_date = v;
                if (std.ascii.eqlIgnoreCase(h.name, "x-amz-content-sha256")) s.content_sha = v;
                if (std.ascii.eqlIgnoreCase(h.name, "range")) s.range = v;
                if (std.ascii.eqlIgnoreCase(h.name, "if-none-match")) s.if_none_match = v;
            }
            if (req.head.content_length) |n| {
                var bbuf: [4096]u8 = undefined;
                s.body = try req.readerExpectNone(&bbuf).readAlloc(gpa, @intCast(n));
            }
            if (s.authorization) |auth| {
                var signed: hs.Signed = undefined;
                hs.sign(&signed, f.options.creds, f.options.secs orelse secsOf(s.amz_date orelse ""), s.method, s.host orelse "", s.target, s.range, s.if_none_match != null, s.body);
                s.sig_ok = std.mem.eql(u8, auth, signed.authorization()) and std.mem.eql(u8, s.amz_date orelse "", &signed.amz_date) and
                    std.mem.eql(u8, s.content_sha orelse "", &signed.payload_hash);
            }

            f.mutex.lock();
            f.requests += 1;
            f.last = s;
            const mode = f.mode;
            var status: u16 = 200;
            var body: []const u8 = "";
            const key = s.target;
            if (f.options.require_signature and !s.sig_ok) {
                status = 403;
            } else if (std.mem.eql(u8, s.method, "PUT")) {
                if (s.if_none_match == null) f.plain_puts += 1;
                if (s.if_none_match != null and f.objects.contains(key)) status = 412 else f.objects.put(gpa, key, s.body) catch {};
            } else if (f.objects.get(key)) |obj| {
                body = obj;
                if (s.range) |r| if (mode != .ignore_range) {
                    const dash = std.mem.indexOfScalar(u8, r, '-').?;
                    const first = std.fmt.parseInt(usize, r["bytes=".len..dash], 10) catch 0;
                    const last = std.fmt.parseInt(usize, r[dash + 1 ..], 10) catch 0;
                    if (first >= obj.len) {
                        status = 416;
                        body = "";
                    } else {
                        status = 206;
                        body = obj[first .. @min(last, obj.len - 1) + 1];
                    }
                };
            } else status = 404;
            f.mutex.unlock();

            switch (mode) {
                .hang_up => return,
                .status => |code| {
                    status = code;
                    body = "";
                },
                else => {},
            }
            if (mode == .chunked or mode == .chunked_cut) {
                try w.print("HTTP/1.1 {d} X\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n{x}\r\n", .{ status, body.len });
                // Cut: the chunk announces the whole body, half of it is sent, and the connection closes.
                if (mode == .chunked_cut) {
                    try w.writeAll(body[0 .. body.len / 2]);
                    try w.flush();
                    return;
                }
                try w.writeAll(body);
                try w.writeAll("\r\n0\r\n\r\n");
                try w.flush();
                return;
            }
            const claimed = if (mode == .truncate) body.len + 10 else body.len;
            try w.print("HTTP/1.1 {d} X\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ status, claimed });
            try w.writeAll(body);
            try w.flush();
        }
    };
}

/// The seconds since the epoch of `YYYYMMDDTHHMMSSZ`, the inverse of the HTTP store's `amzDate`; 0 for any other text, whose signature
/// then compares unequal.
fn secsOf(text: []const u8) i64 {
    if (text.len != 16 or text[8] != 'T' or text[15] != 'Z') return 0;
    var n: [6]i64 = undefined;
    for (&n, [_][2]usize{ .{ 0, 4 }, .{ 4, 6 }, .{ 6, 8 }, .{ 9, 11 }, .{ 11, 13 }, .{ 13, 15 } }) |*x, at|
        x.* = std.fmt.parseInt(i64, text[at[0]..at[1]], 10) catch return 0;
    // Days since the epoch, the year counted from March so that a leap day ends it.
    const y = if (n[1] <= 2) n[0] - 1 else n[0];
    const m = @mod(n[1] + 9, 12);
    const days = 365 * y + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) + @divFloor(153 * m + 2, 5) + n[2] - 1 - 719468;
    return ((days * 24 + n[3]) * 60 + n[4]) * 60 + n[5];
}
