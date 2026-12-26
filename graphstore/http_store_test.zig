//! http_store_against_fake_front: the HTTP store against an S3 front faked in this process on loopback (port 0). It gets whole objects,
//! gets ranges (206) and puts create-only (`If-None-Match: *`, 412 is `Exists`); every request is path-style and, with credentials, signed with
//! SigV4 over exactly the headers it sends (the front re-signs what it received and compares); `put_replace` is `Unsupported` and sends
//! nothing; a reader at a manifest digest reads a graph through it; each unexpected answer is refused by name. The signature itself is checked
//! against vectors made by an independent implementation of the algorithm. Red if a create-only put is sent without `If-None-Match`, a range
//! answer of the wrong length is taken, or the signature covers other bytes than the request carries.
const std = @import("std");
const hs = @import("http_store.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

/// 2026-12-01T12:00:00Z.
const fixed_secs: i64 = 1796126400;
const creds = hs.Credentials{ .access_key_id = "testkey", .secret_access_key = "testsecret" };

fn fixedNow(_: ?*anyopaque) i64 {
    return fixed_secs;
}

const Front = @import("fake_s3_front.zig").Front(hs);

/// The front of these tests: it signs what it receives again with `creds` at `fixed_secs` and compares.
fn startFront() !*Front {
    return Front.start(.{ .creds = creds, .secs = fixed_secs });
}

fn open(f: *Front, ep_buf: []u8, c: ?hs.Credentials) !hs.HttpStore {
    return hs.HttpStore.init(t.allocator, .{ .endpoint = try f.endpoint(ep_buf), .bucket = "graphs", .credentials = c, .clock = .{ .nowFn = fixedNow } });
}

test "http_store_against_fake_front: signed get, ranges and create-only puts" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, creds);
    defer h.deinit();
    const st = h.store();

    try st.put_create_only("graph/main/m/abc", "{\"v\":1}");
    var s = f.seen();
    try t.expectEqualStrings("PUT", s.method);
    try t.expectEqualStrings("/graphs/graph/main/m/abc", s.target);
    try t.expectEqualStrings("*", s.if_none_match.?);
    try t.expectEqualStrings(ep[7..][0 .. s.host.?.len], s.host.?);
    try t.expectEqualStrings("20261201T120000Z", s.amz_date.?);
    var want_sha: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("{\"v\":1}", &want_sha, .{});
    try t.expectEqualStrings(&std.fmt.bytesToHex(want_sha, .lower), s.content_sha.?);
    try t.expect(std.mem.startsWith(u8, s.authorization.?, "AWS4-HMAC-SHA256 Credential=testkey/20261201/us-east-1/s3/aws4_request, " ++
        "SignedHeaders=host;if-none-match;x-amz-content-sha256;x-amz-date, Signature="));
    try t.expect(s.sig_ok);
    try t.expectError(error.Exists, st.put_create_only("graph/main/m/abc", "{\"v\":2}"));

    const got = try st.get(t.allocator, "graph/main/m/abc");
    defer t.allocator.free(got);
    try t.expectEqualStrings("{\"v\":1}", got);
    s = f.seen();
    try t.expect(s.sig_ok);
    try t.expectEqual(@as(?[]const u8, null), s.range);
    try t.expectError(error.NotFound, st.get(t.allocator, "graph/main/m/none"));

    var buf: [4]u8 = undefined;
    try st.get_range("graph/main/m/abc", 2, &buf);
    try t.expectEqualStrings("v\":1", &buf);
    s = f.seen();
    try t.expectEqualStrings("bytes=2-5", s.range.?);
    try t.expect(std.mem.indexOf(u8, s.authorization.?, "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date") != null);
    try t.expect(s.sig_ok);
    // The object is 7 bytes: a range that runs past its end is answered short, one that starts past it 416; both are ShortRead.
    try t.expectError(error.ShortRead, st.get_range("graph/main/m/abc", 5, &buf));
    try t.expectError(error.ShortRead, st.get_range("graph/main/m/abc", 7, &buf));
    try t.expectError(error.NotFound, st.get_range("graph/main/m/none", 0, &buf));

    // Nothing is sent for an empty range, a replace, or a key outside the rules.
    const before = f.count();
    try st.get_range("graph/main/m/abc", 3, buf[0..0]);
    try t.expectError(error.Unsupported, st.put_replace("graph/main/m/abc", "x", os.tagOf("{\"v\":1}")));
    try t.expectError(error.BadKey, st.get(t.allocator, "../x"));
    try t.expectError(error.BadKey, st.get_range("a//b", 0, &buf));
    try t.expectError(error.BadKey, st.put_create_only("", "x"));
    try t.expectEqual(before, f.count());
}

test "http_store_against_fake_front: without credentials nothing is signed" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, null);
    defer h.deinit();
    try h.store().put_create_only("k", "v");
    const s = f.seen();
    try t.expectEqual(@as(?[]const u8, null), s.authorization);
    try t.expectEqual(@as(?[]const u8, null), s.amz_date);
    try t.expectEqual(@as(?[]const u8, null), s.content_sha);
    try t.expectEqualStrings("*", s.if_none_match.?);
}

