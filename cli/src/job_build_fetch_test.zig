//! job-build's downloads, over a store directory and over an S3 front: a download_file is fetched from a file host on loopback, stored as
//! the blob of its SHA-256 with the action record that names it; a host the network refuses and bytes that are not the pin's are exit 1
//! and store nothing; and a target changed where its download is not finds the download's record and blob behind a network that refuses
//! everything, asking it nothing. The same over an S3 front (graphstore/fake_s3_front.zig, on loopback): each object is put create-only
//! and signed, a second run finds the record and fetches nothing, a front that refuses the key, that is not there or that is not a store
//! is refused by name, and so is a blob there that holds other bytes; a `run` action, which needs the scratch directory a store directory
//! keeps for the sandbox, is refused over a front, naming it.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const job_build = @import("job_build.zig");
const Ctx = @import("ctx.zig").Ctx;
const job = @import("job");
const client = @import("client");
const events = @import("events");
const fetch = @import("fetch");
const Front = @import("fake_s3_front").Front(@import("buck2_graph").graph.http_store);
const tree = @import("query").tree;
const t = std.testing;
const jk = @import("job_build_kit_test.zig");
const harness = jk.harness;
const keyOf = jk.keyOf;
const flags = jk.flags;
const zeros = jk.zeros;
const Counter = jk.Counter;
const sha = jk.sha;
const Network = jk.Network;

const dl_defs =
    \\def _dl(ctx):
    \\    out = ctx.actions.download_file("file.bin", ctx.attrs.url, sha256 = ctx.attrs.sha256, size_bytes = ctx.attrs.size)
    \\    if ctx.attrs.note:
    \\        ctx.actions.write("note.txt", ctx.attrs.note)
    \\    return [DefaultInfo(default_output = out)]
    \\dl = rule(impl = _dl, attrs = {"url": attrs.string(), "sha256": attrs.string(), "size": attrs.int(), "note": attrs.string(default = "")})
    \\
;

/// The bytes the file host serves, and the pin of a download of them.
const served = "the pinned file\n";

/// Writes the package `d` at the harness's repository: one `dl` target `//d:f` of `url`, pinned by `sha256` and the size of `served`,
/// with the note `note`.
fn putDownload(h: *kit.Harness, url: []const u8, sha256: []const u8, note: []const u8) !void {
    try h.put("repo/d/defs.bzl", dl_defs);
    try h.put("repo/d/RULES", try std.fmt.allocPrint(h.a(),
        \\load("//d:defs.bzl", "dl")
        \\dl(name = "f", url = "{s}", sha256 = "{s}", size = {d}, note = "{s}")
        \\
    , .{ url, sha256, served.len, note }));
}

/// A file host on the loopback interface, port 0, on a thread of the test: each connection is one GET, answered with `served` whatever
/// its path, then closed. A connection that sends no request in 10 seconds is closed unanswered, so a client that gave up before it sent
/// one (an allocation the replays of the harness fail) does not hold the host. It bounds how long the host waits, and no test reads time.
const FileHost = struct {
    listener: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    /// The GETs answered.
    gets: std.atomic.Value(usize) = .init(0),

    fn start(self: *FileHost) !void {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        self.* = .{ .listener = try addr.listen(.{ .reuse_address = true }) };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn stop(self: *FileHost) void {
        self.stopping.store(true, .release);
        // One more connection wakes the accept; the thread sees the flag and ends.
        if (std.net.tcpConnectToAddress(self.listener.listen_address)) |s| s.close() else |_| {}
        self.thread.join();
        self.listener.deinit();
    }

    fn url(self: *FileHost, a: std.mem.Allocator) ![]const u8 {
        return std.fmt.allocPrint(a, "http://127.0.0.1:{d}/file.bin", .{self.listener.listen_address.getPort()});
    }

    fn serve(self: *FileHost) void {
        while (true) {
            const conn = self.listener.accept() catch return;
            defer conn.stream.close();
            if (self.stopping.load(.acquire)) return;
            self.answer(conn.stream) catch {};
        }
    }

    fn answer(self: *FileHost, s: std.net.Stream) !void {
        const wait: std.posix.timeval = .{ .sec = 10, .usec = 0 };
        try std.posix.setsockopt(s.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&wait));
        var buf: [4096]u8 = undefined;
        var n: usize = 0;
        while (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") == null) {
            if (n == buf.len) return;
            const got = try s.read(buf[n..]);
            if (got == 0) return;
            n += got;
        }
        _ = self.gets.fetchAdd(1, .monotonic);
        var head: [128]u8 = undefined;
        try s.writeAll(try std.fmt.bufPrint(&head, "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {d}\r\n\r\n", .{served.len}));
        try s.writeAll(served);
    }
};

