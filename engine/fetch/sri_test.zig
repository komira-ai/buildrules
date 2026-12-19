//! `sriPin` (fetch.zig, "SRI pins"): the SHA-256, SHA-384 and SHA-512 vectors of FIPS 180-4 in SRI form read into pins of their kinds, the
//! strongest of several hashes, and each refusal with its message; and `download` with such a pin: the right bytes stored as the blob of
//! their SHA-256, wrong bytes refused with nothing stored, a body hashed as it arrives in pieces, and a pin with no size stopped at
//! `max_download_bytes`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const fetch = @import("fetch.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The message "abc" and its digests (FIPS 180-4's examples), each in hexadecimal and as an SRI string.
const abc = "abc";
const Vector = struct { kind: record.HashKind, hex: []const u8, sri: []const u8 };
const vectors = [_]Vector{
    .{
        .kind = .sha256,
        .hex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        .sri = "sha256-ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=",
    },
    .{
        .kind = .sha384,
        .hex = "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
        .sri = "sha384-ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn",
    },
    .{
        .kind = .sha512,
        .hex = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
        .sri = "sha512-3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==",
    },
};
const abc_sha1 = "sha1-qZk+NkcGgWq6PiVxeFDCbJzQ2J0=";
/// The object of the blob of "abc": `cas/l/` and its SHA-256.
const abc_blob = "cas/l/" ++ vectors[0].hex;
const url = "https://registry.example/abc/-/abc-1.0.0.tgz";

fn hexOf(a: Allocator, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{x}", .{bytes});
}

fn pinOf(a: Allocator, integrity: []const u8) !record.Pin {
    var why: []const u8 = "";
    errdefer std.debug.print("{s}\n", .{why});
    return fetch.sriPin(a, integrity, &why);
}

test "sriPin: the SHA-256, SHA-384 and SHA-512 vectors read as pins of their kinds, with their digests" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (vectors) |v| {
        const p = try pinOf(a, v.sri);
        try t.expectEqual(v.kind, p.kind);
        try t.expectEqualStrings(v.hex, try hexOf(a, p.digest));
        try t.expect(p.valid());
    }
}

test "sriPin: of several hashes the strongest is the pin, as npm reads an integrity" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(record.HashKind.sha512, (try pinOf(a, vectors[0].sri ++ " " ++ vectors[2].sri ++ " " ++ vectors[1].sri)).kind);
    try t.expectEqual(record.HashKind.sha384, (try pinOf(a, abc_sha1 ++ " " ++ vectors[1].sri ++ " " ++ vectors[0].sri)).kind);
    try t.expectEqual(record.HashKind.sha256, (try pinOf(a, abc_sha1 ++ " " ++ vectors[0].sri)).kind);
}

test "sriPin: a SHA-1 alone, two hashes of one algorithm and a malformed string are refused, each with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const other512 = "sha512-GphAwnpc8i2rBgzdioPaKw+8sa61LU+dOJS2OQg+IFpas/avrushuOmbXg/pPar6q+7ydNpdbq3MnbNuW29kxA==";
    const Case = struct { integrity: []const u8, why: []const u8 };
    const cases = [_]Case{
        .{ .integrity = abc_sha1, .why = "integrity " ++ abc_sha1 ++ " is sha1, which is not a pin; a pin is sha512, sha384 or sha256" },
        .{ .integrity = vectors[2].sri ++ " " ++ other512, .why = "integrity " ++ vectors[2].sri ++ " " ++ other512 ++ " has two sha512 hashes" },
        .{ .integrity = "", .why = "integrity  is not sha512-, sha384- or sha256-<base64>" },
        .{ .integrity = "md5-kAFQmDzST7DWlj99KOF/cg==", .why = "integrity md5-kAFQmDzST7DWlj99KOF/cg== is not sha512-, sha384- or sha256-<base64>" },
        // A SHA-384's base64 under the name of a SHA-512: the wrong length for its kind.
        .{ .integrity = "sha512-" ++ vectors[1].sri[7..], .why = "integrity sha512-" ++ vectors[1].sri[7..] ++ " is not sha512-, sha384- or sha256-<base64>" },
    };
    for (cases) |c| {
        var why: []const u8 = "";
        try t.expectError(error.NotPin, fetch.sriPin(a, c.integrity, &why));
        try t.expectEqualStrings(c.why, why);
    }
}

