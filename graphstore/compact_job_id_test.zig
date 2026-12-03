//! job_id_is_digest_of_input_list: the job id of a compaction is the SHA-256 of its canonical text, so the same input list, level, table size,
//! space and tables below give the same id (twice, and from two equal manifests built separately), and a reordered or extended input list, another
//! target level, table size, space or set of tables below gives another. The text of a small fixed plan equals a pinned literal; the scheduler id
//! is `gc-` and the first 60 hex digits of the job id: 63 bytes of letters, digits, `.`, `_` and `-`. Red if the id leaves out or reorders one
//! of the facts it names, or the scheduler id is longer than 63 bytes or takes a byte outside its alphabet.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const C = @import("compact.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};
const cfg = C.Config{ .level = 0, .l0_tables = 3 };
const table_bytes: u64 = 4096;

fn baseTables() [5]mf.TableRef {
    return .{
        K.ref("deps", 0, "k0010", "k0020", 10),
        K.ref("deps", 0, "k0030", "k0040", 11),
        K.ref("deps", 0, "k0050", "k0060", 12),
        K.ref("deps", 1, "k0015", "k0035", 100), // meets the level-0 range: goes in
        K.ref("deps", 2, "k0000", "k0999", 1000), // below the target: decides tombstones
    };
}

fn manifestOf(tables: []const mf.TableRef) mf.Manifest {
    return .{ .trunk = 4, .tables = tables, .schema = &schema };
}

fn idOf(tables: []const mf.TableRef, space: []const u8, tb: u64) !mf.Digest {
    const m = manifestOf(tables);
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    return C.jobId(t.allocator, &m, space, &p, tb);
}

test "job_id_is_digest_of_input_list: the same inputs give the same id, from one manifest twice and from two built separately" {
    const a = baseTables();
    const b = baseTables();
    const first = try idOf(&a, "main", table_bytes);
    try t.expectEqualSlices(u8, &first, &(try idOf(&a, "main", table_bytes)));
    try t.expectEqualSlices(u8, &first, &(try idOf(&b, "main", table_bytes)));
}

test "job_id_is_digest_of_input_list: reordering the input tables changes the id" {
    var a = baseTables();
    const before = try idOf(&a, "main", table_bytes);
    std.mem.swap(mf.TableRef, &a[0], &a[1]);
    try t.expect(!std.mem.eql(u8, &before, &(try idOf(&a, "main", table_bytes))));
}

test "job_id_is_digest_of_input_list: adding an input table changes the id" {
    const a = baseTables();
    const before = try idOf(&a, "main", table_bytes);
    var more: [6]mf.TableRef = undefined;
    more[0] = K.ref("deps", 0, "k0070", "k0080", 13);
    @memcpy(more[1..], &a);
    try t.expect(!std.mem.eql(u8, &before, &(try idOf(&more, "main", table_bytes))));
}

test "job_id_is_digest_of_input_list: the table size and the space change the id" {
    const a = baseTables();
    const id = try idOf(&a, "main", table_bytes);
    try t.expect(!std.mem.eql(u8, &id, &(try idOf(&a, "main", table_bytes + 1))));
    try t.expect(!std.mem.eql(u8, &id, &(try idOf(&a, "other", table_bytes))));
}

test "job_id_is_digest_of_input_list: the table name changes the id, so two names whose tables have the same bytes are two jobs" {
    const a = baseTables();
    const m = manifestOf(&a);
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    const id = try C.jobId(t.allocator, &m, "main", &p, table_bytes);
    var other = p;
    other.name = "edges";
    try t.expect(!std.mem.eql(u8, &id, &(try C.jobId(t.allocator, &m, "main", &other, table_bytes))));
}

test "job_id_is_digest_of_input_list: the target level and the set of tables below change the id" {
    const a = baseTables();
    const m = manifestOf(&a);
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, p.inputs);
    try t.expectEqualSlices(usize, &.{4}, p.below);
    const id = try C.jobId(t.allocator, &m, "main", &p, table_bytes);

    // The same inputs and tables below, another target level.
    var deeper = p;
    deeper.target = p.target + 1;
    try t.expect(!std.mem.eql(u8, &id, &(try C.jobId(t.allocator, &m, "main", &deeper, table_bytes))));

    // The same inputs, no table below, and another table below.
    var none = p;
    none.below = &.{};
    const id_none = try C.jobId(t.allocator, &m, "main", &none, table_bytes);
    try t.expect(!std.mem.eql(u8, &id, &id_none));
    var one = [_]usize{3};
    var other = p;
    other.below = &one;
    const id_other = try C.jobId(t.allocator, &m, "main", &other, table_bytes);
    try t.expect(!std.mem.eql(u8, &id, &id_other));
    try t.expect(!std.mem.eql(u8, &id_none, &id_other));

    // A table below is not an input: the same table listed as an input gives another text.
    var five = [_]usize{ 0, 1, 2, 3, 4 };
    var as_input = p;
    as_input.inputs = &five;
    as_input.below = &.{};
    try t.expect(!std.mem.eql(u8, &id, &(try C.jobId(t.allocator, &m, "main", &as_input, table_bytes))));
}

fn hex(d: mf.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

test "job_id_is_digest_of_input_list: the text of a small plan is pinned, and the id is its SHA-256" {
    const a = baseTables();
    const m = manifestOf(&a);
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    const text = try C.jobText(t.allocator, &m, "main", &p, table_bytes);
    defer t.allocator.free(text);

    const want = try std.fmt.allocPrint(t.allocator, "kgcompact 1\nspace main\ntable deps\nlevel 1\ntable_bytes 4096\nin {s}\nin {s}\nin {s}\nin {s}\nbelow {s}\n", .{
        hex(a[0].sha256), hex(a[1].sha256), hex(a[2].sha256), hex(a[3].sha256), hex(a[4].sha256),
    });
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, text);

    const id = try C.jobId(t.allocator, &m, "main", &p, table_bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(text, &digest, .{});
    try t.expectEqualSlices(u8, &digest, &id);
}

test "job_id_is_digest_of_input_list: the scheduler id is gc- and 60 hex digits, 63 bytes of the allowed alphabet" {
    const a = baseTables();
    const id = try idOf(&a, "main", table_bytes);
    var ramp: mf.Digest = undefined;
    for (&ramp, 0..) |*b, i| b.* = @intCast(i * 8 + 3);
    const all_ones: mf.Digest = @splat(0xff);
    for ([_]mf.Digest{ id, ramp, all_ones, @splat(0) }) |job| {
        const sid = C.schedulerId(job);
        try t.expectEqual(@as(usize, 63), sid.len);
        try t.expectEqual(@as(usize, 63), C.scheduler_id_len);
        try t.expectEqualStrings("gc-", sid[0..3]);
        const h = hex(job);
        try t.expectEqualStrings(h[0..60], sid[3..]);
        for (sid) |c| try t.expect(std.ascii.isAlphanumeric(c) or c == '.' or c == '_' or c == '-');
    }
}

fn textAndId(gpa: std.mem.Allocator, m: *const mf.Manifest, p: *const C.Plan) !void {
    const text = try C.jobText(gpa, m, "main", p, table_bytes);
    gpa.free(text);
    _ = try C.jobId(gpa, m, "main", p, table_bytes);
}

test "job_id_is_digest_of_input_list: the allocation failures of jobText and jobId are returned with nothing leaked" {
    const a = baseTables();
    const m = manifestOf(&a);
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    try t.checkAllAllocationFailures(t.allocator, textAndId, .{ &m, &p });
}
