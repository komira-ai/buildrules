//! `download` (fetch.zig, steps 1 to 4) over an `Http` in memory: each kind of pin, a pin that does not match and a size that does not,
//! each refusal of the network with its message, a body longer than its cap handed on by an `Http` that breaks its contract, and the two
//! sweeps. Every refusal leaves the store as it was.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const fetch = @import("fetch.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const body = "the bytes of a package";

fn get(a: Allocator, m: *kit.MemStore, d: record.Download, h: *kit.FakeHttp, why: *[]const u8) !fetch.Blob {
    return fetch.download(a, m.store(), d, h.http(), fetch.default_max_download_bytes, why);
}

test "download: a pin of each kind, and two pins together, store the bytes as the blob of their SHA-256 and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]record.HashKind{ .sha1, .sha256, .sha512 }) |kind| {
        var m: kit.MemStore = .{ .a = a };
        var h: kit.FakeHttp = .{ .body = body };
        var why: []const u8 = "";
        const b = try get(a, &m, .{ .url = "https://registry.example/p.tgz", .pins = &.{try kit.pinOf(a, kind, body)} }, &h, &why);
        try t.expectEqual(@as(u64, body.len), b.size);
        try t.expectEqualSlices(u8, &kit.sha256(body), &b.sha256);
        try t.expectEqualDeep(@as([]const []const u8, &.{try kit.blobKey(a, body)}), m.created.items);
        try t.expectEqualStrings(body, m.objects.get(try kit.blobKey(a, body)).?);
        try t.expectEqualStrings("", why);
    }
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = body };
    var why: []const u8 = "";
    const pins = [_]record.Pin{ try kit.pinOf(a, .sha1, body), try kit.pinOf(a, .sha512, body) };
    _ = try get(a, &m, .{ .url = "https://registry.example/p.tgz", .pins = &pins, .size = body.len }, &h, &why);
    try t.expectEqual(@as(usize, 1), m.created.items.len);
}

test "download: bytes that miss one of two pins are refused with both digests named, and nothing is stored (defect: bad bytes stored)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = "other bytes" };
    var why: []const u8 = "";
    const pins = [_]record.Pin{ try kit.pinOf(a, .sha1, "other bytes"), try kit.pinOf(a, .sha512, body) };
    try t.expectError(error.PinMismatch, get(a, &m, .{ .url = "https://registry.example/p.tgz", .pins = &pins }, &h, &why));
    var got: [64]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash("other bytes", &got, .{});
    const want = try std.fmt.allocPrint(a, "the bytes at https://registry.example/p.tgz have sha512 {x}; the pin says {x}. Nothing was stored", .{ &got, pins[1].digest });
    try t.expectEqualStrings(want, why);
    try t.expectEqual(@as(usize, 0), m.objects.count());
    try t.expectEqual(@as(usize, 0), m.calls);
}

test "download: bytes of another length than the pin's size are refused, and nothing is stored (defect: a short body stored as the file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = body };
    var why: []const u8 = "";
    const d: record.Download = .{ .url = "https://registry.example/p.tgz", .pins = &.{try kit.pinOf(a, .sha256, body)}, .size = body.len + 1 };
    try t.expectError(error.SizeMismatch, get(a, &m, d, &h, &why));
    try t.expectEqualStrings("the bytes at https://registry.example/p.tgz are 22 bytes; the pin says 23. Nothing was stored", why);
    try t.expectEqual(@as(usize, 0), m.calls);
}

test "download: a download with no pin is refused before any request" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = body };
    var why: []const u8 = "";
    try t.expectError(error.NoPin, get(a, &m, .{ .url = "https://registry.example/p.tgz", .pins = &.{} }, &h, &why));
    try t.expectEqualStrings("https://registry.example/p.tgz: a download with no pin is refused; nothing was fetched", why);
    try t.expectEqual(@as(usize, 0), h.calls);
    try t.expectEqual(@as(usize, 0), m.calls);
}

