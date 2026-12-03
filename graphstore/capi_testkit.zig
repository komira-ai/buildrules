//! Shared helpers of the C ABI tests: the graph of space `main` built from the golden fixture tables (testdata/*.tbl) in a store, the rows a
//! reader of it must answer, calls of `capi.Api` with Zig slices (reading and writing), and a snapshot of a directory store's files.
//!
//! The graph: trunk 1 lists the bases `multi` (tbl_multi_block.tbl, 300 rows), `t1`, `t16` and `t17` (tbl_1, tbl_16, tbl_17); trunk 2 adds a
//! delta of `multi` over them that deletes key00010 (a tombstone), writes key00020 again and adds key00150a. The head names trunk 2.
const std = @import("std");
const Allocator = std.mem.Allocator;
const T = @import("table.zig");
const K = @import("testkit.zig");
const G = @import("graph_testkit.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const capi = @import("capi.zig");
const t = std.testing;

pub const space = "main";

/// A golden fixture: its table name in the graph, its bytes and its number of rows (entries 0..n-1 of the fixtures' list, testkit.zig).
pub const Fixture = struct { name: []const u8, bytes: []const u8, n: usize };

/// In the order the manifests list them (any order: each is the only table of its name but `multi`).
pub const fixtures = [_]Fixture{
    .{ .name = "multi", .bytes = @embedFile("testdata/tbl_multi_block.tbl"), .n = 300 },
    .{ .name = "t1", .bytes = @embedFile("testdata/tbl_1.tbl"), .n = 1 },
    .{ .name = "t16", .bytes = @embedFile("testdata/tbl_16.tbl"), .n = 16 },
    .{ .name = "t17", .bytes = @embedFile("testdata/tbl_17.tbl"), .n = 17 },
};

/// The delta of `multi` at trunk 2.
pub const delta_rows = [_]T.Entry{
    .{ .key = "key00010", .value = &T.tombstone },
    .{ .key = "key00020", .value = "\x00w00020" },
    .{ .key = "key00150a", .value = "\x00new" },
};

const schema = [_]mf.SchemaEntry{
    .{ .table = "multi", .version = 1 },
    .{ .table = "t1", .version = 1 },
    .{ .table = "t16", .version = 1 },
    .{ .table = "t17", .version = 1 },
};

/// The digests of the manifests of trunks 1 and 2.
pub const Graph = struct { trunk1: mf.Digest, trunk2: mf.Digest };

/// Writes a fixture's bytes under `cas/l/<sha256>` and returns its manifest entry (strings allocated with `a`).
fn putFixture(a: Allocator, st: os.ObjectStore, f: Fixture) !mf.TableRef {
    const d = os.tagOf(f.bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    try st.put_create_only(key, f.bytes);
    var kb: [8]u8 = undefined;
    const first = try a.dupe(u8, K.key(&kb, 0));
    const last = try a.dupe(u8, K.key(&kb, f.n - 1));
    return .{ .name = f.name, .level = 1, .key = key, .sha256 = d, .size = f.bytes.len, .first_key = first, .last_key = last, .kind = .base };
}

/// Writes the graph (tables, two manifests, the head at trunk 2) to `st`.
pub fn writeGraph(st: os.ObjectStore) !Graph {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bases: [fixtures.len]mf.TableRef = undefined;
    for (&bases, fixtures) |*b, f| b.* = try putFixture(a, st, f);
    const delta = try G.putTable(a, st, "multi", .delta, 0, &delta_rows);
    var with_delta: [fixtures.len + 1]mf.TableRef = undefined;
    with_delta[0] = delta;
    @memcpy(with_delta[1..], &bases);
    const d1 = try mf.put(t.allocator, st, space, &.{ .trunk = 1, .tables = &bases, .schema = &schema });
    const d2 = try mf.put(t.allocator, st, space, &.{ .trunk = 2, .parent_trunk = 1, .parent_manifest = d1, .tables = &with_delta, .schema = &schema });
    _ = try hd.advance(t.allocator, st, space, .{ .trunk = 1, .manifest = d1 });
    _ = try hd.advance(t.allocator, st, space, .{ .trunk = 2, .manifest = d2 });
    return .{ .trunk1 = d1, .trunk2 = d2 };
}

/// A scratch directory holding the graph, and its absolute path.
pub const Scratch = struct {
    tmp: t.TmpDir,
    path: []u8,
    graph: Graph,

    pub fn init() !Scratch {
        var tmp = t.tmpDir(.{});
        errdefer tmp.cleanup();
        var ds = os.DirStore.init(t.allocator, tmp.dir);
        const graph = try writeGraph(ds.store());
        return .{ .tmp = tmp, .path = try tmp.dir.realpathAlloc(t.allocator, "."), .graph = graph };
    }

    pub fn deinit(s: *Scratch) void {
        t.allocator.free(s.path);
        s.tmp.cleanup();
    }
};

/// Expects code `want` from a call.
pub fn expectCode(want: capi.Code, got: i32) !void {
    if (got != @intFromEnum(want)) {
        std.debug.print("expected code {d} ({s}), got {d} (last error {s})\n", .{ @intFromEnum(want), @tagName(want), got, capi.lastError() });
        return error.TestUnexpectedCode;
    }
}

pub fn openDir(api: *capi.Api, path: []const u8) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.storeOpenDir(capi.abi_version, path.ptr, path.len, &h));
    return h;
}

