//! capi_errors_propagate: every failure reaches the C caller as its code, with `gs_last_error()` naming the error behind it, and leaves no
//! handle and no memory behind: NULL pointers with a length and NULL out pointers (`GS_E_BAD_ARGUMENT`), a missing head or manifest
//! (`GS_E_NOT_FOUND`), a bad space (`GS_E_BAD_KEY`), a table the schema does not list (`GS_E_UNKNOWN_TABLE`), a manifest of other bytes
//! (`GS_E_MANIFEST_DIGEST`), a damaged table block (`GS_E_BLOCK_CRC`), a directory that is not there (`GS_E_OTHER`, `FileNotFound`), refused
//! endpoints and credentials, an HTTP front without the head (asked unsigned, or signed in the default or the given region), a full handle table, and an allocation failure at every point of every open,
//! read and scan (`GS_E_OUT_OF_MEMORY`). The writer's refusals the same way: a finish with no row (`GS_E_EMPTY_TABLE`, the builder kept), a
//! layer of a table not set and a base on top of other layers (`GS_E_UNKNOWN_TABLE`, `GS_E_BAD_MANIFEST`), a kind that is no kind, names and
//! spaces outside the rules (`GS_E_BAD_KEY`), a layer missing, damaged, empty or not hashing to its digest (`GS_E_NOT_FOUND`,
//! `GS_E_SHORT_FILE`, `GS_E_EMPTY_TABLE`, `GS_E_LAYER_DIGEST`), a missing parent and a parent with no next trunk, and an allocation failure at
//! every point of a write from the store's open to the commit, each changing nothing. Every error the library can meet has its code (and only
//! those named). Red if an error is reported as another code, or a failed open leaks or leaves a handle.
const std = @import("std");
const capi = @import("capi.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const wr = @import("writer.zig");
const K = @import("testkit.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

test "capi_errors_propagate: each library error has its code, and any other is GS_E_OTHER" {
    const table = [_]struct { anyerror, capi.Code }{
        .{ error.InvalidHandle, .invalid_handle },
        .{ error.AbiVersion, .abi_version },
        .{ error.BadArgument, .bad_argument },
        .{ error.InUse, .in_use },
        .{ error.TooManyHandles, .too_many_handles },
        .{ error.OutOfMemory, .out_of_memory },
        .{ error.NotFound, .not_found },
        .{ error.BadKey, .bad_key },
        .{ error.ShortRead, .short_read },
        .{ error.Unsupported, .unsupported },
        .{ error.UnknownTable, .unknown_table },
        .{ error.ManifestDigest, .manifest_digest },
        .{ error.UnknownVersion, .unknown_version },
        .{ error.UnknownTableKind, .unknown_table_kind },
        .{ error.BadManifest, .bad_manifest },
        .{ error.ShortFile, .short_file },
        .{ error.BadMagic, .bad_magic },
        .{ error.BlockCrc, .block_crc },
        .{ error.UnknownCompression, .unknown_compression },
        .{ error.BadHandle, .bad_block_handle },
        .{ error.BadBlock, .bad_block },
        .{ error.BadEndpoint, .bad_endpoint },
        .{ error.BadCredentials, .bad_credentials },
        .{ error.RangeIgnored, .range_ignored },
        .{ error.UnexpectedStatus, .unexpected_status },
        .{ error.TruncatedBody, .truncated_body },
        .{ error.KeyOrder, .key_order },
        .{ error.DuplicateKey, .duplicate_key },
        .{ error.EmptyTable, .empty_table },
        .{ error.StaleParent, .stale_parent },
        .{ error.LayerDigest, .layer_digest },
    };
    for (table) |row| {
        try t.expectEqual(row[1], capi.codeOf(row[0]));
        try t.expectEqual(@intFromEnum(row[1]), capi.status(row[0]));
        try t.expectEqualStrings(@errorName(row[0]), std.mem.span(capi.lastError()));
    }
    // Every failure code but `other` is some error's: a code with no error behind it would be a number no caller ever sees.
    for (std.enums.values(capi.Code)) |c| {
        if (@intFromEnum(c) < 10 or c == .other) continue;
        const n = for (table) |row| {
            if (row[1] == c) break true;
        } else false;
        try t.expect(n);
    }
    for ([_]anyerror{ error.FileNotFound, error.ConnectionRefused, error.Exists, error.Conflict }) |e| {
        try t.expectEqual(capi.Code.other, capi.codeOf(e));
        try t.expectEqual(@as(i32, 99), capi.status(e));
        try t.expectEqualStrings(@errorName(e), std.mem.span(capi.lastError()));
    }
    try t.expectEqual(@as(i32, 2), capi.status(capi.Code.end));
}

test "capi_errors_propagate: NULL pointers with a length and NULL out pointers are GS_E_BAD_ARGUMENT" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const v1 = capi.abi_version;
    var h: u64 = 0;
    try C.expectCode(.bad_argument, api.storeOpenDir(v1, null, 1, &h));
    try C.expectCode(.bad_argument, api.storeOpenDir(v1, s.path.ptr, s.path.len, null));
    try C.expectCode(.bad_argument, api.storeOpenHttp(v1, .{ "http://h", "b", null, null, null }, .{ 8, 1, 0, 0, 0 }, null));
    for (0..5) |i| {
        var lens = [5]usize{ 8, 1, 1, 1, 1 };
        var ptrs = [5]?[*]const u8{ "http://h", "b", "k", "s", "r" };
        ptrs[i] = null;
        lens[i] = 1;
        try C.expectCode(.bad_argument, api.storeOpenHttp(v1, ptrs, lens, &h));
    }
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqual(@as(usize, 0), api.handles.live);

    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var d: [32]u8 = s.graph.trunk1;
    try C.expectCode(.bad_argument, api.openHead(store, null, 4, &h));
    try C.expectCode(.bad_argument, api.openHead(store, "main", 4, null));
    try C.expectCode(.bad_argument, api.openAtDigest(store, "main", 4, null, &h));
    try C.expectCode(.bad_argument, api.openAtDigest(store, null, 4, &d, &h));
    try C.expectCode(.bad_argument, api.openAtDigest(store, "main", 4, &d, null));
    try t.expectEqual(@as(u64, 0), h);

    const reader = try C.openHead(&api, store);
    defer C.close(&api, reader) catch unreachable;
    try C.expectCode(.bad_argument, api.readerDigest(reader, null));
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    try C.expectCode(.bad_argument, api.get(reader, null, 2, "k", 1, &v, &n));
    try C.expectCode(.bad_argument, api.get(reader, "t1", 2, null, 1, &v, &n));
    try C.expectCode(.bad_argument, api.get(reader, "t1", 2, "k", 1, null, &n));
    try C.expectCode(.bad_argument, api.get(reader, "t1", 2, "k", 1, &v, null));
    try C.expectCode(.bad_argument, api.scan(reader, null, 2, "", 0, null, 0, &h));
    try C.expectCode(.bad_argument, api.scan(reader, "t1", 2, null, 1, null, 0, &h));
    try C.expectCode(.bad_argument, api.scan(reader, "t1", 2, "", 0, null, 1, &h));
    try C.expectCode(.bad_argument, api.scan(reader, "t1", 2, "", 0, null, 0, null));
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqualStrings("BadArgument", std.mem.span(capi.lastError()));

    // A NULL pointer of length 0 is the empty string: the empty key is no row of t1, the empty table name no table.
    try C.expectCode(.no_row, api.get(reader, "t1", 2, null, 0, &v, &n));
    try C.expectCode(.unknown_table, api.get(reader, null, 0, null, 0, &v, &n));

    const rows = try C.scan(&api, reader, "t1", "", null);
    defer C.close(&api, rows) catch unreachable;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    try C.expectCode(.bad_argument, api.scanNext(rows, null, &kn, &v, &n));
    try C.expectCode(.bad_argument, api.scanNext(rows, &k, null, &v, &n));
    try C.expectCode(.bad_argument, api.scanNext(rows, &k, &kn, null, &n));
    try C.expectCode(.bad_argument, api.scanNext(rows, &k, &kn, &v, null));
    // The scan did not move: its one row is still next.
    try C.expectCode(.ok, api.scanNext(rows, &k, &kn, &v, &n));
    try t.expectEqualStrings("key00000", k.?[0..kn]);
}

test "capi_errors_propagate: the store's, the manifest's and the format's refusals reach the caller by code" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    var h: u64 = 0;

    const missing = "no-such-dir";
    try C.expectCode(.other, api.storeOpenDir(capi.abi_version, missing, missing.len, &h));
    try t.expectEqualStrings("FileNotFound", std.mem.span(capi.lastError()));

    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    try C.expectCode(.not_found, api.openHead(store, "other", 5, &h));
    var unknown: [32]u8 = @splat(0xAB);
    try C.expectCode(.not_found, api.openAtDigest(store, "main", 4, &unknown, &h));
    try C.expectCode(.bad_key, api.openHead(store, "a space", 7, &h));
    try C.expectCode(.bad_key, api.openAtDigest(store, "../main", 7, &s.graph.trunk1, &h));
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqual(@as(usize, 1), api.handles.live);

    const reader = try C.openHead(&api, store);
    defer C.close(&api, reader) catch unreachable;
    try C.expectCode(.unknown_table, C.get(&api, reader, "deps", "k").code);
    try C.expectCode(.unknown_table, api.scan(reader, "deps", 4, "", 0, null, 0, &h));
    try t.expectEqualStrings("UnknownTable", std.mem.span(capi.lastError()));

    // The manifest of trunk 1 rewritten with other bytes under its key: its digest no longer matches.
    var kb: [mf.max_name_len + 80]u8 = undefined;
    const mkey = try mf.manifestKey(&kb, "main", s.graph.trunk1);
    try s.tmp.dir.writeFile(.{ .sub_path = mkey, .data = "{\"v\":1}" });
    try C.expectCode(.manifest_digest, api.openAtDigest(store, "main", 4, &s.graph.trunk1, &h));

    // A byte of the first data block of tbl_multi_block flipped: a read of that block fails its CRC, in get, in a scan's open and in its rows.
    var path_buf: [80]u8 = undefined;
    const tkey = try std.fmt.bufPrint(&path_buf, "cas/l/{x}", .{os.tagOf(C.fixtures[0].bytes)[0..]});
    var damaged = try t.allocator.dupe(u8, C.fixtures[0].bytes);
    defer t.allocator.free(damaged);
    damaged[3] ^= 0xFF;
    try s.tmp.dir.writeFile(.{ .sub_path = tkey, .data = damaged });
    const fresh = try C.openHead(&api, store);
    defer C.close(&api, fresh) catch unreachable;
    try C.expectCode(.block_crc, C.get(&api, fresh, "multi", "key00001").code);
    try C.expectCode(.block_crc, api.scan(fresh, "multi", 5, "", 0, null, 0, &h));
    try t.expectEqualStrings("BlockCrc", std.mem.span(capi.lastError()));
    // A scan that starts in the last block never reads the damaged first one.
    const later = try C.scan(&api, fresh, "multi", "key00299", null);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    try C.drain(&api, later, &got);
    try C.close(&api, later);
    try t.expectEqualStrings("key00299=00763030323939\n", got.items);
    try t.expectEqual(@as(usize, 3), api.handles.live);
}

