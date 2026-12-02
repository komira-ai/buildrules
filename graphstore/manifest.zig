//! The graph manifest (docs/manifest-and-head.md, "The manifest"): one immutable object per trunk commit that names the tables a reader at that
//! trunk reads, newest first. It is content addressed: its key is `graph/<space>/m/<sha256 of its bytes>`, so the digest names it and a reader
//! refuses bytes that do not hash to the digest it asked for (`error.ManifestDigest`).
//!
//! The bytes are canonical JSON: keys sorted, no whitespace, `v` = 1. `encode` writes them; `decode` reads them, ignores fields it does not know
//! and refuses a `v` other than 1 by name (`error.UnknownVersion`), so a field can be added later without a new version and an old reader never
//! reads a new layout as the old one. Byte keys (`first_key`, `last_key`) and digests are written as lowercase hex.
const std = @import("std");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");

/// A SHA-256 digest: of a manifest's bytes (its name) or of a table's.
pub const Digest = [32]u8;

/// The one version of the layout this code writes and reads.
pub const version = 1;

/// The longest table name and space name.
pub const max_name_len = 64;

/// What a reader refuses, by name. `ManifestDigest`: the bytes do not hash to the digest they were read under. `UnknownVersion`: `v` is a number
/// other than 1. `UnknownTableKind`: a table's `kind` is neither `base` nor `delta`. `BadManifest`: anything else that breaks the layout or the
/// rules of `check` (not JSON, a duplicate field, a missing or mistyped field, a bad name, key or hex string, a broken layering).
pub const ManifestError = error{ ManifestDigest, UnknownVersion, UnknownTableKind, BadManifest };

/// `base`: a table that holds every row of its name up to its trunk; the oldest table of a name. `delta`: the rows changed since the table
/// listed after it, tombstones included.
pub const TableKind = enum { base, delta };

/// One table of the manifest: `name` is the table it is a layer of (the schema's name); `key` the object key of its `.tbl`; `sha256` and `size`
/// those of the `.tbl` bytes; `first_key` and `last_key` its smallest and largest row keys.
pub const TableRef = struct {
    name: []const u8,
    level: u32,
    key: []const u8,
    sha256: Digest,
    size: u64,
    first_key: []const u8,
    last_key: []const u8,
    kind: TableKind,
};

/// The schema version of one table name.
pub const SchemaEntry = struct { table: []const u8, version: u32 };

/// The manifest of trunk `trunk`. `tables` are newest first; `schema` is sorted by name, one entry per name.
pub const Manifest = struct {
    trunk: u64,
    parent_trunk: ?u64 = null,
    parent_manifest: ?Digest = null,
    tables: []const TableRef,
    schema: []const SchemaEntry,
};

/// A name (table or space): 1 to `max_name_len` ASCII letters, digits, `-`, `_` and `.`, not starting with `.`. So it is one key segment and
/// a JSON string with nothing to escape.
pub fn validName(s: []const u8) bool {
    if (s.len == 0 or s.len > max_name_len or s[0] == '.') return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return false;
    return true;
}

/// The rules a manifest keeps, on write and on read. The parents are both null or both set, and the parent's trunk is below this one. The
/// schema's names are valid and strictly ascending. Each table has a valid name the schema lists, a valid object key, and `first_key <=
/// last_key`; a `base` table is the last (oldest) table of its name.
pub fn check(m: *const Manifest) ManifestError!void {
    if ((m.parent_trunk == null) != (m.parent_manifest == null)) return error.BadManifest;
    if (m.parent_trunk) |p| if (p >= m.trunk) return error.BadManifest;
    for (m.schema, 0..) |s, i| {
        if (!validName(s.table)) return error.BadManifest;
        if (i > 0 and !std.mem.lessThan(u8, m.schema[i - 1].table, s.table)) return error.BadManifest;
    }
    for (m.tables, 0..) |t, i| {
        if (schemaVersion(m, t.name) == null) return error.BadManifest;
        os.checkKey(t.key) catch return error.BadManifest;
        if (std.mem.lessThan(u8, t.last_key, t.first_key)) return error.BadManifest;
        if (t.kind == .base) for (m.tables[i + 1 ..]) |older| if (std.mem.eql(u8, older.name, t.name)) return error.BadManifest;
    }
}

/// The schema version of `name`; null when the schema does not list it.
pub fn schemaVersion(m: *const Manifest, name: []const u8) ?u32 {
    for (m.schema) |s| if (std.mem.eql(u8, s.table, name)) return s.version;
    return null;
}