test "http_store_against_fake_front: a graph is read through it; the first head is created and the next refused" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, creds);
    defer h.deinit();
    const st = h.store();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const tbl = try G.putTable(arena.allocator(), st, "deps", .base, 1, &.{
        .{ .key = "k1", .value = "\x00one" },
        .{ .key = "k2", .value = "\x00two" },
    });
    const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};
    const d = try mf.put(t.allocator, st, "main", &.{ .trunk = 1, .tables = &.{tbl}, .schema = &schema });
    var r = try R.GraphReader.open(t.allocator, st, "main", .{ .manifest = d });
    defer r.deinit();
    try t.expectEqualSlices(u8, "\x00two", (try r.get("deps", "k2")).?);
    try t.expectEqual(@as(?[]const u8, null), try r.get("deps", "k3"));

    try t.expectEqual(hd.Advanced.advanced, try hd.advance(t.allocator, st, "main", .{ .trunk = 1, .manifest = d }));
    var at_head = try R.GraphReader.open(t.allocator, st, "main", .head);
    defer at_head.deinit();
    try t.expectEqualSlices(u8, "\x00one", (try at_head.get("deps", "k1")).?);
    try t.expectError(error.Unsupported, hd.advance(t.allocator, st, "main", .{ .trunk = 2, .manifest = d }));
}

test "http_store_against_fake_front: unexpected answers are refused by name" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, creds);
    defer h.deinit();
    const st = h.store();
    try st.put_create_only("k", "0123456789");
    var buf: [4]u8 = undefined;

    // The status is kept beside the error, whichever operation met it.
    try t.expectEqual(@as(?u16, null), h.unexpected_status);
    f.setMode(.{ .status = 500 });
    try t.expectError(error.UnexpectedStatus, st.get(t.allocator, "k"));
    try t.expectEqual(@as(?u16, 500), h.unexpected_status);
    f.setMode(.{ .status = 403 });
    try t.expectError(error.UnexpectedStatus, st.get_range("k", 0, &buf));
    try t.expectEqual(@as(?u16, 403), h.unexpected_status);
    f.setMode(.{ .status = 503 });
    try t.expectError(error.UnexpectedStatus, st.put_create_only("k2", "x"));
    try t.expectEqual(@as(?u16, 503), h.unexpected_status);

    f.setMode(.ignore_range);
    try t.expectError(error.RangeIgnored, st.get_range("k", 0, &buf));

    f.setMode(.truncate);
    try t.expectError(error.TruncatedBody, st.get(t.allocator, "k"));
    // A 206 whose length is not the range's is refused before its body is read.
    try t.expectError(error.ShortRead, st.get_range("k", 0, &buf));

    f.setMode(.hang_up);
    if (st.get(t.allocator, "k")) |got| {
        t.allocator.free(got);
        return error.TestExpectedError;
    } else |_| {}
    if (st.get_range("k", 0, &buf)) |_| return error.TestExpectedError else |_| {}
    if (st.put_create_only("k3", "x")) |_| return error.TestExpectedError else |_| {}
}

test "http_store_against_fake_front: a chunked body is read whole, a cut one is TruncatedBody; an allocation failure for the body is OutOfMemory" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, null);
    defer h.deinit();
    try h.store().put_create_only("k", "0123456789");
    f.setMode(.chunked);
    const got = try h.store().get(t.allocator, "k");
    defer t.allocator.free(got);
    try t.expectEqualStrings("0123456789", got);
    f.setMode(.chunked_cut);
    try t.expectError(error.TruncatedBody, h.store().get(t.allocator, "k"));
    f.setMode(.normal);
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, h.store().get(failing.allocator(), "k"));
}

test "http_store_against_fake_front: a front that closes without reading a put fails the send" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, null);
    defer h.deinit();
    f.setMode(.close_unread);
    // Far larger than the socket buffers on both sides, so the write cannot finish before the front has closed.
    const big = try t.allocator.alloc(u8, 64 << 20);
    defer t.allocator.free(big);
    @memset(big, 'x');
    if (h.store().put_create_only("k", big)) |_| return error.TestExpectedError else |e| try t.expect(e != error.Exists and e != error.UnexpectedStatus);
}

test "http_store_against_fake_front: a body cut short inside a range is TruncatedBody" {
    // The front claims the range's length but sends less: the length check passes and the read fails.
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try open(f, &ep, null);
    defer h.deinit();
    try h.store().put_create_only("k", "0123456789");
    f.setMode(.truncate);
    var buf: [14]u8 = undefined;
    // The object has 10 bytes from 0; the front answers bytes 0..9 and claims 20, so a range of 14 sees a 206 of the wrong length...
    try t.expectError(error.ShortRead, h.store().get_range("k", 0, &buf));
    // ...and a range of exactly the claimed 20 passes the check and runs out.
    var big: [20]u8 = undefined;
    try t.expectError(error.TruncatedBody, h.store().get_range("k", 0, &big));
}

