//! The folder record reader: a record reads to its mode and children, a child is found by name, and every bytes that are not the canonical
//! form of a record are refused with the fault the format names.
const std = @import("std");
const t = std.testing;
const tstr = @import("tstr.zig");
const kit = @import("kit_test.zig");

/// Reads `bytes` as a record and drops it.
fn parse(bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    _ = try tstr.parse(arena.allocator(), bytes);
}

/// `prefix` with `count` children made of `body`.
fn withBody(a: std.mem.Allocator, count: u64, body: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "TSTR\x01\x01\xed");
    try kit.uvarint(a, &out, count);
    try out.appendSlice(a, body);
    return out.items;
}

test "tstr: a record reads to its mode and its children, and a child is found by name and only by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try kit.record(a, 0o1777, &.{
        kit.file("a.txt", 0o4755, "abc"),
        kit.dir("bin", kit.fill(7)),
        kit.link("lib", "bin"),
    });
    const r = try tstr.parse(a, bytes);
    try t.expectEqual(@as(tstr.Mode, 0o1777), r.mode);
    try t.expectEqual(@as(usize, 3), r.children.len);
    const f = r.child("a.txt").?.file;
    try t.expectEqual(@as(tstr.Mode, 0o4755), f.mode);
    try t.expectEqual(@as(u64, 3), f.size);
    try t.expectEqual(tstr.digestOf("abc"), f.sha256);
    try t.expectEqual(kit.fill(7), r.child("bin").?.dir.digest);
    try t.expectEqualStrings("bin", r.child("lib").?.symlink.target);
    for ([_][]const u8{ "", "a", "a.txt0", "bim", "bio", "lia", "lic", "zzz" }) |absent| try t.expect(r.child(absent) == null);
}

test "tstr: an empty record and sizes that need several varint bytes read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const empty = try tstr.parse(a, try kit.record(a, 0o755, &.{}));
    try t.expectEqual(@as(usize, 0), empty.children.len);
    for ([_]u64{ 0, 127, 128, 300, 1 << 35, std.math.maxInt(u64) }) |size| {
        const bytes = try kit.record(a, 0o644, &.{.{ .file = .{ .name = "f", .mode = 0o644, .size = size, .sha256 = kit.fill(1) } }});
        try t.expectEqual(size, (try tstr.parse(a, bytes)).children[0].file.size);
    }
}

test "tstr: the key of a record is trees/ and the lowercase hex of its digest" {
    try t.expectEqualStrings("trees/" ++ "ab" ** 32, &tstr.keyOf([_]u8{0xab} ** 32));
}

test "tstr: bytes that are not the canonical form of a record are refused with the fault the format names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sha = "\x00" ** 32;
    const Case = struct { bytes: []const u8, want: tstr.ParseError };
    const cases = [_]Case{
        .{ .bytes = "", .want = error.Truncated },
        .{ .bytes = "TSTX\x01\x01\xed\x00", .want = error.BadMagic },
        .{ .bytes = "TSTR\x02\x01\xed\x00", .want = error.UnsupportedVersion },
        .{ .bytes = "TSTR\x01", .want = error.Truncated },
        .{ .bytes = "TSTR\x01\x01", .want = error.Truncated },
        .{ .bytes = "TSTR\x01\x10\x00\x00", .want = error.ModeTooLarge },
        .{ .bytes = "TSTR\x01\x01\xed", .want = error.Truncated },
        .{ .bytes = "TSTR\x01\x01\xed\x00\x00", .want = error.TrailingBytes },
        // A count of 0 written in two bytes, and one with a last byte of zero.
        .{ .bytes = "TSTR\x01\x01\xed\x80\x00", .want = error.NonMinimalVarint },
        // Ten bytes whose last holds more than the 64th bit.
        .{ .bytes = "TSTR\x01\x01\xed" ++ "\xff" ** 9 ++ "\x02", .want = error.VarintOverflow },
        .{ .bytes = try withBody(a, 1, "\x04\x01a"), .want = error.UnknownKind },
        .{ .bytes = try withBody(a, 1, "\x01\x01\xff\x01\xa4\x00" ++ sha), .want = error.NotUtf8 },
        .{ .bytes = try withBody(a, 1, "\x03\x01a\x01\xff"), .want = error.NotUtf8 },
        .{ .bytes = try withBody(a, 1, "\x01"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x80"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x05a"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x01a\x01\xa4"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x01a\x01\xa4\x80\x00" ++ sha), .want = error.NonMinimalVarint },
        .{ .bytes = try withBody(a, 1, "\x03\x01a"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x01a\x01"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x01\x01a\x10\x00\x00" ++ sha), .want = error.ModeTooLarge },
        .{ .bytes = try withBody(a, 1, "\x01\x01a\x01\xa4\x00" ++ "\x00" ** 31), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x02\x01a" ++ "\x00" ** 31), .want = error.Truncated },
        .{ .bytes = try withBody(a, 2, "\x03\x01a\x01b"), .want = error.Truncated },
        .{ .bytes = try withBody(a, 1, "\x02\x00" ++ sha), .want = error.UnsupportedName },
        .{ .bytes = try withBody(a, 1, "\x02\x01." ++ sha), .want = error.UnsupportedName },
        .{ .bytes = try withBody(a, 1, "\x02\x02.." ++ sha), .want = error.UnsupportedName },
        .{ .bytes = try withBody(a, 1, "\x02\x03a/b" ++ sha), .want = error.UnsupportedName },
        .{ .bytes = try withBody(a, 1, "\x02\x03a\x00b" ++ sha), .want = error.UnsupportedName },
        .{ .bytes = try withBody(a, 2, "\x03\x01b\x01x\x03\x01a\x01x"), .want = error.Unsorted },
        .{ .bytes = try withBody(a, 2, "\x03\x01a\x01x\x03\x01a\x01y"), .want = error.Unsorted },
    };
    for (cases, 0..) |c, i| {
        parse(c.bytes) catch |e| {
            if (e != c.want) std.debug.print("case {d}: {s}, want {s}\n", .{ i, @errorName(e), @errorName(c.want) });
            try t.expectEqual(c.want, e);
            continue;
        };
        std.debug.print("case {d} read, want {s}\n", .{ i, @errorName(c.want) });
        return error.TestUnexpectedResult;
    }
}