/// An S3 front on loopback (port 0) that answers every request 404 until it is stopped, and keeps the `Authorization` header of the last
/// request ("" when it had none).
const NotFoundFront = struct {
    server: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    mutex: std.Thread.Mutex = .{},
    auth_buf: [512]u8 = undefined,
    auth_len: usize = 0,

    /// A copy of the last request's `Authorization` header.
    fn lastAuth(f: *NotFoundFront, out: []u8) []const u8 {
        f.mutex.lock();
        defer f.mutex.unlock();
        @memcpy(out[0..f.auth_len], f.auth_buf[0..f.auth_len]);
        return out[0..f.auth_len];
    }

    fn start(f: *NotFoundFront) !void {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        f.* = .{ .server = try addr.listen(.{ .reuse_address = true }) };
        f.thread = try std.Thread.spawn(.{}, serve, .{f});
    }

    fn stop(f: *NotFoundFront) void {
        f.stopping.store(true, .release);
        if (std.net.tcpConnectToAddress(f.server.listen_address)) |c| c.close() else |_| {}
        f.thread.join();
        f.server.deinit();
    }

    fn endpoint(f: *NotFoundFront, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{f.server.listen_address.getPort()});
    }

    fn serve(f: *NotFoundFront) void {
        while (!f.stopping.load(.acquire)) {
            const conn = f.server.accept() catch continue;
            defer conn.stream.close();
            if (f.stopping.load(.acquire)) return;
            var rbuf: [8192]u8 = undefined;
            var wbuf: [256]u8 = undefined;
            var reader = conn.stream.reader(&rbuf);
            var writer = conn.stream.writer(&wbuf);
            var srv = std.http.Server.init(reader.interface(), &writer.interface);
            var req = srv.receiveHead() catch continue;
            var auth: []const u8 = "";
            var it = req.iterateHeaders();
            while (it.next()) |h| if (std.ascii.eqlIgnoreCase(h.name, "authorization")) {
                auth = h.value;
            };
            f.mutex.lock();
            f.auth_len = @min(auth.len, f.auth_buf.len);
            @memcpy(f.auth_buf[0..f.auth_len], auth[0..f.auth_len]);
            f.mutex.unlock();
            writer.interface.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") catch continue;
            writer.interface.flush() catch continue;
        }
    }
};

