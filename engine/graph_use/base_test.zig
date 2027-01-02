//! base.zig: the base graph of a delta read whole from a reader, and the refusals of a base that was not made by `graph build`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const query = @import("query");
const base = @import("base.zig");
const kit = @import("kit_test.zig");
const gs = bg.graph;
const mf = gs.manifest;
const table = gs.table;
const t = std.testing;

/// The manifest, at trunk 4, of a graph that lists the tables `names` (sorted) and `refs`, written to `space` of `store`.
fn listing(a: Allocator, store: gs.ObjectStore, names: []const []const u8, refs: []const mf.TableRef) !gs.Digest {
    const schema = try a.alloc(mf.SchemaEntry, names.len);
    for (names, schema) |n, *s| s.* = .{ .table = n, .version = 1 };
    return mf.put(t.allocator, store, "crafted", &.{ .trunk = 4, .tables = refs, .schema = schema });
}

const all_tables = [_][]const u8{ "attrs", "configured", "edges", "edges_rev", "files", "targets", "validity" };

/// Reads the base of the manifest `digest` of the space `space`.
fn readIn(a: Allocator, store: gs.ObjectStore, space: []const u8, digest: gs.Digest, why: *[]const u8) !base.Base {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    return base.read(a, &r, why);
}

/// Reads the base of the manifest `digest` of the space `crafted`.
fn readOf(a: Allocator, store: gs.ObjectStore, digest: gs.Digest, why: *[]const u8) !base.Base {
    return readIn(a, store, "crafted", digest, why);
}

test "base: a base that lists the tables a delta reads is read, with a table configured when it lists one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var why: []const u8 = "";
    const bare = try listing(a, store.store(), &.{ "attrs", "edges", "edges_rev", "files", "targets", "validity" }, &.{});
    const without = try readOf(a, store.store(), bare, &why);
    try t.expectEqual(@as(u64, 4), without.trunk);
    try t.expectEqual(@as(usize, 0), without.validity.len);
    try t.expect(without.configured == null);
    const full = try listing(a, store.store(), &all_tables, &.{});
    const with = try readOf(a, store.store(), full, &why);
    try t.expect(with.configured != null);
    try t.expectEqual(@as(usize, 0), with.configured.?.len);
}

test "base: a base that lists no table of those a delta needs is refused, naming the first it lacks" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var why: []const u8 = "";
    for ([_][]const u8{ "validity", "attrs", "targets", "files" }) |lacking| {
        var names: std.ArrayList([]const u8) = .empty;
        for (all_tables) |n| {
            if (!std.mem.eql(u8, n, lacking)) try names.append(a, n);
        }
        const d = try listing(a, store.store(), names.items, &.{});
        try t.expectError(error.Refused, readOf(a, store.store(), d, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the base graph lists no `{s}` table: a delta is made on a graph `graph build` wrote", .{lacking}), why);
    }
    // Several lacking: the first of the tables in the order a delta reads them.
    const d = try listing(a, store.store(), &.{ "edges", "edges_rev" }, &.{});
    try t.expectError(error.Refused, readOf(a, store.store(), d, &why));
    try t.expectEqualStrings("the base graph lists no `validity` table: a delta is made on a graph `graph build` wrote", why);
}

test "base: a table of the base that cannot be read refuses it, naming the table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var why: []const u8 = "";
    // The manifest names an object the store does not hold, as a table of each of the names a delta reads.
    for ([_][]const u8{ "validity", "attrs", "targets", "files", "configured" }) |name| {
        const d = try listing(a, store.store(), &all_tables, &.{unheld(name)});
        try t.expectError(error.Refused, readOf(a, store.store(), d, &why));
        try t.expect(std.mem.startsWith(u8, why, try std.fmt.allocPrint(a, "cannot read the table `{s}` of the base graph: ", .{name})));
    }
}

/// The reference to a table `name` whose object the store does not hold.
fn unheld(name: []const u8) mf.TableRef {
    return .{ .name = name, .level = 0, .key = "graph/crafted/t/absent", .sha256 = @splat(0), .size = 1, .first_key = "a", .last_key = "b", .kind = .base };
}

/// The reference to a table `name` whose object holds the rows `a` and `b`, each in a data block of its own, the second block altered: the
/// open of the table and the read of its first block succeed, and the read of the second fails. The object is put in `store` under `key`.
fn corrupted(a: Allocator, store: *query.write_graph.MemoryStore, name: []const u8, key: []const u8) !mf.TableRef {
    var out: std.Io.Writer.Allocating = .init(a);
    var w = table.TableWriter.init(t.allocator, &out.writer, .{ .block_size = 1 });
    defer w.deinit();
    try w.add("a", "x");
    try w.add("b", "y");
    try w.finish();
    const bytes = try a.dupe(u8, out.written());
    // A block of one entry is its three lengths, its key, its value, one restart, their count and the five bytes of the trailer: 18 bytes. The
    // second block starts at 18; its length byte is changed.
    bytes[20] ^= 0xff;
    try store.objects.put(a, key, bytes);
    return .{ .name = name, .level = 0, .key = key, .sha256 = @splat(0), .size = bytes.len, .first_key = "a", .last_key = "b", .kind = .base };
}

