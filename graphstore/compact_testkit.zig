//! Shared helpers of the compaction tests: manifest entries for tables in no store (`plan` reads the manifest only), tables written to a
//! store with their entries, a manifest put on top of another, and the answers of a manifest (point reads and scans), recorded once and
//! compared with a reader at any manifest later.
const std = @import("std");
const T = @import("table.zig");
const mf = @import("manifest.zig");
const os = @import("object_store.zig");
const R = @import("reader.zig");
const G = @import("graph_testkit.zig");
const t = std.testing;

pub const space = "main";

/// The schema of the tests that use one table name.
pub const deps_schema = [_]mf.SchemaEntry{.{ .table = "deps", .version = 1 }};

/// The test key `k` + `i` in 4 zero-padded digits.
pub fn key(buf: *[5]u8, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "k{d:0>4}", .{i}) catch unreachable;
}

/// A manifest entry for a table in no store; its SHA-256 is that of its name, level and range, so entries that differ have other digests.
pub fn ref(name: []const u8, level: u32, first: []const u8, last: []const u8, size: u64) mf.TableRef {
    @setEvalBranchQuota(100_000);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update(name);
    h.update(&std.mem.toBytes(level));
    h.update(first);
    h.update("/");
    h.update(last);
    return .{ .name = name, .level = level, .key = "cas/l/none", .sha256 = h.finalResult(), .size = size, .first_key = first, .last_key = last, .kind = .delta };
}

/// Writes a table of `entries` (keys ascending) and returns its manifest entry (strings in `a`).
pub fn put(a: std.mem.Allocator, store: os.ObjectStore, level: u32, entries: []const T.Entry) !mf.TableRef {
    return G.putTable(a, store, "deps", .delta, level, entries);
}

/// The manifest of trunk `trunk` over `tables` (newest first), with `parent` as its parent (trunk - 1) when given; returns its digest.
pub fn manifest(store: os.ObjectStore, trunk: u64, parent: ?mf.Digest, tables: []const mf.TableRef) !mf.Digest {
    return mf.put(t.allocator, store, space, &.{
        .trunk = trunk,
        .parent_trunk = if (parent != null) trunk - 1 else null,
        .parent_manifest = parent,
        .tables = tables,
        .schema = &deps_schema,
    });
}

/// A range scan `[start, end)`.
pub const Span = struct { start: []const u8, end: ?[]const u8 };

/// The answers of one manifest of table `deps`: the value of each key read (null for none) and the rows of each scan.
pub const Answers = struct {
    arena: std.heap.ArenaAllocator,
    gets: []?[]const u8,
    scans: [][]T.Entry,

    pub fn deinit(x: *Answers) void {
        x.arena.deinit();
    }

    /// Reads every key and scans every span at manifest `at`.
    pub fn record(store: os.ObjectStore, at: mf.Digest, keys: []const []const u8, spans: []const Span) !Answers {
        var x = Answers{ .arena = .init(t.allocator), .gets = &.{}, .scans = &.{} };
        errdefer x.deinit();
        const a = x.arena.allocator();
        var r = try R.GraphReader.open(t.allocator, store, space, .{ .manifest = at });
        defer r.deinit();
        x.gets = try a.alloc(?[]const u8, keys.len);
        for (keys, x.gets) |k, *g| g.* = if (try r.get("deps", k)) |v| try a.dupe(u8, v) else null;
        x.scans = try a.alloc([]T.Entry, spans.len);
        for (spans, x.scans) |sp, *rows| {
            var list: std.ArrayList(T.Entry) = .empty;
            var s = try r.scan("deps", sp.start, sp.end);
            defer s.deinit();
            while (try s.next()) |e| try list.append(a, .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) });
            rows.* = list.items;
        }
        return x;
    }

    /// Expects a reader at manifest `at` to give exactly these answers.
    pub fn expectAt(x: *const Answers, store: os.ObjectStore, at: mf.Digest, keys: []const []const u8, spans: []const Span) !void {
        var now = try record(store, at, keys, spans);
        defer now.deinit();
        for (x.gets, now.gets, keys) |want, got, k| {
            errdefer std.debug.print("key {s}\n", .{k});
            if (want) |w| try t.expectEqualSlices(u8, w, got orelse return error.TestExpectedValue) else try t.expectEqual(@as(?[]const u8, null), got);
        }
        for (x.scans, now.scans) |want, got| {
            try t.expectEqual(want.len, got.len);
            for (want, got) |w, g| {
                try t.expectEqualStrings(w.key, g.key);
                try t.expectEqualSlices(u8, w.value, g.value);
            }
        }
    }
};

