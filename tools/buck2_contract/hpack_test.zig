//! hpack.zig against the examples of RFC 7541 appendix C (integers, each literal representation, the request and response series with and without Huffman
//! coding, with the evictions of a 256-octet table), the encoder's bytes, and every refusal: bad indexes, truncations, Huffman errors, size updates.

const std = @import("std");
const hpack = @import("hpack.zig");
const t = std.testing;

const Pair = [2][]const u8;

fn hex(a: std.mem.Allocator, s: []const u8) ![]u8 {
    const out = try a.alloc(u8, s.len / 2);
    _ = try std.fmt.hexToBytes(out, s);
    return out;
}

/// Decodes the block given in hex with `d` and returns its fields, in memory of `a`.
fn decodeHex(d: *hpack.Decoder, a: std.mem.Allocator, s: []const u8) ![]hpack.Field {
    var out: std.ArrayList(hpack.Field) = .empty;
    try d.decode(a, try hex(a, s), &out);
    return out.items;
}

fn expectFields(want: []const Pair, got: []const hpack.Field) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w[0], g.name);
        try t.expectEqualStrings(w[1], g.value);
    }
}

/// The dynamic table of `d`, newest first.
fn expectTable(d: *const hpack.Decoder, want: []const Pair, size: usize) !void {
    try t.expectEqual(want.len, d.entries.items.len);
    for (want, 1..) |w, i| {
        const e = try d.entryAt(61 + i);
        try t.expectEqualStrings(w[0], e.name);
        try t.expectEqualStrings(w[1], e.value);
    }
    try t.expectEqual(size, d.size);
}

// ---- RFC 7541 appendix C.1: integers ------------------------------------------------------------------------------------------------------

test "C.1: 10 in a 5-bit prefix, 1337 in a 5-bit prefix, 42 at an octet boundary" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try hpack.putInt(&out, t.allocator, 0, 5, 10);
    try t.expectEqualSlices(u8, "\x0a", out.items);
    var pos: usize = 0;
    try t.expectEqual(@as(u64, 10), try hpack.readInt(out.items, &pos, 5));
    try t.expectEqual(@as(usize, 1), pos);

    out.clearRetainingCapacity();
    try hpack.putInt(&out, t.allocator, 0, 5, 1337);
    try t.expectEqualSlices(u8, "\x1f\x9a\x0a", out.items);
    pos = 0;
    try t.expectEqual(@as(u64, 1337), try hpack.readInt(out.items, &pos, 5));
    try t.expectEqual(@as(usize, 3), pos);

    out.clearRetainingCapacity();
    try hpack.putInt(&out, t.allocator, 0, 8, 42);
    try t.expectEqualSlices(u8, "\x2a", out.items);
    pos = 0;
    try t.expectEqual(@as(u64, 42), try hpack.readInt(out.items, &pos, 8));
}

test "an integer equal to the prefix's maximum takes a second octet, and the flag bits stay" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try hpack.putInt(&out, t.allocator, 0x80, 7, 127);
    try t.expectEqualSlices(u8, "\xff\x00", out.items);
    var pos: usize = 0;
    try t.expectEqual(@as(u64, 127), try hpack.readInt(out.items, &pos, 7));
    try t.expectEqual(@as(usize, 2), pos);
}

test "an integer of five continuation octets is the most that is read; one more is refused" {
    var pos: usize = 0;
    // 127 + 0x7f + 0x7f<<7 + ... : five continuation octets, the last without the continuation bit.
    try t.expectEqual(@as(u64, 127 + 0x7f + (0x7f << 7) + (0x7f << 14) + (0x7f << 21) + (0x7f << 28)), try hpack.readInt("\xff\xff\xff\xff\xff\x7f", &pos, 7));
    pos = 0;
    try t.expectError(error.IntegerOverflow, hpack.readInt("\xff\x80\x80\x80\x80\x80\x00", &pos, 7));
    pos = 0;
    try t.expectError(error.Truncated, hpack.readInt("\xff\x80", &pos, 7));
}

// ---- RFC 7541 appendix C.2: the representations ---------------------------------------------------------------------------------------------

