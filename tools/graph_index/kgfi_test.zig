//! The KGFI object and its SCIP document (kgfi.zig): the exact bytes for small documents, derived by hand below, and that the order the
//! definitions are given in does not change them. Protobuf: a field's tag is `field << 3 | wire type` (2 for bytes and strings, 0 for a varint),
//! a length is a varint (7 bits at a time, low first, the high bit set on all but the last byte).

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const common = @import("common.zig");
const kgfi = @import("kgfi.zig");

/// The header of every document below: blob = 32 bytes of 0x01, indexer id `I`, version `1`, language configuration = 32 bytes of 0x02, set digest
/// = 32 bytes of 0x03. Its bytes: field 1 (tag 0x0a, length 0x20, 32 bytes), field 2 (tag 0x12, length 1, `I`), field 3 (tag 0x1a, length 1, `1`),
/// field 4 (tag 0x22, length 0x20, 32 bytes), field 5 (tag 0x2a, length 0x20, 32 bytes): 34 + 3 + 3 + 34 + 34 = 108 = 0x6c bytes.
const header = kgfi.Header{
    .blob = [_]u8{0x01} ** 32,
    .indexer_id = "I",
    .indexer_version = "1",
    .lang_config = [_]u8{0x02} ** 32,
    .set_digest = [_]u8{0x03} ** 32,
};
const header_bytes = "KGFI\x01" ++ "\x6c" ++
    "\x0a\x20" ++ "\x01" ** 32 ++
    "\x12\x01I" ++
    "\x1a\x011" ++
    "\x22\x20" ++ "\x02" ** 32 ++
    "\x2a\x20" ++ "\x03" ** 32;

test "one definition: the object's bytes" {
    var c = kit.Case.init();
    defer c.deinit();
    // The document: path (tag 0x0a, length 5, `a.zig`); one occurrence (tag 0x12) of 10 bytes: the range (tag 0x0a, length 3, then the varints 0, 4,
    // 5), the symbol (tag 0x12, length 1, `s`), the role (tag 0x18, 1); one symbol information (tag 0x1a) of 6 bytes: symbol (tag 0x0a, length 1,
    // `s`) and display name (field 6: tag 0x32, length 1, `n`); the language (tag 0x22, length 3, `zig`); the position encoding (field 6, varint:
    // tag 0x30, 1).
    const want = header_bytes ++
        "\x0a\x05a.zig" ++
        "\x12\x0a" ++ "\x0a\x03\x00\x04\x05" ++ "\x12\x01s" ++ "\x18\x01" ++
        "\x1a\x06" ++ "\x0a\x01s" ++ "\x32\x01n" ++
        "\x22\x03zig" ++
        "\x30\x01";
    const got = try kgfi.encode(c.a(), header, "a.zig", "zig", &.{.{ .symbol = "s", .name = "n", .line = 0, .col = 4, .end = 5 }});
    try t.expectEqualSlices(u8, want, got);
    try t.expect(std.mem.startsWith(u8, got, kgfi.magic));
}

test "three definitions: occurrences by range, symbols by id" {
    var c = kit.Case.init();
    defer c.deinit();
    // Given as s2 at (3,1..3), s1 at (3,0..2), s3 at (0,9..10). Occurrences in range order: s3 (line 0), s1 (line 3, column 0), s2 (line 3,
    // column 1), each of 5 + 4 + 2 = 11 bytes (0x0b). Symbol informations by id: s1, s2, s3, each 4 + 4 = 8 bytes.
    const want = header_bytes ++
        "\x0a\x06d/x.rs" ++
        "\x12\x0b" ++ "\x0a\x03\x00\x09\x0a" ++ "\x12\x02s3" ++ "\x18\x01" ++
        "\x12\x0b" ++ "\x0a\x03\x03\x00\x02" ++ "\x12\x02s1" ++ "\x18\x01" ++
        "\x12\x0b" ++ "\x0a\x03\x03\x01\x03" ++ "\x12\x02s2" ++ "\x18\x01" ++
        "\x1a\x08" ++ "\x0a\x02s1" ++ "\x32\x02n1" ++
        "\x1a\x08" ++ "\x0a\x02s2" ++ "\x32\x02n2" ++
        "\x1a\x08" ++ "\x0a\x02s3" ++ "\x32\x02n3" ++
        "\x22\x04rust" ++
        "\x30\x01";
    const got = try kgfi.encode(c.a(), header, "d/x.rs", "rust", &.{
        .{ .symbol = "s2", .name = "n2", .line = 3, .col = 1, .end = 3 },
        .{ .symbol = "s1", .name = "n1", .line = 3, .col = 0, .end = 2 },
        .{ .symbol = "s3", .name = "n3", .line = 0, .col = 9, .end = 10 },
    });
    try t.expectEqualSlices(u8, want, got);
}

