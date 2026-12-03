//! The graph writer behind the C ABI's writing functions (docs/capi.md, "Writing"): a table builder that takes rows in key order and writes
//! them as one layer object, and a manifest builder that starts from a parent manifest (or from nothing, for the first trunk of a space), sets
//! the layer lists of tables and commits: it writes the manifest and moves the head with a compare-and-set on the parent.
//!
//! There is one table format and one writer of it: a layer's bytes are those `table.TableWriter` writes with its default options, kept under
//! `cas/l/<sha256 of the bytes>` as every other writer of the package keeps its tables, so the same rows give the same digest whoever writes
//! them.
//!
//! Every refusal leaves things as they were. `TableBuilder.put` either adds the row or changes nothing (a key not above the one before it is
//! `KeyOrder`, the same key `DuplicateKey`); `finish` either writes the layer or leaves the rows in the builder to finish again. Rows are
//! copied into the builder and the table is written only by `finish`, so a builder that is dropped writes nothing. `commit` reads the head
//! first and refuses a parent that is no longer the head (`StaleParent`) before it writes anything; a commit that fails after it wrote the
//! manifest (a lost race, a store error) leaves that object, named by no head, and the head as it was.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const table = @import("table.zig");

/// What the table builder refuses, by name. `KeyOrder`: a key below the key put before it. `DuplicateKey`: the key put before it again.
/// `EmptyTable`: a finish with no row, or a layer object that holds none (a layer has a first and a last key).
pub const BuildError = error{ KeyOrder, DuplicateKey, EmptyTable };

/// What the manifest builder refuses, by name. `StaleParent`: the head no longer names the manifest the builder started from (or, for a first
/// manifest, a head exists). `LayerDigest`: the bytes under a layer's key do not hash to its digest.
pub const CommitError = error{ StaleParent, LayerDigest };

/// The length of a layer's key: `cas/l/` and 64 hex digits.
pub const layer_key_len = 6 + 64;

/// `cas/l/<hex digest>` in `buf`: where a layer with digest `d` is kept.
pub fn layerKey(buf: *[layer_key_len]u8, d: mf.Digest) []const u8 {
    const hex = std.fmt.bytesToHex(d, .lower);
    return mf.concat(buf, &.{ "cas/l/", &hex });
}

/// One row of a builder: its key and value, as offsets into the builder's bytes.
const Row = struct { at: usize, key_len: usize, value_len: usize };

/// The rows of one table, in strictly ascending key order, held until `finish` writes them.
pub const TableBuilder = struct {
    gpa: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    rows: std.ArrayList(Row) = .empty,

    pub fn init(gpa: Allocator) TableBuilder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *TableBuilder) void {
        b.bytes.deinit(b.gpa);
        b.rows.deinit(b.gpa);
    }

    fn keyOf(b: *const TableBuilder, r: Row) []const u8 {
        return b.bytes.items[r.at..][0..r.key_len];
    }

    fn valueOf(b: *const TableBuilder, r: Row) []const u8 {
        return b.bytes.items[r.at + r.key_len ..][0..r.value_len];
    }

    /// Adds a row whose key is above every key put before it. `KeyOrder` (a key below the last one) and `DuplicateKey` (the last one again)
    /// change nothing; so does `OutOfMemory`: the room is taken before the row is added.
    pub fn put(b: *TableBuilder, key: []const u8, value: []const u8) (Allocator.Error || BuildError)!void {
        if (b.rows.items.len > 0) switch (std.mem.order(u8, key, b.keyOf(b.rows.items[b.rows.items.len - 1]))) {
            .lt => return error.KeyOrder,
            .eq => return error.DuplicateKey,
            .gt => {},
        };
        try b.rows.ensureUnusedCapacity(b.gpa, 1);
        try b.bytes.ensureUnusedCapacity(b.gpa, key.len + value.len);
        b.rows.appendAssumeCapacity(.{ .at = b.bytes.items.len, .key_len = key.len, .value_len = value.len });
        b.bytes.appendSliceAssumeCapacity(key);
        b.bytes.appendSliceAssumeCapacity(value);
    }

    /// Writes the rows as one table with `table.TableWriter`'s default options under `layerKey` of the table's digest (create-only: a layer
    /// already there has these bytes) and returns the digest. `EmptyTable` with no row. On any failure the rows stay, to finish again.
    pub fn finish(b: *const TableBuilder, store: os.ObjectStore) anyerror!mf.Digest {
        if (b.rows.items.len == 0) return error.EmptyTable;
        var aw: std.Io.Writer.Allocating = .init(b.gpa);
        defer aw.deinit();
        var w = table.TableWriter.init(b.gpa, &aw.writer, .{});
        defer w.deinit();
        // The rows are in order (put refused any other), so the writer refuses none; its sink is memory, whose one failure is an allocation.
        for (b.rows.items) |r| w.add(b.keyOf(r), b.valueOf(r)) catch |e| return oom(e);
        w.finish() catch |e| return oom(e);
        const d = os.tagOf(aw.written());
        var kb: [layer_key_len]u8 = undefined;
        store.put_create_only(layerKey(&kb, d), aw.written()) catch |e| if (e != error.Exists) return e;
        return d;
    }
};