test "C.2.1: a literal field with incremental indexing and a new name is added to the table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    const got = try decodeHex(&d, arena.allocator(), "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
    try expectFields(&.{.{ "custom-key", "custom-header" }}, got);
    try t.expect(!got[0].never_indexed);
    try expectTable(&d, &.{.{ "custom-key", "custom-header" }}, 55);
}

test "C.2.2: a literal field without indexing, its name from the static table, leaves the table alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    const got = try decodeHex(&d, arena.allocator(), "040c2f73616d706c652f70617468");
    try expectFields(&.{.{ ":path", "/sample/path" }}, got);
    try t.expect(!got[0].never_indexed);
    try expectTable(&d, &.{}, 0);
}

test "C.2.3: a literal field never indexed says so and leaves the table alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    const got = try decodeHex(&d, arena.allocator(), "100870617373776f726406736563726574");
    try expectFields(&.{.{ "password", "secret" }}, got);
    try t.expect(got[0].never_indexed);
    try expectTable(&d, &.{}, 0);
}

test "C.2.4: an indexed field of the static table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    try expectFields(&.{.{ ":method", "GET" }}, try decodeHex(&d, arena.allocator(), "82"));
    try expectTable(&d, &.{}, 0);
}

test "a literal never indexed and a literal with indexing may take their name from either table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    // Never indexed, name 1 (`:authority`) of the static table, value `abc`.
    const a = try decodeHex(&d, arena.allocator(), "1103616263");
    try expectFields(&.{.{ ":authority", "abc" }}, a);
    try t.expect(a[0].never_indexed);
    // Incremental, name `custom-key` of the dynamic table (index 62) after it was added; the new entry goes in front.
    _ = try decodeHex(&d, arena.allocator(), "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
    const b = try decodeHex(&d, arena.allocator(), "7e0178");
    try expectFields(&.{.{ "custom-key", "x" }}, b);
    try expectTable(&d, &.{ .{ "custom-key", "x" }, .{ "custom-key", "custom-header" } }, 55 + 43);
}

// ---- RFC 7541 appendix C.3 to C.6: series on one connection -----------------------------------------------------------------------------

const Step = struct { block: []const u8, fields: []const Pair, table: []const Pair, size: usize };

fn series(limit: usize, steps: []const Step) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, limit);
    defer d.deinit();
    for (steps) |s| {
        try expectFields(s.fields, try decodeHex(&d, arena.allocator(), s.block));
        try expectTable(&d, s.table, s.size);
    }
}

const request_1: []const Pair = &.{ .{ ":method", "GET" }, .{ ":scheme", "http" }, .{ ":path", "/" }, .{ ":authority", "www.example.com" } };
const request_2: []const Pair = &.{ .{ ":method", "GET" }, .{ ":scheme", "http" }, .{ ":path", "/" }, .{ ":authority", "www.example.com" }, .{ "cache-control", "no-cache" } };
const request_3: []const Pair = &.{ .{ ":method", "GET" }, .{ ":scheme", "https" }, .{ ":path", "/index.html" }, .{ ":authority", "www.example.com" }, .{ "custom-key", "custom-value" } };
const table_1: []const Pair = &.{.{ ":authority", "www.example.com" }};
const table_2: []const Pair = &.{ .{ "cache-control", "no-cache" }, .{ ":authority", "www.example.com" } };
const table_3: []const Pair = &.{ .{ "custom-key", "custom-value" }, .{ "cache-control", "no-cache" }, .{ ":authority", "www.example.com" } };

test "C.3: three requests without Huffman coding" {
    try series(4096, &.{
        .{ .block = "828684410f7777772e6578616d706c652e636f6d", .fields = request_1, .table = table_1, .size = 57 },
        .{ .block = "828684be58086e6f2d6361636865", .fields = request_2, .table = table_2, .size = 110 },
        .{ .block = "828785bf400a637573746f6d2d6b65790c637573746f6d2d76616c7565", .fields = request_3, .table = table_3, .size = 164 },
    });
}

test "C.4: the same three requests with Huffman coding" {
    try series(4096, &.{
        .{ .block = "828684418cf1e3c2e5f23a6ba0ab90f4ff", .fields = request_1, .table = table_1, .size = 57 },
        .{ .block = "828684be5886a8eb10649cbf", .fields = request_2, .table = table_2, .size = 110 },
        .{ .block = "828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf", .fields = request_3, .table = table_3, .size = 164 },
    });
}

