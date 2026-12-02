//! Leveled compaction of the graph of a space (docs/compaction.md): the tables of one level of one table name are merged into the next level,
//! and a new manifest for the same trunk names the merged tables in their place.
//!
//! `plan` (pure) says whether a level's trigger is met and which tables go in: every level-0 table once there are `l0_tables` of them, or,
//! for a level L of 1 and up whose tables hold more than `level_bytes * level_ratio^L` bytes, its first table; with them, the tables of the
//! next level whose key range meets theirs. `run` merges those tables (`MergeIterator`, newest first, one data block per input in memory) into
//! output tables of about `table_bytes` of keys and values each, written create-only at their content address. `compact` does it all for a
//! manifest: plan, job id, the result object of an earlier run, the merge, the replacement manifest and the result object.
//!
//! What a merge drops: an older value of a key a newer input holds (the merge returns the newest only), and a tombstone no table of the name
//! below the target level can need (none of them holds the key in its range). Every other row is kept, tombstones included. Nothing is
//! deleted or rewritten: the input tables stay where they are, so every manifest that lists them, a retained one or the one being compacted,
//! reads as it did. The output is a function of the inputs: the same tables, level, table size and tables below give the same bytes.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const table = @import("table.zig");

/// The version of this compactor: part of every job id, so a compactor that writes other bytes for the same inputs has other ids.
pub const compactor_version: u32 = 1;

pub const mib: u64 = 1 << 20;

/// The triggers and the output size. The defaults are the document's defaults, not fixed by the design: every one is a flag of
/// `buildrules graph compact`.
pub const Config = struct {
    /// The level to compact; the target is the next one.
    level: u32,
    /// The table name to compact; null: the first name of the schema whose `level` meets its trigger.
    table: ?[]const u8 = null,
    /// Level 0 is compacted once it holds this many tables or more.
    l0_tables: u32 = 8,
    /// Level L (1 and up) is compacted once its tables hold more than `level_bytes * level_ratio^L` bytes.
    level_bytes: u64 = 64 * mib,
    level_ratio: u64 = 10,
    /// An output table is closed once its keys and values reach this many bytes.
    table_bytes: u64 = 64 * mib,
};

/// What `plan` refuses, by name. `BadConfig`: a trigger or size of 0, or a level with no level below it. `UnknownTable`: `Config.table` names
/// a table the schema does not list. `LevelOrder`: the tables of a name are not in level order, newest first (a level after a deeper one), or
/// two tables of one level of 1 and up meet or are not in ascending key order.
pub const PlanError = error{ BadConfig, UnknownTable, LevelOrder };

/// One compaction: the tables of `name` that go in (indexes into the manifest's tables, in its order, newest first), the level they go to,
/// and the tables of `name` below that level whose key range meets theirs (they decide which tombstones may go).
pub const Plan = struct {
    /// Borrowed from the manifest.
    name: []const u8,
    level: u32,
    target: u32,
    inputs: []usize,
    below: []usize,

    pub fn deinit(p: *Plan, gpa: Allocator) void {
        gpa.free(p.inputs);
        gpa.free(p.below);
    }
};

/// The byte limit of level `level` (1 and up): `level_bytes * level_ratio^level`, saturating.
pub fn levelLimit(cfg: Config, level: u32) u64 {
    var limit = cfg.level_bytes;
    var i: u32 = 0;
    while (i < level and limit != std.math.maxInt(u64)) : (i += 1) limit = std.math.mul(u64, limit, cfg.level_ratio) catch std.math.maxInt(u64);
    return limit;
}

/// The compaction `cfg` asks for at manifest `m`, or null when no trigger is met. Pure: it reads the manifest only.
pub fn plan(gpa: Allocator, m: *const mf.Manifest, cfg: Config) (Allocator.Error || PlanError)!?Plan {
    const bad = [_]bool{ cfg.l0_tables == 0, cfg.level_bytes == 0, cfg.level_ratio == 0, cfg.table_bytes == 0, cfg.level == std.math.maxInt(u32) };
    if (std.mem.indexOfScalar(bool, &bad, true) != null) return error.BadConfig;
    if (cfg.table) |name| {
        if (mf.schemaVersion(m, name) == null) return error.UnknownTable;
        return planName(gpa, m, name, cfg);
    }
    for (m.schema) |s| {
        if (try planName(gpa, m, s.table, cfg)) |p| return p;
    }
    return null;
}

