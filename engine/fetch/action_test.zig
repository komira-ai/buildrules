//! `fetch` (fetch.zig): a download as an ordinary action, run through the executor with the real `Client` against a server on loopback.
//! The record `ac/<key>` answers a second fetch with no request, from any URL; a pin that does not match, a redirect loop, a body longer
//! than the pin's size and a truncated one store nothing; the only objects ever written are the blob and the action record (no index from
//! a pin); and two fetches of one pin at once write each object once.
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const records = @import("store").records;
const executor = @import("job").executor;
const fetch = @import("fetch.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const body = "a package's tarball, as the registry serves it";

/// The one output of a fetch that found its record or ran: its blob.
fn blobOf(o: executor.Outcome) fetch.Blob {
    const outs = switch (o) {
        .hit => |h| h.outputs,
        .ran => |r| r.outputs,
        .failed => unreachable,
    };
    std.debug.assert(outs.len == 1);
    return outs[0].what.file.blob;
}

/// The object of the action record of `key` in the shared namespace, made in `a`.
fn recordKey(a: Allocator, o: executor.Outcome) ![]const u8 {
    const key = switch (o) {
        .hit => |h| h.key,
        .ran => |r| r.key,
        .failed => unreachable,
    };
    return std.fmt.allocPrint(a, "ns/shared/ac/{s}", .{&std.fmt.bytesToHex(key.digest, .lower)});
}

test "fetch: wrong pin fails and the store is unchanged; the failure names the URL and says both digests (defect: bad bytes stored)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/p.tgz", .answer = .{ .raw = try kit.ok(a, "not the pinned bytes") } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};

    const pin = try kit.pinOf(a, .sha256, body);
    const url = try s.url(a, "/p.tgz");
    try t.expectError(error.PinMismatch, fetch.fetch(a, try kit.download(a, url, &.{pin}, null), m.store(), .shared, &f, &failure));
    try t.expectEqualStrings("download_file out/pkg.tgz", failure.action);
    try t.expectEqualStrings(url, failure.path);
    const want = try std.fmt.allocPrint(a, "the bytes at {s} have sha256 {x}; the pin says {x}. Nothing was stored", .{ url, &kit.sha256("not the pinned bytes"), pin.digest });
    try t.expectEqualStrings(want, f.why);
    try t.expectEqual(@as(usize, 0), m.objects.count());
    try t.expectEqual(@as(usize, 0), m.created.items.len);
    try t.expectEqual(@as(usize, 1), s.count());
}

test "fetch: second fetch of a present pin makes zero requests, from the same URL or a mirror's (defect: the URL in the key, or a hit that fetches)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/p.tgz", .answer = .{ .raw = try kit.ok(a, body) } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};

    const pin = try kit.pinOf(a, .sha256, body);
    const first = try fetch.fetch(a, try kit.download(a, try s.url(a, "/p.tgz"), &.{pin}, body.len), m.store(), .shared, &f, &failure);
    try t.expect(first == .ran);
    try t.expectEqual(records.Put.written, first.ran.put);
    try t.expectEqual(@as(usize, 1), s.count());
    try t.expectEqualSlices(u8, &kit.sha256(body), &blobOf(first).sha256);

    for ([_][]const u8{ "/p.tgz", "/mirror/p.tgz" }) |path| {
        const again = try fetch.fetch(a, try kit.download(a, try s.url(a, path), &.{pin}, body.len), m.store(), .shared, &f, &failure);
        try t.expect(again == .hit);
        try t.expectEqual(first.ran.key, again.hit.key);
        try t.expectEqual(blobOf(first), blobOf(again));
        try t.expectEqual(@as(usize, 1), s.count());
    }
}