/// The entries of the table at `ref` in `store`, copied into `a`.
pub fn entriesOf(a: std.mem.Allocator, store: os.ObjectStore, r: mf.TableRef) ![]T.Entry {
    const bytes = try store.get(t.allocator, r.key);
    defer t.allocator.free(bytes);
    const src = T.MemorySource{ .bytes = bytes };
    var tbl = try T.Table.open(t.allocator, src.reader());
    defer tbl.deinit();
    var it = tbl.iterator();
    defer it.deinit();
    var list: std.ArrayList(T.Entry) = .empty;
    while (try it.next()) |e| try list.append(a, .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) });
    return list.items;
}

/// The trunks of a space whose every landing added one level-0 table of `deps`: `tables` tables over keys k0000..k0299, each holding about
/// a fifth of the keys, a sixth of them tombstones, drawn from `seed`. Trunk i (1-based) lists tables i..1, newest first; `trunks[i - 1]` is
/// its manifest's digest. The same seed gives the same bytes in any store.
pub const Landed = struct {
    arena: std.heap.ArenaAllocator,
    trunks: []mf.Digest,
    tables: []mf.TableRef,

    pub fn deinit(l: *Landed) void {
        l.arena.deinit();
    }

    pub fn init(store: os.ObjectStore, tables: usize, seed: u64) !Landed {
        var l = Landed{ .arena = .init(t.allocator), .trunks = &.{}, .tables = &.{} };
        errdefer l.deinit();
        const a = l.arena.allocator();
        var prng = std.Random.DefaultPrng.init(seed);
        const rnd = prng.random();
        l.trunks = try a.alloc(mf.Digest, tables);
        // Newest first: the table of trunk i is at tables - i.
        l.tables = try a.alloc(mf.TableRef, tables);
        for (0..tables) |n| {
            var entries: std.ArrayList(T.Entry) = .empty;
            for (0..300) |k| {
                if (rnd.uintLessThan(u8, 5) != 0) continue;
                var kb: [5]u8 = undefined;
                const value = if (rnd.uintLessThan(u8, 6) == 0) &T.tombstone else try std.fmt.allocPrint(a, "\x00t{d}k{d}", .{ n + 1, k });
                try entries.append(a, .{ .key = try a.dupe(u8, key(&kb, k)), .value = value });
            }
            l.tables[tables - 1 - n] = try put(a, store, 0, entries.items);
            l.trunks[n] = try manifest(store, n + 1, if (n == 0) null else l.trunks[n - 1], l.tables[tables - 1 - n ..]);
        }
        return l;
    }
};

/// Point reads at 200 fixed keys (every key of k0000..k0299 that is not a multiple of 3, then k0300..k0333 outside every table's range)
/// and 20 fixed scans, some of them unbounded, one of them empty.
pub const Reads = struct {
    buf: [200][5]u8 = undefined,
    keys: [200][]const u8 = undefined,

    pub fn init(r: *Reads) void {
        var n: usize = 0;
        var k: usize = 0;
        while (n < 200) : (k += 1) {
            if (k < 300 and k % 3 == 0) continue;
            r.keys[n] = key(&r.buf[n], k);
            n += 1;
        }
    }

    pub const spans = [20]Span{
        .{ .start = "", .end = null },             .{ .start = "", .end = "k0010" },
        .{ .start = "k0010", .end = "k0020" },     .{ .start = "k0015", .end = "k0016" },
        .{ .start = "k0050", .end = "k0150" },     .{ .start = "k0100", .end = null },
        .{ .start = "k0123", .end = "k0124" },     .{ .start = "k0199", .end = "k0201" },
        .{ .start = "k0200", .end = "k0300" },     .{ .start = "k0250", .end = null },
        .{ .start = "k0299", .end = null },        .{ .start = "k0300", .end = null },
        .{ .start = "k0", .end = "k1" },           .{ .start = "k0042", .end = "k0042" },
        .{ .start = "k00", .end = "k01" },         .{ .start = "a", .end = "b" },
        .{ .start = "k0001", .end = "k0299" },     .{ .start = "k0070", .end = "k0071" },
        .{ .start = "k0180", .end = "k0190" },     .{ .start = "k0277", .end = "k0288" },
    };
};