test "capi_errors_propagate: HTTP stores: refused endpoints and credentials, and a front without the head" {
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const v1 = capi.abi_version;
    var h: u64 = 0;
    try C.expectCode(.bad_endpoint, api.storeOpenHttp(v1, .{ "ftp://h", "b", null, null, null }, .{ 7, 1, 0, 0, 0 }, &h));
    try C.expectCode(.bad_endpoint, api.storeOpenHttp(v1, .{ null, "b", null, null, null }, .{ 0, 1, 0, 0, 0 }, &h));
    try C.expectCode(.bad_endpoint, api.storeOpenHttp(v1, .{ "http://h", ".b", null, null, null }, .{ 8, 2, 0, 0, 0 }, &h));
    // A key id without a secret, a secret without a key id, a region without credentials, a region that is not a name.
    for ([_][5]usize{ .{ 8, 1, 1, 0, 0 }, .{ 8, 1, 0, 1, 0 }, .{ 8, 1, 0, 0, 1 }, .{ 8, 1, 1, 1, 7 } }) |lens| {
        try C.expectCode(.bad_credentials, api.storeOpenHttp(v1, .{ "http://h", "b", "k", "s", "a space" }, lens, &h));
    }
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqual(@as(usize, 0), api.handles.live);

    var front: NotFoundFront = undefined;
    try front.start();
    defer front.stop();
    var ep_buf: [64]u8 = undefined;
    const ep = try front.endpoint(&ep_buf);
    // Unsigned, signed in the default region, signed in a named one: the front has no head, so each open is GS_E_NOT_FOUND, and the
    // request it got carries no signature, or one by the key id in that region.
    const cases = [_]struct { creds: [3][]const u8, auth: []const u8 }{
        .{ .creds = .{ "", "", "" }, .auth = "" },
        .{ .creds = .{ "key", "secret", "" }, .auth = "AWS4-HMAC-SHA256 Credential=key/" },
        .{ .creds = .{ "key", "secret", "eu-west-1" }, .auth = "AWS4-HMAC-SHA256 Credential=key/" },
    };
    const regions = [_][]const u8{ "", "/us-east-1/s3/aws4_request", "/eu-west-1/s3/aws4_request" };
    for (cases, regions) |case, region| {
        const c = case.creds;
        var store: u64 = 0;
        try C.expectCode(.ok, api.storeOpenHttp(v1, .{ ep.ptr, "graphs", c[0].ptr, c[1].ptr, c[2].ptr }, .{ ep.len, 6, c[0].len, c[1].len, c[2].len }, &store));
        var reader: u64 = 0;
        try C.expectCode(.not_found, api.openHead(store, "main", 4, &reader));
        try t.expectEqual(@as(u64, 0), reader);
        try C.close(&api, store);
        var ab: [512]u8 = undefined;
        const auth = front.lastAuth(&ab);
        try t.expect(std.mem.startsWith(u8, auth, case.auth));
        if (region.len == 0) {
            try t.expectEqualStrings("", auth);
        } else {
            try t.expect(std.mem.indexOf(u8, auth, region) != null);
        }
    }
    try t.expectEqual(@as(usize, 0), api.handles.live);
}