test "fetch: a sha512 pin (npm integrity) finds its blob through its action record on the second fetch, with zero requests (defect: a SHA-512 pin looked up as a blob name)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/pkg/-/pkg-1.0.0.tgz", .answer = .{ .raw = try kit.okUntilClose(a, body) } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};

    // The pin as package-lock.json writes it, `sha512-<base64>`, read as engine/actions/download.zig reads it; an npm pin has no size.
    var digest: [64]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash(body, &digest, .{});
    var b64: [88]u8 = undefined;
    const integrity = try std.fmt.allocPrint(a, "sha512-{s}", .{std.base64.standard.Encoder.encode(&b64, &digest)});
    const pinned = try a.alloc(u8, 64);
    try std.base64.standard.Decoder.decode(pinned, integrity["sha512-".len..]);
    const pin: record.Pin = .{ .kind = .sha512, .digest = pinned };
    const act = try kit.download(a, try s.url(a, "/pkg/-/pkg-1.0.0.tgz"), &.{pin}, null);

    const first = try fetch.fetch(a, act, m.store(), .shared, &f, &failure);
    try t.expect(first == .ran);
    try t.expectEqual(@as(usize, 1), s.count());
    // Stored under its SHA-256, the store's name for a file, not under its SHA-512.
    try t.expectEqualDeep(@as([]const []const u8, &.{ try kit.blobKey(a, body), try recordKey(a, first) }), m.created.items);

    const second = try fetch.fetch(a, act, m.store(), .shared, &f, &failure);
    try t.expect(second == .hit);
    try t.expectEqual(@as(usize, 1), s.count());
    try t.expectEqual(blobOf(first), blobOf(second));
    try t.expectEqual(@as(usize, 2), m.created.items.len);
}

test "fetch: no pins/ key is ever written: fetches by each kind of pin, a refused one and a hit write only blobs and action records (defect: a pin index)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{
        .{ .path = "/a", .answer = .{ .raw = try kit.ok(a, "a") } },
        .{ .path = "/b", .answer = .{ .raw = try kit.ok(a, "b") } },
        .{ .path = "/c", .answer = .{ .raw = try kit.ok(a, "c") } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};

    var want: std.ArrayList([]const u8) = .empty;
    const fetches = [_]struct { path: []const u8, pins: []const record.Pin }{
        .{ .path = "/a", .pins = &.{try kit.pinOf(a, .sha1, "a")} },
        .{ .path = "/b", .pins = &.{try kit.pinOf(a, .sha256, "b")} },
        .{ .path = "/c", .pins = &.{ try kit.pinOf(a, .sha1, "c"), try kit.pinOf(a, .sha512, "c") } },
    };
    for (fetches, [_][]const u8{ "a", "b", "c" }) |x, bytes| {
        const o = try fetch.fetch(a, try kit.download(a, try s.url(a, x.path), x.pins, null), m.store(), .shared, &f, &failure);
        try want.appendSlice(a, &.{ try kit.blobKey(a, bytes), try recordKey(a, o) });
        // A second time: a hit, which writes nothing.
        try t.expect(try fetch.fetch(a, try kit.download(a, try s.url(a, x.path), x.pins, null), m.store(), .shared, &f, &failure) == .hit);
    }
    try t.expectError(error.PinMismatch, fetch.fetch(a, try kit.download(a, try s.url(a, "/a"), &.{try kit.pinOf(a, .sha512, "z")}, null), m.store(), .shared, &f, &failure));

    try t.expectEqualDeep(@as([]const []const u8, want.items), m.created.items);
    for (try m.keys()) |k| {
        try t.expect(!std.mem.startsWith(u8, k, "pins/"));
        try t.expect(std.mem.startsWith(u8, k, "cas/l/") or std.mem.startsWith(u8, k, "ns/shared/ac/"));
    }
}

test "fetch: redirect loop bounded, a response larger than the pin size and a truncated body each fail with their message and store nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{
        .{ .path = "/loop", .answer = .{ .raw = try kit.redirect(a, "/loop") } },
        .{ .path = "/large", .answer = .{ .raw = try kit.okUntilClose(a, body ++ body) } },
        .{ .path = "/short", .answer = .{ .raw = "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\n" ++ body } },
    };
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};
    const pin = try kit.pinOf(a, .sha256, body);

    const Case = struct { path: []const u8, size: ?u64, err: anyerror, why: []const u8 };
    const cases = [_]Case{
        .{ .path = "/loop", .size = null, .err = error.TooManyRedirects, .why = "{s} redirected too many times; nothing was stored" },
        .{ .path = "/large", .size = body.len, .err = error.TooLarge, .why = "{s} sent more than 46 bytes (the pin's size); nothing was stored" },
        .{ .path = "/short", .size = null, .err = error.Truncated, .why = "{s} ended after 46 bytes, before the length it announced; nothing was stored" },
    };
    inline for (cases) |x| {
        const url = try s.url(a, x.path);
        try t.expectError(x.err, fetch.fetch(a, try kit.download(a, url, &.{pin}, x.size), m.store(), .shared, &f, &failure));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, x.why, .{url}), f.why);
        try t.expectEqualStrings(url, failure.path);
    }
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