// The responses of C.5 and C.6 with their `date` moved to a later day of the same length: the lengths and table sizes are the RFC's, and the octets of
// the date in each block are the date's own (in C.6 its Huffman code, worked out with the code of hpack.zig).
const date_1 = "Mon, 21 Dec 2026 20:13:21 GMT";
const date_2 = "Mon, 21 Dec 2026 20:13:22 GMT";
const cookie = "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1";
const response_1: []const Pair = &.{ .{ ":status", "302" }, .{ "cache-control", "private" }, .{ "date", date_1 }, .{ "location", "https://www.example.com" } };
const response_2: []const Pair = &.{ .{ ":status", "307" }, .{ "cache-control", "private" }, .{ "date", date_1 }, .{ "location", "https://www.example.com" } };
const response_3: []const Pair = &.{ .{ ":status", "200" }, .{ "cache-control", "private" }, .{ "date", date_2 }, .{ "location", "https://www.example.com" }, .{ "content-encoding", "gzip" }, .{ "set-cookie", cookie } };
const rtable_1: []const Pair = &.{ .{ "location", "https://www.example.com" }, .{ "date", date_1 }, .{ "cache-control", "private" }, .{ ":status", "302" } };
const rtable_2: []const Pair = &.{ .{ ":status", "307" }, .{ "location", "https://www.example.com" }, .{ "date", date_1 }, .{ "cache-control", "private" } };
const rtable_3: []const Pair = &.{ .{ "set-cookie", cookie }, .{ "content-encoding", "gzip" }, .{ "date", date_2 } };

test "C.5: three responses without Huffman coding in a table of 256 octets, with its evictions" {
    try series(256, &.{
        .{
            .block = "4803333032580770726976617465611d4d6f6e2c2032312044656320323032362032303a31333a323120474d546e1768747470733a2f2f7777772e6578616d706c652e636f6d",
            .fields = response_1,
            .table = rtable_1,
            .size = 222,
        },
        .{ .block = "4803333037c1c0bf", .fields = response_2, .table = rtable_2, .size = 222 },
        .{
            .block = "88c1611d4d6f6e2c2032312044656320323032362032303a31333a323220474d54c05a04677a69707738666f6f3d4153444a4b48514b425a584f5157454f50495541585157454f49553b206d61782d6167653d333630303b2076657273696f6e3d31",
            .fields = response_3,
            .table = rtable_3,
            .size = 215,
        },
    });
}

test "C.6: the same three responses with Huffman coding" {
    try series(256, &.{
        .{
            .block = "488264025885aec3771a4b6196d07abe941054be52282009c5040b8166e082a62d1bff6e919d29ad171863c78f0b97c8e9ae82ae43d3",
            .fields = response_1,
            .table = rtable_1,
            .size = 222,
        },
        .{ .block = "4883640effc1c0bf", .fields = response_2, .table = rtable_2, .size = 222 },
        .{
            .block = "88c16196d07abe941054be52282009c5040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2e6c7b335dfdfcd5b3960d5af27087f3672c1ab270fb5291f9587316065c003ed4ee5b1063d5007",
            .fields = response_3,
            .table = rtable_3,
            .size = 215,
        },
    });
}

// ---- the static table and the dynamic table's limits ------------------------------------------------------------------------------------------

test "the static table has 61 entries, from `:authority` to `www-authenticate`" {
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    try t.expectEqualStrings(":authority", (try d.entryAt(1)).name);
    try t.expectEqualStrings("GET", (try d.entryAt(2)).value);
    try t.expectEqualStrings("200", (try d.entryAt(8)).value);
    try t.expectEqualStrings("content-type", (try d.entryAt(31)).name);
    try t.expectEqualStrings("www-authenticate", (try d.entryAt(61)).name);
}

test "index 0 and an index past the dynamic table are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    try t.expectError(error.BadIndex, d.entryAt(0));
    try t.expectError(error.BadIndex, d.entryAt(62));
    try t.expectError(error.BadIndex, decodeHex(&d, arena.allocator(), "80"));
    try t.expectError(error.BadIndex, decodeHex(&d, arena.allocator(), "be"));
    // A literal whose name index is past the tables, in a multi-octet integer: 63 + 128.
    try t.expectError(error.BadIndex, decodeHex(&d, arena.allocator(), "7f800100"));
}

