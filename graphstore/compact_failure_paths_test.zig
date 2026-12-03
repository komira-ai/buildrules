//! compaction_errors_propagate: every failure of a compaction reaches the caller as itself and leaks nothing. A store that fails the k-th call
//! of a whole compaction, for each k, gives `error.InjectedStoreFailure` and never a result object; the first k past the last call succeeds. An
//! allocator that fails at each allocation gives `error.OutOfMemory` and no leak, with and without an earlier result to read. A result object
//! that is not JSON, lacks a field or has `v` 2 is refused by name, one with extra fields is read, a store error that is not "not found" on the
//! result get is passed on, a corrupt input table fails with the table reader's error before anything is written, and an object that exists
//! already (tables, manifest, result) is success. The result object has its exact canonical bytes. `replacementTables` makes the one output the
//! base only when it holds the whole name, keeps other names in place, and drops the name when nothing is left. Red if an error is swallowed,
//! turned into another error, leaves a result object behind, leaks, or a replacement manifest puts a base before another table.
const std = @import("std");
const Allocator = std.mem.Allocator;
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const T = @import("table.zig");
const C = @import("compact.zig");
const G = @import("graph_testkit.zig");
const K = @import("compact_testkit.zig");
const t = std.testing;

const cfg = C.Config{ .level = 0, .l0_tables = 3, .table_bytes = 8 };

/// Three level-0 tables of `deps`, newest first: t3 {a, e}, t2 {b tombstone, d}, t1 {a, b, c}; trunks 1..3 list the last one, two, three.
/// Merged, the kept rows are a (t3), c, d, e; the tombstone of b has nothing below it and goes.
const Fx = struct {
    arena: std.heap.ArenaAllocator,
    tables: [3]mf.TableRef,
    early: [2]mf.Digest,
    at: mf.Digest,

    fn init(ms: *G.MemStore) !Fx {
        var f: Fx = undefined;
        f.arena = .init(t.allocator);
        errdefer f.arena.deinit();
        const a = f.arena.allocator();
        const store = ms.store();
        f.tables[2] = try K.put(a, store, 0, &.{ .{ .key = "a", .value = "\x00a1" }, .{ .key = "b", .value = "\x00b1" }, .{ .key = "c", .value = "\x00c1" } });
        f.tables[1] = try K.put(a, store, 0, &.{ .{ .key = "b", .value = &T.tombstone }, .{ .key = "d", .value = "\x00d2" } });
        f.tables[0] = try K.put(a, store, 0, &.{ .{ .key = "a", .value = "\x00a3" }, .{ .key = "e", .value = "\x00e3" } });
        f.early[0] = try K.manifest(store, 1, null, f.tables[2..]);
        f.early[1] = try K.manifest(store, 2, f.early[0], f.tables[1..]);
        f.at = try K.manifest(store, 3, f.early[1], &f.tables);
        return f;
    }

    fn deinit(f: *Fx) void {
        f.arena.deinit();
    }
};

/// The job id of `cfg` on the fixture's manifest.
fn jobOf(store: os.ObjectStore, f: *const Fx) !mf.Digest {
    var base = try mf.read(t.allocator, store, K.space, f.at);
    defer base.deinit();
    var p = (try C.plan(t.allocator, &base.manifest, cfg)).?;
    defer p.deinit(t.allocator);
    return C.jobId(t.allocator, &base.manifest, K.space, &p, cfg.table_bytes);
}

fn countPrefix(ms: *const G.MemStore, prefix: []const u8) usize {
    var n: usize = 0;
    for (ms.objects.keys()) |k| {
        if (std.mem.startsWith(u8, k, prefix)) n += 1;
    }
    return n;
}

fn runCompact(ms: *G.MemStore, f: *const Fx) anyerror!?C.Outcome {
    return C.compact(t.allocator, ms.store(), K.space, f.at, cfg, &f.early);
}