test "capi_errors_propagate: a full handle table refuses the open, and the reader it opened is freed" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator, .handles = .{ .limit = 1 } };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var h: u64 = 0;
    try C.expectCode(.too_many_handles, api.openHead(store, "main", 4, &h));
    try C.expectCode(.too_many_handles, api.storeOpenDir(capi.abi_version, s.path.ptr, s.path.len, &h));
    try C.expectCode(.too_many_handles, api.storeOpenHttp(capi.abi_version, .{ "http://h", "b", null, null, null }, .{ 8, 1, 0, 0, 0 }, &h));
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqualStrings("TooManyHandles", std.mem.span(capi.lastError()));
    api.handles.limit = 2;
    const reader = try C.openHead(&api, store);
    defer C.close(&api, reader) catch unreachable;
    try C.expectCode(.too_many_handles, api.scan(reader, "multi", 5, "", 0, "key1", 4, &h));
}

/// Every call of a read through the C ABI, from opening the store to closing it, stopping at the first that fails; what it opened is
/// closed either way. The code of the failure, or `GS_OK`.
fn flow(api: *capi.Api, path: []const u8) i32 {
    var store: u64 = 0;
    var c = api.storeOpenDir(capi.abi_version, path.ptr, path.len, &store);
    if (c != 0) return c;
    defer _ = api.close(store);
    var reader: u64 = 0;
    c = api.openHead(store, "main", 4, &reader);
    if (c != 0) return c;
    defer _ = api.close(reader);
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    c = api.get(reader, "multi", 5, "key00200", 8, &v, &n);
    if (c != 0) return c;
    var rows: u64 = 0;
    c = api.scan(reader, "multi", 5, "key00140", 8, "key00160", 8, &rows);
    if (c != 0) return c;
    defer _ = api.close(rows);
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    while (true) {
        c = api.scanNext(rows, &k, &kn, &v, &n);
        if (c == @intFromEnum(capi.Code.end)) return 0;
        if (c != 0) return c;
    }
}

