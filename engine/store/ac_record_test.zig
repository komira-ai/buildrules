//! The action cache record (ac_record.zig): its bytes written and read back, each form `decode` refuses, a record read under the
//! wrong key, and the objects a record needs that a store does not hold (`blobs_missing`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ac = @import("ac_record.zig");
const action_key = @import("key").action_key;
const kit = @import("kit_test.zig");
const tstr = @import("tstr.zig");
const t = std.testing;
const Record = ac.Record;
const Blob = ac.Blob;

fn sha(bytes: []const u8) ac.Digest {
    var d: ac.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

fn blobOf(bytes: []const u8) Blob {
    return .{ .size = bytes.len, .sha256 = sha(bytes) };
}

/// Records of every shape: no outputs and many, each kind of output, the exit codes at the ends of 32 bits, blobs of size 0 and
/// not, durations of one byte and of ten. Made at compile time, so their blobs of size above 0 have digests written out, not hashed.
const records = [_]Record{
    .{ .key = kit.fill(1), .outputs = &.{}, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 },
    .{ .key = kit.fill(2), .outputs = &.{
        .{ .path = "out/a", .what = .{ .file = .{ .mode = 0o7777, .blob = .{ .size = 3, .sha256 = kit.fill(0xab) } } } },
        .{ .path = "out/a.d", .what = .{ .directory = kit.fill(3) } },
        .{ .path = "out/b/c", .what = .{ .symlink = "../a" } },
        .{ .path = "out/e", .what = .{ .symlink = "" } },
    }, .exit_code = std.math.minInt(i32), .stdout = .{ .size = 1, .sha256 = kit.fill(0x0f) }, .stderr = .{ .size = 1, .sha256 = kit.fill(0x0e) }, .duration_us = std.math.maxInt(u64) },
    .{ .key = kit.fill(4), .outputs = &.{.{ .path = "x", .what = .{ .file = .{ .mode = 0, .blob = Blob.empty } } }}, .exit_code = std.math.maxInt(i32), .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 1 << 40 },
};

test "ac record: the SHA-256 of nothing is the digest of every blob of size 0" {
    try t.expectEqualSlices(u8, &sha(""), &ac.empty_sha256);
}

test "ac record: each record encodes to bytes that decode to it, and encodes again to the same bytes" {
    for (records) |r| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try ac.encode(a, r);
        const back = try ac.decode(a, bytes);
        try t.expectEqualDeep(r, back);
        try t.expectEqualSlices(u8, bytes, try ac.encode(a, back));
    }
}

/// The bytes of a record whose key is 32 bytes of 0xaa, with `outputs` (their count and bytes), the exit code `exit` (its varint),
/// stdout and stderr of size 0, and a duration of 0.
fn raw(comptime outputs: []const u8, comptime exit: []const u8) []const u8 {
    const empty = "\x00" ++ ac.empty_sha256;
    return "ACR\x01" ++ "\xaa" ** 32 ++ outputs ++ exit ++ empty ++ empty ++ "\x00";
}