test "base: a table whose rows cannot be read to the end is refused, naming the table and what failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var why: []const u8 = "";
    const bad = try corrupted(a, &store, "files", "graph/crafted/t/corrupted");
    const d = try listing(a, store.store(), &all_tables, &.{bad});
    try t.expectError(error.Refused, readOf(a, store.store(), d, &why));
    try t.expectEqualStrings("cannot read the table `files` of the base graph: BlockCrc", why);
}

test "base: find answers the row of a key among rows sorted by key, wherever it is, and none for a key that is not there" {
    const rows = [_]table.Entry{
        .{ .key = "b", .value = "1" },
        .{ .key = "d", .value = "2" },
        .{ .key = "f", .value = "3" },
        .{ .key = "h", .value = "4" },
    };
    for (rows) |r| try t.expectEqualStrings(r.value, base.find(&rows, r.key).?.value);
    for ([_][]const u8{ "a", "c", "e", "g", "i", "" }) |absent| try t.expect(base.find(&rows, absent) == null);
    try t.expect(base.find(&.{}, "a") == null);
}

test "base: a package row names the targets of its package in the order the row holds them, and a missing or unreadable row is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.world(a));
    const written = try kit.writeFull(a, &f, store.store(), "main", 1, null);
    const b = try kit.readBase(a, store.store(), "main", written.digest);
    var why: []const u8 = "";

    const q = try base.packageRow(a, b, "root//q", &why);
    try t.expectEqual(@as(usize, 2), q.labels.len);
    try t.expect(std.mem.eql(u8, q.labels[0], "root//q:top") or std.mem.eql(u8, q.labels[0], "root//q:solo"));
    try t.expect(std.mem.eql(u8, q.labels[1], "root//q:top") or std.mem.eql(u8, q.labels[1], "root//q:solo"));
    try t.expect(!std.mem.eql(u8, q.labels[0], q.labels[1]));
    // The package of the root directory has a label with no directory in it.
    const root = try base.packageRow(a, b, "root//", &why);
    try t.expectEqual(@as(usize, 1), root.labels.len);
    try t.expectEqualStrings("root//:all", root.labels[0]);

    try t.expectError(error.Refused, base.packageRow(a, b, "root//nowhere", &why));
    try t.expectEqualStrings("the base graph has no `attrs` row of the package `root//nowhere`", why);

    // The row of `root//q` holds bytes no package row decodes from.
    var corrupt = b;
    const attrs = try a.dupe(table.Entry, b.attrs);
    for (attrs) |*e| {
        if (std.mem.eql(u8, e.key, &bg.attrs.key(bg.attrs.package_row, table.keys.h64("root//q")))) e.value = "\xff";
    }
    corrupt.attrs = attrs;
    try t.expectError(error.Refused, base.packageRow(a, corrupt, "root//q", &why));
    try t.expect(std.mem.startsWith(u8, why, "an `attrs` package row of the base graph cannot be read: "));
    try t.expectError(error.OutOfMemory, base.packageRow(t.failing_allocator, corrupt, "root//q", &why));
}

test "base: what cannot be read of a row is refused with the name of the reason, and running out of memory is not a refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    try t.expect(base.unreadable(a, &why, "a row", error.BadRow) == error.Refused);
    try t.expectEqualStrings("a row cannot be read: BadRow", why);
    why = "";
    try t.expect(base.unreadable(a, &why, "a row", error.OutOfMemory) == error.OutOfMemory);
    try t.expectEqualStrings("", why);
    try t.expect(base.refuse(a, &why, "no {s} of {d}", .{ "row", 3 }) == error.Refused);
    try t.expectEqualStrings("no row of 3", why);
}

/// The bases the sweep reads, made before it: each in a store of its own of `a`, which the sweep does not refuse.
const Swept = struct {
    store: gs.ObjectStore,
    /// A graph made in full, in the space `main`.
    real: gs.Digest,
    /// Crafted manifests, in the space `crafted`: one with no row, one lacking a table, one whose object is absent, one whose object is
    /// damaged.
    empty: gs.Digest,
    lacking: gs.Digest,
    missing: gs.Digest,
    damaged: gs.Digest,

    fn run(s: Swept, a: Allocator, refused: bool) !void {
        var why: []const u8 = "";
        const got = try readOf(a, s.store, s.empty, &why);
        const real = try readIn(a, s.store, "main", s.real, &why);
        for ([_]gs.Digest{ s.lacking, s.missing, s.damaged }) |d| {
            if (readOf(a, s.store, d, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
        }
        if (refused) return;
        try t.expectEqual(@as(u64, 4), got.trunk);
        try t.expect(real.configured != null);
        try t.expect(real.validity.len != 0 and real.attrs.len != 0 and real.targets.len != 0 and real.files.len != 0);
    }
};

test "base: with each allocation refused in turn, the base is read or runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, try kit.mini(a));
    const made = try kit.writeFull(a, &f, store.store(), "main", 1, kit.configure);
    const damaged = try corrupted(a, &store, "files", "graph/crafted/t/corrupted");
    const s: Swept = .{
        .store = store.store(),
        .real = made.digest,
        .empty = try listing(a, store.store(), &all_tables, &.{}),
        .lacking = try listing(a, store.store(), &.{"edges"}, &.{}),
        .missing = try listing(a, store.store(), &all_tables, &.{unheld("attrs")}),
        .damaged = try listing(a, store.store(), &all_tables, &.{damaged}),
    };
    try kit.sweep(s, Swept.run);
}