/// The URL of a port of the loopback interface that nothing listens on: a connection to it is refused, as the network of a job refuses
/// one to a host it does not allow.
fn refusedUrl(a: std.mem.Allocator) ![]const u8 {
    const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
    var l = try addr.listen(.{ .reuse_address = true });
    const port = l.listen_address.getPort();
    l.deinit();
    return std.fmt.allocPrint(a, "http://127.0.0.1:{d}/file.bin", .{port});
}

/// The names in the directory `path` of the harness, or none when it is not there.
fn entries(h: *kit.Harness, path: []const u8) ![]const []const u8 {
    var dir = h.tmp.dir.openDir(path, .{ .iterate = true }) catch |e| return if (e == error.FileNotFound) &.{} else e;
    defer dir.close();
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next()) |e| try names.append(h.a(), try h.a().dupe(u8, e.name));
    return names.items;
}

/// The SHA-256 of `bytes`, as bytes.
fn digestOf(bytes: []const u8) [32]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

test "job-build: a download_file target fetches its pinned file, stores it as the blob of its SHA-256 and writes the action record that names it (defect: a download refused for want of a fetcher)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    try putDownload(h, try host.url(h.a()), &sha(served), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    // The one action, the download, ran.
    try t.expect(std.mem.endsWith(u8, r.out, " shared written ran 1\n"));
    try t.expectEqualStrings(served, h.read(try std.fmt.allocPrint(h.a(), "store/cas/l/{s}", .{&sha(served)})));
    // One action record, and it names the blob.
    const records = try entries(h, "store/ns/shared/ac");
    try t.expectEqual(@as(usize, 1), records.len);
    const ac = h.read(try std.fmt.allocPrint(h.a(), "store/ns/shared/ac/{s}", .{records[0]}));
    try t.expect(std.mem.indexOf(u8, ac, &digestOf(served)) != null);
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&k.hex})));
}

test "job-build: a download from a host the network refuses is exit 1, naming its URL, and stores nothing (defect: a refused connection answered as a build)" {
    const h = try harness();
    defer h.destroy();
    const url = try refusedUrl(h.a());
    try putDownload(h, url, &sha(served), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
    try t.expect(std.mem.endsWith(u8, r.err, try std.fmt.allocPrint(h.a(), "`: ConnectionRefused `{s}`\n", .{url})));
    try t.expect(!h.has("store/cas"));
    try t.expect(!h.has("store/ns"));
}

test "job-build: a download whose bytes are not the pin's is exit 1, says what was refused, and stores nothing (defect: bytes stored without their hash checked)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    const url = try host.url(h.a());
    // A pin of other bytes of the same size: only the hash tells them apart.
    const other = "another one, too";
    try t.expectEqual(served.len, other.len);
    try putDownload(h, url, &sha(other), "");
    const k = try keyOf(h, "//d:f");
    const r = h.run(try flags(h.a(), "//d:f", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    const why = try std.fmt.allocPrint(h.a(), "`: PinMismatch `{s}`\nbuildrules: job-build: the bytes at {s} have sha256 {s}; the pin says {s}. Nothing was stored\n", .{ url, url, &sha(served), &sha(other) });
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: job-build: "));
    try t.expect(std.mem.endsWith(u8, r.err, why));
    try t.expect(!h.has("store/cas"));
    try t.expect(!h.has("store/ns"));
}

test "job-build: a target whose download is unchanged finds the download's action record and blob, and asks the network nothing (defect: a second fetch of a present pin goes to the network)" {
    const h = try harness();
    defer h.destroy();
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    try putDownload(h, try host.url(h.a()), &sha(served), "one");
    const first = try keyOf(h, "//d:f");
    const built = h.run(try flags(h.a(), "//d:f", &first.hex, &.{}));
    try t.expectEqualStrings("", built.err);
    try t.expect(std.mem.endsWith(u8, built.out, " shared written ran 2\n"));

    // The note changes, so the target's key does; the download's pin does not. Its URL now names a refused port, and the network handed in
    // refuses every connection as well.
    try putDownload(h, try refusedUrl(h.a()), &sha(served), "two");
    const second = try keyOf(h, "//d:f");
    try t.expect(!std.mem.eql(u8, &first.hex, &second.hex));
    var network: Network = .{};
    var counter: Counter = .{};
    var no_ctx: u8 = 0;
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const code = job_build.runWith(&h.ctx, (try flags(h.a(), "//d:f", &second.hex, &.{}))[1..], main.version, .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } }, counter.clock(), network.http());
    try t.expectEqualStrings("", h.err.written());
    try t.expectEqual(@as(u8, 0), code);
    try t.expectEqual(@as(usize, 0), network.gets);
    // The write of the new note ran; the download was found.
    try t.expect(std.mem.endsWith(u8, h.out.written(), " shared written ran 1\n"));
    try t.expect(h.has(try std.fmt.allocPrint(h.a(), "store/ns/shared/tr/{s}", .{&second.hex})));
}