test "sriPin: an allocation that fails, for the digest or for the message, gives error.OutOfMemory" {
    var why: []const u8 = "";
    try t.expectError(error.OutOfMemory, fetch.sriPin(t.failing_allocator, vectors[2].sri, &why));
    try t.expectError(error.OutOfMemory, fetch.sriPin(t.failing_allocator, abc_sha1, &why));
    try t.expectEqualStrings("", why);
}

fn download(a: Allocator, m: *kit.MemStore, pin: record.Pin, h: *kit.FakeHttp, cap: u64, why: *[]const u8) !fetch.Blob {
    return fetch.download(a, m.store(), .{ .url = url, .pins = &.{pin} }, h.http(), cap, why);
}

test "download: the bytes of each SRI vector are stored as the blob of their SHA-256, and nothing else is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (vectors) |v| {
        var m: kit.MemStore = .{ .a = a };
        var h: kit.FakeHttp = .{ .body = abc };
        var why: []const u8 = "";
        const b = try download(a, &m, try pinOf(a, v.sri), &h, fetch.default_max_download_bytes, &why);
        try t.expectEqual(@as(u64, 3), b.size);
        try t.expectEqualStrings(vectors[0].hex, try hexOf(a, &b.sha256));
        try t.expectEqualDeep(@as([]const []const u8, &.{abc_blob}), m.created.items);
        try t.expectEqualStrings(abc, m.objects.get(abc_blob).?);
        try t.expectEqualStrings("", why);
    }
}

test "download: wrong bytes for an SRI pin of each kind are refused with the kind and both digests named, and nothing is stored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (vectors) |v| {
        var m: kit.MemStore = .{ .a = a };
        var h: kit.FakeHttp = .{ .body = "abd" };
        var why: []const u8 = "";
        try t.expectError(error.PinMismatch, download(a, &m, try pinOf(a, v.sri), &h, fetch.default_max_download_bytes, &why));
        const got = try hexOf(a, (try kit.pinOf(a, v.kind, "abd")).digest);
        const want = try std.fmt.allocPrint(a, "the bytes at {s} have {s} {s}; the pin says {s}. Nothing was stored", .{ url, @tagName(v.kind), got, v.hex });
        try t.expectEqualStrings(want, why);
        try t.expectEqual(@as(usize, 0), m.calls);
    }
}

test "download: a body handed on in pieces is hashed as it arrives, and each kind's pin matches the bytes as a whole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const body = "the bytes of a package, handed on one piece at a time";
    for ([_]usize{ 1, 7, body.len }) |piece| {
        // Every kind at once, in the order of their numbers, so one pass checks each against the same pieces.
        const pins = [_]record.Pin{
            try kit.pinOf(a, .sha1, body),
            try kit.pinOf(a, .sha256, body),
            try kit.pinOf(a, .sha512, body),
            try kit.pinOf(a, .sha384, body),
        };
        var m: kit.MemStore = .{ .a = a };
        var h: kit.FakeHttp = .{ .body = body, .piece = piece };
        var why: []const u8 = "";
        const b = try fetch.download(a, m.store(), .{ .url = url, .pins = &pins, .size = body.len }, h.http(), fetch.default_max_download_bytes, &why);
        try t.expectEqualSlices(u8, &kit.sha256(body), &b.sha256);
        try t.expectEqualStrings(body, m.objects.get(try kit.blobKey(a, body)).?);
    }
}

test "download: a pin with no size stops at max_download_bytes and stores nothing; a body of exactly the cap is stored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pin = try pinOf(a, vectors[2].sri);
    for ([_]?usize{ null, 1 }) |piece| {
        var m: kit.MemStore = .{ .a = a };
        var h: kit.FakeHttp = .{ .body = abc, .piece = piece };
        var why: []const u8 = "";
        try t.expectError(error.TooLarge, download(a, &m, pin, &h, 2, &why));
        try t.expectEqualStrings(url ++ " sent more than 2 bytes (max_download_bytes); nothing was stored", why);
        try t.expectEqual(@as(usize, 0), m.calls);
    }
    var m: kit.MemStore = .{ .a = a };
    var h: kit.FakeHttp = .{ .body = abc, .piece = 1 };
    var why: []const u8 = "";
    _ = try download(a, &m, pin, &h, 3, &why);
    try t.expectEqualDeep(@as([]const []const u8, &.{abc_blob}), m.created.items);
}
