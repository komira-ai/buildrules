//! The records of a build in an object store (docs/store-layout.md): blobs, target result records (`tr/<target key>`, tr_record.zig) and
//! action cache records (`ac/<action key>`, ac_record.zig), read and written through graphstore's `ObjectStore`, so a local directory
//! (graphstore's `DirStore`) is one store and the farm's is another.
//!
//! A record is kept in a namespace: the shared one, `ns/shared/`, or the private one of a principal, `ns/private/<principal>/`. A write goes
//! to the namespace its caller names (the caller follows the cache write rules). A lookup in the shared namespace reads the shared namespace
//! only; a lookup in a principal's private namespace reads that namespace, then the shared one. So a private record is seen by its own
//! principal alone, and never by a shared lookup.
//!
//! Blobs are not in a namespace: a blob is the object `cas/l/<sha256 of its bytes>`, named by its bytes, so it answers for no other bytes
//! whoever wrote it, and a record of any namespace can name it. A record is a hit only when the store holds every blob it names: one whose
//! blob is gone is a miss, and a lookup goes on to the next namespace.
//!
//! Every write is create-only. A blob already there holds the same bytes, so writing it again does nothing; a record already there under its
//! key stays, and the write says so (`Put.existed`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const key = @import("key");
const action_key = key.action_key;
const target_key = key.target_key;
const ac = @import("ac_record.zig");
const tr = @import("tr_record.zig");

pub const Digest = ac.Digest;
pub const Blob = ac.Blob;

/// Who a private namespace belongs to: a name that is one segment of a store's key (graphstore's `checkKey`): 1 to `max_len` lowercase
/// ASCII letters, digits, `-`, `_` and `.`, not starting with `.`. Lowercase only, so two principals never share a namespace on a store
/// whose names ignore case (a directory on such a file system). Made by `init`, which refuses any other name.
pub const Principal = struct {
    name: []const u8,

    pub const max_len = 128;

    pub fn init(name: []const u8) error{BadPrincipal}!Principal {
        if (name.len == 0 or name.len > max_len or name[0] == '.') return error.BadPrincipal;
        for (name) |c| if (!(std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '-' or c == '_' or c == '.')) return error.BadPrincipal;
        return .{ .name = name };
    }
};

/// Where a record is written, or where a lookup starts.
pub const Namespace = union(enum) {
    shared,
    private: Principal,

    /// The namespaces a lookup in `ns` reads, in order, up to the first null: the shared one alone, or the principal's then the shared
    /// one.
    fn lookup(ns: Namespace) [2]?Namespace {
        return switch (ns) {
            .shared => .{ .shared, null },
            .private => .{ ns, .shared },
        };
    }
};

/// What a write did: wrote the object, or found one under its key and left it.
pub const Put = enum { written, existed };

/// The kinds of record, by the name of the folder they are kept in.
const Kind = enum { tr, ac };

/// The object of the record of kind `kind` with key `digest` in `ns`, made in `a`: `ns/shared/<kind>/<hex>` or
/// `ns/private/<principal>/<kind>/<hex>`. A principal `Principal.init` refuses is `error.BadPrincipal`, whoever made it.
fn objectKey(a: Allocator, ns: Namespace, kind: Kind, digest: Digest) (Allocator.Error || error{BadPrincipal})![]const u8 {
    const hex = std.fmt.bytesToHex(digest, .lower);
    return switch (ns) {
        .shared => std.fmt.allocPrint(a, "ns/shared/{s}/{s}", .{ @tagName(kind), &hex }),
        .private => |p| std.fmt.allocPrint(a, "ns/private/{s}/{s}/{s}", .{ (try Principal.init(p.name)).name, @tagName(kind), &hex }),
    };
}

