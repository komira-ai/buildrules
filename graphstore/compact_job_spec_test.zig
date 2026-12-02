//! job_spec_has_id_argv_and_input_tables: the job spec of a plan carries the scheduler id of its job id, the job id, the whole `buildrules graph
//! compact` command with every flag explicit (and one `--retain` per retained manifest), and each input table's key, SHA-256 and size in
//! manifest order, nothing more. Its strings are copies: they hold their values after the manifest, the plan's name, the space and the store
//! directory are overwritten and freed. Red if a flag, its value or its order is off, an input is missing or extra, or the spec borrows a string.
const std = @import("std");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const C = @import("compact.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};
const cfg_literal = C.Config{ .level = 0, .table = "deps", .l0_tables = 8, .level_bytes = 67108864, .level_ratio = 10, .table_bytes = 67108864 };

const keys = [_][]const u8{ "cas/l/t0", "cas/l/t1", "cas/l/t2", "cas/l/t3", "cas/l/t4", "cas/l/t5", "cas/l/t6", "cas/l/t7" };

/// Eight level-0 tables and a level-1 table that meets them go in; a second level-1 table out of their range stays.
fn originals() [10]mf.TableRef {
    var out: [10]mf.TableRef = undefined;
    for (out[0..8], 0..) |*x, i| {
        x.* = K.ref("deps", 0, "k0100", "k0200", 10 + i);
        x.key = keys[i];
    }
    out[8] = K.ref("deps", 1, "k0150", "k0300", 700);
    out[8].key = "cas/l/t8";
    out[9] = K.ref("deps", 1, "k0900", "k0999", 800);
    out[9].key = "cas/l/t9";
    return out;
}

/// Heap copies of every string of a manifest, so they can be overwritten.
const Clobberable = struct {
    bufs: std.ArrayList([]u8) = .empty,

    fn dupe(c: *Clobberable, s: []const u8) ![]const u8 {
        const b = try t.allocator.dupe(u8, s);
        errdefer t.allocator.free(b);
        try c.bufs.append(t.allocator, b);
        return b;
    }

    /// Overwrites every copy, then frees it.
    fn destroy(c: *Clobberable) void {
        for (c.bufs.items) |b| {
            @memset(b, 'Z');
            t.allocator.free(b);
        }
        c.bufs.deinit(t.allocator);
    }
};

fn hex(d: mf.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

const at = digestOf("manifest at");
const retained = [_]mf.Digest{ digestOf("retained one"), digestOf("retained two") };

fn digestOf(comptime s: []const u8) mf.Digest {
    @setEvalBranchQuota(100_000);
    return os.tagOf(s);
}

fn expectArgv(a: std.mem.Allocator, got: []const []const u8, retains: []const mf.Digest) !void {
    var want: std.ArrayList([]const u8) = .empty;
    try want.appendSlice(a, &.{ "buildrules", "graph", "compact", "--store", "/store/dir", "--space", "main", "--at", &hex(at), "--level", "0", "--table", "deps" });
    try want.appendSlice(a, &.{ "--l0-tables", "8", "--level-bytes", "67108864", "--level-ratio", "10", "--table-bytes", "67108864" });
    for (retains) |d| try want.appendSlice(a, &.{ "--retain", try a.dupe(u8, &hex(d)) });
    try t.expectEqual(want.items.len, got.len);
    for (want.items, got) |w, g| try t.expectEqualStrings(w, g);
}

test "job_spec_has_id_argv_and_input_tables: the id, the job, the whole argv and the input tables, and the strings are copies" {
    const orig = originals();
    var c = Clobberable{};
    var tables: [10]mf.TableRef = orig;
    for (&tables) |*x| {
        x.name = try c.dupe(x.name);
        x.key = try c.dupe(x.key);
        x.first_key = try c.dupe(x.first_key);
        x.last_key = try c.dupe(x.last_key);
    }
    const m = mf.Manifest{ .trunk = 3, .tables = &tables, .schema = &schema };
    const name_buf = try c.dupe("deps");
    const space_buf = try c.dupe("main");
    const store_buf = try c.dupe("/store/dir");
    var cfg = cfg_literal;
    cfg.table = name_buf;
    var p = (try C.plan(t.allocator, &m, cfg)).?;
    defer p.deinit(t.allocator);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 }, p.inputs);

    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const spec = try C.jobSpec(arena.allocator(), store_buf, space_buf, at, &m, &p, cfg, &retained);
    const job = try C.jobId(t.allocator, &m, "main", &p, cfg.table_bytes);

    // Everything the spec borrowed would now read 'Z'.
    c.destroy();

    try t.expectEqualSlices(u8, &job, &spec.job);
    try t.expectEqualSlices(u8, &C.schedulerId(job), &spec.id);
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    try expectArgv(scratch.allocator(), spec.argv, &retained);

    try t.expectEqual(@as(usize, 9), spec.inputs.len);
    for (spec.inputs, orig[0..9], 0..) |got, want, i| {
        try t.expectEqualStrings(want.key, got.key);
        try t.expectEqualSlices(u8, &want.sha256, &got.sha256);
        try t.expectEqual(want.size, got.size);
        try t.expectEqual(if (i < 8) 10 + i else 700, got.size);
    }
}

test "job_spec_has_id_argv_and_input_tables: a spec with no retained manifest has no --retain" {
    const tables = originals();
    const m = mf.Manifest{ .trunk = 3, .tables = &tables, .schema = &schema };
    var p = (try C.plan(t.allocator, &m, cfg_literal)).?;
    defer p.deinit(t.allocator);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const spec = try C.jobSpec(arena.allocator(), "/store/dir", "main", at, &m, &p, cfg_literal, &.{});
    try expectArgv(arena.allocator(), spec.argv, &.{});
    try t.expectEqual(@as(usize, 21), spec.argv.len);
    try t.expectEqual(@as(usize, 9), spec.inputs.len);
}

fn specified(gpa: std.mem.Allocator, m: *const mf.Manifest, p: *const C.Plan) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    _ = try C.jobSpec(arena.allocator(), "/store/dir", "main", at, m, p, cfg_literal, &retained);
}

test "job_spec_has_id_argv_and_input_tables: the allocation failures of jobSpec are returned with nothing leaked" {
    const tables = originals();
    const m = mf.Manifest{ .trunk = 3, .tables = &tables, .schema = &schema };
    var p = (try C.plan(t.allocator, &m, cfg_literal)).?;
    defer p.deinit(t.allocator);
    try t.checkAllAllocationFailures(t.allocator, specified, .{ &m, &p });
}