// ---- an S3 front ---------------------------------------------------------------------------------------------------------------------

/// The access key of the front, and the file `key` that holds it.
const front_key: @import("buck2_graph").graph.http_store.Credentials = .{ .access_key_id = "testkey", .secret_access_key = "testsecret" };
const key_json = "{\"access_key_id\": \"testkey\", \"secret_access_key\": \"testsecret\"}";

/// The flags of a job of `target` with the key `hex` over the bucket `farm` of the front at `endpoint`, then `more`.
fn frontFlags(a: std.mem.Allocator, target: []const u8, hex: []const u8, endpoint: []const u8, more: []const []const u8) ![]const []const u8 {
    const base = [_][]const u8{ "job-build", "--tree", "repo", "--endpoint", endpoint, "--bucket", "farm", "--target", target, "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", hex };
    return std.mem.concat(a, []const u8, &.{ &base, more });
}

/// A harness with the key file `key`, and a front that takes only requests signed with it.
const Fronted = struct {
    h: *kit.Harness,
    front: *Front,
    endpoint: []const u8,

    fn start() !Fronted {
        const h = try harness();
        try h.put("key", key_json);
        const front = try Front.start(.{ .creds = front_key, .require_signature = true });
        const buf = try h.a().alloc(u8, 64);
        return .{ .h = h, .front = front, .endpoint = try front.endpoint(buf) };
    }

    fn stop(f: Fronted) void {
        f.front.stop();
        f.h.destroy();
    }

    fn argv(f: Fronted, target: []const u8, hex: []const u8, more: []const []const u8) ![]const []const u8 {
        return frontFlags(f.h.a(), target, hex, f.endpoint, more);
    }

    /// Runs the job once, with no replay, behind a network that refuses every download and counts them.
    fn once(f: Fronted, args: []const []const u8, network: *Network) kit.Run {
        var counter: Counter = .{};
        var no_ctx: u8 = 0;
        f.h.out.clearRetainingCapacity();
        f.h.err.clearRetainingCapacity();
        const code = job_build.runWith(&f.h.ctx, args[1..], main.version, .{ .ctx = &no_ctx, .vtable = &.{ .run = undefined } }, counter.clock(), network.http());
        return .{ .code = code, .out = f.h.out.written(), .err = f.h.err.written() };
    }
};

test "job-build: over an S3 front a download_file job stores the blob and the records with signed create-only puts; a second run finds the record and sends no GET to the file host (defect: records kept where the next job does not find them)" {
    const f = try Fronted.start();
    defer f.stop();
    const h = f.h;
    var host: FileHost = undefined;
    try host.start();
    defer host.stop();
    try putDownload(h, try host.url(h.a()), &sha(served), "one");
    const first = try keyOf(h, "//d:f");
    const signed = [_][]const u8{ "--credentials-file", "key" };
    const built = h.run(try f.argv("//d:f", &first.hex, &signed));
    try t.expectEqualStrings("", built.err);
    try t.expectEqual(@as(u8, 0), built.code);
    try t.expect(std.mem.endsWith(u8, built.out, " shared written ran 2\n"));
    // The blob is the object of its SHA-256; the result record and one action record for each action are in the shared namespace.
    try t.expectEqualStrings(served, f.front.object(try std.fmt.allocPrint(h.a(), "/farm/cas/l/{s}", .{&sha(served)})).?);
    try t.expect(f.front.object(try std.fmt.allocPrint(h.a(), "/farm/ns/shared/tr/{s}", .{&first.hex})) != null);
    try t.expectEqual(@as(usize, 2), f.front.countUnder("/farm/ns/shared/ac/"));
    try t.expectEqual(@as(usize, 0), f.front.plain_puts);
    // Nothing went to a directory.
    try t.expect(!h.has("store/cas"));
    try t.expect(!h.has("store/ns"));
    // The replays of the run found the record: the file host was asked once.
    try t.expectEqual(@as(usize, 1), host.gets.load(.monotonic));

    const again = h.run(try f.argv("//d:f", &first.hex, &signed));
    try t.expectEqualStrings("", again.err);
    try t.expectEqual(@as(u8, 0), again.code);
    try t.expect(std.mem.startsWith(u8, again.out, "hit "));
    try t.expect(std.mem.endsWith(u8, again.out, " shared\n"));
    try t.expectEqual(@as(usize, 1), host.gets.load(.monotonic));

    // Another key of the target with the same pin: the download is found by its action record, and the network is asked nothing.
    try putDownload(h, try refusedUrl(h.a()), &sha(served), "two");
    const second = try keyOf(h, "//d:f");
    try t.expect(!std.mem.eql(u8, &first.hex, &second.hex));
    var network: Network = .{};
    const found = f.once(try f.argv("//d:f", &second.hex, &signed), &network);
    try t.expectEqualStrings("", found.err);
    try t.expect(std.mem.endsWith(u8, found.out, " shared written ran 1\n"));
    try t.expectEqual(@as(usize, 0), network.gets);
}