/// The table writer writes to memory, whose writer fails only when an allocation does (`WriteFailed`): that is `OutOfMemory`.
fn oom(e: anyerror) anyerror {
    return if (e == error.WriteFailed) error.OutOfMemory else e;
}

/// The facts a manifest records of a layer, read from the layer object itself: its size, its first and last keys.
pub const LayerFacts = struct { size: u64, first_key: []u8, last_key: []u8 };

/// Reads the layer with digest `d` (one `get` of `layerKey`), refuses bytes that do not hash to `d` (`LayerDigest`), reads every row (so a
/// damaged block is refused by the table format's name) and returns its size and first and last keys, allocated with `a`. `EmptyTable` for a
/// table with no row.
pub fn readLayer(gpa: Allocator, a: Allocator, store: os.ObjectStore, d: mf.Digest) anyerror!LayerFacts {
    var kb: [layer_key_len]u8 = undefined;
    const bytes = try store.get(gpa, layerKey(&kb, d));
    defer gpa.free(bytes);
    if (!std.mem.eql(u8, &os.tagOf(bytes), &d)) return error.LayerDigest;
    const src = table.MemorySource{ .bytes = bytes };
    var t = try table.Table.open(gpa, src.reader());
    defer t.deinit();
    var it = t.iterator();
    defer it.deinit();
    const first = (try it.next()) orelse return error.EmptyTable;
    const first_key = try a.dupe(u8, first.key);
    errdefer a.free(first_key);
    // The key of the last row read after the first; a view is valid only until the next call, so it is copied.
    var last: std.ArrayList(u8) = .empty;
    defer last.deinit(gpa);
    var more = false;
    while (try it.next()) |e| {
        last.clearRetainingCapacity();
        try last.appendSlice(gpa, e.key);
        more = true;
    }
    const last_key = try a.dupe(u8, if (more) last.items else first_key);
    return .{ .size = bytes.len, .first_key = first_key, .last_key = last_key };
}