test "capi_errors_propagate: an allocation failure at every point of a read is GS_E_OUT_OF_MEMORY, with nothing leaked" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var i: usize = 0;
    var failures: usize = 0;
    while (true) : (i += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var api = capi.Api{ .gpa = fa.allocator() };
        defer api.deinit();
        const c = flow(&api, s.path);
        try t.expectEqual(@as(usize, 0), api.handles.live);
        if (!fa.has_induced_failure) {
            try C.expectCode(.ok, c);
            break;
        }
        try C.expectCode(.out_of_memory, c);
        failures += 1;
    }
    try t.expect(failures > 10);
}

test "capi_errors_propagate: an allocation failure at every point of an HTTP store's open is GS_E_OUT_OF_MEMORY, with nothing leaked" {
    var i: usize = 0;
    while (true) : (i += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var api = capi.Api{ .gpa = fa.allocator() };
        defer api.deinit();
        var store: u64 = 0;
        const c = api.storeOpenHttp(capi.abi_version, .{ "http://h", "b", "k", "s", "r" }, .{ 8, 1, 1, 1, 1 }, &store);
        if (!fa.has_induced_failure) {
            try C.expectCode(.ok, c);
            try C.close(&api, store);
            try t.expect(i >= 3);
            break;
        }
        try C.expectCode(.out_of_memory, c);
        try t.expectEqual(@as(usize, 0), api.handles.live);
    }
}