test "job-build: over an S3 front the events of --request are objects of the front, and --region signs for another region" {
    const f = try Fronted.start();
    defer f.stop();
    f.front.options.creds.region = "eu-west-1";
    // The two-line form of the key file.
    try f.h.put("key", "testkey\ntestsecret\n");
    const k = try keyOf(f.h, "//p:n");
    var network: Network = .{};
    const r = f.once(try f.argv("//p:n", &k.hex, &.{ "--credentials-file", "key", "--region", "eu-west-1", "--request", "r1" }), &network);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(f.front.countUnder(try std.fmt.allocPrint(f.h.a(), "/farm/requests/r1/{s}/", .{&k.hex})) > 0);
    try t.expectEqualStrings(&k.hex, f.front.object("/farm/requests/r1/jobs/0").?);

    const other = f.h.run(try f.argv("//p:n", &k.hex, &.{ "--credentials-file", "key", "--region", "a b" }));
    try t.expectEqual(@as(u8, 2), other.code);
    try t.expectEqualStrings("buildrules: job-build: --region a b: not the name of a region\n", other.err);
}

test "job-build: an --endpoint or a --bucket that is not one is exit 2, naming both and what they must be" {
    const h = try harness();
    defer h.destroy();
    for ([_][2][]const u8{ .{ "ftp://h", "farm" }, .{ "http://h/path", "farm" }, .{ "http://h", ".b" } }) |c| {
        const r = h.run(&.{ "job-build", "--tree", "repo", "--endpoint", c[0], "--bucket", c[1], "--target", "//p:n", "--platform", "//cfg:linux", "--principal", "ci", "--class", "trusted", "--key", zeros });
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: job-build: --endpoint {s} --bucket {s}: not http://HOST[:PORT] or https://HOST[:PORT], and the name of a bucket\n", .{ c[0], c[1] }), r.err);
    }
}

test "job-build: an S3 front that refuses the access key is exit 4, naming the front and not the key, and nothing is stored (defect: a refused key retried as a failed store)" {
    const f = try Fronted.start();
    defer f.stop();
    const k = try keyOf(f.h, "//p:n");
    try f.h.put("bad", "testkey\nanothersecret\n");
    const bad = f.h.run(try f.argv("//p:n", &k.hex, &.{ "--credentials-file", "bad" }));
    try t.expectEqual(@as(u8, 4), bad.code);
    try t.expectEqualStrings("", bad.out);
    try t.expectEqualStrings(try std.fmt.allocPrint(f.h.a(), "buildrules: job-build: the store {s} refused the key of --credentials-file (403), at the step probe\n", .{f.endpoint}), bad.err);

    const none = f.h.run(try f.argv("//p:n", &k.hex, &.{}));
    try t.expectEqual(@as(u8, 4), none.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(f.h.a(), "buildrules: job-build: the store {s} refused a request with no key (give --credentials-file) (403), at the step probe\n", .{f.endpoint}), none.err);
    try t.expectEqual(@as(usize, 0), f.front.countUnder("/"));
}