test "ac record: bytes that are not the canonical form of a record are refused, each by what is wrong" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { bytes: []const u8, want: ac.DecodeError };
    const ok = comptime raw("\x00", "\x00");
    _ = try ac.decode(a, ok);
    const cases = [_]Case{
        .{ .bytes = "XCR\x01" ++ ok[4..], .want = error.BadMagic },
        .{ .bytes = "ACR\x02" ++ ok[4..], .want = error.UnsupportedVersion },
        .{ .bytes = ok ++ "\x00", .want = error.TrailingBytes },
        .{ .bytes = raw("\x80\x00", "\x00"), .want = error.NonMinimalVarint },
        .{ .bytes = raw("\x00", "\xff\xff\xff\xff\xff\xff\xff\xff\xff\x02"), .want = error.VarintOverflow },
        // 2^31: the zigzag of 2^31, one past the largest exit code; the zigzag of -2^31 - 1 is one more.
        .{ .bytes = raw("\x00", "\x80\x80\x80\x80\x10"), .want = error.VarintOverflow },
        .{ .bytes = raw("\x00", "\x81\x80\x80\x80\x10"), .want = error.VarintOverflow },
        .{ .bytes = raw("\x01\x01a\x04", "\x00"), .want = error.UnknownValue },
        .{ .bytes = raw("\x01\x01a\x01\x10\x00\x00" ++ ac.empty_sha256, "\x00"), .want = error.ModeTooLarge },
        .{ .bytes = raw("\x01\x00\x03\x00", "\x00"), .want = error.BadPath },
        .{ .bytes = raw("\x01\x02/a\x03\x00", "\x00"), .want = error.BadPath },
        .{ .bytes = raw("\x01\x04a//b\x03\x00", "\x00"), .want = error.BadPath },
        .{ .bytes = raw("\x01\x03a/.\x03\x00", "\x00"), .want = error.BadPath },
        .{ .bytes = raw("\x01\x04../a\x03\x00", "\x00"), .want = error.BadPath },
        .{ .bytes = raw("\x02\x01b\x03\x00\x01a\x03\x00", "\x00"), .want = error.Unsorted },
        .{ .bytes = raw("\x02\x01a\x03\x00\x01a\x03\x00", "\x00"), .want = error.Unsorted },
        .{ .bytes = raw("\x01\x01a\x01\x01\xa4\x00" ++ "\x11" ** 32, "\x00"), .want = error.NotEmptyDigest },
        .{ .bytes = ok[0 .. ok.len - 1 - 66] ++ "\x00" ++ "\x11" ** 32 ++ "\x00" ++ ac.empty_sha256 ++ "\x00", .want = error.NotEmptyDigest },
        // A count of outputs larger than the bytes left: refused before anything is made for them.
        .{ .bytes = raw("\xff\xff\x03", "\x00"), .want = error.Truncated },
    };
    for (cases, 0..) |c, i| {
        t.expectError(c.want, ac.decode(a, c.bytes)) catch |e| {
            std.debug.print("case {d}\n", .{i});
            return e;
        };
    }
}

test "ac record: a record cut short anywhere is refused as truncated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (records) |r| {
        const bytes = try ac.encode(a, r);
        for (0..bytes.len) |n| try t.expectError(error.Truncated, ac.decode(a, bytes[0..n]));
    }
}

test "ac record: encode refuses a record that is not in the form, so every record it writes reads back" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sym = struct {
        fn out(p: []const u8) ac.Output {
            return .{ .path = p, .what = .{ .symlink = "t" } };
        }
    }.out;
    const bad = [_]Record{
        .{ .key = kit.fill(1), .outputs = &.{ sym("b"), sym("a") }, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 },
        .{ .key = kit.fill(1), .outputs = &.{ sym("a"), sym("a") }, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 },
        .{ .key = kit.fill(1), .outputs = &.{sym("/a")}, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 },
        .{ .key = kit.fill(1), .outputs = &.{.{ .path = "a", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = 0, .sha256 = kit.fill(1) } } } }}, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 },
        .{ .key = kit.fill(1), .outputs = &.{}, .exit_code = 0, .stdout = Blob.empty, .stderr = .{ .size = 0, .sha256 = kit.fill(1) }, .duration_us = 0 },
    };
    for (bad) |r| try t.expectError(error.NotCanonical, ac.encode(a, r));
}

/// A store holding the record `r` under the object of the key `under`.
fn holding(a: Allocator, m: *kit.MemStore, r: Record, under: action_key.Key) !void {
    const p = under.path();
    try m.store().put_create_only(&p, try ac.encode(a, r));
}

test "ac record: a record whose key field does not match the object it is read from is refused (defect: a record stored under a wrong key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const right: action_key.Key = .{ .digest = records[1].key };
    const wrong: action_key.Key = .{ .digest = kit.fill(9) };
    try holding(a, &m, records[1], right);
    try holding(a, &m, records[1], wrong);

    try t.expectEqualDeep(records[1], (try ac.load(a, m.store(), right)).?);
    try t.expectError(error.KeyMismatch, ac.load(a, m.store(), wrong));
    // No record: the action has not run.
    try t.expect(try ac.load(a, m.store(), .{ .digest = kit.fill(8) }) == null);
    try t.expectEqualStrings("ac/" ++ "02" ** 32, m.gets.items[0]);
}