pub fn openHead(api: *capi.Api, store: u64) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.openHead(store, space.ptr, space.len, &h));
    return h;
}

pub fn openAt(api: *capi.Api, store: u64, d: mf.Digest) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.openAtDigest(store, space.ptr, space.len, &d, &h));
    return h;
}

/// `gs_get` with slices: the code and, on `GS_OK`, the value view.
pub const Got = struct { code: i32, value: []const u8 };

pub fn get(api: *capi.Api, reader: u64, table: []const u8, key: []const u8) Got {
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    const c = api.get(reader, table.ptr, table.len, key.ptr, key.len, &v, &n);
    return .{ .code = c, .value = if (v) |p| p[0..n] else "" };
}

/// Opens a scan of `table` over `[start, end)` (no end when null).
pub fn scan(api: *capi.Api, reader: u64, table: []const u8, start: []const u8, end: ?[]const u8) !u64 {
    var h: u64 = 0;
    const e_ptr: ?[*]const u8 = if (end) |e| e.ptr else null;
    try expectCode(.ok, api.scan(reader, table.ptr, table.len, start.ptr, start.len, e_ptr, if (end) |e| e.len else 0, &h));
    return h;
}

/// Appends every row a scan returns to `out` as `key=hex(value)` lines, then expects `GS_END`.
pub fn drain(api: *capi.Api, rows: u64, out: *std.ArrayList(u8)) !void {
    while (true) {
        var k: ?[*]const u8 = null;
        var kn: usize = 0;
        var v: ?[*]const u8 = null;
        var vn: usize = 0;
        const c = api.scanNext(rows, &k, &kn, &v, &vn);
        if (c == @intFromEnum(capi.Code.end)) {
            try t.expect(k == null and v == null and kn == 0 and vn == 0);
            return;
        }
        try expectCode(.ok, c);
        try line(out, k.?[0..kn], v.?[0..vn]);
    }
}

/// One `key=hex(value)` line.
pub fn line(out: *std.ArrayList(u8), key: []const u8, value: []const u8) !void {
    try out.print(t.allocator, "{s}={x}\n", .{ key, value });
}

pub fn close(api: *capi.Api, h: u64) !void {
    try expectCode(.ok, api.close(h));
}

// Writing: the builders' calls with Zig slices, and a snapshot of a directory store to show a call left it unchanged.

pub fn tableBegin(api: *capi.Api, store: u64) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.tableBegin(store, &h));
    return h;
}

/// `gs_table_put`: its code.
pub fn put(api: *capi.Api, builder: u64, key: []const u8, value: []const u8) i32 {
    return api.tablePut(builder, key.ptr, key.len, value.ptr, value.len);
}

/// Puts every row, expecting each to be taken.
pub fn putAll(api: *capi.Api, builder: u64, rows: []const T.Entry) !void {
    for (rows) |r| try expectCode(.ok, put(api, builder, r.key, r.value));
}