test "lengths and numbers over 127 take two or three bytes, and an empty path and language are left out" {
    var c = kit.Case.init();
    defer c.deinit();
    // Line 300 is the varint 0xac 0x02, column 128 is 0x80 0x01, end 16384 is 0x80 0x80 0x01: a range of 7 bytes. The symbol is 200 bytes (the
    // length 0xc8 0x01). The occurrence is 2 + 7 + 3 + 200 + 2 = 214 bytes (0xd6 0x01); the symbol information 3 + 200 + 3 = 206 (0xce 0x01).
    const symbol = "x" ** 200;
    const want = header_bytes ++
        "\x12\xd6\x01" ++ "\x0a\x07\xac\x02\x80\x01\x80\x80\x01" ++ "\x12\xc8\x01" ++ symbol ++ "\x18\x01" ++
        "\x1a\xce\x01" ++ "\x0a\xc8\x01" ++ symbol ++ "\x32\x01n" ++
        "\x30\x01";
    const got = try kgfi.encode(c.a(), header, "", "", &.{.{ .symbol = symbol, .name = "n", .line = 300, .col = 128, .end = 16384 }});
    try t.expectEqualSlices(u8, want, got);
}

test "a source with no definition is the header and the document's path, language and encoding" {
    var c = kit.Case.init();
    defer c.deinit();
    const want = header_bytes ++ "\x0a\x01p" ++ "\x22\x01c" ++ "\x30\x01";
    try t.expectEqualSlices(u8, want, try kgfi.encode(c.a(), header, "p", "c", &.{}));
}

test "a definition made twice is two occurrences and two symbol informations" {
    var c = kit.Case.init();
    defer c.deinit();
    const want = header_bytes ++ "\x0a\x01p" ++
        "\x12\x0a" ++ "\x0a\x03\x00\x00\x01" ++ "\x12\x01s" ++ "\x18\x01" ++
        "\x12\x0a" ++ "\x0a\x03\x00\x00\x01" ++ "\x12\x01s" ++ "\x18\x01" ++
        "\x1a\x06" ++ "\x0a\x01s" ++ "\x32\x01n" ++
        "\x1a\x06" ++ "\x0a\x01s" ++ "\x32\x01n" ++
        "\x22\x01c" ++ "\x30\x01";
    const def = kgfi.Definition{ .symbol = "s", .name = "n", .line = 0, .col = 0, .end = 1 };
    try t.expectEqualSlices(u8, want, try kgfi.encode(c.a(), header, "p", "c", &.{ def, def }));
}

/// The next arrangement of `idx` in lexicographic order; false when `idx` was the last one.
fn nextPermutation(idx: []usize) bool {
    var i = idx.len - 1;
    while (i > 0 and idx[i - 1] >= idx[i]) i -= 1;
    if (i == 0) return false;
    var j = idx.len - 1;
    while (idx[j] <= idx[i - 1]) j -= 1;
    std.mem.swap(usize, &idx[i - 1], &idx[j]);
    std.mem.reverse(usize, idx[i..]);
    return true;
}

test "the order the definitions are given in does not change the bytes, ties and repeats included" {
    var c = kit.Case.init();
    defer c.deinit();
    // The same line and column with another end; the same range with another symbol; the same symbol with another name; one repeated.
    const defs = [_]kgfi.Definition{
        .{ .symbol = "a", .name = "x", .line = 1, .col = 1, .end = 2 },
        .{ .symbol = "a", .name = "x", .line = 1, .col = 1, .end = 2 },
        .{ .symbol = "a", .name = "y", .line = 1, .col = 1, .end = 3 },
        .{ .symbol = "b", .name = "z", .line = 1, .col = 1, .end = 3 },
        .{ .symbol = "a", .name = "w", .line = 1, .col = 2, .end = 3 },
        .{ .symbol = "a", .name = "v", .line = 0, .col = 5, .end = 6 },
    };
    const want = try kgfi.encode(c.a(), header, "p", "c", &defs);
    var idx = [_]usize{ 0, 1, 2, 3, 4, 5 };
    var arranged: [defs.len]kgfi.Definition = undefined;
    var runs: usize = 0;
    while (true) {
        for (idx, 0..) |k, i| arranged[i] = defs[k];
        try t.expectEqualSlices(u8, want, try kgfi.encode(c.a(), header, "p", "c", &arranged));
        runs += 1;
        if (!nextPermutation(&idx)) break;
    }
    try t.expectEqual(@as(usize, 720), runs);
    // and the encoder does not reorder the caller's list
    try t.expectEqualStrings("x", defs[1].name);
}

test "the set digest is the sha256 of the message { 1: { 1: id, 2: version } }" {
    var c = kit.Case.init();
    defer c.deinit();
    // printf '\x0a\x06\x0a\x01I\x12\x011' | sha256sum
    const small = try kgfi.setDigest(c.a(), "I", "1");
    const want_small = "07e850b9a16c1cdc2e07deb63e9f757c2ebf60f911d245d684d41717a71bce45";
    const hex_small = common.hex(small);
    try t.expectEqualStrings(want_small, &hex_small);
    // printf '\x0a\x19\x0a\x14buildrules-syntactic\x12\x011' | sha256sum
    const real = try kgfi.setDigest(c.a(), "buildrules-syntactic", "1");
    const hex_real = common.hex(real);
    try t.expectEqualStrings("874b4478da882959fad218297d01c84125f7a24d9c004f964ded4c19cde1af8a", &hex_real);
}

test "a failed allocation ends the encoding and the digest as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    const defs = [_]kgfi.Definition{
        .{ .symbol = "s2", .name = "n2", .line = 3, .col = 1, .end = 3 },
        .{ .symbol = "s1", .name = "n1", .line = 0, .col = 0, .end = 2 },
    };
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (kgfi.encode(failing.allocator(), header, "p", "c", &defs)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 500) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
    index = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (kgfi.setDigest(failing.allocator(), "I", "1")) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}