/// A closed key range `[lo, hi]`.
const Range = struct {
    lo: []const u8,
    hi: []const u8,

    fn of(t: mf.TableRef) Range {
        return .{ .lo = t.first_key, .hi = t.last_key };
    }

    fn meets(r: Range, t: mf.TableRef) bool {
        return !std.mem.lessThan(u8, t.last_key, r.lo) and !std.mem.lessThan(u8, r.hi, t.first_key);
    }

    fn widen(r: *?Range, t: mf.TableRef) void {
        const cur = r.* orelse {
            r.* = of(t);
            return;
        };
        r.* = .{
            .lo = if (std.mem.lessThan(u8, t.first_key, cur.lo)) t.first_key else cur.lo,
            .hi = if (std.mem.lessThan(u8, cur.hi, t.last_key)) t.last_key else cur.hi,
        };
    }
};

/// Refuses tables of `name` out of level order (see `LevelOrder`).
fn checkLevels(m: *const mf.Manifest, name: []const u8) PlanError!void {
    var prev: ?mf.TableRef = null;
    for (m.tables) |t| {
        if (!std.mem.eql(u8, t.name, name)) continue;
        if (prev) |p| {
            if (t.level < p.level) return error.LevelOrder;
            if (t.level == p.level and t.level > 0 and !std.mem.lessThan(u8, p.last_key, t.first_key)) return error.LevelOrder;
        }
        prev = t;
    }
}

fn planName(gpa: Allocator, m: *const mf.Manifest, name: []const u8, cfg: Config) (Allocator.Error || PlanError)!?Plan {
    try checkLevels(m, name);
    var count: usize = 0;
    var bytes: u64 = 0;
    var first: usize = 0;
    for (m.tables, 0..) |t, i| {
        if (!std.mem.eql(u8, t.name, name) or t.level != cfg.level) continue;
        if (count == 0) first = i;
        count += 1;
        bytes +|= t.size;
    }
    // Both triggers need a table: l0_tables and the limit are at least 1.
    const met = if (cfg.level == 0) count >= cfg.l0_tables else bytes > levelLimit(cfg, cfg.level);
    if (!met) return null;
    const target = cfg.level + 1;
    // The source tables (every level-0 table, or the first table of the level, its smallest keys) and their range.
    var src: ?Range = null;
    for (m.tables, 0..) |t, i| {
        if (isSource(t, i, name, cfg.level, first)) Range.widen(&src, t);
    }
    var inputs: std.ArrayList(usize) = .empty;
    errdefer inputs.deinit(gpa);
    var all: ?Range = null;
    for (m.tables, 0..) |t, i| {
        const next_level = std.mem.eql(u8, t.name, name) and t.level == target and src.?.meets(t);
        if (!isSource(t, i, name, cfg.level, first) and !next_level) continue;
        try inputs.append(gpa, i);
        Range.widen(&all, t);
    }
    var below: std.ArrayList(usize) = .empty;
    errdefer below.deinit(gpa);
    for (m.tables, 0..) |t, i| {
        if (std.mem.eql(u8, t.name, name) and t.level > target and all.?.meets(t)) try below.append(gpa, i);
    }
    const in = try inputs.toOwnedSlice(gpa);
    errdefer gpa.free(in);
    return .{ .name = name, .level = cfg.level, .target = target, .inputs = in, .below = try below.toOwnedSlice(gpa) };
}