test "capi_errors_propagate: the writing functions refuse NULL pointers with a length and NULL out pointers" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var h: u64 = 0;
    var d: [32]u8 = s.graph.trunk2;
    try C.expectCode(.bad_argument, api.tableBegin(store, null));
    try C.expectCode(.bad_argument, api.manifestBegin(store, null, 4, 1, &h));
    try C.expectCode(.bad_argument, api.manifestBegin(store, "main", 4, 1, null));
    try C.expectCode(.bad_argument, api.manifestBeginFrom(store, null, 4, &d, &h));
    try C.expectCode(.bad_argument, api.manifestBeginFrom(store, "main", 4, null, &h));
    try C.expectCode(.bad_argument, api.manifestBeginFrom(store, "main", 4, &d, null));
    try t.expectEqual(@as(u64, 0), h);

    const b = try C.tableBegin(&api, store);
    defer C.close(&api, b) catch unreachable;
    try C.expectCode(.bad_argument, api.tablePut(b, null, 1, "v", 1));
    try C.expectCode(.bad_argument, api.tablePut(b, "k", 1, null, 1));
    try C.expectCode(.ok, api.tablePut(b, "k", 1, "\x00v", 2));
    try C.expectCode(.bad_argument, api.tableFinish(b, null));
    // A NULL pointer of length 0 is the empty string: an empty value above the last key is a row.
    try C.expectCode(.ok, api.tablePut(b, "l", 1, null, 0));

    const m = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    defer C.close(&api, m) catch unreachable;
    try C.expectCode(.bad_argument, api.manifestSetTable(m, null, 1, 1));
    try C.expectCode(.bad_argument, api.manifestPushLayer(m, null, 1, &d, 0, capi.layer_delta));
    try C.expectCode(.bad_argument, api.manifestPushLayer(m, "t1", 2, null, 0, capi.layer_delta));
    // A kind that is neither GS_LAYER_BASE nor GS_LAYER_DELTA.
    for ([_]u32{ 0, 3, std.math.maxInt(u32) }) |kind| try C.expectCode(.bad_argument, api.manifestPushLayer(m, "t1", 2, &d, 0, kind));
    try C.expectCode(.bad_argument, api.manifestCommit(m, null));
    try t.expectEqualStrings("BadArgument", std.mem.span(capi.lastError()));
    try t.expectEqualSlices(u8, &s.graph.trunk2, &d);
    try t.expectEqual(@as(usize, 3), api.handles.live);
}