test "http_store_against_fake_front: a front that is not there is the connection's error" {
    // A port that was free a moment ago: listen on 0, take the port, close.
    const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
    var l = try addr.listen(.{});
    const port = l.listen_address.getPort();
    l.deinit();
    var ep: [64]u8 = undefined;
    var h = try hs.HttpStore.init(t.allocator, .{ .endpoint = try std.fmt.bufPrint(&ep, "http://127.0.0.1:{d}", .{port}), .bucket = "b" });
    defer h.deinit();
    var buf: [1]u8 = undefined;
    if (h.store().get_range("k", 0, &buf)) |_| return error.TestExpectedError else |e| try t.expect(e != error.ShortRead);
    if (h.store().get(t.allocator, "k")) |got| {
        t.allocator.free(got);
        return error.TestExpectedError;
    } else |e| try t.expect(e != error.NotFound);
    if (h.store().put_create_only("k", "x")) |_| return error.TestExpectedError else |e| try t.expect(e != error.Exists);
}

test "http_store_against_fake_front: endpoints and credentials outside the rules are refused" {
    for ([_][]const u8{ "ftp://h", "http://", "http://h/path", "http://u@h", "http://h?q=1", "h:80", "http:h", "http://:80", "::" }) |e| {
        try t.expectError(error.BadEndpoint, hs.HttpStore.init(t.allocator, .{ .endpoint = e, .bucket = "b" }));
    }
    try t.expectError(error.BadEndpoint, hs.HttpStore.init(t.allocator, .{ .endpoint = "http://h", .bucket = ".b" }));
    const long = "k" ** (hs.max_credential_len + 1);
    for ([_]hs.Credentials{
        .{ .access_key_id = "k", .secret_access_key = "s", .region = "us east" },
        .{ .access_key_id = long, .secret_access_key = "s" },
        .{ .access_key_id = "k", .secret_access_key = long },
    }) |c| try t.expectError(error.BadCredentials, hs.HttpStore.init(t.allocator, .{ .endpoint = "http://h", .bucket = "b", .credentials = c }));
    var ok = try hs.HttpStore.init(t.allocator, .{ .endpoint = "https://h:8443", .bucket = "b", .credentials = .{
        .access_key_id = "k" ** hs.max_credential_len,
        .secret_access_key = "s" ** hs.max_credential_len,
        .region = "r" ** mf.max_name_len,
    } });
    ok.deinit();
    var plain = try hs.HttpStore.init(t.allocator, .{ .endpoint = "http://h:1", .bucket = "b" });
    try t.expectEqualStrings("h:1", plain.authority);
    plain.deinit();
}

test "http_store_against_fake_front: the default clock signs with the system time" {
    const f = try startFront();
    defer f.stop();
    var ep: [64]u8 = undefined;
    var h = try hs.HttpStore.init(t.allocator, .{ .endpoint = try f.endpoint(&ep), .bucket = "graphs", .credentials = creds });
    defer h.deinit();
    try h.store().put_create_only("k", "v");
    try t.expectEqual(@as(usize, 16), f.seen().amz_date.?.len);
}

test "http_store_against_fake_front: SigV4 against vectors of an independent implementation" {
    // Made with a second implementation of AWS Signature Version 4, itself checked against the GET example of the S3 documentation.
    var s: hs.Signed = undefined;
    hs.sign(&s, creds, fixed_secs, "GET", "127.0.0.1:9000", "/bucket/graph/main/head", "bytes=0-9", false, "");
    try t.expectEqualStrings("AWS4-HMAC-SHA256 Credential=testkey/20261201/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, " ++
        "Signature=92a6f6a24146d671eadfcbbacaa51b301b0819980f955c2250ac86127e545b40", s.authorization());
    try t.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", &s.payload_hash);
    hs.sign(&s, creds, fixed_secs, "PUT", "127.0.0.1:9000", "/bucket/graph/main/m/abc", null, true, "{\"v\":1}");
    try t.expectEqualStrings("AWS4-HMAC-SHA256 Credential=testkey/20261201/us-east-1/s3/aws4_request, SignedHeaders=host;if-none-match;x-amz-content-sha256;x-amz-date, " ++
        "Signature=4de5e97befbcf9045de4f4be14e54e4efd22ce3027140b91094bc867e4f7090e", s.authorization());
}

test "http_store_against_fake_front: x-amz-date at day, month, year and leap-day edges" {
    try t.expectEqualStrings("20261201T120000Z", &hs.amzDate(fixed_secs));
    try t.expectEqualStrings("20280229T235959Z", &hs.amzDate(1835481599));
    try t.expectEqualStrings("20261231T235959Z", &hs.amzDate(1798761599));
    try t.expectEqualStrings("20270101T000000Z", &hs.amzDate(1798761600));
    // A time before the epoch is the epoch.
    try t.expectEqualSlices(u8, &hs.amzDate(0), &hs.amzDate(-5));
}