test "download: each refusal of the network is given with its message; another error is given unchanged and says nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const url = "https://registry.example/p.tgz";
    const pin = try kit.pinOf(a, .sha512, body);
    const Case = struct { h: kit.FakeHttp, size: ?u64, err: anyerror, why: []const u8 };
    const cases = [_]Case{
        .{ .h = .{ .status = 404 }, .size = null, .err = error.HttpStatus, .why = url ++ " answered 404; nothing was stored" },
        .{ .h = .{ .fail = error.TooManyRedirects }, .size = null, .err = error.TooManyRedirects, .why = url ++ " redirected too many times; nothing was stored" },
        .{ .h = .{ .fail = error.TooLarge }, .size = 9, .err = error.TooLarge, .why = url ++ " sent more than 9 bytes (the pin's size); nothing was stored" },
        .{ .h = .{ .fail = error.TooLarge }, .size = null, .err = error.TooLarge, .why = url ++ " sent more than 268435456 bytes (max_download_bytes); nothing was stored" },
        .{ .h = .{ .fail = error.Truncated }, .size = null, .err = error.Truncated, .why = url ++ " ended after 0 bytes, before the length it announced; nothing was stored" },
        .{ .h = .{ .fail = error.ConnectionRefused }, .size = null, .err = error.ConnectionRefused, .why = "" },
    };
    for (cases) |c| {
        var m: kit.MemStore = .{ .a = a };
        var h = c.h;
        var why: []const u8 = "";
        try t.expectError(c.err, get(a, &m, .{ .url = url, .pins = &.{pin}, .size = c.size }, &h, &why));
        try t.expectEqualStrings(c.why, why);
        try t.expectEqual(@as(usize, 0), m.calls);
    }
}

test "download: an Http that hands on more than the cap is held to it, and nothing is stored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = body };
    var why: []const u8 = "";
    const d: record.Download = .{ .url = "https://registry.example/p.tgz", .pins = &.{try kit.pinOf(a, .sha256, body)} };
    try t.expectError(error.TooLarge, fetch.download(a, m.store(), d, h.http(), body.len - 1, &why));
    try t.expectEqualStrings("https://registry.example/p.tgz sent more than 21 bytes (max_download_bytes); nothing was stored", why);
    try t.expectEqual(@as(usize, 0), m.calls);
}

test "download: an empty file pinned by its hash is the empty blob, which has no object" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{};
    var why: []const u8 = "";
    const b = try get(a, &m, .{ .url = "https://registry.example/empty", .pins = &.{try kit.pinOf(a, .sha256, "")}, .size = 0 }, &h, &why);
    try t.expectEqual(fetch.Blob.empty, b);
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

/// One download of `body`, pinned by its SHA-512, and one refused for its pin, over the allocator and store each sweep hands in.
const Sweep = struct {
    pub fn run(_: Sweep, a: Allocator, s: graph.ObjectStore) !void {
        const pin = try kit.pinOf(a, .sha512, body);
        var h: kit.FakeHttp = .{ .body = body };
        var why: []const u8 = "";
        _ = try fetch.download(a, s, .{ .url = "https://registry.example/p.tgz", .pins = &.{pin} }, h.http(), 1 << 20, &why);
        var bad: kit.FakeHttp = .{ .body = "other bytes" };
        if (fetch.download(a, s, .{ .url = "https://registry.example/p.tgz", .pins = &.{pin} }, bad.http(), 1 << 20, &why)) |_| {
            return error.TestUnexpectedResult;
        } else |e| if (e != error.PinMismatch) return e;
        var status: kit.FakeHttp = .{ .status = 500 };
        if (fetch.download(a, s, .{ .url = "https://registry.example/p.tgz", .pins = &.{pin} }, status.http(), 1 << 20, &why)) |_| {
            return error.TestUnexpectedResult;
        } else |e| if (e != error.HttpStatus) return e;
    }
};

test "download: every allocation failing in turn gives error.OutOfMemory, and every store call failing in turn gives the store's error" {
    try kit.everyAllocationFails(Sweep{});
    try kit.everyStoreCallFails(Sweep{});
}
