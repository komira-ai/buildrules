//! The target result record (tr_record.zig): its bytes written and read back, every class of a failed call by its name, each form `decode`
//! refuses, each record `encode` refuses, and the digest a dependent's key takes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const ac = @import("ac_record.zig");
const tr = @import("tr_record.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Record = tr.Record;

/// Records of many shapes: empty lists and full ones, each kind of output, each operation of a call and each thing it can see, each kind
/// of read, an engine version empty and not.
const records = [_]Record{
    .{ .key = kit.fill(1), .providers = ac.Blob.empty, .outputs = &.{}, .actions = &.{}, .tests = &.{}, .validity = .{ .package = &.{}, .reads = &.{} }, .engine = "" },
    .{
        .key = kit.fill(2),
        .providers = .{ .size = std.math.maxInt(u64), .sha256 = kit.fill(3) },
        .outputs = &.{
            .{ .path = "a", .what = .{ .file = .{ .mode = 0o7777, .blob = .{ .size = 1, .sha256 = kit.fill(4) } } } },
            .{ .path = "a/b", .what = .{ .directory = kit.fill(5) } },
            .{ .path = "c", .what = .{ .symlink = "" } },
        },
        .actions = &.{ kit.fill(0), kit.fill(6), kit.fill(0xff) },
        .tests = &.{ kit.fill(7), kit.fill(8) },
        .validity = .{
            .package = &.{
                .{ .op = .read, .path = "", .seen = .{ .digest = kit.fill(9) } },
                .{ .op = .list, .path = "p", .seen = .unknown },
                .{ .op = .stat, .path = "p/q", .seen = .{ .failed = .symlink } },
                .{ .op = .digest, .path = "p/q", .seen = .{ .digest = kit.fill(10) } },
                .{ .op = .read, .path = "p", .seen = .{ .failed = .unreadable } },
            },
            .reads = &.{
                .{ .path = "z", .seen = .{ .other = kit.fill(11) } },
                .{ .path = "a", .seen = .{ .failed = .not_directory } },
                .{ .path = "a", .seen = .{ .file = kit.fill(12) } },
            },
        },
        .engine = "buildrules 1.0.0",
    },
};

test "tr record: each record encodes to bytes that decode to it, and encodes again to the same bytes" {
    for (records) |r| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try tr.encode(a, r);
        const back = try tr.decode(a, bytes);
        try t.expectEqualDeep(r, back);
        try t.expectEqualSlices(u8, bytes, try tr.encode(a, back));
    }
}

test "tr record: every class of engine/tree is kept by its name, in a call and in a read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (std.enums.values(tree.Class)) |c| {
        const r: Record = .{
            .key = kit.fill(1),
            .providers = ac.Blob.empty,
            .outputs = &.{},
            .actions = &.{},
            .tests = &.{},
            .validity = .{ .package = &.{.{ .op = .stat, .path = "x", .seen = .{ .failed = c } }}, .reads = &.{.{ .path = "x", .seen = .{ .failed = c } }} },
            .engine = "",
        };
        const bytes = try tr.encode(a, r);
        // The class's name is in the bytes, so a reader of version 1 reads it whatever its number in the enum.
        try t.expect(std.mem.indexOf(u8, bytes, @tagName(c)) != null);
        try t.expectEqualDeep(r, try tr.decode(a, bytes));
    }
}

test "tr record: the digest of a record is the SHA-256 of its bytes" {
    var d: tr.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash("TRR", &d, .{});
    try t.expectEqualSlices(u8, &d, &tr.digestOf("TRR"));
}

const empty_blob = "\x00" ++ ac.empty_sha256;

/// The parts of a record's bytes after its key, each its count or length and its bytes; by default each empty.
const Parts = struct {
    providers: []const u8 = empty_blob,
    outputs: []const u8 = "\x00",
    actions: []const u8 = "\x00",
    tests: []const u8 = "\x00",
    calls: []const u8 = "\x00",
    reads: []const u8 = "\x00",
    engine: []const u8 = "\x00",
};

/// The bytes of a record whose key is 32 bytes of 0xaa, with `p`.
fn raw(comptime p: Parts) []const u8 {
    return "TRR\x01" ++ "\xaa" ** 32 ++ p.providers ++ p.outputs ++ p.actions ++ p.tests ++ p.calls ++ p.reads ++ p.engine;
}

const Refused = struct { bytes: []const u8, err: tr.DecodeError };