/// Writes the canonical bytes of `m` (which `check` accepts). Every write is at least one byte, so a writer that runs out of room fails at the
/// write that does not fit.
pub fn encodeTo(m: *const Manifest, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.writeAll("{\"parent_manifest\":");
    if (m.parent_manifest) |d| try w.print("\"{x}\"", .{d[0..]}) else try w.writeAll("null");
    try w.writeAll(",\"parent_trunk\":");
    if (m.parent_trunk) |p| try w.print("{d}", .{p}) else try w.writeAll("null");
    try w.writeAll(",\"schema\":{");
    for (m.schema, 0..) |s, i| try w.print("{s}\"{s}\":{d}", .{ sep(i), s.table, s.version });
    try w.writeAll("},\"tables\":[");
    for (m.tables, 0..) |t, i| try w.print(
        "{s}{{\"first_key\":\"{x}\",\"key\":\"{s}\",\"kind\":\"{s}\",\"last_key\":\"{x}\",\"level\":{d},\"name\":\"{s}\",\"sha256\":\"{x}\",\"size\":{d}}}",
        .{ sep(i), t.first_key, t.key, @tagName(t.kind), t.last_key, t.level, t.name, t.sha256[0..], t.size },
    );
    try w.print("],\"trunk\":{d},\"v\":{d}}}", .{ m.trunk, version });
}

fn sep(i: usize) []const u8 {
    return if (i == 0) "" else ",";
}

/// The canonical bytes of `m`, allocated with `gpa`; `error.BadManifest` when `check` refuses it.
pub fn encode(gpa: Allocator, m: *const Manifest) (Allocator.Error || ManifestError)![]u8 {
    try check(m);
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    encodeTo(m, &aw.writer) catch return error.OutOfMemory;
    return aw.toOwnedSlice();
}

/// A decoded manifest and the arena that holds its slices.
pub const Decoded = struct {
    arena: std.heap.ArenaAllocator,
    manifest: Manifest,

    pub fn deinit(d: *Decoded) void {
        d.arena.deinit();
    }
};