test "job-build: a --credentials-file that is not there or holds no key is exit 1, naming the file and what it lacks, and the front is asked nothing" {
    const f = try Fronted.start();
    defer f.stop();
    try f.h.put("half", "testkey\n");
    const missing = f.h.run(try f.argv("//p:n", zeros, &.{ "--credentials-file", "nokey" }));
    try t.expectEqual(@as(u8, 1), missing.code);
    try t.expectEqualStrings("buildrules: job-build: cannot read --credentials-file nokey: FileNotFound\n", missing.err);
    const half = f.h.run(try f.argv("//p:n", zeros, &.{ "--credentials-file", "half" }));
    try t.expectEqual(@as(u8, 1), half.code);
    try t.expectEqualStrings("buildrules: job-build: --credentials-file half: the secret access key is missing\n", half.err);
    try t.expectEqual(@as(usize, 0), f.front.count());
}

test "job-build: an endpoint nothing listens on is exit 3, one that is not a store is exit 4, and one that fails is exit 3, each naming the endpoint (defect: a wrong endpoint read as a miss)" {
    const f = try Fronted.start();
    defer f.stop();
    const k = try keyOf(f.h, "//p:n");
    const url = try refusedUrl(f.h.a());
    const closed = url[0 .. url.len - "/file.bin".len];
    const signed = [_][]const u8{ "--credentials-file", "key" };
    const gone = f.h.run(try frontFlags(f.h.a(), "//p:n", &k.hex, closed, &signed));
    try t.expectEqual(@as(u8, 3), gone.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(f.h.a(), "buildrules: job-build: the store {s} failed (ConnectionRefused), at the step probe\n", .{closed}), gone.err);

    // A server that has nothing under any name: the record is a miss, and the first write says so.
    f.front.setMode(.{ .status = 404 });
    const other = f.h.run(try f.argv("//p:n", &k.hex, &signed));
    try t.expectEqual(@as(u8, 4), other.code);
    try t.expectEqualStrings("", other.out);
    try t.expect(std.mem.startsWith(u8, other.err, try std.fmt.allocPrint(f.h.a(), "buildrules: job-build: the store {s} answered 404, at the step ", .{f.endpoint})));

    f.front.setMode(.{ .status = 503 });
    const busy = f.h.run(try f.argv("//p:n", &k.hex, &signed));
    try t.expectEqual(@as(u8, 3), busy.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(f.h.a(), "buildrules: job-build: the store {s} answered 503, at the step probe\n", .{f.endpoint}), busy.err);
}

test "job-build: a blob already in an S3 front with the same bytes is the write done; with other bytes the job is exit 4, naming the object, and no record is written (defect: a record that names bytes the store does not hold)" {
    const signed = [_][]const u8{ "--credentials-file", "key" };
    for ([_][]const u8{ served, "another one, too" }) |held| {
        const f = try Fronted.start();
        defer f.stop();
        const h = f.h;
        var host: FileHost = undefined;
        try host.start();
        defer host.stop();
        try putDownload(h, try host.url(h.a()), &sha(served), "");
        const k = try keyOf(h, "//d:f");
        const object = try std.fmt.allocPrint(h.a(), "/farm/cas/l/{s}", .{&sha(served)});
        try f.front.put(object, held);
        const r = h.run(try f.argv("//d:f", &k.hex, &signed));
        if (std.mem.eql(u8, held, served)) {
            try t.expectEqualStrings("", r.err);
            try t.expectEqual(@as(u8, 0), r.code);
            try t.expect(std.mem.endsWith(u8, r.out, " shared written ran 1\n"));
            continue;
        }
        try t.expectEqual(@as(u8, 4), r.code);
        try t.expectEqualStrings("", r.out);
        try t.expect(std.mem.startsWith(u8, r.err, try std.fmt.allocPrint(h.a(), "buildrules: job-build: the store {s} holds other bytes under {s} than the ones to write (ExistsWithOtherBytes), at the step ", .{ f.endpoint, object["/farm/".len..] })));
        try t.expectEqual(@as(usize, 0), f.front.countUnder("/farm/ns/"));
        try t.expectEqualStrings(held, f.front.object(object).?);
    }
}

test "job-build: over an S3 front a run action is refused, exit 1, naming it, and no result is stored: the front keeps no scratch directory for the sandbox (defect: a process run with its scratch directory nowhere)" {
    const f = try Fronted.start();
    defer f.stop();
    const k = try keyOf(f.h, "//p:c");
    const r = f.h.run(try f.argv("//p:c", &k.hex, &.{ "--credentials-file", "key" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("buildrules: job-build: action `cc` runs a process, and over an S3 front there is no scratch directory to run it in (give --store DIR)\n", r.err);
    try t.expect(f.front.object(try std.fmt.allocPrint(f.h.a(), "/farm/ns/shared/tr/{s}", .{&k.hex})) == null);
    try t.expect(!f.h.has("store/.run"));
}