test "tstr: a name is valid unless empty, . or .., or with a / or a NUL" {
    for ([_][]const u8{ "a", "...", ".a", "a.", "\xc3\xa9" }) |ok| try t.expect(tstr.isValidName(ok));
    for ([_][]const u8{ "", ".", "..", "a/b", "/", "a\x00" }) |bad| try t.expect(!tstr.isValidName(bad));
}

test "tstr: a parse that runs out of memory says so" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try kit.record(arena.allocator(), 0o755, &.{kit.link("a", "b")});
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, tstr.parse(failing.allocator(), bytes));
}

test "tstr: encode writes the bytes of the record writer for every kind of child, and they read back to the record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const children = [_]tstr.Child{
        .{ .file = .{ .name = "a.txt", .mode = 0o4755, .size = 300, .sha256 = kit.fill(1) } },
        .{ .dir = .{ .name = "bin", .digest = kit.fill(7) } },
        .{ .symlink = .{ .name = "lib", .target = "bin/" ++ "x" ** 200 } },
    };
    var fault: tstr.Fault = .{};
    const bytes = try tstr.encode(a, .{ .mode = 0o1777, .children = &children }, &fault);
    try t.expectEqualSlices(u8, try kit.record(a, 0o1777, &.{
        .{ .file = .{ .name = "a.txt", .mode = 0o4755, .size = 300, .sha256 = kit.fill(1) } },
        kit.dir("bin", kit.fill(7)),
        kit.link("lib", "bin/" ++ "x" ** 200),
    }), bytes);
    const back = try tstr.parse(a, bytes);
    try t.expectEqual(@as(tstr.Mode, 0o1777), back.mode);
    try t.expectEqualDeep(@as([]const tstr.Child, &children), back.children);
    try t.expectEqualSlices(u8, try kit.record(a, 0o700, &.{}), try tstr.encode(a, .{ .mode = 0o700, .children = &.{} }, &fault));
}

test "tstr: encode refuses a bad name, a name or target that is not UTF-8, and children out of order, naming the child" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok: tstr.Child = .{ .dir = .{ .name = "a", .digest = kit.fill(1) } };
    const Case = struct { kids: []const tstr.Child, err: tstr.EncodeError, at: usize };
    const cases = [_]Case{
        .{ .kids = &.{ ok, .{ .dir = .{ .name = "..", .digest = kit.fill(1) } } }, .err = error.UnsupportedName, .at = 1 },
        .{ .kids = &.{.{ .dir = .{ .name = "", .digest = kit.fill(1) } }}, .err = error.UnsupportedName, .at = 0 },
        .{ .kids = &.{.{ .file = .{ .name = "x/y", .mode = 0o644, .size = 0, .sha256 = kit.fill(0) } }}, .err = error.UnsupportedName, .at = 0 },
        .{ .kids = &.{ ok, .{ .symlink = .{ .name = "b\xff", .target = "a" } } }, .err = error.NotUtf8, .at = 1 },
        .{ .kids = &.{ ok, .{ .symlink = .{ .name = "b", .target = "\xc3" } } }, .err = error.NotUtf8, .at = 1 },
        .{ .kids = &.{ ok, ok }, .err = error.Unsorted, .at = 1 },
        .{ .kids = &.{ .{ .dir = .{ .name = "b", .digest = kit.fill(1) } }, ok }, .err = error.Unsorted, .at = 1 },
    };
    for (cases) |c| {
        var fault: tstr.Fault = .{};
        try t.expectError(c.err, tstr.encode(a, .{ .mode = 0o755, .children = c.kids }, &fault));
        try t.expectEqual(c.at, fault.at);
    }
}

test "tstr: encode gives up with OutOfMemory at each allocation and frees what it made" {
    const children = [_]tstr.Child{
        .{ .file = .{ .name = "a", .mode = 0o644, .size = 1, .sha256 = kit.fill(1) } },
        .{ .symlink = .{ .name = "b", .target = "a" ** 300 } },
    };
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = index });
        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(failing.allocator(), .{ .mode = 0o755, .children = &children }, &fault) catch |e| {
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        t.allocator.free(bytes);
        try t.expect(!failing.has_induced_failure);
        break;
    }
}
