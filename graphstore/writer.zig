//! Not implemented yet: every operation below answers `error.Unimplemented`; the next commit implements them.
//!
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
    pub fn put(b: *TableBuilder, key: []const u8, value: []const u8) anyerror!void {
        _ = b;
        _ = key;
        _ = value;
        return error.Unimplemented;
    }

    /// Writes the rows as one table with `table.TableWriter`'s default options under `layerKey` of the table's digest (create-only: a layer
    /// already there has these bytes) and returns the digest. `EmptyTable` with no row. On any failure the rows stay, to finish again.
    pub fn finish(b: *const TableBuilder, store: os.ObjectStore) anyerror!mf.Digest {
        _ = b;
        _ = store;
        return error.Unimplemented;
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
    _ = gpa;
    _ = a;
    _ = store;
    _ = d;
    return error.Unimplemented;
}

/// A manifest being made: the trunk, the parent it starts from, the schema and the tables (newest first). Its strings live in its arena.
pub const ManifestBuilder = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    space: []const u8,
    trunk: u64,
    parent_trunk: ?u64,
    parent: ?mf.Digest,
    tables: std.ArrayList(mf.TableRef) = .empty,
    schema: std.ArrayList(mf.SchemaEntry) = .empty,

    /// The first manifest of `space`: trunk `trunk`, no parent, no table. Its commit creates the head, and is `StaleParent` if one exists.
    pub fn first(gpa: Allocator, space: []const u8, trunk: u64) anyerror!ManifestBuilder {
        _ = gpa;
        _ = space;
        _ = trunk;
        return error.Unimplemented;
    }

    /// The manifest after `parent` (read from the store, one `get`): trunk parent + 1, the parent's schema and tables. Its commit moves the
    /// head only while the head still names `parent`.
    pub fn from(gpa: Allocator, store: os.ObjectStore, space: []const u8, parent: mf.Digest) anyerror!ManifestBuilder {
        _ = gpa;
        _ = store;
        _ = space;
        _ = parent;
        return error.Unimplemented;
    }

    pub fn deinit(b: *ManifestBuilder) void {
        b.tables.deinit(b.gpa);
        b.schema.deinit(b.gpa);
        b.arena.deinit();
    }

    fn schemaIndex(b: *const ManifestBuilder, name: []const u8) ?usize {
        for (b.schema.items, 0..) |s, i| if (std.mem.eql(u8, s.table, name)) return i;
        return null;
    }

    /// Lists table `name` in the schema at `version` (or sets its version) and empties its layer list. `BadKey` for a name outside the name
    /// rules. Changes nothing when it fails.
    pub fn setTable(b: *ManifestBuilder, name: []const u8, version: u32) anyerror!void {
        _ = b;
        _ = name;
        _ = version;
        return error.Unimplemented;
    }

    /// Puts the layer with digest `d` on top of table `name`'s list, as its newest layer, read from the store (`readLayer`). `UnknownTable`
    /// for a name the schema does not list; `BadManifest` for a base on top of other layers (a base is the oldest layer of its table).
    /// Changes nothing when it fails.
    pub fn pushLayer(b: *ManifestBuilder, store: os.ObjectStore, name: []const u8, d: mf.Digest, level: u32, kind: mf.TableKind) anyerror!void {
        _ = b;
        _ = store;
        _ = name;
        _ = d;
        _ = level;
        _ = kind;
        return error.Unimplemented;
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
        _ = b;
        _ = store;
        return error.Unimplemented;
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