test "compaction_errors_propagate: a store failure at each call of a compaction is that error, with no result object and no leak" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    var failures: usize = 0;
    var k: usize = 1;
    while (k < 500) : (k += 1) {
        ms.calls = 0;
        ms.fail_at = k;
        const got = runCompact(&ms, &f) catch |e| {
            try t.expect(e == error.InjectedStoreFailure);
            try t.expectEqual(@as(usize, 0), countPrefix(&ms, "graph/main/compacted/"));
            failures += 1;
            continue;
        };
        try t.expect(got != null);
        try t.expect(!got.?.reused);
        break;
    }
    try t.expect(k < 500);
    // The base manifest, two retained manifests and the result get; 4 footers, 4 indexes and 4 blocks at least; 2+ outputs, the manifest and
    // the result put.
    try t.expect(failures >= 15);
    try t.expectEqual(failures + 1, k);
    try t.expectEqual(@as(usize, 1), countPrefix(&ms, "graph/main/compacted/"));
}

fn allocAttempt(gpa: Allocator, earlier_result: bool) !void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    if (earlier_result) _ = try runCompact(&ms, &f);
    const got = try C.compact(gpa, ms.store(), K.space, f.at, cfg, &f.early);
    try t.expect(got.?.reused == earlier_result);
}

/// Runs `attempt` with an allocator that fails its n-th allocation, for n = 0, 1, ... until one run succeeds. Every failed run must be an
/// out-of-memory error (the table writer's sink reports its allocation failure as `error.WriteFailed`; `run` names it) and a run that succeeds
/// must not have swallowed a failure. A leak fails the test through the backing allocator.
fn failEachAllocation(comptime attempt: anytype, args: anytype) !void {
    return failEachAllocationWith(std.math.maxInt(usize), attempt, args);
}

/// `failEachAllocation`, with every resize and remap refused from `resize_fail_index` on (0: all of them), so that a list that is turned into
/// an owned slice or grown in place has to allocate afresh, and that allocation can fail.
fn failEachAllocationWith(resize_fail_index: usize, comptime attempt: anytype, args: anytype) !void {
    var n: usize = 0;
    while (n < 20_000) : (n += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = n, .resize_fail_index = resize_fail_index });
        if (@call(.auto, attempt, .{fa.allocator()} ++ args)) |_| {
            try t.expect(!fa.has_induced_failure);
            return;
        } else |e| {
            try t.expect(fa.has_induced_failure);
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
    return error.TestUnexpectedResult;
}

test "compaction_errors_propagate: an allocation failure at any point of a compaction is an error with no leak" {
    try t.checkAllAllocationFailures(t.allocator, allocAttempt, .{false});
}

test "compaction_errors_propagate: an allocation failure while reusing an earlier result is out of memory with no leak" {
    try t.checkAllAllocationFailures(t.allocator, allocAttempt, .{true});
}

test "compaction_errors_propagate: run and the replacement of a whole name fail cleanly under allocation failure" {
    try failEachAllocation(runAttempt, .{});
}

fn runAttempt(gpa: Allocator) !void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    var base = try mf.read(gpa, ms.store(), K.space, f.at);
    defer base.deinit();
    var p = (try C.plan(gpa, &base.manifest, cfg)).?;
    defer p.deinit(gpa);
    var out = try C.run(gpa, ms.store(), &base.manifest, &p, 1 << 20);
    defer out.deinit();
    const tables = try C.replacementTables(gpa, &base.manifest, &p, out.tables);
    defer gpa.free(tables);
    try t.expectEqual(@as(usize, 1), tables.len);
}

fn badResult(f: *Fx, ms: *G.MemStore, bytes: []const u8) !void {
    var kb: [C.max_result_key_len]u8 = undefined;
    const key = try C.resultKey(&kb, K.space, try jobOf(ms.store(), f));
    try ms.set(key, bytes);
}