test "ac record: load refuses bytes that are not a record, and gives the store's own error unchanged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const k: action_key.Key = .{ .digest = kit.fill(5) };
    const p = k.path();
    try m.store().put_create_only(&p, "ACR\x01");
    try t.expectError(error.Truncated, ac.load(a, m.store(), k));
    m.fail = error.ConnectionResetByPeer;
    try t.expectError(error.ConnectionResetByPeer, ac.load(a, m.store(), k));
}

/// Stores `bytes` under `cas/l/<their sha256>`.
fn putBlob(m: *kit.MemStore, bytes: []const u8) !void {
    const key = try std.fmt.allocPrint(m.a, "cas/l/{s}", .{std.fmt.bytesToHex(sha(bytes), .lower)});
    try m.store().put_create_only(key, bytes);
}

fn casKey(a: Allocator, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "cas/l/{s}", .{std.fmt.bytesToHex(sha(bytes), .lower)});
}

fn treeKey(a: Allocator, d: ac.Digest) ![]const u8 {
    return a.dupe(u8, &tstr.keyOf(d));
}

fn expectMissing(want: []const ac.Missing, got: []const ac.Missing) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqual(w.need, g.need);
        try t.expectEqualStrings(w.path, g.path);
        try t.expectEqualStrings(w.key, g.key);
    }
}

test "ac record: a missing output blob in a record is reported by blobs_missing (defect: a record that answers with bytes the store lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    try putBlob(&m, "kept");
    try putBlob(&m, "out");
    const r: Record = .{
        .key = kit.fill(1),
        .outputs = &.{
            .{ .path = "out/a", .what = .{ .file = .{ .mode = 0o644, .blob = blobOf("kept") } } },
            .{ .path = "out/b", .what = .{ .file = .{ .mode = 0o644, .blob = blobOf("lost") } } },
            .{ .path = "out/c", .what = .{ .file = .{ .mode = 0o644, .blob = Blob.empty } } },
            .{ .path = "out/d", .what = .{ .symlink = "a" } },
        },
        .exit_code = 0,
        .stdout = blobOf("out"),
        .stderr = blobOf("err"),
        .duration_us = 7,
    };
    try expectMissing(&.{
        .{ .need = .file, .path = "out/b", .key = try casKey(a, "lost") },
        .{ .need = .stderr, .path = "", .key = try casKey(a, "err") },
    }, try ac.blobs_missing(a, m.store(), r));
    // A blob is read at its last byte only, and one of size 0 is not read.
    try t.expectEqual(4, m.ranges.items.len);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}@3+1", .{try casKey(a, "kept")}), m.ranges.items[0]);
    try t.expectEqual(0, m.gets.items.len);

    // Every blob there: nothing missing.
    try putBlob(&m, "lost");
    try putBlob(&m, "err");
    try expectMissing(&.{}, try ac.blobs_missing(a, m.store(), r));
}

test "ac record: blobs_missing names an object shorter than its blob's size as missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    try m.store().put_create_only(try casKey(a, "whole"), "who");
    const r: Record = .{ .key = kit.fill(1), .outputs = &.{}, .exit_code = 0, .stdout = blobOf("whole"), .stderr = Blob.empty, .duration_us = 0 };
    try expectMissing(&.{.{ .need = .stdout, .path = "", .key = try casKey(a, "whole") }}, try ac.blobs_missing(a, m.store(), r));
}