/// A manifest being made: the trunk, the parent it starts from, the schema and the tables (newest first). The strings it copied are in
/// `owned`, one allocation each; those it took from its parent stay in the parent as decoded.
pub const ManifestBuilder = struct {
    gpa: Allocator,
    /// Every string the builder copied, freed by `deinit`.
    owned: std.ArrayList([]const u8) = .empty,
    space: []const u8,
    /// The key of the space's head, made once from `space`.
    head_key: []const u8,
    /// The parent as read, which holds the strings of the tables and schema entries taken from it; none for a first manifest.
    parent_decoded: ?mf.Decoded = null,
    trunk: u64,
    parent_trunk: ?u64,
    parent: ?mf.Digest,
    tables: std.ArrayList(mf.TableRef) = .empty,
    schema: std.ArrayList(mf.SchemaEntry) = .empty,

    /// The first manifest of `space`: trunk `trunk`, no parent, no table. Its commit creates the head, and is `StaleParent` if one exists.
    pub fn first(gpa: Allocator, space: []const u8, trunk: u64) (Allocator.Error || os.StoreError)!ManifestBuilder {
        // The head's key exists only for a valid name: `BadKey` otherwise.
        var hkb: [mf.max_name_len + 16]u8 = undefined;
        const hk = try hd.headKey(&hkb, space);
        var b: ManifestBuilder = .{ .gpa = gpa, .space = "", .head_key = "", .trunk = trunk, .parent_trunk = null, .parent = null };
        errdefer b.deinit();
        b.space = try b.keep(space);
        b.head_key = try b.keep(hk);
        return b;
    }

    /// The manifest after `parent` (read from the store, one `get`): trunk parent + 1, the parent's schema and tables. Its commit moves the
    /// head only while the head still names `parent`.
    pub fn from(gpa: Allocator, store: os.ObjectStore, space: []const u8, parent: mf.Digest) anyerror!ManifestBuilder {
        var decoded = try mf.read(gpa, store, space, parent);
        errdefer decoded.deinit();
        const pm = &decoded.manifest;
        // A trunk at the top of the range has no next one.
        const trunk = std.math.add(u64, pm.trunk, 1) catch return error.BadManifest;
        var b = try first(gpa, space, trunk);
        errdefer b.deinit();
        b.parent_trunk = pm.trunk;
        b.parent = parent;
        // The parent's tables and schema entries point into `decoded`, which the builder keeps until its deinit.
        try b.tables.appendSlice(gpa, pm.tables);
        try b.schema.appendSlice(gpa, pm.schema);
        b.parent_decoded = decoded;
        return b;
    }

    pub fn deinit(b: *ManifestBuilder) void {
        b.tables.deinit(b.gpa);
        b.schema.deinit(b.gpa);
        if (b.parent_decoded) |*p| p.deinit();
        for (b.owned.items) |o| b.gpa.free(o);
        b.owned.deinit(b.gpa);
    }

    /// A copy of `s` the builder owns until its deinit.
    fn keep(b: *ManifestBuilder, s: []const u8) Allocator.Error![]const u8 {
        try b.owned.ensureUnusedCapacity(b.gpa, 1);
        const c = try b.gpa.dupe(u8, s);
        b.owned.appendAssumeCapacity(c);
        return c;
    }

    fn schemaIndex(b: *const ManifestBuilder, name: []const u8) ?usize {
        for (b.schema.items, 0..) |s, i| if (std.mem.eql(u8, s.table, name)) return i;
        return null;
    }

    /// Lists table `name` in the schema at `version` (or sets its version) and empties its layer list. `BadKey` for a name outside the name
    /// rules. Changes nothing when it fails.
    pub fn setTable(b: *ManifestBuilder, name: []const u8, version: u32) (Allocator.Error || os.StoreError)!void {
        if (!mf.validName(name)) return error.BadKey;
        if (b.schemaIndex(name)) |i| {
            b.schema.items[i].version = version;
        } else {
            var at: usize = 0;
            while (at < b.schema.items.len and std.mem.lessThan(u8, b.schema.items[at].table, name)) at += 1;
            try b.schema.ensureUnusedCapacity(b.gpa, 1);
            const copy = try b.keep(name);
            b.schema.insertAssumeCapacity(at, .{ .table = copy, .version = version });
        }
        var i: usize = 0;
        while (i < b.tables.items.len) {
            if (std.mem.eql(u8, b.tables.items[i].name, name)) {
                _ = b.tables.orderedRemove(i);
            } else {
                i += 1;
            }
        }
    }

    /// Puts the layer with digest `d` on top of table `name`'s list, as its newest layer, read from the store (`readLayer`). `UnknownTable`
    /// for a name the schema does not list; `BadManifest` for a base on top of other layers (a base is the oldest layer of its table).
    /// Changes nothing when it fails.
    pub fn pushLayer(b: *ManifestBuilder, store: os.ObjectStore, name: []const u8, d: mf.Digest, level: u32, kind: mf.TableKind) anyerror!void {
        const si = b.schemaIndex(name) orelse return error.UnknownTable;
        if (kind == .base) for (b.tables.items) |t| if (std.mem.eql(u8, t.name, name)) return error.BadManifest;
        try b.tables.ensureUnusedCapacity(b.gpa, 1);
        const facts = try readLayer(b.gpa, b.gpa, store, d);
        defer b.gpa.free(facts.first_key);
        defer b.gpa.free(facts.last_key);
        const first_key = try b.keep(facts.first_key);
        const last_key = try b.keep(facts.last_key);
        var kb: [layer_key_len]u8 = undefined;
        const key = try b.keep(layerKey(&kb, d));
        b.tables.insertAssumeCapacity(0, .{
            .name = b.schema.items[si].table,
            .level = level,
            .key = key,
            .sha256 = d,
            .size = facts.size,
            .first_key = first_key,
            .last_key = last_key,
            .kind = kind,
        });
    }

    pub fn manifest(b: *const ManifestBuilder) mf.Manifest {
        return .{ .trunk = b.trunk, .parent_trunk = b.parent_trunk, .parent_manifest = b.parent, .tables = b.tables.items, .schema = b.schema.items };
    }

    /// Writes the manifest and moves the head of the space to it, only while the head is still the builder's parent (none, for a first
    /// manifest). The head is read first: a head that is not the parent is `StaleParent`, and nothing is written. Then the manifest is written
    /// (create-only, under its digest) and the head replaced over the bytes read. A replace that loses a race is `StaleParent` too, unless the
    /// head the winner wrote is this very manifest; the manifest written stays, named by no head (as a compaction's unused output does). A
    /// head already at this manifest (a commit repeated after a failure that came after the head moved) is success. Returns the digest.
    pub fn commit(b: *const ManifestBuilder, store: os.ObjectStore) anyerror!mf.Digest {
        const m = b.manifest();
        const bytes = try mf.encode(b.gpa, &m);
        defer b.gpa.free(bytes);
        const d = os.tagOf(bytes);
        const new = hd.Head{ .trunk = b.trunk, .manifest = d };
        var hb: [hd.max_head_len]u8 = undefined;
        const head_bytes = hd.encode(&hb, new);

        const cur: ?hd.Read = hd.read(b.gpa, store, b.space) catch |e| if (e == error.NotFound) null else return e;
        if (cur) |c| {
            if (isHead(c.head, new)) return d;
            if (b.parent == null or !std.mem.eql(u8, &c.head.manifest, &b.parent.?)) return error.StaleParent;
            try b.putManifest(store, bytes, d);
            // Over the bytes read: `Conflict` when another writer replaced them first.
            store.put_replace(b.head_key, head_bytes, c.tag) catch |e| return if (e == error.Conflict) settle(b.gpa, store, b.space, new, d) else e;
        } else {
            if (b.parent != null) return error.StaleParent;
            try b.putManifest(store, bytes, d);
            // Where there was none: `Exists` when another writer made one first.
            store.put_create_only(b.head_key, head_bytes) catch |e| return if (e == error.Exists) settle(b.gpa, store, b.space, new, d) else e;
        }
        return d;
    }

    /// Writes the manifest's bytes under its key, create-only. The key is the hash of the bytes, so a manifest already there is this one.
    fn putManifest(b: *const ManifestBuilder, store: os.ObjectStore, bytes: []const u8, d: mf.Digest) anyerror!void {
        var mkb: [mf.max_name_len + 80]u8 = undefined;
        store.put_create_only(try mf.manifestKey(&mkb, b.space, d), bytes) catch |e| if (e != error.Exists) return e;
    }
};

fn isHead(h: hd.Head, new: hd.Head) bool {
    return h.trunk == new.trunk and std.mem.eql(u8, &h.manifest, &new.manifest);
}

/// After a lost race: the digest when the head is now `new`, else `StaleParent`.
fn settle(gpa: Allocator, store: os.ObjectStore, space: []const u8, new: hd.Head, d: mf.Digest) anyerror!mf.Digest {
    const cur = try hd.read(gpa, store, space);
    return if (isHead(cur.head, new)) d else error.StaleParent;
}