test "compaction_errors_propagate: a result object that is not valid is refused by name and nothing is written" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const creates = ms.creates;
    const objects = ms.objects.count();

    try badResult(&f, &ms, "this is not json");
    try t.expectError(error.BadManifest, runCompact(&ms, &f));
    try badResult(&f, &ms, "[1]");
    try t.expectError(error.BadManifest, runCompact(&ms, &f));
    try badResult(&f, &ms, "{\"v\":1}");
    try t.expectError(error.BadManifest, runCompact(&ms, &f));

    var buf: [C.result_len]u8 = undefined;
    const good = C.encodeResult(&buf, .{ .from = f.at, .job = f.at, .manifest = f.at });
    var v2: [C.result_len]u8 = buf;
    v2[good.len - 2] = '2';
    try badResult(&f, &ms, &v2);
    try t.expectError(error.UnknownVersion, runCompact(&ms, &f));
    var no_v: [C.result_len]u8 = buf;
    @memcpy(no_v[good.len - 6 ..][0..3], "\"w\"");
    try badResult(&f, &ms, &no_v);
    try t.expectError(error.BadManifest, runCompact(&ms, &f));
    var short_hex: [C.result_len]u8 = buf;
    short_hex[10] = 'Z';
    try badResult(&f, &ms, &short_hex);
    try t.expectError(error.BadManifest, runCompact(&ms, &f));
    // The job id and the manifest digest are checked as the first is: `{"from":"` is 9 bytes and a digest 64, `","job":"` is 9 and
    // `","manifest":"` is 14.
    var bad_job: [C.result_len]u8 = buf;
    bad_job[9 + 64 + 9 + 3] = 'Z';
    try badResult(&f, &ms, &bad_job);
    try t.expectError(error.BadManifest, runCompact(&ms, &f));
    var bad_manifest: [C.result_len]u8 = buf;
    bad_manifest[9 + 64 + 9 + 64 + 14 + 3] = 'Z';
    try badResult(&f, &ms, &bad_manifest);
    try t.expectError(error.BadManifest, runCompact(&ms, &f));

    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects + 1, ms.objects.count()); // the result key itself, set by the test
}

test "compaction_errors_propagate: a result with extra fields is read, and its manifest is the answer" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const job = try jobOf(ms.store(), &f);
    const answer = [_]u8{0xAB} ** 32;
    var buf: [C.result_len]u8 = undefined;
    const enc = C.encodeResult(&buf, .{ .from = f.at, .job = job, .manifest = answer });
    var extended: [C.result_len + 32]u8 = undefined;
    const bytes = mf.concat(&extended, &.{ enc[0 .. enc.len - 1], ",\"zz_future\":{\"x\":[1,2]}}" });
    try badResult(&f, &ms, bytes);
    const creates = ms.creates;
    const got = (try runCompact(&ms, &f)).?;
    try t.expect(got.reused);
    try t.expectEqualSlices(u8, &answer, &got.manifest);
    try t.expectEqualSlices(u8, &job, &got.job);
    try t.expectEqual(creates, ms.creates);
}

test "compaction_errors_propagate: objects that exist already are success, and the earlier result object is kept" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const job = try jobOf(ms.store(), &f);
    // A result of a run on another manifest: this run is not reused, and its result put finds the key taken.
    var buf: [C.result_len]u8 = undefined;
    const other = C.encodeResult(&buf, .{ .from = f.early[1], .job = job, .manifest = f.early[1] });
    try badResult(&f, &ms, other);
    var kb: [C.max_result_key_len]u8 = undefined;
    const key = try C.resultKey(&kb, K.space, job);

    const first = (try runCompact(&ms, &f)).?;
    try t.expect(!first.reused);
    try t.expect(!std.mem.eql(u8, &first.manifest, &f.early[1]));
    const objects = ms.objects.count();
    const creates = ms.creates;
    // The second run finds every output table and the manifest, and the result key, taken.
    const second = (try runCompact(&ms, &f)).?;
    try t.expect(!second.reused);
    try t.expectEqualSlices(u8, &first.manifest, &second.manifest);
    try t.expect(ms.creates > creates);
    try t.expectEqual(objects, ms.objects.count());
    const kept = try ms.store().get(t.allocator, key);
    defer t.allocator.free(kept);
    try t.expectEqualStrings(other, kept);
}