/// Reads manifest bytes (see the file comment for what it ignores and refuses). Does not check a digest: `read` does.
pub fn decode(gpa: Allocator, bytes: []const u8) (Allocator.Error || ManifestError)!Decoded {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const obj = try parseObject(a, bytes);
    try checkVersion(obj);
    const m = Manifest{
        .trunk = try uint(u64, obj.get("trunk")),
        .parent_trunk = try optUint(obj.get("parent_trunk")),
        .parent_manifest = try optDigest(obj.get("parent_manifest")),
        .tables = try decodeTables(a, obj.get("tables")),
        .schema = try decodeSchema(a, obj.get("schema")),
    };
    try check(&m);
    return .{ .arena = arena, .manifest = m };
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// JSON fields, shared with head.zig. Numbers are kept as their text (`parse_numbers = false`) and read as unsigned decimal integers, so a u64
// above the range of an i64 reads exactly and a fraction, an exponent or a sign is refused.

const Json = std.json.Value;
pub const Object = std.json.ObjectMap;

/// The top-level object of `bytes`, allocated with `a`; `error.BadManifest` when the bytes are not JSON (or repeat a field) or not an object.
pub fn parseObject(a: Allocator, bytes: []const u8) (Allocator.Error || ManifestError)!Object {
    const root = std.json.parseFromSliceLeaky(Json, a, bytes, .{ .parse_numbers = false }) catch |e|
        return if (e == error.OutOfMemory) error.OutOfMemory else error.BadManifest;
    return if (root == .object) root.object else error.BadManifest;
}

/// `v` must be the number 1: another number is `UnknownVersion`, anything else (or none) `BadManifest`.
pub fn checkVersion(obj: Object) ManifestError!void {
    const v = obj.get("v") orelse return error.BadManifest;
    if (v != .number_string) return error.BadManifest;
    if (!std.mem.eql(u8, v.number_string, "1")) return error.UnknownVersion;
}

pub fn uint(comptime T: type, v: ?Json) ManifestError!T {
    const x = v orelse return error.BadManifest;
    if (x != .number_string) return error.BadManifest;
    return std.fmt.parseUnsigned(T, x.number_string, 10) catch error.BadManifest;
}

fn optUint(v: ?Json) ManifestError!?u64 {
    if (v == null or v.? == .null) return null;
    return try uint(u64, v);
}

fn str(v: ?Json) ManifestError![]const u8 {
    const x = v orelse return error.BadManifest;
    return if (x == .string) x.string else error.BadManifest;
}

fn nibble(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

/// Decodes lowercase hex into `out` (`out.len` bytes from `2 * out.len` characters).
fn unhex(out: []u8, s: []const u8) ManifestError!void {
    if (s.len != 2 * out.len) return error.BadManifest;
    for (out, 0..) |*b, i| {
        const hi = nibble(s[2 * i]) orelse return error.BadManifest;
        const lo = nibble(s[2 * i + 1]) orelse return error.BadManifest;
        b.* = hi << 4 | lo;
    }
}

pub fn digest(v: ?Json) ManifestError!Digest {
    var d: Digest = undefined;
    try unhex(&d, try str(v));
    return d;
}

fn optDigest(v: ?Json) ManifestError!?Digest {
    if (v == null or v.? == .null) return null;
    return try digest(v);
}

fn hexKey(a: Allocator, v: ?Json) (Allocator.Error || ManifestError)![]u8 {
    const s = try str(v);
    if (s.len % 2 != 0) return error.BadManifest;
    const out = try a.alloc(u8, s.len / 2);
    try unhex(out, s);
    return out;
}

fn decodeTables(a: Allocator, v: ?Json) (Allocator.Error || ManifestError)![]TableRef {
    const x = v orelse return error.BadManifest;
    if (x != .array) return error.BadManifest;
    const out = try a.alloc(TableRef, x.array.items.len);
    for (x.array.items, out) |item, *t| {
        if (item != .object) return error.BadManifest;
        const o = item.object;
        t.* = .{
            .name = try str(o.get("name")),
            .level = try uint(u32, o.get("level")),
            .key = try str(o.get("key")),
            .sha256 = try digest(o.get("sha256")),
            .size = try uint(u64, o.get("size")),
            .first_key = try hexKey(a, o.get("first_key")),
            .last_key = try hexKey(a, o.get("last_key")),
            .kind = std.meta.stringToEnum(TableKind, try str(o.get("kind"))) orelse return error.UnknownTableKind,
        };
    }
    return out;
}

fn decodeSchema(a: Allocator, v: ?Json) (Allocator.Error || ManifestError)![]SchemaEntry {
    const x = v orelse return error.BadManifest;
    if (x != .object) return error.BadManifest;
    const out = try a.alloc(SchemaEntry, x.object.count());
    for (x.object.keys(), x.object.values(), out) |name, ver, *s| s.* = .{ .table = name, .version = try uint(u32, ver) };
    return out;
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// In the store

/// `graph/<space>/m/<hex digest>` in `buf`; `error.BadKey` for a space that is not a valid name.
pub fn manifestKey(buf: *[max_name_len + 80]u8, space: []const u8, d: Digest) os.StoreError![]const u8 {
    if (!validName(space)) return error.BadKey;
    const hex = std.fmt.bytesToHex(d, .lower);
    return concat(buf, &.{ "graph/", space, "/m/", &hex });
}

/// The parts one after another in `buf`, which the caller sized for them.
pub fn concat(buf: []u8, parts: []const []const u8) []const u8 {
    var n: usize = 0;
    for (parts) |p| {
        @memcpy(buf[n..][0..p.len], p);
        n += p.len;
    }
    return buf[0..n];
}

/// Writes `m` to the store under its digest and returns the digest. A manifest already there has the same bytes (its key is their hash), so
/// `Exists` is success.
pub fn put(gpa: Allocator, store: os.ObjectStore, space: []const u8, m: *const Manifest) anyerror!Digest {
    const bytes = try encode(gpa, m);
    defer gpa.free(bytes);
    const d = os.tagOf(bytes);
    var buf: [max_name_len + 80]u8 = undefined;
    store.put_create_only(try manifestKey(&buf, space, d), bytes) catch |e| if (e != error.Exists) return e;
    return d;
}

/// Reads the manifest named `d`: one `get`. `error.ManifestDigest` when the bytes do not hash to `d`.
pub fn read(gpa: Allocator, store: os.ObjectStore, space: []const u8, d: Digest) anyerror!Decoded {
    var buf: [max_name_len + 80]u8 = undefined;
    const bytes = try store.get(gpa, try manifestKey(&buf, space, d));
    defer gpa.free(bytes);
    if (!std.mem.eql(u8, &os.tagOf(bytes), &d)) return error.ManifestDigest;
    return decode(gpa, bytes);
}
