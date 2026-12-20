//! What the tests of the fetch module share: an object store in memory that threads can share, that logs every object it created and can
//! fail its calls from one on; an HTTP server on loopback (127.0.0.1, a port the system picks) that answers each path from a table of raw
//! answers and counts the connections it accepted; an `Http` in memory for the sweeps; builders of pins and download actions; and the two
//! sweeps, every allocation failing in turn and every store call failing in turn.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const executor = @import("job").executor;
const fetch = @import("fetch.zig");
const t = std.testing;

// ---------------------------------------------------------------------------------------------------------------------------------
// The store.

/// Objects in memory, behind a lock. `created` lists each object a create-only put wrote, in order; `calls` counts every call; with
/// `fail_at`, the call of that number (from 0) and every call after it fail with `error.Transport` and change nothing.
pub const MemStore = struct {
    a: Allocator,
    mutex: std.Thread.Mutex = .{},
    objects: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    created: std.ArrayList([]const u8) = .empty,
    calls: usize = 0,
    fail_at: ?usize = null,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    /// Counts a call (the lock held); `error.Transport` from `fail_at` on.
    fn call(m: *MemStore) error{Transport}!void {
        defer m.calls += 1;
        if (m.fail_at) |n| if (m.calls >= n) return error.Transport;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        try m.call();
        return gpa.dupe(u8, m.objects.get(key) orelse return error.NotFound);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        try m.call();
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset > bytes.len or buf.len > bytes.len - offset) return error.ShortRead;
        @memcpy(buf, bytes[@intCast(offset)..][0..buf.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        m.mutex.lock();
        defer m.mutex.unlock();
        try m.call();
        if (m.objects.contains(key)) return error.Exists;
        const k = try m.a.dupe(u8, key);
        try m.objects.put(m.a, k, try m.a.dupe(u8, bytes));
        try m.created.append(m.a, k);
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Loses the object `key`, as a store that dropped it would.
    pub fn remove(m: *MemStore, key: []const u8) void {
        _ = m.objects.orderedRemove(key);
    }

    /// The keys held, sorted.
    pub fn keys(m: *MemStore) ![]const []const u8 {
        const sorted = try m.a.dupe([]const u8, m.objects.keys());
        std.mem.sort([]const u8, sorted, {}, lessThan);
        return sorted;
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The server.

/// An HTTP server on loopback, on a thread of the test. Each connection is one request: the server reads its head, then writes the answer
/// its path has in `routes` (or a 404) and closes. A head it cannot read (the client hung up, or sent more than 8 KiB of it) is closed at
/// once, unread. With `gather` above 1 it reads that many requests before it answers any, so that many clients are waiting at once.
/// `connections` counts the connections it accepted.
pub const Server = struct {
    listener: std.net.Server,
    thread: std.Thread = undefined,
    port: u16 = 0,
    routes: []const Route,
    gather: usize = 1,
    stopping: std.atomic.Value(bool) = .init(false),
    mutex: std.Thread.Mutex = .{},
    connections: usize = 0,

    pub const Route = struct { path: []const u8, answer: Answer };

    pub const Answer = union(enum) {
        /// Written as they are, then the connection is closed.
        raw: []const u8,
        /// Written as they are, then the connection is reset (closed with a linger of 0), so the client's next read fails.
        reset: []const u8,
    };

    // Everything the server allocates is the page allocator's, freed when the process ends.
    const gpa = std.heap.page_allocator;

    pub fn start(routes: []const Route, gather: usize) !*Server {
        const s = try gpa.create(Server);
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        s.* = .{ .listener = try addr.listen(.{ .reuse_address = true }), .routes = routes, .gather = gather };
        s.port = s.listener.listen_address.getPort();
        s.thread = try std.Thread.spawn(.{}, serve, .{s});
        return s;
    }

    pub fn stop(s: *Server) void {
        s.stopping.store(true, .release);
        if (std.net.tcpConnectToAddress(s.listener.listen_address)) |c| c.close() else |_| {}
        s.thread.join();
        s.listener.deinit();
    }

    /// The URL of `path` on this server, made in `a`.
    pub fn url(s: *Server, a: Allocator, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(a, "http://127.0.0.1:{d}{s}", .{ s.port, path });
    }

    pub fn count(s: *Server) usize {
        s.mutex.lock();
        defer s.mutex.unlock();
        return s.connections;
    }

    const Open = struct { conn: std.net.Server.Connection, path: []const u8 };

    fn serve(s: *Server) void {
        var open: [8]Open = undefined;
        while (!s.stopping.load(.acquire)) {
            var n: usize = 0;
            while (n < s.gather) {
                const conn = s.listener.accept() catch continue;
                if (s.stopping.load(.acquire)) {
                    conn.stream.close();
                    break;
                }
                s.mutex.lock();
                s.connections += 1;
                s.mutex.unlock();
                const path = readPath(conn) orelse {
                    conn.stream.close();
                    continue;
                };
                open[n] = .{ .conn = conn, .path = path };
                n += 1;
            }
            for (open[0..n]) |o| s.answer(o);
        }
    }

    /// The path of the request on `conn`, or null when its head cannot be read.
    fn readPath(conn: std.net.Server.Connection) ?[]const u8 {
        const rbuf = gpa.alloc(u8, 8192) catch return null;
        const reader = gpa.create(std.net.Stream.Reader) catch return null;
        reader.* = conn.stream.reader(rbuf);
        var srv = std.http.Server.init(reader.interface(), undefined);
        const req = srv.receiveHead() catch return null;
        return gpa.dupe(u8, req.head.target) catch null;
    }

    fn answer(s: *Server, o: Open) void {
        defer o.conn.stream.close();
        const a: Answer = for (s.routes) |r| {
            if (std.mem.eql(u8, r.path, o.path)) break r.answer;
        } else .{ .raw = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" };
        var wbuf: [1024]u8 = undefined;
        var wr = o.conn.stream.writer(&wbuf);
        const bytes = switch (a) {
            .raw, .reset => |b| b,
        };
        wr.interface.writeAll(bytes) catch return;
        wr.interface.flush() catch return;
        if (a == .reset) {
            const Linger = extern struct { onoff: c_int, linger: c_int };
            const off: Linger = .{ .onoff = 1, .linger = 0 };
            std.posix.setsockopt(o.conn.stream.handle, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&off)) catch {};
        }
    }
};

/// The raw answer 200 with `body` and its length, made in `a`.
pub fn ok(a: Allocator, body: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
}

/// The raw answer 200 with `body` and no length: the body ends when the connection closes.
pub fn okUntilClose(a: Allocator, body: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{s}", .{body});
}

/// The raw answer 302 to `location`.
pub fn redirect(a: Allocator, location: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "HTTP/1.1 302 Found\r\nLocation: {s}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{location});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// An `Http` in memory.

/// An `Http` that answers every GET with `status` and, for 200, hands `body` to the sink whole (whatever `max` says), or in pieces of
/// `piece` bytes each (the last one shorter) as a network hands a body on, or fails with `fail`. `calls` counts the GETs.
pub const FakeHttp = struct {
    status: u16 = 200,
    body: []const u8 = "",
    piece: ?usize = null,
    fail: ?anyerror = null,
    calls: usize = 0,

    pub fn http(f: *FakeHttp) fetch.Http {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = fetch.Http.VTable{ .get = get };

    fn get(ctx: *anyopaque, _: []const u8, _: u64, sink: fetch.Sink, status: *u16) anyerror!void {
        const f: *FakeHttp = @ptrCast(@alignCast(ctx));
        f.calls += 1;
        status.* = f.status;
        if (f.status != 200) return error.HttpStatus;
        if (f.fail) |e| return e;
        var rest = f.body;
        if (f.piece) |n| {
            while (rest.len > n) {
                try sink.write(rest[0..n]);
                rest = rest[n..];
            }
        }
        try sink.write(rest);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Pins and actions.

/// The pin of `kind` that `bytes` have, made in `a`.
pub fn pinOf(a: Allocator, kind: record.HashKind, bytes: []const u8) !record.Pin {
    const d = try a.alloc(u8, kind.size());
    switch (kind) {
        .sha1 => std.crypto.hash.Sha1.hash(bytes, d[0..20], .{}),
        .sha256 => std.crypto.hash.sha2.Sha256.hash(bytes, d[0..32], .{}),
        .sha384 => std.crypto.hash.sha2.Sha384.hash(bytes, d[0..48], .{}),
        .sha512 => std.crypto.hash.sha2.Sha512.hash(bytes, d[0..64], .{}),
    }
    return .{ .kind = kind, .digest = d };
}

/// A SHA-256 as the store names a blob.
pub fn sha256(bytes: []const u8) [32]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

/// The object of the blob of `bytes`: `cas/l/<sha256 hex>`, made in `a`.
pub fn blobKey(a: Allocator, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "cas/l/{s}", .{&std.fmt.bytesToHex(sha256(bytes), .lower)});
}

/// A `download_file` of `url` pinned by `pins` (in the order of their kinds), with `size`, to the output `out/pkg.tgz`.
pub fn download(a: Allocator, url: []const u8, pins: []const record.Pin, size: ?u64) !executor.Action {
    return .{
        .record = .{
            .category = "download_file",
            .identifier = "out/pkg.tgz",
            .inputs = &.{},
            .outputs = try a.dupe(record.Output, &.{.{ .path = "out/pkg.tgz", .type = .file, .content_based = false }}),
            .payload = .{ .download_file = .{ .url = url, .pins = try a.dupe(record.Pin, pins), .size = size } },
        },
        .inputs = &.{},
    };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Sweeps.

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run. A counter that is not zero is set to one here, after each run of a sweep (as graphstore's testkit does). In a build without the
/// counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store, with the allocator failing at its first allocation, then the second, and so on
/// until a run meets no failure: each run that meets one must give `error.OutOfMemory`, and the last must succeed.
pub fn everyAllocationFails(ctx: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer saturateCounters();
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var m: MemStore = .{ .a = backing.allocator() };
        var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        ctx.run(failing.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// Runs `ctx.run(allocator, store)` over a fresh store, with the store failing from its first call on, then from its second, and so on
/// until a run makes no call that fails: each run that meets one must give the store's error, unchanged, and the last must succeed.
pub fn everyStoreCallFails(ctx: anytype) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var m: MemStore = .{ .a = arena.allocator(), .fail_at = n };
        ctx.run(arena.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}
