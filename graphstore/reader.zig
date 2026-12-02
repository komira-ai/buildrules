//! GraphReader (docs/manifest-and-head.md, "Reading"): the graph of one space at one trunk, read straight from the object store.
//!
//! `open` resolves `at` to a manifest: the head (read now, or from a `HeadCache`) names its digest, or the caller gives the digest. Then a read
//! of table `name` goes through the manifest's tables of that name, newest first, skipping those whose key range does not cover it. A table is
//! opened (its footer and index, two `get_range`s) the first time a read needs it and kept open; a point read then costs one more `get_range`
//! (its data block) per table it looks in. `get` stops at the first table that holds the key, and a tombstone there means no row. `scan`
//! merges the tables with `MergeIterator`, newest winning, and leaves out tombstones. The reader calls nothing but the store: no listing, no
//! other service.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const table = @import("table.zig");

/// Which manifest to read. `head`: the head, read now. `cached_head`: the head as the cache has it (at most its cache life old). `manifest`: the
/// manifest with this digest, exactly (a query that must be exact; the digest of trunk N comes from the trunk record of N).
pub const At = union(enum) { head, cached_head: *hd.HeadCache, manifest: mf.Digest };

/// `UnknownTable`: a read of a table name the manifest's schema does not list.
pub const ReadError = error{UnknownTable};

/// The `RangeReader` of one table: ranges of its object.
const Source = struct {
    store: os.ObjectStore,
    key: []const u8,

    fn read(ctx: *const anyopaque, offset: u64, out: []u8) anyerror!void {
        const s: *const Source = @ptrCast(@alignCast(ctx));
        return s.store.get_range(s.key, offset, out);
    }
};

pub const GraphReader = struct {
    gpa: Allocator,
    /// The digest of the manifest read.
    digest: mf.Digest,
    decoded: mf.Decoded,
    sources: []Source,
    tables: []?table.Table,

    /// Reads the head (unless `at` is a digest) and the manifest; opens no table yet.
    pub fn open(gpa: Allocator, store: os.ObjectStore, space: []const u8, at: At) anyerror!GraphReader {
        const d = switch (at) {
            .head => (try hd.read(gpa, store, space)).head.manifest,
            .cached_head => |c| (try c.get(gpa, store, space)).manifest,
            .manifest => |m| m,
        };
        var decoded = try mf.read(gpa, store, space, d);
        errdefer decoded.deinit();
        const n = decoded.manifest.tables.len;
        const sources = try gpa.alloc(Source, n);
        errdefer gpa.free(sources);
        for (sources, decoded.manifest.tables) |*s, t| s.* = .{ .store = store, .key = t.key };
        const tables = try gpa.alloc(?table.Table, n);
        @memset(tables, null);
        return .{ .gpa = gpa, .digest = d, .decoded = decoded, .sources = sources, .tables = tables };
    }

    pub fn deinit(r: *GraphReader) void {
        for (r.tables) |*t| if (t.*) |*x| x.deinit();
        r.gpa.free(r.tables);
        r.gpa.free(r.sources);
        r.decoded.deinit();
    }

    pub fn manifest(r: *const GraphReader) *const mf.Manifest {
        return &r.decoded.manifest;
    }

    /// Table `i` of the manifest, opened on first use.
    fn opened(r: *GraphReader, i: usize) anyerror!*table.Table {
        if (r.tables[i] == null) {
            const src = table.RangeReader{ .ctx = &r.sources[i], .readFn = Source.read, .size = r.manifest().tables[i].size };
            r.tables[i] = try table.Table.open(r.gpa, src);
        }
        return &r.tables[i].?;
    }

    fn checkName(r: *const GraphReader, name: []const u8) ReadError!void {
        if (mf.schemaVersion(r.manifest(), name) == null) return error.UnknownTable;
    }

    /// The value of `key` in table `name` (with its version byte), or null when no table has it or the newest one that has it holds a
    /// tombstone. The value is valid until the next `get` on this reader.
    pub fn get(r: *GraphReader, name: []const u8, key: []const u8) anyerror!?[]const u8 {
        try r.checkName(name);
        for (r.manifest().tables, 0..) |t, i| {
            if (!std.mem.eql(u8, t.name, name)) continue;
            if (std.mem.lessThan(u8, key, t.first_key) or std.mem.lessThan(u8, t.last_key, key)) continue;
            const v = (try (try r.opened(i)).get(key)) orelse continue;
            return if (std.mem.eql(u8, v, &table.tombstone)) null else v;
        }
        return null;
    }

    /// The live rows of table `name` with keys in `[start, end)` (no upper bound when `end` is null), in key order, each key once with its
    /// newest value. The scan must be deinited, and must not outlive the reader.
    pub fn scan(r: *GraphReader, name: []const u8, start: []const u8, end: ?[]const u8) anyerror!Scan {
        try r.checkName(name);
        var n: usize = 0;
        for (r.manifest().tables) |t| {
            if (meets(t, name, start, end)) n += 1;
        }
        const its = try r.gpa.alloc(table.Iterator, n);
        var filled: usize = 0;
        errdefer {
            for (its[0..filled]) |*it| it.deinit();
            r.gpa.free(its);
        }
        for (r.manifest().tables, 0..) |t, i| {
            if (!meets(t, name, start, end)) continue;
            its[filled] = (try r.opened(i)).iterator();
            filled += 1;
            try its[filled - 1].range(start, end);
        }
        return .{ .gpa = r.gpa, .its = its, .merge = try table.MergeIterator.init(r.gpa, its) };
    }
};

/// Whether table `t` is of `name` and its key range meets `[start, end)`.
fn meets(t: mf.TableRef, name: []const u8, start: []const u8, end: ?[]const u8) bool {
    if (!std.mem.eql(u8, t.name, name) or std.mem.lessThan(u8, t.last_key, start)) return false;
    return if (end) |e| std.mem.lessThan(u8, t.first_key, e) else true;
}

/// The rows of a `GraphReader.scan`.
pub const Scan = struct {
    gpa: Allocator,
    its: []table.Iterator,
    merge: table.MergeIterator,

    /// The next live row, or null at the end. Its slices are valid until the next call.
    pub fn next(s: *Scan) anyerror!?table.Entry {
        while (try s.merge.next()) |e| {
            if (e.kind == .live) return .{ .key = e.key, .value = e.value };
        }
        return null;
    }

    pub fn deinit(s: *Scan) void {
        s.merge.deinit();
        for (s.its) |*it| it.deinit();
        s.gpa.free(s.its);
    }
};