/// A store whose result gets fail with `error.AccessDenied` and which passes everything else to `inner`.
const Denying = struct {
    inner: os.ObjectStore,

    fn store(d: *Denying) os.ObjectStore {
        return .{ .ctx = d, .vtable = &vtable };
    }

    const vtable = os.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn self(ctx: *anyopaque) *Denying {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        if (std.mem.indexOf(u8, key, "/compacted/") != null) return error.AccessDenied;
        return self(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        return self(ctx).inner.get_range(key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return self(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, if_match: os.Tag) anyerror!void {
        return self(ctx).inner.put_replace(key, bytes, if_match);
    }
};

test "compaction_errors_propagate: a store error other than not-found on the result get is passed on and nothing is written" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    var d = Denying{ .inner = ms.store() };
    const creates = ms.creates;
    try t.expectError(error.AccessDenied, C.compact(t.allocator, d.store(), K.space, f.at, cfg, &f.early));
    try t.expectEqual(creates, ms.creates);
}

test "compaction_errors_propagate: a corrupt input table fails with the table reader's error and writes nothing" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const creates = ms.creates;
    const objects = ms.objects.count();

    // The oldest table replaced by zeros of its size: no footer magic.
    const zeros = try t.allocator.alloc(u8, f.tables[2].size);
    defer t.allocator.free(zeros);
    @memset(zeros, 0);
    try ms.set(f.tables[2].key, zeros);
    try t.expectError(error.BadMagic, runCompact(&ms, &f));

    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects, ms.objects.count());
    try t.expectEqual(@as(usize, 0), countPrefix(&ms, "graph/main/compacted/"));
}

test "compaction_errors_propagate: a flipped data block byte is a block checksum error" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const creates = ms.creates;
    const orig = try ms.store().get(t.allocator, f.tables[1].key);
    defer t.allocator.free(orig);
    const flipped = try t.allocator.dupe(u8, orig);
    defer t.allocator.free(flipped);
    flipped[0] ^= 0xFF;
    try ms.set(f.tables[1].key, flipped);
    try t.expectError(error.BlockCrc, runCompact(&ms, &f));
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(@as(usize, 0), countPrefix(&ms, "graph/main/compacted/"));
}

test "compaction_errors_propagate: no trigger is null and writes nothing, a bad config is refused" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const creates = ms.creates;
    const objects = ms.objects.count();
    try t.expect((try C.compact(t.allocator, ms.store(), K.space, f.at, .{ .level = 0, .l0_tables = 4 }, &.{})) == null);
    try t.expectEqual(creates, ms.creates);
    try t.expectEqual(objects, ms.objects.count());
    try t.expectError(error.BadConfig, C.compact(t.allocator, ms.store(), K.space, f.at, .{ .level = 0, .table_bytes = 0 }, &.{}));
    try t.expectError(error.BadConfig, C.compact(t.allocator, ms.store(), K.space, f.at, .{ .level = 0, .l0_tables = 0 }, &.{}));
    try t.expectEqual(creates, ms.creates);
}

test "compaction_errors_propagate: a retained manifest that is not in the store fails the command before anything is written" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    const creates = ms.creates;
    const missing = [_]u8{7} ** 32;
    try t.expectError(error.NotFound, C.compact(t.allocator, ms.store(), K.space, f.at, cfg, &.{ f.early[0], missing }));
    try t.expectEqual(creates, ms.creates);
}

test "compaction_errors_propagate: the result object has its canonical 232 bytes and reads back" {
    var buf: [C.result_len]u8 = undefined;
    const r = C.Result{ .from = [_]u8{0x01} ** 32, .job = [_]u8{0xab} ** 32, .manifest = [_]u8{0xfe} ** 32 };
    const bytes = C.encodeResult(&buf, r);
    try t.expectEqual(@as(usize, 232), bytes.len);
    const want = "{\"from\":\"" ++ "01" ** 32 ++ "\",\"job\":\"" ++ "ab" ** 32 ++ "\",\"manifest\":\"" ++ "fe" ** 32 ++ "\",\"v\":1}";
    try t.expectEqualStrings(want, bytes);
    const back = try C.decodeResult(t.allocator, bytes);
    try t.expectEqualSlices(u8, &r.from, &back.from);
    try t.expectEqualSlices(u8, &r.job, &back.job);
    try t.expectEqualSlices(u8, &r.manifest, &back.manifest);
    try t.expectError(error.BadManifest, C.decodeResult(t.allocator, "{\"from\":\"" ++ "01" ** 32 ++ "\"}"));
}

test "compaction_errors_propagate: a space that is not a name has no result key" {
    var kb: [C.max_result_key_len]u8 = undefined;
    const job = [_]u8{0} ** 32;
    try t.expectError(error.BadKey, C.resultKey(&kb, "a/b", job));
    try t.expectError(error.BadKey, C.resultKey(&kb, "", job));
    const key = try C.resultKey(&kb, "main", job);
    try t.expectEqualStrings("graph/main/compacted/" ++ "00" ** 32, key);
}