test "a new entry evicts the oldest ones until it fits" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 100);
    defer d.deinit();
    _ = try decodeHex(&d, arena.allocator(), "4003616263" ++ "0161");
    try expectTable(&d, &.{.{ "abc", "a" }}, 36);
    // `custom-key: custom-header` is 55 octets with its overhead: the table of 100 holds it beside the first entry (91)...
    _ = try decodeHex(&d, arena.allocator(), "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
    try expectTable(&d, &.{ .{ "custom-key", "custom-header" }, .{ "abc", "a" } }, 91);
    // ...but not beside a second one: both older entries leave.
    _ = try decodeHex(&d, arena.allocator(), "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
    try expectTable(&d, &.{.{ "custom-key", "custom-header" }}, 55);
}

test "a table that cannot hold a field is emptied by it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    _ = try decodeHex(&d, arena.allocator(), "400161" ++ "0162");
    try expectTable(&d, &.{.{ "a", "b" }}, 34);
    // Size update to 40, then a field of 55 octets: it does not fit, and the table is empty afterwards.
    _ = try decodeHex(&d, arena.allocator(), "3f09" ++ "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
    try expectTable(&d, &.{}, 0);
}

test "a size update shrinks the table, evicting the oldest entries, and may come before the first field only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 256);
    defer d.deinit();
    _ = try decodeHex(&d, arena.allocator(), "4003616263" ++ "0161");
    _ = try decodeHex(&d, arena.allocator(), "4003646566" ++ "0162");
    try expectTable(&d, &.{ .{ "def", "b" }, .{ "abc", "a" } }, 72);
    // Update to 40 (0x3f 0x09): one entry of 36 stays.
    _ = try decodeHex(&d, arena.allocator(), "3f09");
    try expectTable(&d, &.{.{ "def", "b" }}, 36);
    // Two updates, then a field.
    const got = try decodeHex(&d, arena.allocator(), "2020" ++ "82");
    try expectFields(&.{.{ ":method", "GET" }}, got);
    try expectTable(&d, &.{}, 0);
    // After a field it is refused.
    try t.expectError(error.TableSizeUpdateMisplaced, decodeHex(&d, arena.allocator(), "82" ++ "20"));
}

test "a size update above the limit is refused, and one at the limit is not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 256);
    defer d.deinit();
    // 256 in a 5-bit prefix: 31 + 225 (0xe1 0x01); 257 is 31 + 226.
    _ = try decodeHex(&d, arena.allocator(), "3fe101");
    try t.expectError(error.TableSizeTooLarge, decodeHex(&d, arena.allocator(), "3fe201"));
}

// ---- malformed blocks -------------------------------------------------------------------------------------------------------------------------

test "a block cut inside a representation is truncated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    // A literal with a new name and nothing after the representation byte; the name's length, then its octets; the value's string absent.
    inline for (.{ "40", "4003616263", "400361626303", "40036162630461", "4003616263" ++ "81" }) |block| {
        try t.expectError(error.Truncated, decodeHex(&d, a, block));
    }
    // An integer whose continuation is missing, in an indexed field and in a size update.
    try t.expectError(error.Truncated, decodeHex(&d, a, "ff"));
    try t.expectError(error.Truncated, decodeHex(&d, a, "3f"));
}

test "an integer too large is refused in a block" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    try t.expectError(error.IntegerOverflow, decodeHex(&d, arena.allocator(), "ff8080808080" ++ "00"));
}

test "a Huffman string that holds EOS, or whose padding is wrong, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    // EOS is thirty 1 bits: four octets of 1 bits hold it.
    try t.expectError(error.HuffmanEos, decodeHex(&d, a, "4084ffffffff" ++ "00"));
    // Padding of 11 bits of 1 (after the complete symbol `a`), which is longer than 7.
    try t.expectError(error.HuffmanPadding, decodeHex(&d, a, "4082" ++ "1fff" ++ "00"));
    // `a` is 00011; padding of 000 is not the start of EOS.
    try t.expectError(error.HuffmanPadding, decodeHex(&d, a, "4081" ++ "18" ++ "00"));
    // The same with the right padding (111) decodes to `a`.
    const got = try decodeHex(&d, a, "4081" ++ "1f" ++ "00");
    try expectFields(&.{.{ "a", "" }}, got);
}