test "ac record: blobs_missing reads a directory output's folder records, each once, and names a missing record or file below it by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    try putBlob(&m, "here");
    // out/d: here (held), gone (not held), empty (size 0), link, shared/ (a record held, with gone2 not held), lost/ (no record).
    const shared = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("gone2", 0o644, "gone2")}));
    const lost = kit.fill(0x42);
    const root = try m.putRecord(try kit.record(a, 0o755, &.{
        kit.file("empty", 0o644, ""),
        kit.file("gone", 0o644, "gone"),
        kit.file("here", 0o755, "here"),
        kit.link("link", "here"),
        kit.dir("lost", lost),
        kit.dir("shared", shared),
    }));
    // out/e: the same directory as out/d/shared, read once.
    const r: Record = .{
        .key = kit.fill(1),
        .outputs = &.{
            .{ .path = "out/d", .what = .{ .directory = root } },
            .{ .path = "out/e", .what = .{ .directory = shared } },
        },
        .exit_code = 0,
        .stdout = Blob.empty,
        .stderr = Blob.empty,
        .duration_us = 0,
    };
    try expectMissing(&.{
        .{ .need = .file, .path = "out/d/gone", .key = try casKey(a, "gone") },
        .{ .need = .tree, .path = "out/d/lost", .key = try treeKey(a, lost) },
        .{ .need = .file, .path = "out/d/shared/gone2", .key = try casKey(a, "gone2") },
    }, try ac.blobs_missing(a, m.store(), r));
    const reads = try m.sortedGets();
    try t.expectEqual(3, reads.len);

    // The directory's own record missing: named, and nothing below it.
    const gone_root = kit.fill(0x43);
    const r2: Record = .{ .key = kit.fill(1), .outputs = &.{.{ .path = "out/x", .what = .{ .directory = gone_root } }}, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 };
    try expectMissing(&.{.{ .need = .tree, .path = "out/x", .key = try treeKey(a, gone_root) }}, try ac.blobs_missing(a, m.store(), r2));
}

test "ac record: blobs_missing refuses a folder record whose bytes have another digest, or are not a record, and gives the store's errors unchanged" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const claimed = kit.fill(0x50);
    try m.store().put_create_only(&tstr.keyOf(claimed), try kit.record(a, 0o755, &.{}));
    const not_record = try m.putRecord("not a record");
    const one = struct {
        fn of(d: ac.Digest) Record {
            return .{ .key = kit.fill(1), .outputs = &.{.{ .path = "out/d", .what = .{ .directory = d } }}, .exit_code = 0, .stdout = Blob.empty, .stderr = Blob.empty, .duration_us = 0 };
        }
    }.of;
    try t.expectError(error.TreeWrongDigest, ac.blobs_missing(a, m.store(), one(claimed)));
    try t.expectError(error.BadMagic, ac.blobs_missing(a, m.store(), one(not_record)));

    m.fail = error.ConnectionResetByPeer;
    try t.expectError(error.ConnectionResetByPeer, ac.blobs_missing(a, m.store(), one(kit.fill(0x51))));
    const blob: Record = .{ .key = kit.fill(1), .outputs = &.{}, .exit_code = 0, .stdout = blobOf("x"), .stderr = Blob.empty, .duration_us = 0 };
    try t.expectError(error.ConnectionResetByPeer, ac.blobs_missing(a, m.store(), blob));
}

test "ac record: every allocation failing in turn gives OutOfMemory, for decode and for blobs_missing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const sub = try m.putRecord(try kit.record(a, 0o755, &.{kit.file("f", 0o644, "f")}));
    const root = try m.putRecord(try kit.record(a, 0o755, &.{ kit.file("g", 0o644, "g"), kit.dir("s", sub) }));
    const r: Record = .{ .key = kit.fill(1), .outputs = &.{
        .{ .path = "out/d", .what = .{ .directory = root } },
        .{ .path = "out/f", .what = .{ .file = .{ .mode = 0o644, .blob = blobOf("h") } } },
    }, .exit_code = 0, .stdout = blobOf("o"), .stderr = Blob.empty, .duration_us = 0 };
    const bytes = try ac.encode(a, r);
    try kit.everyAllocationFails(struct {
        bytes: []const u8,
        pub fn run(c: @This(), x: Allocator) !void {
            _ = try ac.decode(x, c.bytes);
        }
    }{ .bytes = bytes });
    try kit.everyAllocationFails(struct {
        m: *kit.MemStore,
        r: Record,
        pub fn run(c: @This(), x: Allocator) !void {
            const missing = try ac.blobs_missing(x, c.m.store(), c.r);
            try t.expectEqual(4, missing.len);
        }
    }{ .m = &m, .r = r });
    try kit.everyAllocationFails(struct {
        r: Record,
        pub fn run(c: @This(), x: Allocator) !void {
            _ = try ac.encode(x, c.r);
        }
    }{ .r = r });
}