test "compaction_errors_propagate: a table size of one byte gives one output table per kept row, in key order" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    var base = try mf.read(t.allocator, ms.store(), K.space, f.at);
    defer base.deinit();
    var p = (try C.plan(t.allocator, &base.manifest, cfg)).?;
    defer p.deinit(t.allocator);

    var out = try C.run(t.allocator, ms.store(), &base.manifest, &p, 1);
    defer out.deinit();
    const keys = [_][]const u8{ "a", "c", "d", "e" };
    const values = [_][]const u8{ "\x00a3", "\x00c1", "\x00d2", "\x00e3" };
    try t.expectEqual(@as(usize, 4), out.tables.len);
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    for (out.tables, keys, values) |o, k, v| {
        try t.expectEqualStrings(k, o.first_key);
        try t.expectEqualStrings(k, o.last_key);
        try t.expectEqual(@as(u32, 1), o.level);
        try t.expectEqualStrings("deps", o.name);
        const rows = try K.entriesOf(scratch.allocator(), ms.store(), o);
        try t.expectEqual(@as(usize, 1), rows.len);
        try t.expectEqualStrings(k, rows[0].key);
        try t.expectEqualSlices(u8, v, rows[0].value);
    }

    // With a large size the same rows are one table, which is the base once it replaces every table of the name.
    var one = try C.run(t.allocator, ms.store(), &base.manifest, &p, 1 << 20);
    defer one.deinit();
    try t.expectEqual(@as(usize, 1), one.tables.len);
    const all = try C.replacementTables(t.allocator, &base.manifest, &p, one.tables);
    defer t.allocator.free(all);
    try t.expectEqual(@as(usize, 1), all.len);
    try t.expectEqual(mf.TableKind.base, all[0].kind);
    try t.expectEqualStrings("a", all[0].first_key);
    try t.expectEqualStrings("e", all[0].last_key);
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// replacementTables on manifest entries in no store

fn planOf(inputs: []usize) C.Plan {
    return .{ .name = "deps", .level = 0, .target = 1, .inputs = inputs, .below = &.{} };
}

fn manifestOf(tables: []const mf.TableRef) mf.Manifest {
    return .{ .trunk = 1, .tables = tables, .schema = &K.deps_schema };
}

fn expectTables(want: []const mf.TableRef, got: []const mf.TableRef) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got, 0..) |w, g, i| {
        errdefer std.debug.print("table {d}\n", .{i});
        try t.expectEqualSlices(u8, &w.sha256, &g.sha256);
        try t.expectEqual(w.kind, g.kind);
    }
}

fn withKind(r: mf.TableRef, kind: mf.TableKind) mf.TableRef {
    var x = r;
    x.kind = kind;
    return x;
}

test "compaction_errors_propagate: the one output is the base when every table of the name went in, and a split output is deltas" {
    const a = K.ref("deps", 0, "a", "m", 10);
    const b = K.ref("deps", 0, "c", "z", 10);
    const tables = [_]mf.TableRef{ a, b };
    const m = manifestOf(&tables);
    var inputs = [_]usize{ 0, 1 };
    const p = planOf(&inputs);
    const o = K.ref("deps", 1, "a", "z", 20);
    const one = try C.replacementTables(t.allocator, &m, &p, &.{o});
    defer t.allocator.free(one);
    try expectTables(&.{withKind(o, .base)}, one);

    const o1 = K.ref("deps", 1, "a", "m", 10);
    const o2 = K.ref("deps", 1, "n", "z", 10);
    const two = try C.replacementTables(t.allocator, &m, &p, &.{ o1, o2 });
    defer t.allocator.free(two);
    try expectTables(&.{ o1, o2 }, two);
}