/// Writes `bytes` create-only under `object`: `.existed` when the object is there.
fn putCreateOnly(store: ObjectStore, object: []const u8, bytes: []const u8) anyerror!Put {
    store.put_create_only(object, bytes) catch |e| return if (e == error.Exists) .existed else e;
    return .written;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Blobs.

/// Stores `bytes` as the blob `cas/l/<their SHA-256>`, the digest computed here, and gives the blob. Create-only: a blob already there holds
/// these bytes, so writing it again writes nothing. The blob of size 0 has no object, and nothing is written for it.
pub fn put_blob(store: ObjectStore, bytes: []const u8) anyerror!Blob {
    if (bytes.len == 0) return Blob.empty;
    var b: Blob = .{ .size = bytes.len, .sha256 = undefined };
    Sha256.hash(bytes, &b.sha256, .{});
    const object = ac.blobKey(b.sha256);
    _ = try putCreateOnly(store, &object, bytes);
    return b;
}

/// The bytes of the blob `b`, made in `a`, or null when the store does not hold it. Bytes whose SHA-256 is not the blob's (another size,
/// or a damaged object) are `error.BlobWrongDigest`. The blob of size 0 is no bytes, read from nowhere.
pub fn get_blob(a: Allocator, store: ObjectStore, b: Blob) anyerror!?[]const u8 {
    if (b.size == 0) return &.{};
    const object = ac.blobKey(b.sha256);
    const bytes = store.get(a, &object) catch |e| return if (e == error.NotFound) null else e;
    if (!std.mem.eql(u8, &tr.digestOf(bytes), &b.sha256)) return error.BlobWrongDigest;
    return bytes;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Target result records.

/// Writes the record `r` of the final key `k` to `ns`, create-only. A predicted key is never stored (`error.PredictedKey`); a record that
/// answers another key is `error.KeyMismatch`, and one out of the form is `error.NotCanonical`. Nothing is written for any of them.
pub fn put_target_result(a: Allocator, store: ObjectStore, ns: Namespace, k: target_key.Key, r: tr.Record) anyerror!Put {
    if (!k.final) return error.PredictedKey;
    if (!std.mem.eql(u8, &r.key, &k.digest)) return error.KeyMismatch;
    const bytes = try tr.encode(a, r);
    return putCreateOnly(store, try objectKey(a, ns, .tr, k.digest), bytes);
}

/// A target result record found by a lookup: the record, the SHA-256 of its bytes (the digest a dependent's key takes), and the namespace
/// it was read from.
pub const TargetHit = struct { record: tr.Record, digest: Digest, namespace: Namespace };

/// The record of the final key `k`, looked up from `ns` (the file comment), or null on a miss: no namespace the lookup reads holds a
/// record of `k` whose blobs the store holds (its providers' blob, each file output's blob, each directory output's folder records and
/// the blobs below). Made in `a`. A predicted key is never stored, so looking one up is `error.PredictedKey`. Bytes that are not a record
/// are refused as tr_record.zig's `decode` refuses them, a record of another key is `error.KeyMismatch`, and an error of the store is
/// the store's, unchanged: none of them is a miss.
pub fn get_target_result(a: Allocator, store: ObjectStore, ns: Namespace, k: target_key.Key) anyerror!?TargetHit {
    if (!k.final) return error.PredictedKey;
    for (ns.lookup()) |maybe| {
        const at = maybe orelse break;
        const bytes = store.get(a, try objectKey(a, at, .tr, k.digest)) catch |e| {
            if (e == error.NotFound) continue;
            return e;
        };
        const r = try tr.decode(a, bytes);
        if (!std.mem.eql(u8, &r.key, &k.digest)) return error.KeyMismatch;
        if (!try ac.blob_held(store, r.providers)) continue;
        if ((try ac.outputs_missing(a, store, r.outputs)).len != 0) continue;
        return .{ .record = r, .digest = tr.digestOf(bytes), .namespace = at };
    }
    return null;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Action cache records.

/// Writes the record `r` to `ns` under its own key, create-only. One out of the form is `error.NotCanonical`, and nothing is written.
pub fn put_ac(a: Allocator, store: ObjectStore, ns: Namespace, r: ac.Record) anyerror!Put {
    const bytes = try ac.encode(a, r);
    return putCreateOnly(store, try objectKey(a, ns, .ac, r.key), bytes);
}

/// An action cache record found by a lookup, and the namespace it was read from.
pub const ActionHit = struct { record: ac.Record, namespace: Namespace };

/// The record of `k`, looked up from `ns` (the file comment), or null on a miss: no namespace the lookup reads holds a record of `k` whose
/// blobs the store holds (ac_record.zig's `blobs_missing` names none). Made in `a`. Refused as ac_record.zig's `load` refuses, and an
/// error of the store is the store's, unchanged: none of them is a miss.
pub fn get_ac(a: Allocator, store: ObjectStore, ns: Namespace, k: action_key.Key) anyerror!?ActionHit {
    for (ns.lookup()) |maybe| {
        const at = maybe orelse break;
        const r = try ac.loadAt(a, store, try objectKey(a, at, .ac, k.digest), k) orelse continue;
        if ((try ac.blobs_missing(a, store, r)).len != 0) continue;
        return .{ .record = r, .namespace = at };
    }
    return null;
}
