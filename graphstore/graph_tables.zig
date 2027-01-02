//! The build graph tables (docs/build-graph-tables.md): `attrs`, `targets`, `edges`, `edges_rev` and `files`, their keys and the bytes of their
//! values (the `attrs` table's are in attrs_table.zig).
//!
//! Keys are fixed-width: an h64 (keys.zig) is 8 bytes, an edge kind 1 byte. Every value starts with the version byte 0x00 (merge.zig's
//! `live_version`; a tombstone is the single byte 0xFF), then its fields in order: a string is a varint length and its bytes, a list a varint
//! count and that many strings, a digest 32 raw bytes, a count a varint. A reader reads the fields it knows and ignores any bytes after them, so
//! a later writer may append a field; a value whose version byte is not 0x00 is refused by name (`error.UnknownRowVersion`).
const std = @import("std");
const Allocator = std.mem.Allocator;
const table = @import("table.zig");
const mf = @import("manifest.zig");

pub const H64 = [8]u8;
/// The hash of every key component: `keys.h64` unless a test forces collisions.
pub const HashFn = *const fn (bytes: []const u8) H64;

/// The five tables, sorted by name: the order of the manifest's schema and of every list indexed by `Id`.
pub const names = [_][]const u8{ "attrs", "edges", "edges_rev", "files", "targets" };
pub const Id = enum(u3) { attrs = 0, edges = 1, edges_rev = 2, files = 3, targets = 4 };

/// The tables a manifest written before `attrs` was added lists: a base without `attrs` is still read, as one with no `attrs` rows.
pub const optional = "attrs";

/// The schema the manifest of these tables carries: each table at version 1.
pub const schema = [_]mf.SchemaEntry{
    .{ .table = "attrs", .version = 1 },
    .{ .table = "edges", .version = 1 },
    .{ .table = "edges_rev", .version = 1 },
    .{ .table = "files", .version = 1 },
    .{ .table = "targets", .version = 1 },
};

/// The edge kind of an entry of a target's `buck.deps`: every dependency Buck2's `deps()` follows. The only kind today; the byte leaves room for
/// kinds a later producer tells apart.
pub const edge_dep: u8 = 1;

/// The edge kind of a row of table `loads` (docs/build-graph-tables.md): a file whose `load()` names a rule file. Not a table of `names`: a
/// producer that records the loads of its build files lists `loads` in its manifest's schema, and Buck2's uquery output records none.
pub const edge_load: u8 = 2;

/// Table `loads`: its name and the version a producer that records loads lists it at in its manifest's schema.
pub const loads_name = "loads";
pub const loads_version: u32 = 1;

pub const edge_key_len = 17;
pub const edge_prefix_len = 9;

/// `kind ‖ a ‖ b`: an `edges` key (a = source, b = destination) or an `edges_rev` key (a = destination, b = source).
pub fn edgeKey(kind: u8, a: H64, b: H64) [edge_key_len]u8 {
    var k: [edge_key_len]u8 = undefined;
    k[0] = kind;
    k[1..9].* = a;
    k[9..17].* = b;
    return k;
}

/// `kind ‖ a`: the prefix of every edge of `a` of that kind.
pub fn edgePrefix(kind: u8, a: H64) [edge_prefix_len]u8 {
    var k: [edge_prefix_len]u8 = undefined;
    k[0] = kind;
    k[1..9].* = a;
    return k;
}

/// The smallest key above every key that starts with `prefix`, in `buf` (`prefix` incremented as a big-endian number); null when there is none
/// (the prefix is all 0xFF bytes).
pub fn prefixEnd(buf: []u8, prefix: []const u8) ?[]const u8 {
    var n = prefix.len;
    while (n > 0) : (n -= 1) {
        if (prefix[n - 1] != 0xFF) {
            @memcpy(buf[0..n], prefix[0..n]);
            buf[n - 1] += 1;
            return buf[0..n];
        }
    }
    return null;
}

/// One `targets` row: the label, its rule type (`buck.type`), its dependencies (`buck.deps`, sorted, each once) and its source files (paths
/// from the repository root, sorted, each once).
pub const Target = struct { label: []const u8, kind: []const u8, deps: []const []const u8, srcs: []const []const u8 };