test "compaction_errors_propagate: a table of the name that stays is not the base unless it is the last" {
    // Y (level 2) stays and is last: it keeps its kind (base); the output before it is a delta.
    const x = K.ref("deps", 0, "a", "m", 10);
    const y = withKind(K.ref("deps", 2, "a", "z", 90), .base);
    const o = K.ref("deps", 1, "a", "m", 10);
    const tables1 = [_]mf.TableRef{ x, y };
    var inputs = [_]usize{0};
    const m1 = manifestOf(&tables1);
    const p = planOf(&inputs);
    const got1 = try C.replacementTables(t.allocator, &m1, &p, &.{o});
    defer t.allocator.free(got1);
    try expectTables(&.{ o, y }, got1);

    // Y is a base of level 1 that sorts before the output (same first key, earlier in the manifest): it is a delta now, and so is the output,
    // which does not hold the whole name.
    const y1 = withKind(K.ref("deps", 1, "a", "c", 10), .base);
    const o2 = K.ref("deps", 1, "a", "z", 10);
    const tables2 = [_]mf.TableRef{ x, y1 };
    const m2 = manifestOf(&tables2);
    const got2 = try C.replacementTables(t.allocator, &m2, &p, &.{o2});
    defer t.allocator.free(got2);
    try expectTables(&.{ withKind(y1, .delta), withKind(o2, .delta) }, got2);

    // The same with first keys that differ: the smaller first key goes first.
    const y3 = withKind(K.ref("deps", 1, "n", "q", 10), .base);
    const o3 = K.ref("deps", 1, "a", "c", 10);
    const tables3 = [_]mf.TableRef{ x, y3 };
    const m3 = manifestOf(&tables3);
    const got3 = try C.replacementTables(t.allocator, &m3, &p, &.{o3});
    defer t.allocator.free(got3);
    try expectTables(&.{ withKind(o3, .delta), withKind(y3, .base) }, got3);
}

test "compaction_errors_propagate: other names keep their places and the group takes the place of the first table of the name" {
    const z = K.ref("targets", 0, "a", "z", 10);
    const q = K.ref("others", 0, "a", "z", 10);
    const pre = K.ref("deps", 0, "a", "b", 10);
    const x = K.ref("deps", 0, "c", "d", 10);
    const r = K.ref("deps", 2, "a", "z", 100);
    const tables = [_]mf.TableRef{ z, pre, x, r, q };
    const m = manifestOf(&tables);
    var inputs = [_]usize{2};
    const p = planOf(&inputs);
    const o = K.ref("deps", 1, "c", "d", 10);
    const got = try C.replacementTables(t.allocator, &m, &p, &.{o});
    defer t.allocator.free(got);
    try expectTables(&.{ z, pre, o, r, q }, got);
}

test "compaction_errors_propagate: an empty output removes the name's tables and leaves the others" {
    const z = K.ref("targets", 0, "a", "z", 10);
    const x = K.ref("deps", 0, "a", "m", 10);
    const y = K.ref("deps", 1, "a", "z", 10);
    const tables = [_]mf.TableRef{ z, x, y };
    const m = manifestOf(&tables);
    var inputs = [_]usize{ 1, 2 };
    const p = planOf(&inputs);
    const got = try C.replacementTables(t.allocator, &m, &p, &.{});
    defer t.allocator.free(got);
    try expectTables(&.{z}, got);
}

