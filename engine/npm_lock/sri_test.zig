//! `sri.parse` on integrities of each shape: the pin it picks, the SHA-1 alone, two hashes of one algorithm, and each malformed item.

const std = @import("std");
const sri = @import("sri.zig");
const t = std.testing;

const a512 = "sha512-H0D8ktokFpR1CXnubPWC8tXX0o4YM13gWrxU0FYOD1MChgxlK/CNVgJSql50IQVG82n7u86MEs/HlXsmUv6adQ==";
const a384 = "sha384-VKWbnyKwuAiA2EJ+VIt8I6vYc0huHwNdzpzWl+hRdQM8qojm1XvDXvrgta/TFF8x";
const a256 = "sha256-ypeBEsobvcr6wjGzmiPcTaeG7/gUfE5yuYB3ha/uSLs=";
const b256 = "sha256-PiPoFgA5WUoziU9lZOGxNIu9egCI1CxKy3PurtWcAJ0=";
const a1 = "sha1-hvfkN/qlp/zhXR3cuerq6jd2Z7g=";

fn parse(arena: *std.heap.ArenaAllocator, integrity: []const u8) !sri.Parsed {
    return sri.parse(arena.allocator(), integrity);
}

test "the pin is the strongest hash, with its digest decoded and its item as written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const p = (try parse(&arena, "\t" ++ a256 ++ "\n" ++ a512 ++ "\r\n" ++ a1 ++ " ")).pin;
    try t.expectEqual(sri.Algo.sha512, p.algo);
    try t.expectEqualStrings(a512, p.text);
    var want: [64]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash("a", &want, .{});
    try t.expectEqualSlices(u8, &want, p.digest);
    try t.expectEqual(sri.Algo.sha384, (try parse(&arena, a384 ++ " " ++ a256)).pin.algo);
    try t.expectEqual(sri.Algo.sha256, (try parse(&arena, a256)).pin.algo);
    // The same hash twice is one hash.
    try t.expectEqualStrings(a256, (try parse(&arena, a256 ++ " " ++ a256)).pin.text);
}

test "a SHA-1 alone, or beside items of other algorithms, is sha1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqual(sri.Parsed.sha1, try parse(&arena, a1));
    try t.expectEqual(sri.Parsed.sha1, try parse(&arena, "md5-x " ++ a1));
    // The body of a SHA-1 is not read.
    try t.expectEqual(sri.Parsed.sha1, try parse(&arena, "sha1-"));
}

test "two different hashes of one algorithm" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqual(sri.Parsed{ .two = .sha256 }, try parse(&arena, a256 ++ " " ++ b256));
}

test "malformed: empty, an item with no dash, no item of a pin's algorithm or SHA-1, and base64 that is not one hash" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "",
        "   ",
        "sha512",
        "md5-1B2M2Y8AsgTpgAmY7PhCfg==",
        "sha512-",
        a256 ++ "AAAA", // four characters too many: 36 bytes, the padding in the middle
        a256[0 .. a256.len - 1], // its padding cut
        "sha256-!peBEsobvcr6wjGzmiPcTaeG7/gUfE5yuYB3ha/uSLs=", // a character outside base64
        "sha256-ypeBEsobvcr6wjGzmiPcTaeG7/gUfE5yuYB3ha/uSLt=", // bits after the hash that are not zero
        a512 ++ " sha384-short",
    }) |text| {
        errdefer std.debug.print("integrity: {s}\n", .{text});
        try t.expectEqual(sri.Parsed.malformed, try parse(&arena, text));
    }
}

test "each algorithm's digest length" {
    try t.expectEqual(@as(usize, 32), sri.Algo.sha256.digestLength());
    try t.expectEqual(@as(usize, 48), sri.Algo.sha384.digestLength());
    try t.expectEqual(@as(usize, 64), sri.Algo.sha512.digestLength());
}

test "pins are equal by algorithm and digest, not by text" {
    const p: sri.Pin = .{ .algo = .sha256, .digest = "x" ** 32, .text = "one" };
    try t.expect(p.eql(.{ .algo = .sha256, .digest = "x" ** 32, .text = "two" }));
    try t.expect(!p.eql(.{ .algo = .sha256, .digest = "y" ** 32, .text = "one" }));
    try t.expect(!p.eql(.{ .algo = .sha512, .digest = "x" ** 32, .text = "one" }));
}

test "a failed allocation fails the parse" {
    try t.expectError(error.OutOfMemory, sri.parse(t.failing_allocator, a256));
    var buf: [40]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buf);
    try t.expectError(error.OutOfMemory, sri.parse(fixed.allocator(), a256));
}