/// What a `files` row's path was in the checkout the producer read: a regular file (its SHA-256), a directory, or nothing at all (a path a
/// target names that the checkout does not hold). The digest of a directory or an absent path is 32 zero bytes.
pub const FileState = enum(u8) { file = 0, directory = 1, absent = 2 };

/// One `files` row: the path, every target that names it as a source (sorted), the language its extension says (empty when the table does not
/// know it), its state and digest, and its symbol count (0 until a symbol indexer fills it).
pub const File = struct {
    path: []const u8,
    owners: []const []const u8,
    language: []const u8,
    state: FileState,
    sha256: [32]u8,
    symbols: u64,
};

/// The value bytes of a row: counted first (`buf` null), then written into a slice of exactly that size, so encoding allocates once.
const Out = struct {
    buf: ?[]u8 = null,
    n: usize = 0,

    fn bytes(o: *Out, s: []const u8) void {
        if (o.buf) |b| @memcpy(b[o.n..][0..s.len], s);
        o.n += s.len;
    }

    fn byte(o: *Out, x: u8) void {
        o.bytes(&.{x});
    }

    fn varint(o: *Out, v: u64) void {
        var buf: [table.max_varint]u8 = undefined;
        o.bytes(buf[0..table.encodeVarint(&buf, v)]);
    }

    fn str(o: *Out, s: []const u8) void {
        o.varint(s.len);
        o.bytes(s);
    }

    fn strs(o: *Out, items: []const []const u8) void {
        o.varint(items.len);
        for (items) |s| o.str(s);
    }
};

/// The bytes `fill` writes for `x`, allocated with `gpa`.
fn encode(gpa: Allocator, x: anytype, comptime fill: fn (*Out, @TypeOf(x)) void) Allocator.Error![]u8 {
    var size = Out{};
    fill(&size, x);
    const buf = try gpa.alloc(u8, size.n);
    var o = Out{ .buf = buf };
    fill(&o, x);
    return buf;
}

fn fillTarget(o: *Out, t: Target) void {
    o.byte(table.live_version);
    o.str(t.label);
    o.str(t.kind);
    o.strs(t.deps);
    o.strs(t.srcs);
}

pub fn encodeTarget(gpa: Allocator, t: Target) Allocator.Error![]u8 {
    return encode(gpa, t, fillTarget);
}

fn fillEdge(o: *Out, other: []const u8) void {
    o.byte(table.live_version);
    o.str(other);
}

/// An `edges` value holds the destination's label, an `edges_rev` value the source's: the label of the other end, so a scan of one target's
/// edges names them without another read, and a dependency outside the graph's cell (which has no `targets` row) is still named.
pub fn encodeEdge(gpa: Allocator, other: []const u8) Allocator.Error![]u8 {
    return encode(gpa, other, fillEdge);
}

fn fillFile(o: *Out, f: File) void {
    o.byte(table.live_version);
    o.str(f.path);
    o.strs(f.owners);
    o.str(f.language);
    o.byte(@intFromEnum(f.state));
    o.bytes(&f.sha256);
    o.varint(f.symbols);
}

pub fn encodeFile(gpa: Allocator, f: File) Allocator.Error![]u8 {
    return encode(gpa, f, fillFile);
}

/// What a reader refuses, by name. `UnknownRowVersion`: the first byte is not 0x00 (a tombstone included: a reader never decodes one).
/// `BadRow`: the bytes end inside a field, or a file state is not one this table defines.
pub const RowError = error{ UnknownRowVersion, BadRow };