test "compaction_errors_propagate: a compaction whose rows are all tombstones with nothing below writes a manifest without the name's tables" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = try K.put(a, ms.store(), 0, &.{.{ .key = "a", .value = "\x00a1" }});
    const dead = try K.put(a, ms.store(), 0, &.{.{ .key = "a", .value = &T.tombstone }});
    const tables = [_]mf.TableRef{ dead, old };
    const at = try K.manifest(ms.store(), 1, null, &tables);
    const got = (try C.compact(t.allocator, ms.store(), K.space, at, .{ .level = 0, .l0_tables = 2 }, &.{})).?;
    var next = try mf.read(t.allocator, ms.store(), K.space, got.manifest);
    defer next.deinit();
    try t.expectEqual(@as(usize, 0), next.manifest.tables.len);
    // The inputs are where they were: the old manifest still reads.
    var again = try mf.read(t.allocator, ms.store(), K.space, at);
    defer again.deinit();
    try t.expectEqual(@as(usize, 2), again.manifest.tables.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Allocation failures in the parts the sweeps above reach only with the right shape of input

fn replaceAttempt(gpa: Allocator) !void {
    const z = K.ref("targets", 0, "a", "z", 10);
    const x1 = K.ref("deps", 0, "a", "b", 10);
    const x2 = K.ref("deps", 0, "c", "d", 10);
    const in = K.ref("deps", 0, "e", "f", 10);
    const r = K.ref("deps", 2, "a", "z", 100);
    const tables = [_]mf.TableRef{ z, x1, x2, in, r };
    const m = manifestOf(&tables);
    var inputs = [_]usize{3};
    const p = planOf(&inputs);
    const o = K.ref("deps", 1, "e", "f", 10);
    const got = try C.replacementTables(gpa, &m, &p, &.{o});
    defer gpa.free(got);
    // The tables that stay come first in the order of the manifest at level 0, then the output of level 1, then the table of level 2.
    try expectTables(&.{ z, x1, x2, o, r }, got);
}

test "compaction_errors_propagate: replacing some tables of a name among others fails cleanly at each allocation, and orders level 0 by the manifest" {
    try failEachAllocation(replaceAttempt, .{});
    try failEachAllocationWith(0, replaceAttempt, .{});
}

test "compaction_errors_propagate: replacing a whole name fails cleanly at each allocation when no list can be resized in place" {
    try failEachAllocationWith(0, runAttempt, .{});
}

fn specAttempt(arena: Allocator, base: *const mf.Manifest, p: *const C.Plan, f: *const Fx) !C.JobSpec {
    return C.jobSpec(arena, "/store", K.space, f.at, base, p, cfg, &f.early);
}

test "compaction_errors_propagate: a job spec under allocation failure is out of memory at each allocation, and complete when it succeeds" {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var f = try Fx.init(&ms);
    defer f.deinit();
    var base = try mf.read(t.allocator, ms.store(), K.space, f.at);
    defer base.deinit();
    var p = (try C.plan(t.allocator, &base.manifest, cfg)).?;
    defer p.deinit(t.allocator);
    var n: usize = 0;
    while (n < 20_000) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var fa = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        const spec = specAttempt(fa.allocator(), &base.manifest, &p, &f) catch |e| {
            try t.expect(fa.has_induced_failure);
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        try t.expect(!fa.has_induced_failure);
        var retains: usize = 0;
        for (spec.argv) |a| {
            if (std.mem.eql(u8, a, "--retain")) retains += 1;
        }
        try t.expectEqual(@as(usize, 2), retains);
        try t.expectEqual(@as(usize, 3), spec.inputs.len);
        try t.expectEqualStrings("/store", spec.argv[4]);
        return;
    }
    return error.TestUnexpectedResult;
}

/// Runs a merge of one table of `rows` rows with keys of `key_len` bytes into one output table per row, with each allocation failing in turn:
/// the manifest entries of the outputs are kept in an arena over the failing allocator, which fails only when the arena takes a new chunk, so
/// rows of this size put that moment on each of the allocations of an entry.
fn manyOutputs(rows: usize, key_len: usize) !void {
    var ms: G.MemStore = .{};
    defer ms.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entries = try a.alloc(T.Entry, rows);
    for (entries, 0..) |*e, i| {
        const k = try a.alloc(u8, key_len);
        @memset(k, 'x');
        _ = try std.fmt.bufPrint(k, "k{d:0>5}", .{i});
        e.* = .{ .key = k, .value = "\x00v" };
    }
    const in = try K.put(a, ms.store(), 0, entries);
    const held = [_]mf.TableRef{in};
    const m = manifestOf(&held);
    var inputs = [_]usize{0};
    const p = planOf(&inputs);
    var n: usize = 0;
    while (n < 20_000) : (n += 1) {
        var fa = t.FailingAllocator.init(t.allocator, .{ .fail_index = n });
        var out = C.run(fa.allocator(), ms.store(), &m, &p, 1) catch |e| {
            try t.expect(fa.has_induced_failure);
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer out.deinit();
        try t.expect(!fa.has_induced_failure);
        try t.expectEqual(rows, out.tables.len);
        return;
    }
    return error.TestUnexpectedResult;
}

test "compaction_errors_propagate: a merge into many output tables fails cleanly whichever allocation fails, for short and long keys" {
    const key_lens = [_]usize{ 8, 40, 150, 400, 900 };
    for (key_lens) |len| {
        try manyOutputs(48, len);
        try manyOutputs(7, len);
    }
}