test "capi_errors_propagate: the writer's refusals reach the caller by code and change nothing" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var h: u64 = 0;
    var d: [32]u8 = undefined;

    // A finish with no row: refused, and the builder is still open, taking rows.
    const b = try C.tableBegin(&api, store);
    try C.expectCode(.empty_table, api.tableFinish(b, &d));
    try t.expectEqualStrings("EmptyTable", std.mem.span(capi.lastError()));
    try C.expectCode(.ok, C.put(&api, b, "key00001", "\x00x"));
    const layer = try C.finish(&api, b);

    // Names and spaces outside the name rules.
    try C.expectCode(.bad_key, api.manifestBegin(store, "a space", 7, 1, &h));
    try C.expectCode(.bad_key, api.manifestBeginFrom(store, "../main", 7, &s.graph.trunk2, &h));
    const m = try C.manifestFrom(&api, store, C.space, s.graph.trunk2);
    for ([_][]const u8{ "", ".hidden", "a/b", "x" ** 65 }) |name| {
        try C.expectCode(.bad_key, api.manifestSetTable(m, name.ptr, name.len, 1));
    }
    // A layer of a table the schema does not list; a base on top of the layers of multi.
    try C.expectCode(.unknown_table, C.push(&api, m, "deps", layer, 0, capi.layer_delta));
    try C.expectCode(.bad_manifest, C.push(&api, m, "multi", layer, 1, capi.layer_base));

    // A layer that is not in the store; one whose bytes do not hash to its digest; one that is no table; one with no row.
    try C.expectCode(.not_found, C.push(&api, m, "multi", @splat(0xAB), 0, capi.layer_delta));
    var kb: [wr.layer_key_len]u8 = undefined;
    const fake: mf.Digest = @splat(0xCD);
    try s.tmp.dir.writeFile(.{ .sub_path = wr.layerKey(&kb, fake), .data = "other bytes" });
    try C.expectCode(.layer_digest, C.push(&api, m, "multi", fake, 0, capi.layer_delta));
    const not_table = "not a table";
    try s.tmp.dir.writeFile(.{ .sub_path = wr.layerKey(&kb, os.tagOf(not_table)), .data = not_table });
    try C.expectCode(.short_file, C.push(&api, m, "multi", os.tagOf(not_table), 0, capi.layer_delta));
    const empty = try K.build(0, .{});
    defer t.allocator.free(empty);
    try s.tmp.dir.writeFile(.{ .sub_path = wr.layerKey(&kb, os.tagOf(empty)), .data = empty });
    try C.expectCode(.empty_table, C.push(&api, m, "multi", os.tagOf(empty), 0, capi.layer_delta));
    // Tables whose footer and index are whole but a data block is damaged: the first block (refused at the first row) and the last (refused
    // after rows were read). Each object is kept under the hash of its damaged bytes, so it is the digest the caller names.
    const many = try K.build(300, .{ .block_size = 1024 });
    defer t.allocator.free(many);
    for ([_]usize{ 3, many.len - 48 - 200 }) |at| {
        const bad = try t.allocator.dupe(u8, many);
        defer t.allocator.free(bad);
        bad[at] ^= 0xFF;
        try s.tmp.dir.writeFile(.{ .sub_path = wr.layerKey(&kb, os.tagOf(bad)), .data = bad });
        try C.expectCode(.block_crc, C.push(&api, m, "multi", os.tagOf(bad), 0, capi.layer_delta));
    }

    // None of them changed the builder: its commit (which closes it) lists exactly the parent's tables, at trunk 3.
    try C.expectCode(.ok, C.commit(&api, m, &d));
    var ds = os.DirStore.init(t.allocator, s.tmp.dir);
    var got = try mf.read(t.allocator, ds.store(), C.space, d);
    defer got.deinit();
    var parent = try mf.read(t.allocator, ds.store(), C.space, s.graph.trunk2);
    defer parent.deinit();
    try t.expectEqual(@as(u64, 3), got.manifest.trunk);
    try t.expectEqual(parent.manifest.tables.len, got.manifest.tables.len);
    try t.expectEqual(parent.manifest.schema.len, got.manifest.schema.len);

    // A parent that is not there; a parent at the last trunk, which has no next one.
    var missing: [32]u8 = @splat(0x01);
    try C.expectCode(.not_found, api.manifestBeginFrom(store, "main", 4, &missing, &h));
    const top = try mf.put(t.allocator, ds.store(), "last", &.{ .trunk = std.math.maxInt(u64), .tables = &.{}, .schema = &.{} });
    try C.expectCode(.bad_manifest, api.manifestBeginFrom(store, "last", 4, &top, &h));
    try t.expectEqual(@as(u64, 0), h);
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

