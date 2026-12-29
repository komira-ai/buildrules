//! The test result record (test_record.zig): its bytes held to golden text written by hand from the form, a round trip of every status and
//! end, the agreement of a status with its end, and every refusal of `decode` and `encode`.
const std = @import("std");
const tst = @import("test_record.zig");
const ac = @import("store").ac_record;
const t = std.testing;

const empty_hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

fn key(b: u8) tst.Digest {
    return @splat(b);
}

fn hexOf(a: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    const out = try a.alloc(u8, 2 * bytes.len);
    for (bytes, 0..) |b, i| _ = std.fmt.bufPrint(out[2 * i ..][0..2], "{x:0>2}", .{b}) catch unreachable;
    return out;
}

fn bytesOf(a: std.mem.Allocator, hex: []const u8) ![]u8 {
    const out = try a.alloc(u8, hex.len / 2);
    _ = try std.fmt.hexToBytes(out, hex);
    return out;
}

const pass: tst.Record = .{ .key = key(0x11), .status = .pass, .end = .{ .exited = 0 }, .duration_us = 40, .stdout = ac.Blob.empty, .stderr = ac.Blob.empty };

/// The bytes of `pass` and of a test killed by signal 9 after 300 µs, written from the form in test_record.zig's file comment.
const pass_hex = "545354" ++ "01" ++ "11" ** 32 ++ "01" ++ "0100" ++ "28" ++ "00" ++ empty_hex ++ "00" ++ empty_hex;
const killed_hex = "545354" ++ "01" ++ "22" ** 32 ++ "02" ++ "0209" ++ "ac02" ++ "00" ++ empty_hex ++ "00" ++ empty_hex;

test "test record: the bytes of a pass and of a test killed by a signal are the golden ones, and read back (defect: a format changed in place)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(pass_hex, try hexOf(a, try tst.encode(a, pass)));
    const killed: tst.Record = .{ .key = key(0x22), .status = .fail, .end = .{ .signaled = 9 }, .duration_us = 300, .stdout = ac.Blob.empty, .stderr = ac.Blob.empty };
    try t.expectEqualStrings(killed_hex, try hexOf(a, try tst.encode(a, killed)));
    try t.expectEqualDeep(pass, try tst.decode(try bytesOf(a, pass_hex)));
    try t.expectEqualDeep(killed, try tst.decode(try bytesOf(a, killed_hex)));
}

test "test record: every status and end reads back as written, the log's blobs with it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const log: ac.Blob = .{ .size = 300, .sha256 = key(0x33) };
    const cases = [_]struct { tst.Status, tst.End }{
        .{ .pass, .{ .exited = 0 } },
        .{ .skip, .{ .exited = tst.skip_code } },
        .{ .fail, .{ .exited = 1 } },
        .{ .fail, .{ .exited = 255 } },
        .{ .fail, .{ .signaled = 15 } },
        .{ .timeout, .timed_out },
    };
    for (cases) |c| {
        const r: tst.Record = .{ .key = key(0x44), .status = c[0], .end = c[1], .duration_us = std.math.maxInt(u64), .stdout = log, .stderr = ac.Blob.empty };
        try t.expectEqual(c[0], c[1].status());
        try t.expectEqualDeep(r, try tst.decode(try tst.encode(a, r)));
    }
}

test "test record: a status that does not agree with how the command ended is refused both ways (defect: a failed run recorded as a pass)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const wrong = [_]struct { tst.Status, tst.End }{
        .{ .pass, .{ .exited = 1 } },
        .{ .pass, .{ .signaled = 9 } },
        .{ .pass, .timed_out },
        .{ .skip, .{ .exited = 0 } },
        .{ .fail, .{ .exited = 0 } },
        .{ .fail, .timed_out },
        .{ .timeout, .{ .exited = 1 } },
    };
    for (wrong) |c| {
        var r = pass;
        r.status = c[0];
        r.end = c[1];
        try t.expectError(error.NotCanonical, tst.encode(a, r));
    }
    // A pass that says it was killed: the status byte of `killed_hex` made 1.
    const bytes = try bytesOf(a, killed_hex);
    bytes[36] = 1;
    try t.expectError(error.Disagrees, tst.decode(bytes));
}

test "test record: a blob of size 0 whose digest is not that of nothing is refused both ways" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for (0..2) |which| {
        var r = pass;
        if (which == 0) r.stdout = .{ .size = 0, .sha256 = key(1) } else r.stderr = .{ .size = 0, .sha256 = key(1) };
        try t.expectError(error.NotCanonical, tst.encode(a, r));
    }
    const bytes = try bytesOf(a, pass_hex);
    bytes[bytes.len - 1] ^= 1;
    try t.expectError(error.NotEmptyDigest, tst.decode(bytes));
}

test "test record: bytes that are not a record are refused by name" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const good = try bytesOf(a, pass_hex);
    const Case = struct { at: usize, byte: u8, err: anyerror };
    const cases = [_]Case{
        .{ .at = 0, .byte = 'A', .err = error.BadMagic },
        .{ .at = 3, .byte = 2, .err = error.UnsupportedVersion },
        .{ .at = 36, .byte = 0, .err = error.UnknownValue },
        .{ .at = 36, .byte = 5, .err = error.UnknownValue },
        .{ .at = 37, .byte = 0, .err = error.UnknownValue },
        .{ .at = 37, .byte = 4, .err = error.UnknownValue },
    };
    for (cases) |c| {
        const b = try a.dupe(u8, good);
        b[c.at] = c.byte;
        try t.expectError(c.err, tst.decode(b));
    }
    // A timeout whose code is not 0.
    const late = try a.dupe(u8, good);
    late[36] = 3;
    late[37] = 3;
    late[38] = 1;
    try t.expectError(error.UnknownValue, tst.decode(late));
    // A timeout written in its form reads back.
    late[38] = 0;
    try t.expectEqual(tst.End.timed_out, (try tst.decode(late)).end);
    // Every cut of the bytes is truncated; a byte after them is trailing.
    for (0..good.len) |n| try t.expectError(error.Truncated, tst.decode(good[0..n]));
    try t.expectError(error.TrailingBytes, tst.decode(try std.mem.concat(a, u8, &.{ good, "\x00" })));
    // A duration in a longer form than its shortest.
    const long = try std.mem.concat(a, u8, &.{ good[0..39], "\xa8\x00", good[40..] });
    try t.expectError(error.NonMinimalVarint, tst.decode(long));
}

test "test record: an allocation that fails while a record is written is out of memory" {
    var buf: [4]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    try t.expectError(error.OutOfMemory, tst.encode(fba.allocator(), pass));
}