/// Reads the fields of one value in order. Strings are slices of the value.
const Cursor = struct {
    data: []const u8,
    pos: usize = 1,

    fn start(v: []const u8) RowError!Cursor {
        if (v.len == 0) return error.BadRow;
        if (v[0] != table.live_version) return error.UnknownRowVersion;
        return .{ .data = v };
    }

    fn varint(c: *Cursor) RowError!u64 {
        return table.decodeVarint(c.data, &c.pos) orelse error.BadRow;
    }

    fn bytes(c: *Cursor, n: u64) RowError![]const u8 {
        if (n > c.data.len - c.pos) return error.BadRow;
        const s = c.data[c.pos..][0..@intCast(n)];
        c.pos += s.len;
        return s;
    }

    fn str(c: *Cursor) RowError![]const u8 {
        return c.bytes(try c.varint());
    }

    /// The list, allocated with `a`.
    fn strs(c: *Cursor, a: Allocator) (Allocator.Error || RowError)![]const []const u8 {
        const n = try c.varint();
        // Each string is at least one byte (its length), so a count above the bytes left is refused before anything is allocated.
        if (n > c.data.len - c.pos) return error.BadRow;
        const out = try a.alloc([]const u8, @intCast(n));
        errdefer a.free(out);
        for (out) |*s| s.* = try c.str();
        return out;
    }
};

/// A `targets` value. The lists are allocated with `a` (free them with `freeTarget`); the strings are slices of `v`.
pub fn decodeTarget(a: Allocator, v: []const u8) (Allocator.Error || RowError)!Target {
    var c = try Cursor.start(v);
    const label = try c.str();
    const kind = try c.str();
    const deps = try c.strs(a);
    errdefer a.free(deps);
    return .{ .label = label, .kind = kind, .deps = deps, .srcs = try c.strs(a) };
}

pub fn freeTarget(a: Allocator, t: Target) void {
    a.free(t.deps);
    a.free(t.srcs);
}

/// An `edges` or `edges_rev` value: the label of the other end, a slice of `v`.
pub fn decodeEdge(v: []const u8) RowError![]const u8 {
    var c = try Cursor.start(v);
    return c.str();
}

/// A `files` value. `owners` is allocated with `a` (free it); the strings are slices of `v`.
pub fn decodeFile(a: Allocator, v: []const u8) (Allocator.Error || RowError)!File {
    var c = try Cursor.start(v);
    const path = try c.str();
    const owners = try c.strs(a);
    errdefer a.free(owners);
    const lang = try c.str();
    const state = std.meta.intToEnum(FileState, (try c.bytes(1))[0]) catch return error.BadRow;
    const digest = try c.bytes(32);
    return .{ .path = path, .owners = owners, .language = lang, .state = state, .sha256 = digest[0..32].*, .symbols = try c.varint() };
}

/// The language of a path, from its extension (the table in docs/build-graph-tables.md); empty when the table does not know it.
pub fn language(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return "";
    const ext = base[dot + 1 ..];
    for (languages) |l| {
        if (std.mem.eql(u8, l[0], ext)) return l[1];
    }
    return "";
}

/// Extension (exact, case included) to language.
pub const languages = [_][2][]const u8{
    .{ "bxl", "starlark" },
    .{ "bzl", "starlark" },
    .{ "c", "c" },
    .{ "cc", "cpp" },
    .{ "cjs", "javascript" },
    .{ "cpp", "cpp" },
    .{ "cxx", "cpp" },
    .{ "go", "go" },
    .{ "h", "c" },
    .{ "hpp", "cpp" },
    .{ "java", "java" },
    .{ "js", "javascript" },
    .{ "json", "json" },
    .{ "md", "markdown" },
    .{ "mjs", "javascript" },
    .{ "mojo", "mojo" },
    .{ "proto", "protobuf" },
    .{ "py", "python" },
    .{ "rs", "rust" },
    .{ "star", "starlark" },
    .{ "toml", "toml" },
    .{ "ts", "typescript" },
    .{ "tsx", "typescript" },
    .{ "txt", "text" },
    .{ "yaml", "yaml" },
    .{ "yml", "yaml" },
    .{ "zig", "zig" },
    .{ "🔥", "mojo" },
};

/// Writes every live row of the five tables a reader sees, in table and key order, one line each: `<table> <key hex> <value hex>`. Two
/// manifests whose dumps are equal answer every read the same.
pub fn dump(reader: anytype, w: *std.Io.Writer) anyerror!void {
    for (names) |name| {
        var s = try reader.scan(name, "", null);
        defer s.deinit();
        while (try s.next()) |e| try w.print("{s} {x} {x}\n", .{ name, e.key, e.value });
    }
}