test "capi_errors_propagate: a full handle table refuses a builder, and frees what it made" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator, .handles = .{ .limit = 1 } };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var h: u64 = 0;
    try C.expectCode(.too_many_handles, api.tableBegin(store, &h));
    try C.expectCode(.too_many_handles, api.manifestBegin(store, "main", 4, 1, &h));
    try C.expectCode(.too_many_handles, api.manifestBeginFrom(store, "main", 4, &s.graph.trunk2, &h));
    try t.expectEqual(@as(u64, 0), h);
    // The store has no child: it closes.
    try t.expectEqual(@as(usize, 1), api.handles.live);
}

/// Every call of a write through the C ABI, from opening the store to the commit, stopping at the first that fails; what it opened is
/// closed either way. The code of the failure, or `GS_OK`.
fn writeFlow(api: *capi.Api, path: []const u8, space: []const u8) i32 {
    var store: u64 = 0;
    var c = api.storeOpenDir(capi.abi_version, path.ptr, path.len, &store);
    if (c != 0) return c;
    defer _ = api.close(store);
    var b: u64 = 0;
    c = api.tableBegin(store, &b);
    if (c != 0) return c;
    for (0..40) |i| {
        var kb: [8]u8 = undefined;
        var vb: [7]u8 = undefined;
        const k = K.key(&kb, i);
        c = api.tablePut(b, k.ptr, k.len, K.value(&vb, i).ptr, 7);
        if (c != 0) {
            _ = api.close(b);
            return c;
        }
    }
    var layer: [32]u8 = undefined;
    c = api.tableFinish(b, &layer);
    if (c != 0) {
        _ = api.close(b);
        return c;
    }
    var first: u64 = 0;
    c = api.manifestBegin(store, space.ptr, space.len, 1, &first);
    if (c != 0) return c;
    var d: [32]u8 = undefined;
    c = api.manifestSetTable(first, "deps", 4, 1);
    if (c == 0) c = api.manifestPushLayer(first, "deps", 4, &layer, 1, capi.layer_base);
    if (c == 0) c = api.manifestCommit(first, &d);
    if (c != 0) {
        _ = api.close(first);
        return c;
    }
    var next: u64 = 0;
    c = api.manifestBeginFrom(store, space.ptr, space.len, &d, &next);
    if (c != 0) return c;
    c = api.manifestSetTable(next, "names", 5, 1);
    if (c == 0) c = api.manifestPushLayer(next, "deps", 4, &layer, 0, capi.layer_delta);
    if (c == 0) c = api.manifestCommit(next, &d);
    if (c != 0) _ = api.close(next);
    return c;
}

test "capi_errors_propagate: an allocation failure at every point of a write is GS_E_OUT_OF_MEMORY, with nothing leaked" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var i: usize = 0;
    var failures: usize = 0;
    var name_buf: [16]u8 = undefined;
    while (true) : (i += 1) {
        // Each run writes a space of its own, from no head.
        const space = try std.fmt.bufPrint(&name_buf, "w{d}", .{i});
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var api = capi.Api{ .gpa = fa.allocator() };
        defer api.deinit();
        const c = writeFlow(&api, s.path, space);
        try t.expectEqual(@as(usize, 0), api.handles.live);
        if (!fa.has_induced_failure) {
            try C.expectCode(.ok, c);
            try t.expectEqual(@as(u64, 2), (try C.headOf(s.tmp.dir, space)).trunk);
            break;
        }
        try C.expectCode(.out_of_memory, c);
        // A failed run moved the head no further than the commit before the failure: none, or trunk 1.
        const head: ?hd.Head = C.headOf(s.tmp.dir, space) catch |e| if (e == error.NotFound) null else return e;
        if (head) |h| try t.expectEqual(@as(u64, 1), h.trunk);
        failures += 1;
    }
    try t.expect(failures > 10);
}