fn isSource(t: mf.TableRef, i: usize, name: []const u8, level: u32, first: usize) bool {
    if (!std.mem.eql(u8, t.name, name) or t.level != level) return false;
    return level == 0 or i == first;
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Job identity

/// The canonical text a job id is the SHA-256 of: the compactor version, the space, the table name, the target level, the output table size, then the input
/// tables' SHA-256s in manifest order and the SHA-256s of the tables below that decide which tombstones go, one per line.
pub fn jobText(gpa: Allocator, m: *const mf.Manifest, space: []const u8, p: *const Plan, table_bytes: u64) Allocator.Error![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try emit(&aw.writer, "kgcompact {d}\nspace {s}\ntable {s}\nlevel {d}\ntable_bytes {d}\n", .{ compactor_version, space, p.name, p.target, table_bytes });
    for (p.inputs) |i| try emit(&aw.writer, "in {x}\n", .{m.tables[i].sha256[0..]});
    for (p.below) |i| try emit(&aw.writer, "below {x}\n", .{m.tables[i].sha256[0..]});
    return aw.toOwnedSlice();
}

fn emit(w: *std.Io.Writer, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
    w.print(fmt, args) catch return error.OutOfMemory;
}

/// The job id: the SHA-256 of `jobText`. Two requests for the same compaction have the same id, so a scheduler that keys jobs by it runs one.
pub fn jobId(gpa: Allocator, m: *const mf.Manifest, space: []const u8, p: *const Plan, table_bytes: u64) Allocator.Error!mf.Digest {
    const text = try jobText(gpa, m, space, p, table_bytes);
    defer gpa.free(text);
    return os.tagOf(text);
}

/// The longest job id a job scheduler takes (1 to 63 bytes of letters, digits, `.`, `_` and `-`): a hex SHA-256 is 64 digits, one too many.
pub const scheduler_id_len = 63;

/// The id a job is submitted under: `gc-` and the first 60 hex digits of its job id.
pub fn schedulerId(job: mf.Digest) [scheduler_id_len]u8 {
    var out: [scheduler_id_len]u8 = undefined;
    const hex = std.fmt.bytesToHex(job, .lower);
    @memcpy(out[0..3], "gc-");
    @memcpy(out[3..], hex[0 .. scheduler_id_len - 3]);
    return out;
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The merge

/// The `RangeReader` of one input table: ranges of its object.
const Source = struct {
    store: os.ObjectStore,
    key: []const u8,

    fn read(ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void {
        const s: *const Source = @ptrCast(@alignCast(ctx));
        return s.store.get_range(s.key, offset, out);
    }
};

/// The output tables of a merge, in key order, with the arena that holds their strings.
pub const Output = struct {
    arena: std.heap.ArenaAllocator,
    tables: []mf.TableRef,

    pub fn deinit(o: *Output) void {
        o.arena.deinit();
    }
};

/// Writes the merged entries as tables of about `table_bytes` of keys and values each. One table is in memory at a time: its bytes are
/// hashed to name it, then written create-only (a key that exists holds these bytes already).
const Splitter = struct {
    gpa: Allocator,
    arena: Allocator,
    store: os.ObjectStore,
    name: []const u8,
    level: u32,
    table_bytes: u64,
    refs: std.ArrayList(mf.TableRef) = .empty,
    aw: ?std.Io.Writer.Allocating = null,
    w: table.TableWriter = undefined,
    first: std.ArrayList(u8) = .empty,
    last: std.ArrayList(u8) = .empty,
    held: u64 = 0,

    fn deinit(s: *Splitter) void {
        s.close();
        s.first.deinit(s.gpa);
        s.last.deinit(s.gpa);
    }

    fn close(s: *Splitter) void {
        if (s.aw) |*aw| {
            s.w.deinit();
            aw.deinit();
            s.aw = null;
        }
    }

    fn add(s: *Splitter, key: []const u8, value: []const u8) anyerror!void {
        if (s.aw == null) {
            s.aw = std.Io.Writer.Allocating.init(s.gpa);
            s.w = table.TableWriter.init(s.gpa, &s.aw.?.writer, .{});
            s.first.clearRetainingCapacity();
            try s.first.appendSlice(s.gpa, key);
        }
        s.w.add(key, value) catch |e| return oom(e);
        s.last.clearRetainingCapacity();
        try s.last.appendSlice(s.gpa, key);
        s.held += key.len + value.len;
        if (s.held >= s.table_bytes) try s.cut();
    }

    /// The table writer's sink is memory, so its only failure, `error.WriteFailed`, is a failed allocation: named as one.
    fn oom(e: anyerror) anyerror {
        return if (e == error.WriteFailed) error.OutOfMemory else e;
    }

    /// Closes the table being written, if any: finishes it, writes it and records its manifest entry.
    fn cut(s: *Splitter) anyerror!void {
        if (s.aw == null) return;
        s.w.finish() catch |e| return oom(e);
        const bytes = s.aw.?.written();
        const d = os.tagOf(bytes);
        const key = try std.fmt.allocPrint(s.arena, "cas/l/{x}", .{d[0..]});
        s.store.put_create_only(key, bytes) catch |e| if (e != error.Exists) return e;
        try s.refs.append(s.arena, .{
            .name = s.name,
            .level = s.level,
            .key = key,
            .sha256 = d,
            .size = bytes.len,
            .first_key = try s.arena.dupe(u8, s.first.items),
            .last_key = try s.arena.dupe(u8, s.last.items),
            .kind = .delta,
        });
        s.close();
        s.held = 0;
    }
};

/// Whether a table below the target (`p.below`) holds `key` in its range: then a tombstone of `key` must stay to hide it.
fn neededBelow(m: *const mf.Manifest, p: *const Plan, key: []const u8) bool {
    for (p.below) |i| {
        if ((Range{ .lo = key, .hi = key }).meets(m.tables[i])) return true;
    }
    return false;
}

/// Merges the input tables of `p` and writes the output tables (see the file comment for what is dropped). Reads each input through the
/// store's `get_range` (footer, index, then one data block at a time); writes only `put_create_only` of output tables. The entries of the
/// output are `delta` tables of `p.name` at `p.target`; `compact` decides which of them is a base.
pub fn run(gpa: Allocator, store: os.ObjectStore, m: *const mf.Manifest, p: *const Plan, table_bytes: u64) anyerror!Output {
    const n = p.inputs.len;
    const sources = try gpa.alloc(Source, n);
    defer gpa.free(sources);
    const tables = try gpa.alloc(table.Table, n);
    defer gpa.free(tables);
    var opened: usize = 0;
    defer for (tables[0..opened]) |*t| t.deinit();
    for (p.inputs, sources, tables) |i, *s, *t| {
        s.* = .{ .store = store, .key = m.tables[i].key };
        t.* = try table.Table.open(gpa, .{ .ctx = s, .readFn = Source.read, .size = m.tables[i].size });
        opened += 1;
    }
    const its = try gpa.alloc(table.Iterator, n);
    defer gpa.free(its);
    for (its, tables) |*it, *t| it.* = t.iterator();
    defer for (its) |*it| it.deinit();
    var merge = try table.MergeIterator.init(gpa, its);
    defer merge.deinit();

    var out = Output{ .arena = .init(gpa), .tables = &.{} };
    errdefer out.deinit();
    var split = Splitter{ .gpa = gpa, .arena = out.arena.allocator(), .store = store, .name = p.name, .level = p.target, .table_bytes = table_bytes };
    defer split.deinit();
    while (try merge.next()) |e| {
        if (e.kind == .tombstone and !neededBelow(m, p, e.key)) continue;
        try split.add(e.key, e.value);
    }
    try split.cut();
    out.tables = split.refs.items;
    return out;
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The replacement manifest

const Placed = struct { ref: mf.TableRef, order: usize };

/// Level order: lower levels first; within a level of 1 and up, by first key; within level 0, in the manifest's order (newest first).
fn placedBefore(_: void, a: Placed, b: Placed) bool {
    if (a.ref.level != b.ref.level) return a.ref.level < b.ref.level;
    if (a.ref.level > 0 and !std.mem.eql(u8, a.ref.first_key, b.ref.first_key)) return std.mem.lessThan(u8, a.ref.first_key, b.ref.first_key);
    return a.order < b.order;
}

fn contains(xs: []const usize, x: usize) bool {
    return std.mem.indexOfScalar(usize, xs, x) != null;
}

/// The tables of the manifest that replaces `m` once `p` has run: `m`'s tables with the inputs taken out and `outputs` put in level order
/// among the other tables of `p.name`, which take the place of the first table of that name; other names keep their places. Only the last
/// table of the name can be a base: an output is the base when it is the only table of the name and every table of the name went in; a
/// table of the name that is no longer the last is a delta. Allocated with `gpa`; the strings are borrowed from `m` and `outputs`.
pub fn replacementTables(gpa: Allocator, m: *const mf.Manifest, p: *const Plan, outputs: []const mf.TableRef) Allocator.Error![]mf.TableRef {
    var group: std.ArrayList(Placed) = .empty;
    defer group.deinit(gpa);
    var of_name: usize = 0;
    for (m.tables, 0..) |t, i| {
        if (!std.mem.eql(u8, t.name, p.name)) continue;
        of_name += 1;
        if (!contains(p.inputs, i)) try group.append(gpa, .{ .ref = t, .order = i });
    }
    for (outputs) |t| try group.append(gpa, .{ .ref = t, .order = m.tables.len });
    std.mem.sort(Placed, group.items, {}, placedBefore);
    // Every table of the name went in and came out as one: it holds every row of the name.
    const whole = of_name == p.inputs.len and outputs.len == 1;
    for (group.items, 0..) |*g, i| {
        if (i + 1 < group.items.len) g.ref.kind = .delta else if (g.order == m.tables.len) g.ref.kind = if (whole) .base else .delta;
    }
    var out: std.ArrayList(mf.TableRef) = .empty;
    errdefer out.deinit(gpa);
    var placed = false;
    for (m.tables) |t| {
        if (!std.mem.eql(u8, t.name, p.name)) {
            try out.append(gpa, t);
        } else if (!placed) {
            placed = true;
            for (group.items) |g| try out.append(gpa, g.ref);
        }
    }
    return out.toOwnedSlice(gpa);
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The result object

/// The result of a job: the manifest it compacted (`from`), the job id, and the manifest that replaces it. Kept create-only at `resultKey`,
/// so a second run of the job finds it and writes nothing.
pub const Result = struct { from: mf.Digest, job: mf.Digest, manifest: mf.Digest };

/// The longest result key: `graph/`, a space, `/compacted/`, 64 hex digits.
pub const max_result_key_len = mf.max_name_len + 81;

/// `graph/<space>/compacted/<hex job id>` in `buf`; `error.BadKey` for a space that is not a valid name.
pub fn resultKey(buf: *[max_result_key_len]u8, space: []const u8, job: mf.Digest) os.StoreError![]const u8 {
    if (!mf.validName(space)) return error.BadKey;
    const hex = std.fmt.bytesToHex(job, .lower);
    return mf.concat(buf, &.{ "graph/", space, "/compacted/", &hex });
}

/// The canonical result object is 232 bytes: three digests and `v`.
pub const result_len = 232;

/// The canonical bytes of `r`: `{"from":"<hex>","job":"<hex>","manifest":"<hex>","v":1}`, keys sorted, no whitespace.
pub fn encodeResult(buf: *[result_len]u8, r: Result) []const u8 {
    const from = std.fmt.bytesToHex(r.from, .lower);
    const job = std.fmt.bytesToHex(r.job, .lower);
    const m = std.fmt.bytesToHex(r.manifest, .lower);
    return mf.concat(buf, &.{ "{\"from\":\"", &from, "\",\"job\":\"", &job, "\",\"manifest\":\"", &m, "\",\"v\":1}" });
}

/// Reads result bytes: unknown fields ignored, a `v` other than 1 refused (`error.UnknownVersion`), anything else wrong `error.BadManifest`.
pub fn decodeResult(gpa: Allocator, bytes: []const u8) (Allocator.Error || mf.ManifestError)!Result {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const obj = try mf.parseObject(arena.allocator(), bytes);
    try mf.checkVersion(obj);
    return .{ .from = try mf.digest(obj.get("from")), .job = try mf.digest(obj.get("job")), .manifest = try mf.digest(obj.get("manifest")) };
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The command

/// What `compact` did: the job id, the replacement manifest's digest, and whether an earlier run of the job on the same manifest had
/// written it already (then this run wrote nothing).
pub const Outcome = struct { job: mf.Digest, manifest: mf.Digest, reused: bool };

/// Compacts manifest `at` of `space` as `cfg` asks; null when no trigger is met (nothing is written then). Each of `retained` must resolve
/// (`manifest.read`) before anything is written: they are the manifests that must stay readable, and they do, since no table is deleted or
/// rewritten. Then: the result object of the job, if a run on `at` wrote one, is the answer; otherwise the merge writes the output tables,
/// the replacement manifest is written (same trunk and parents as `at`), and last the result object, create-only. The head is not touched.
pub fn compact(gpa: Allocator, store: os.ObjectStore, space: []const u8, at: mf.Digest, cfg: Config, retained: []const mf.Digest) anyerror!?Outcome {
    var base = try mf.read(gpa, store, space, at);
    defer base.deinit();
    for (retained) |d| {
        var r = try mf.read(gpa, store, space, d);
        r.deinit();
    }
    const m = &base.manifest;
    var p = (try plan(gpa, m, cfg)) orelse return null;
    defer p.deinit(gpa);
    const job = try jobId(gpa, m, space, &p, cfg.table_bytes);
    var kb: [max_result_key_len]u8 = undefined;
    const rkey = try resultKey(&kb, space, job);
    if (store.get(gpa, rkey)) |bytes| {
        defer gpa.free(bytes);
        const r = try decodeResult(gpa, bytes);
        if (std.mem.eql(u8, &r.from, &at)) return .{ .job = job, .manifest = r.manifest, .reused = true };
    } else |e| if (e != error.NotFound) return e;

    var out = try run(gpa, store, m, &p, cfg.table_bytes);
    defer out.deinit();
    const tables = try replacementTables(gpa, m, &p, out.tables);
    defer gpa.free(tables);
    const next = mf.Manifest{ .trunk = m.trunk, .parent_trunk = m.parent_trunk, .parent_manifest = m.parent_manifest, .tables = tables, .schema = m.schema };
    const d = try mf.put(gpa, store, space, &next);
    var rb: [result_len]u8 = undefined;
    store.put_create_only(rkey, encodeResult(&rb, .{ .from = at, .job = job, .manifest = d })) catch |e| if (e != error.Exists) return e;
    return .{ .job = job, .manifest = d, .reused = false };
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The job

/// One input table of a job: what the job reads.
pub const InputTable = struct { key: []const u8, sha256: mf.Digest, size: u64 };

/// What a submitter hands a job scheduler for one compaction, as a value: the id the job is keyed by, the command it runs, and the tables
/// it reads. Nothing here submits it.
pub const JobSpec = struct {
    /// `schedulerId(job)`.
    id: [scheduler_id_len]u8,
    job: mf.Digest,
    /// `buildrules graph compact` with every flag explicit, so the job does what the id names whatever the defaults become.
    argv: []const []const u8,
    inputs: []const InputTable,
};

/// The job of `p` on manifest `at` of `space`, with the store directory the job sees at `store`. Everything is allocated with `arena` (the
/// caller frees it at once); strings are copied, so the spec outlives `m`.
pub fn jobSpec(arena: Allocator, store: []const u8, space: []const u8, at: mf.Digest, m: *const mf.Manifest, p: *const Plan, cfg: Config, retained: []const mf.Digest) Allocator.Error!JobSpec {
    const job = try jobId(arena, m, space, p, cfg.table_bytes);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "buildrules", "graph", "compact", "--store", try arena.dupe(u8, store), "--space", try arena.dupe(u8, space) });
    try argv.appendSlice(arena, &.{ "--at", try hexAlloc(arena, at), "--level", try decimal(arena, p.level), "--table", try arena.dupe(u8, p.name) });
    try argv.appendSlice(arena, &.{ "--l0-tables", try decimal(arena, cfg.l0_tables), "--level-bytes", try decimal(arena, cfg.level_bytes) });
    try argv.appendSlice(arena, &.{ "--level-ratio", try decimal(arena, cfg.level_ratio), "--table-bytes", try decimal(arena, cfg.table_bytes) });
    for (retained) |d| try argv.appendSlice(arena, &.{ "--retain", try hexAlloc(arena, d) });
    const inputs = try arena.alloc(InputTable, p.inputs.len);
    for (p.inputs, inputs) |i, *x| x.* = .{ .key = try arena.dupe(u8, m.tables[i].key), .sha256 = m.tables[i].sha256, .size = m.tables[i].size };
    return .{ .id = schedulerId(job), .job = job, .argv = argv.items, .inputs = inputs };
}

fn hexAlloc(a: Allocator, d: mf.Digest) Allocator.Error![]const u8 {
    const hex = std.fmt.bytesToHex(d, .lower);
    return a.dupe(u8, &hex);
}

fn decimal(a: Allocator, v: u64) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{d}", .{v});
}