/// `gs_table_finish`, expecting `GS_OK`: the layer's digest.
pub fn finish(api: *capi.Api, builder: u64) !mf.Digest {
    var d: mf.Digest = undefined;
    try expectCode(.ok, api.tableFinish(builder, &d));
    return d;
}

/// A table builder with `rows` put and finished: the layer's digest.
pub fn writeLayer(api: *capi.Api, store: u64, rows: []const T.Entry) !mf.Digest {
    const b = try tableBegin(api, store);
    try putAll(api, b, rows);
    return finish(api, b);
}

/// `gs_manifest_begin` of the first manifest of `space`.
pub fn manifestFirst(api: *capi.Api, store: u64, sp: []const u8, trunk: u64) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.manifestBegin(store, sp.ptr, sp.len, trunk, &h));
    return h;
}

/// `gs_manifest_begin_from` the manifest `parent` of `space`.
pub fn manifestFrom(api: *capi.Api, store: u64, sp: []const u8, parent: mf.Digest) !u64 {
    var h: u64 = 0;
    try expectCode(.ok, api.manifestBeginFrom(store, sp.ptr, sp.len, &parent, &h));
    return h;
}

pub fn setTable(api: *capi.Api, builder: u64, name: []const u8, version: u32) !void {
    try expectCode(.ok, api.manifestSetTable(builder, name.ptr, name.len, version));
}

/// `gs_manifest_push_layer`: its code.
pub fn push(api: *capi.Api, builder: u64, name: []const u8, d: mf.Digest, level: u32, kind: u32) i32 {
    return api.manifestPushLayer(builder, name.ptr, name.len, &d, level, kind);
}

/// `gs_manifest_commit`: its code, and the digest in `d` on `GS_OK`.
pub fn commit(api: *capi.Api, builder: u64, d: *mf.Digest) i32 {
    return api.manifestCommit(builder, d);
}

/// The head of `space` in the directory store at `dir`.
pub fn headOf(dir: std.fs.Dir, sp: []const u8) !hd.Head {
    var ds = os.DirStore.init(t.allocator, dir);
    return (try hd.read(t.allocator, ds.store(), sp)).head;
}

/// Every file under a directory (hidden ones too), by path, with its bytes: what a store holds.
pub const Snapshot = struct {
    files: std.ArrayList(File) = .empty,

    pub const File = struct { path: []u8, bytes: []u8 };

    pub fn take(dir: std.fs.Dir) !Snapshot {
        var s = Snapshot{};
        errdefer s.deinit();
        var d = try dir.openDir(".", .{ .iterate = true });
        defer d.close();
        var walker = try d.walk(t.allocator);
        defer walker.deinit();
        while (try walker.next()) |e| {
            if (e.kind != .file) continue;
            const path = try t.allocator.dupe(u8, e.path);
            errdefer t.allocator.free(path);
            const bytes = try d.readFileAlloc(t.allocator, e.path, std.math.maxInt(usize));
            errdefer t.allocator.free(bytes);
            try s.files.append(t.allocator, .{ .path = path, .bytes = bytes });
        }
        std.mem.sort(File, s.files.items, {}, lessPath);
        return s;
    }

    fn lessPath(_: void, a: File, b: File) bool {
        return std.mem.lessThan(u8, a.path, b.path);
    }

    pub fn deinit(s: *Snapshot) void {
        for (s.files.items) |f| {
            t.allocator.free(f.path);
            t.allocator.free(f.bytes);
        }
        s.files.deinit(t.allocator);
    }

    /// Expects `later` to hold the same files with the same bytes.
    pub fn expectSame(s: *const Snapshot, later: *const Snapshot) !void {
        for (later.files.items) |f| {
            const was = for (s.files.items) |g| {
                if (std.mem.eql(u8, g.path, f.path)) break g;
            } else {
                std.debug.print("new file in the store: {s}\n", .{f.path});
                return error.TestStoreChanged;
            };
            if (!std.mem.eql(u8, was.bytes, f.bytes)) {
                std.debug.print("file changed in the store: {s}\n", .{f.path});
                return error.TestStoreChanged;
            }
        }
        try t.expectEqual(s.files.items.len, later.files.items.len);
    }
};