test "tr record: bytes that are not the canonical form of a record are refused, each by what is wrong" {
    const d1 = "\x01" ** 32;
    const d2 = "\x02" ** 32;
    const ok = comptime raw(.{});
    const cases = [_]Refused{
        .{ .bytes = "TRX\x01", .err = error.BadMagic },
        .{ .bytes = "TR", .err = error.Truncated },
        .{ .bytes = "TRR\x02", .err = error.UnsupportedVersion },
        .{ .bytes = "TRR\x01" ++ "\xaa" ** 31, .err = error.Truncated },
        .{ .bytes = ok[0 .. ok.len - 1], .err = error.Truncated },
        .{ .bytes = ok ++ "\x00", .err = error.TrailingBytes },
        .{ .bytes = raw(.{ .engine = "\x80\x00" }), .err = error.NonMinimalVarint },
        .{ .bytes = raw(.{ .engine = "\xff\xff\xff\xff\xff\xff\xff\xff\xff\x02" }), .err = error.VarintOverflow },
        // A count of calls larger than the bytes left: refused before anything is made for them.
        .{ .bytes = raw(.{ .calls = "\xff\x01" }), .err = error.Truncated },
        .{ .bytes = raw(.{ .actions = "\x02" ++ d1 }), .err = error.Truncated },
        // An output's kind, a call's operation, what a call saw and what a read saw outside their values; a class that is not one.
        .{ .bytes = raw(.{ .outputs = "\x01\x01x\x04" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .calls = "\x01\x00\x00\x02" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .calls = "\x01\x05\x00\x02" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .calls = "\x01\x01\x00\x04" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .calls = "\x01\x01\x00\x03\x04nope" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .reads = "\x01\x00\x00" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .reads = "\x01\x00\x05" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .reads = "\x01\x00\x04\x00" }), .err = error.UnknownValue },
        .{ .bytes = raw(.{ .outputs = "\x01\x01x\x01\x10\x00" ++ empty_blob }), .err = error.ModeTooLarge },
        // The rules of the form.
        .{ .bytes = raw(.{ .providers = "\x00" ++ d1 }), .err = error.NotEmptyDigest },
        .{ .bytes = raw(.{ .outputs = "\x01\x01x\x01\x01\xa4\x00" ++ d1 }), .err = error.NotEmptyDigest },
        .{ .bytes = raw(.{ .outputs = "\x01\x00\x03\x00" }), .err = error.BadPath },
        .{ .bytes = raw(.{ .outputs = "\x01\x04../x\x03\x00" }), .err = error.BadPath },
        .{ .bytes = raw(.{ .outputs = "\x02\x01b\x03\x00\x01a\x03\x00" }), .err = error.Unsorted },
        .{ .bytes = raw(.{ .outputs = "\x02\x01a\x03\x00\x01a\x03\x00" }), .err = error.Unsorted },
        .{ .bytes = raw(.{ .actions = "\x02" ++ d1 ++ d1 }), .err = error.Unsorted },
        .{ .bytes = raw(.{ .tests = "\x02" ++ d2 ++ d1 }), .err = error.Unsorted },
    };
    for (cases, 0..) |c, i| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        t.expectError(c.err, tr.decode(arena.allocator(), c.bytes)) catch |e| {
            std.debug.print("case {d}\n", .{i});
            return e;
        };
    }
}

test "tr record: every proper prefix of a record's bytes is refused as Truncated, wherever it ends" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // records[1] holds a field of each kind, so its prefixes end inside each: the key, a blob, an output of each kind, a digest list, a
    // call and a read of each kind (a digest, a class's name), the engine's version.
    for (records) |r| {
        const bytes = try tr.encode(a, r);
        for (0..bytes.len) |n| {
            t.expectError(error.Truncated, tr.decode(a, bytes[0..n])) catch |e| {
                std.debug.print("prefix of {d} bytes\n", .{n});
                return e;
            };
        }
    }
}

test "tr record: the same lists in order decode, so the refusals above are of their order alone" {
    const d1 = "\x01" ** 32;
    const d2 = "\x02" ** 32;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try tr.decode(arena.allocator(), raw(.{
        .outputs = "\x02\x01a\x03\x00\x01b\x03\x00",
        .actions = "\x02" ++ d1 ++ d2,
        .tests = "\x02" ++ d1 ++ d2,
    }));
    try t.expectEqual(2, r.outputs.len);
    try t.expectEqual(2, r.actions.len);
    try t.expectEqual(2, r.tests.len);
}

test "tr record: encode refuses a record out of the form, so every record it writes reads back" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = records[0];
    var r = base;
    r.actions = &.{ kit.fill(2), kit.fill(1) };
    try t.expectError(error.NotCanonical, tr.encode(a, r));
    r = base;
    r.tests = &.{ kit.fill(1), kit.fill(1) };
    try t.expectError(error.NotCanonical, tr.encode(a, r));
    r = base;
    r.providers = .{ .size = 0, .sha256 = kit.fill(1) };
    try t.expectError(error.NotCanonical, tr.encode(a, r));
    r = base;
    r.outputs = &.{.{ .path = "/abs", .what = .{ .symlink = "x" } }};
    try t.expectError(error.NotCanonical, tr.encode(a, r));
}

test "tr record: every allocation failing in turn gives OutOfMemory, for encode and decode" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try tr.encode(arena.allocator(), records[1]);
    try kit.everyAllocationFails(struct {
        bytes: []const u8,
        pub fn run(c: @This(), x: Allocator) !void {
            _ = try tr.decode(x, c.bytes);
        }
    }{ .bytes = bytes });
    try kit.everyAllocationFails(struct {
        pub fn run(_: @This(), x: Allocator) !void {
            _ = try tr.encode(x, records[1]);
        }
    }{});
}