test "a decoder that runs out of memory frees what it had taken, wherever that happens" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
        var d = hpack.Decoder.init(failing.allocator(), 4096);
        defer d.deinit();
        var out: std.ArrayList(hpack.Field) = .empty;
        const block = try hex(arena.allocator(), "400a637573746f6d2d6b65790d637573746f6d2d686561646572");
        d.decode(arena.allocator(), block, &out) catch |e| {
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        try t.expectEqual(@as(usize, 1), d.entries.items.len);
        break;
    }
    try t.expect(fail_index >= 2);
}

// ---- the encoder and Huffman coding ----------------------------------------------------------------------------------------------------------

test "the encoder writes an exact static entry as its index, and anything else as a literal without indexing" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try hpack.encodeField(&out, t.allocator, ":method", "GET");
    try hpack.encodeField(&out, t.allocator, ":status", "200");
    // A name of the static table with another value: RFC 7541 C.2.2.
    try hpack.encodeField(&out, t.allocator, ":path", "/sample/path");
    // A new name: RFC 7541 C.2.1 without the indexing.
    try hpack.encodeField(&out, t.allocator, "custom-key", "custom-header");
    // Name index 31 does not fit in a 4-bit prefix: 15 and 16.
    try hpack.encodeField(&out, t.allocator, "content-type", "application/grpc");
    try t.expectEqualSlices(u8, "\x82\x88" ++
        "\x04\x0c/sample/path" ++
        "\x00\x0acustom-key\x0dcustom-header" ++
        "\x0f\x10\x10application/grpc", out.items);
}

test "what the encoder writes the decoder reads, for values of any length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    const long = "v" ** 300;
    try hpack.encodeField(&out, t.allocator, "x-long", long);
    try hpack.encodeField(&out, t.allocator, "grpc-status", "0");
    try hpack.encodeField(&out, t.allocator, ":status", "200");
    // A literal whose value is 127 octets: the length takes its own continuation octet.
    try hpack.encodeField(&out, t.allocator, "x-edge", "e" ** 127);
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    var fields: std.ArrayList(hpack.Field) = .empty;
    try d.decode(a, out.items, &fields);
    try expectFields(&.{ .{ "x-long", long }, .{ "grpc-status", "0" }, .{ ":status", "200" }, .{ "x-edge", "e" ** 127 } }, fields.items);
    try expectTable(&d, &.{}, 0);
}

test "Huffman coding: the RFC's `www.example.com`, its length, and the string as a literal" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try hpack.huffmanEncode(&out, t.allocator, "www.example.com");
    try t.expectEqualSlices(u8, "\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff", out.items);
    try t.expectEqual(@as(usize, 12), hpack.huffmanEncodedLen("www.example.com"));
    out.clearRetainingCapacity();
    try hpack.putString(&out, t.allocator, "www.example.com", true);
    try t.expectEqualSlices(u8, "\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff", out.items);
    out.clearRetainingCapacity();
    try hpack.putString(&out, t.allocator, "no-cache", false);
    try t.expectEqualSlices(u8, "\x08no-cache", out.items);
}

test "every octet survives Huffman coding, alone and all together, with each padding length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var all: [256]u8 = undefined;
    for (&all, 0..) |*b, i| b.* = @intCast(i);
    for (all) |c| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(t.allocator);
        try hpack.huffmanEncode(&out, t.allocator, &.{c});
        try t.expectEqual(hpack.huffmanEncodedLen(&.{c}), out.items.len);
        try t.expectEqualSlices(u8, &.{c}, try hpack.huffmanDecode(a, out.items));
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try hpack.huffmanEncode(&out, t.allocator, &all);
    try t.expectEqualSlices(u8, &all, try hpack.huffmanDecode(a, out.items));
    // The empty string.
    try t.expectEqualSlices(u8, "", try hpack.huffmanDecode(a, ""));
    var empty: std.ArrayList(u8) = .empty;
    try hpack.huffmanEncode(&empty, t.allocator, "");
    try t.expectEqual(@as(usize, 0), empty.items.len);
}

// ---- running out of memory at each point ------------------------------------------------------------------------------------------------------