/// One of two fetches that run at once: its own arena, `Fetch` and failure; the client, the store and the action shared.
const Racer = struct {
    act: executor.Action,
    m: *kit.MemStore,
    http: fetch.Http,
    put: ?records.Put = null,
    err: ?anyerror = null,

    fn run(r: *Racer) void {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var f: fetch.Fetch = .{ .http = r.http };
        var failure: executor.Failure = .{};
        const o = fetch.fetch(arena.allocator(), r.act, r.m.store(), .shared, &f, &failure) catch |e| {
            r.err = e;
            return;
        };
        r.put = if (o == .ran) o.ran.put else null;
    }
};

test "fetch: two concurrent fetches write once: both download, the blob and the record are each created once, and the second record write finds the first (defect: a write that is not create-only)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The server reads both requests before it answers either, so both fetches miss and both download.
    const routes = [_]kit.Server.Route{.{ .path = "/p.tgz", .answer = .{ .raw = try kit.ok(a, body) } }};
    const s = try kit.Server.start(&routes, 2);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    const act = try kit.download(a, try s.url(a, "/p.tgz"), &.{try kit.pinOf(a, .sha512, body)}, body.len);

    var racers = [_]Racer{ .{ .act = act, .m = &m, .http = c.interface() }, .{ .act = act, .m = &m, .http = c.interface() } };
    var threads: [2]std.Thread = undefined;
    for (&threads, &racers) |*th, *r| th.* = try std.Thread.spawn(.{}, Racer.run, .{r});
    for (threads) |th| th.join();

    for (racers) |r| try t.expectEqual(@as(?anyerror, null), r.err);
    try t.expectEqual(@as(usize, 2), s.count());
    // Both ran; one of them wrote the record and the other found it there.
    const first = racers[0].put orelse return error.TestUnexpectedResult;
    const second = racers[1].put orelse return error.TestUnexpectedResult;
    try t.expect(first != second);
    try t.expectEqual(@as(usize, 2), m.created.items.len);
    try t.expectEqualStrings(try kit.blobKey(a, body), m.created.items[0]);
    try t.expect(std.mem.startsWith(u8, m.created.items[1], "ns/shared/ac/"));
}

test "fetch: a record whose blob the store lost is a miss, and the blob is fetched and stored again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const routes = [_]kit.Server.Route{.{ .path = "/p.tgz", .answer = .{ .raw = try kit.ok(a, body) } }};
    const s = try kit.Server.start(&routes, 1);
    defer s.stop();
    var c = fetch.Client.init(t.allocator);
    defer c.deinit();
    var m: kit.MemStore = .{ .a = a };
    var f: fetch.Fetch = .{ .http = c.interface() };
    var failure: executor.Failure = .{};
    const act = try kit.download(a, try s.url(a, "/p.tgz"), &.{try kit.pinOf(a, .sha256, body)}, null);

    try t.expect(try fetch.fetch(a, act, m.store(), .shared, &f, &failure) == .ran);
    m.remove(try kit.blobKey(a, body));
    const again = try fetch.fetch(a, act, m.store(), .shared, &f, &failure);
    try t.expect(again == .ran);
    try t.expectEqual(records.Put.existed, again.ran.put);
    try t.expectEqual(@as(usize, 2), s.count());
    try t.expectEqualStrings(body, m.objects.get(try kit.blobKey(a, body)).?);
}

test "fetch: an action that is not a download_file is refused before anything is looked up, and the sandbox it hands the executor runs nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{};
    var f: fetch.Fetch = .{ .http = h.http() };
    var failure: executor.Failure = .{};
    var act = try kit.download(a, "https://registry.example/p.tgz", &.{try kit.pinOf(a, .sha256, body)}, null);
    act.record.payload = .{ .write = .{ .content = body } };
    try t.expectError(error.NotDownload, fetch.fetch(a, act, m.store(), .shared, &f, &failure));
    try t.expectEqual(@as(usize, 0), m.calls);
    try t.expectEqual(@as(usize, 0), h.calls);

    try t.expectError(error.NoProcess, fetch.no_sandbox.run(a, .{ .argv = &.{}, .env = &.{}, .inputs = &.{}, .tools = &.{}, .outputs = &.{}, .timeout_seconds = null }));
}
