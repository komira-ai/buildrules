//! scan_matches_zig_api_on_fixture: over the graph of the golden fixture tables (capi_testkit.zig), a scan through the C ABI returns exactly the
//! rows `GraphReader.scan` returns, for every table, at the head and at the older manifest, over bounded, unbounded, empty and inverted
//! ranges; and `gs_get` answers every key (present, tombstoned, rewritten, absent) as `GraphReader.get` does. A NULL end is no bound, an empty
//! end is an empty range. Red if the C layer drops, repeats or reorders a row, loses the end bound once the caller's buffer is gone, or turns a
//! tombstone into a row.
const std = @import("std");
const capi = @import("capi.zig");
const rd = @import("reader.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const K = @import("testkit.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

const Range = struct { start: []const u8, end: ?[]const u8 };

const ranges = [_]Range{
    .{ .start = "", .end = null },
    .{ .start = "key00100", .end = "key00200" },
    .{ .start = "key00150", .end = "key00151" },
    .{ .start = "key00010", .end = "key00011" },
    .{ .start = "key00299", .end = null },
    .{ .start = "key00005", .end = "key00012" },
    .{ .start = "zzz", .end = null },
    .{ .start = "key2", .end = "key1" },
    .{ .start = "", .end = "" },
};

/// The rows `GraphReader.scan` returns, as `key=hex` lines.
fn zigRows(r: *rd.GraphReader, table: []const u8, range: Range, out: *std.ArrayList(u8)) !void {
    var s = try r.scan(table, range.start, range.end);
    defer s.deinit();
    while (try s.next()) |e| try C.line(out, e.key, e.value);
}

/// The rows the C ABI returns, with the end bound copied into a buffer that is overwritten once the scan is open.
fn capiRows(api: *capi.Api, reader: u64, table: []const u8, range: Range, out: *std.ArrayList(u8)) !void {
    var end_buf: [16]u8 = undefined;
    const end: ?[]const u8 = if (range.end) |e| blk: {
        @memcpy(end_buf[0..e.len], e);
        break :blk end_buf[0..e.len];
    } else null;
    const rows = try C.scan(api, reader, table, range.start, end);
    @memset(&end_buf, 0xAA);
    defer C.close(api, rows) catch unreachable;
    try C.drain(api, rows, out);
}

test "scan_matches_zig_api_on_fixture: every table, both manifests, every range" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var ds = os.DirStore.init(t.allocator, s.tmp.dir);

    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(t.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    var nonempty: usize = 0;
    for ([_]mf.Digest{ s.graph.trunk1, s.graph.trunk2 }) |d| {
        var zr = try rd.GraphReader.open(t.allocator, ds.store(), C.space, .{ .manifest = d });
        defer zr.deinit();
        const reader = try C.openAt(&api, store, d);
        defer C.close(&api, reader) catch unreachable;
        for (C.fixtures) |f| for (ranges) |range| {
            want.clearRetainingCapacity();
            got.clearRetainingCapacity();
            try zigRows(&zr, f.name, range, &want);
            try capiRows(&api, reader, f.name, range, &got);
            try t.expectEqualStrings(want.items, got.items);
            if (want.items.len != 0) nonempty += 1;
        };
    }
    // The comparison is not of two empty answers: most ranges hold rows.
    try t.expect(nonempty >= 20);
}

test "scan_matches_zig_api_on_fixture: the head's scan of multi is the fixture's rows with the delta applied" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    const reader = try C.openHead(&api, store);
    defer C.close(&api, reader) catch unreachable;

    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(t.allocator);
    for (0..300) |i| {
        var kb: [8]u8 = undefined;
        var vb: [7]u8 = undefined;
        const k = K.key(&kb, i);
        if (i == 10) continue;
        try C.line(&want, k, if (i == 20) "\x00w00020" else K.value(&vb, i));
        if (i == 150) try C.line(&want, "key00150a", "\x00new");
    }
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(t.allocator);
    try capiRows(&api, reader, "multi", .{ .start = "", .end = null }, &got);
    try t.expectEqualStrings(want.items, got.items);

    var digest: [32]u8 = undefined;
    try C.expectCode(.ok, api.readerDigest(reader, &digest));
    try t.expectEqualSlices(u8, &s.graph.trunk2, &digest);
}

test "scan_matches_zig_api_on_fixture: gs_get answers every key as GraphReader.get does" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const store = try C.openDir(&api, s.path);
    defer C.close(&api, store) catch unreachable;
    var ds = os.DirStore.init(t.allocator, s.tmp.dir);
    // Besides the fixtures' keys 0..300 (300 is in no table): the delta's new key, and keys between, before and after every table's.
    const more = [_][]const u8{ "", "key", "key00150a", "key000100", "zzz" };
    var rows = std.ArrayList([]const u8).empty;
    defer rows.deinit(t.allocator);
    var keys: [301][8]u8 = undefined;
    for (&keys, 0..) |*kb, i| try rows.append(t.allocator, K.key(kb, i));
    try rows.appendSlice(t.allocator, &more);

    for ([_]mf.Digest{ s.graph.trunk1, s.graph.trunk2 }) |d| {
        var zr = try rd.GraphReader.open(t.allocator, ds.store(), C.space, .{ .manifest = d });
        defer zr.deinit();
        const reader = try C.openAt(&api, store, d);
        defer C.close(&api, reader) catch unreachable;
        var found: usize = 0;
        for (C.fixtures) |f| for (rows.items) |k| {
            const want = try zr.get(f.name, k);
            const got = C.get(&api, reader, f.name, k);
            if (want) |v| {
                try C.expectCode(.ok, got.code);
                try t.expectEqualSlices(u8, v, got.value);
                found += 1;
            } else {
                try C.expectCode(.no_row, got.code);
            }
        };
        // 300 + 1 + 16 + 17 rows at trunk 1; at trunk 2 key00010 is gone and key00150a is new.
        try t.expectEqual(@as(usize, 334), found);
    }
}