/// A list starts with room for 128 octets (or as many fields as fit in 128 octets): growing it is the allocation that can fail, and where in a header block
/// that happens depends on what came before. So each case is run with 0, 1, 2 ... octets or fields already in the list, which moves the point at which it
/// has to grow through every step of the case.
const longest_prefix = 140;

/// Header fields of every kind the decoder reads: an index of the static table, literals with and without indexing, a name by index and a new name,
/// Huffman-coded and plain strings; after `before` fields that are indexes of the static table. Run with the allocation `fail_at` failing: all of what
/// is allocated is given to `backing`, which the caller frees.
fn decodeEveryKind(backing: std.mem.Allocator, fail_at: usize, before: usize) !void {
    var failing = std.testing.FailingAllocator.init(backing, .{ .fail_index = fail_at, .resize_fail_index = 0 });
    const a = failing.allocator();
    var d = hpack.Decoder.init(a, 4096);
    defer d.deinit();
    var block: std.ArrayList(u8) = .empty;
    for (0..before) |_| try block.append(backing, 0x82); // :method GET
    try block.appendSlice(backing, "\x82" ++ // :method GET
        "\x41\x03abc" ++ // :authority, with indexing, a name by index
        "\x40\x01n\x01v" ++ // a new name, with indexing
        "\x00\x01k\x01v" ++ // a new name, without indexing
        "\x04\x03/ab" ++ // :path, without indexing, a name by index
        "\x10\x01n\x01v" ++ // never indexed
        "\x82");
    var out: std.ArrayList(hpack.Field) = .empty;
    try d.decode(a, block.items, &out);
    try t.expectEqual(before + 7, out.items.len);
}

test "a decoder that runs out of memory at any point of any representation fails with OutOfMemory" {
    for (0..10) |before| {
        var fail_at: usize = 0;
        while (true) : (fail_at += 1) {
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            decodeEveryKind(backing.allocator(), fail_at, before) catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                continue;
            };
            break;
        }
        try t.expect(fail_at > 5);
    }
}

test "a literal whose name is an index past both tables is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d = hpack.Decoder.init(t.allocator, 4096);
    defer d.deinit();
    // Without indexing, the name by index 70 (15 in the prefix and 55 after it).
    try t.expectError(error.BadIndex, decodeHex(&d, arena.allocator(), "0f37"));
}

fn decodeHuffman(a: std.mem.Allocator) !void {
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const coded = "\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff";
    const plain = try hpack.huffmanDecode(scratch.allocator(), coded);
    try t.expectEqualStrings("www.example.com", plain);
}

test "a Huffman string that cannot be stored for lack of memory fails with OutOfMemory" {
    try t.checkAllAllocationFailures(t.allocator, decodeHuffman, .{});
}

fn encodeEverything(a: std.mem.Allocator, before: usize) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try out.appendNTimes(a, 0, before);
    // An integer of several octets, both kinds of string, a known name and an unknown one, an exact static entry, and a Huffman string that ends on a
    // partial octet.
    try hpack.putInt(&out, a, 0x00, 5, 1337);
    try hpack.putString(&out, a, "www.example.com", true);
    try hpack.putString(&out, a, "plain", false);
    try hpack.encodeField(&out, a, ":method", "GET");
    try hpack.encodeField(&out, a, ":authority", "example.org");
    try hpack.encodeField(&out, a, "x-custom", "value");
}

test "an encoder that runs out of memory at any point fails with OutOfMemory and frees everything" {
    for (0..longest_prefix) |before| try t.checkAllAllocationFailures(t.allocator, encodeEverything, .{before});
}

test "an integer, a name or a string cut short in a block is truncated, whichever representation it belongs to" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // An index that goes on past the block, with the 7, 6 and 4 bit prefixes; the length of a plain string and of a Huffman string, cut.
    for ([_][]const u8{ "\xff", "\x7f", "\x0f", "\x40\x7f", "\x40\xff", "\x40\x01n\x7f" }) |block| {
        var d = hpack.Decoder.init(t.allocator, 4096);
        defer d.deinit();
        var out: std.ArrayList(hpack.Field) = .empty;
        try t.expectError(error.Truncated, d.decode(arena.allocator(), block, &out));
    }
}
