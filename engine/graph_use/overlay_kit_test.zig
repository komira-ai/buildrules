//! What the tests of overlays share: the base graph of a checkout written to a store in memory, the overlay of another checkout made on it
//! (`Run`), the graph of that checkout made in full (`full`), a base graph with one row changed (`rewritten`), an analyzer that counts the
//! packages it is asked for, stores that fail, and reads of a graph through engine/query's `Stored`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const query = @import("query");
const bg = @import("buck2_graph");
const kit = @import("kit_test.zig");
const analysis = @import("analysis.zig");
const overlay = @import("overlay.zig");
const produce = @import("produce.zig");
const gs = bg.graph;
const mf = gs.manifest;
const table = gs.table;
const t = std.testing;

pub const space = "main";

/// A base graph of `before` at trunk 1 in a store of its own, and the checkout `after` an overlay is made of.
pub const Run = struct {
    store: query.write_graph.MemoryStore,
    base: gs.Digest,
    after: kit.Fixture,

    pub fn init(r: *Run, a: Allocator, before: []const kit.File, after: []const kit.File) !void {
        r.store = .{ .a = a };
        var old: kit.Fixture = undefined;
        try old.init(a, before);
        r.base = (try kit.writeFull(a, &old, r.store.store(), space, 1, null)).digest;
        try r.after.init(a, after);
    }

    /// The overlay of `edited` on the base, with `analyzer` (null: in this process).
    pub fn overlayOf(r: *Run, a: Allocator, edited: []const []const u8, analyzer: ?overlay.Analyzer, why: *[]const u8) !overlay.Made {
        return r.overlayOn(a, r.base, r.store.store(), edited, analyzer, why);
    }

    /// The overlay of `edited` on the base of the manifest `digest`, written through `store`.
    pub fn overlayOn(r: *Run, a: Allocator, digest: gs.Digest, store: gs.ObjectStore, edited: []const []const u8, analyzer: ?overlay.Analyzer, why: *[]const u8) !overlay.Made {
        var reader = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
        defer reader.deinit();
        return overlay.overlay(a, .{ .produce = r.after.options(t.allocator, null), .analyzer = analyzer }, &reader, store, space, edited, why);
    }

    /// The graph of `after` made in full, written to a space of its own of the same store: its digest.
    pub fn full(r: *Run, a: Allocator) !gs.Digest {
        return (try kit.writeFull(a, &r.after, r.store.store(), "full", 1, null)).digest;
    }

    /// Passes when the overlay `made` reads, table by table and row for row, as the graph of `after` made in full.
    pub fn expectFull(r: *Run, a: Allocator, made: overlay.Made) !void {
        const full_digest = try r.full(a);
        try t.expectEqualStrings(try kit.dump(a, r.store.store(), "full", full_digest), try kit.dump(a, r.store.store(), space, made.digest));
    }

    /// A reader of the graph of the manifest `digest` through engine/query's `Stored`; the caller deinits it.
    pub fn stored(r: *Run, a: Allocator, digest: gs.Digest) !query.Stored {
        var why: []const u8 = "";
        return query.Stored.open(t.allocator, a, r.store.store(), space, .{ .manifest = digest }, r.after.resolver, &why);
    }
};

/// kit.zig's `world` with `q` holding `solo`, a target of the rule `dirs` (`dirs.bzl`, whose sources may be directories) that names the
/// directory `q/data` and the file `q/data/one.txt` in it.
pub fn directoryWorld(a: Allocator) ![]const kit.File {
    var files = try kit.world(a);
    files = try kit.adding(a, files, "dirs.bzl", "def _none(ctx):\n    return [DefaultInfo()]\ndirs = rule(impl = _none, attrs = {\"srcs\": attrs.list(attrs.source(allow_directory = True), default = [])})\n");
    files = try kit.replacing(a, files, "q/BUCK", "load(\"//:defs.bzl\", \"lib\")\nload(\"//:dirs.bzl\", \"dirs\")\nlib(name = \"top\", deps = [\"//p:lib\"], visibility = [\"PUBLIC\"])\ndirs(name = \"solo\", srcs = [\"data\", \"data/one.txt\"])\n");
    return kit.adding(a, files, "q/data/one.txt", "one\n");
}

/// Who reaches `lib.bzl` through the rule files of `chain`: `q`'s build file through `top.bzl`, or the root's through `mid.bzl`.
pub const Reacher = enum { q, root };

/// kit.zig's `world` with a chain of rule files: `lib.bzl` loads `defs.bzl`; `mid.bzl` and `side.bzl` each load `lib.bzl`; `top.bzl` loads
/// both; `p`'s build file loads `lib.bzl`, and `reacher`'s build file reaches it through the chain. The checkout after it has `p` load
/// `defs.bzl` again: whether the edge from `lib.bzl` to `defs.bzl` is still followed is read up the chain.
pub fn chain(a: Allocator, reacher: Reacher) ![2][]const kit.File {
    var files = try kit.world(a);
    files = try kit.adding(a, files, "lib.bzl", "load(\"//:defs.bzl\", _lib = \"lib\")\nlib = _lib\n");
    files = try kit.adding(a, files, "mid.bzl", "load(\"//:lib.bzl\", _lib = \"lib\")\nlib = _lib\n");
    files = try kit.adding(a, files, "side.bzl", "load(\"//:lib.bzl\", _lib = \"lib\")\nlib = _lib\n");
    files = try kit.adding(a, files, "top.bzl", "load(\"//:mid.bzl\", _lib = \"lib\")\nload(\"//:side.bzl\", _side = \"lib\")\nlib = _lib\n");
    files = try kit.replacing(a, files, "p/BUCK", try std.mem.replaceOwned(u8, a, kit.p_build, "load(\"//:defs.bzl\", \"gen\", \"lib\")", "load(\"//:defs.bzl\", \"gen\")\nload(\"//:lib.bzl\", \"lib\")"));
    switch (reacher) {
        .q => files = try kit.replacing(a, files, "q/BUCK", try std.mem.replaceOwned(u8, a, kit.q_build, "load(\"//:defs.bzl\", \"lib\")", "load(\"//:top.bzl\", \"lib\")")),
        .root => files = try kit.replacing(a, files, "BUCK", try std.mem.replaceOwned(u8, a, kit.root_build, "load(\"//:defs.bzl\", \"lib\")", "load(\"//:mid.bzl\", \"lib\")")),
    }
    return .{ files, try kit.replacing(a, files, "p/BUCK", kit.p_build) };
}

/// The label `//package:name` of the root cell.
pub fn id(package: []const u8, name: []const u8) query.graph.Id {
    return .{ .label = .{ .cell = "root", .package = package, .name = name } };
}

/// The labels of `ids`, as text, sorted.
pub fn texts(a: Allocator, ids: []const query.graph.Id) ![]const []const u8 {
    const out = try a.alloc([]const u8, ids.len);
    for (ids, out) |x, *s| s.* = try x.text(a);
    std.mem.sort([]const u8, out, {}, lessString);
    return out;
}

fn lessString(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

pub fn expectTexts(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

/// The names of the delta tables `made` wrote, in order.
pub fn tableNames(a: Allocator, made: overlay.Made) ![]const []const u8 {
    const out = try a.alloc([]const u8, made.tables.len);
    for (made.tables, out) |x, *n| n.* = x.name;
    return out;
}

/// An analyzer that records each package it is asked for and hands it to analysis.zig's `run` in this process, or answers `answer` when set.
pub const Counting = struct {
    o: produce.Options,
    asked: std.ArrayList([]const u8) = .empty,
    a: Allocator,
    /// The bytes answered for every package, instead of its analysis.
    answer: ?[]const u8 = null,
    /// Answer `error.Refused` with this reason.
    refuse: ?[]const u8 = null,

    pub fn analyzer(c: *Counting) overlay.Analyzer {
        return .{ .ctx = c, .analyze = analyze };
    }

    fn analyze(ctx: *anyopaque, a: Allocator, package: labels.CellPath, why: *[]const u8) overlay.Error![]const u8 {
        const c: *Counting = @ptrCast(@alignCast(ctx));
        try c.asked.append(c.a, try package.text(c.a));
        if (c.refuse) |r| {
            why.* = r;
            return error.Refused;
        }
        if (c.answer) |bytes| return bytes;
        const check_corpus = @import("check_corpus");
        return analysis.run(a, c.o, try check_corpus.evaluate.natives(a), package);
    }
};

/// The manifest of the graph of `digest` in `space` of `store` written again, with the row of `key` in table `name` given the value
/// `value` (a new row when the table has none under `key`), or taken away when `value` is null: its digest. The head is left as it is.
pub fn rewritten(a: Allocator, store: gs.ObjectStore, digest: gs.Digest, name: []const u8, key: []const u8, value: ?[]const u8) !gs.Digest {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    const m = r.manifest();
    var refs: std.ArrayList(mf.TableRef) = .empty;
    for (m.schema) |s| {
        var rows: std.ArrayList(table.Entry) = .empty;
        for (try kit.tableRows(a, store, space, digest, s.table)) |e| {
            if (std.mem.eql(u8, s.table, name) and std.mem.eql(u8, e.key, key)) continue;
            try rows.append(a, e);
        }
        if (std.mem.eql(u8, s.table, name)) if (value) |v| try rows.append(a, .{ .key = key, .value = v });
        std.mem.sort(table.Entry, rows.items, {}, lessEntry);
        if (rows.items.len == 0) continue;
        try refs.append(a, try putBase(a, store, s.table, rows.items));
    }
    const out: mf.Manifest = .{ .trunk = m.trunk, .tables = refs.items, .schema = try a.dupe(mf.SchemaEntry, m.schema) };
    return mf.put(t.allocator, store, space, &out);
}

/// The graph of `digest` written again with its manifest's schema `schema`, and its tables of the names `schema` lists.
pub fn withSchema(a: Allocator, store: gs.ObjectStore, digest: gs.Digest, schema: []const mf.SchemaEntry) !gs.Digest {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    const m = r.manifest();
    var refs: std.ArrayList(mf.TableRef) = .empty;
    for (m.tables) |x| {
        for (schema) |s| {
            if (std.mem.eql(u8, s.table, x.name)) try refs.append(a, x);
        }
    }
    const out: mf.Manifest = .{ .trunk = m.trunk, .tables = refs.items, .schema = schema };
    return mf.put(t.allocator, store, space, &out);
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

fn putBase(a: Allocator, store: gs.ObjectStore, name: []const u8, entries: []const table.Entry) !mf.TableRef {
    var aw: std.Io.Writer.Allocating = .init(a);
    var w = table.TableWriter.init(a, &aw.writer, .{});
    for (entries) |e| try w.add(e.key, e.value);
    try w.finish();
    const bytes = aw.written();
    const d = gs.object_store.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    store.put_create_only(key, bytes) catch |e| if (e != error.Exists) return e;
    return .{ .name = name, .level = 1, .key = key, .sha256 = d, .size = bytes.len, .first_key = entries[0].key, .last_key = entries[entries.len - 1].key, .kind = .base };
}

/// A store over `inner` whose reads of a range fail with `read_error` once `fail_reads` is set or from the `fail_read`th on, and whose
/// create-only puts fail from the `fail_put`th on.
pub const Failing = struct {
    inner: gs.ObjectStore,
    fail_reads: bool = false,
    fail_read: ?usize = null,
    read_error: anyerror = error.Unavailable,
    reads: usize = 0,
    fail_put: ?usize = null,
    puts: usize = 0,

    pub fn store(f: *Failing) gs.ObjectStore {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = gs.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn cast(ctx: *anyopaque) *Failing {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return cast(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const f = cast(ctx);
        defer f.reads += 1;
        if (f.fail_reads) return f.read_error;
        if (f.fail_read) |n| if (f.reads >= n) return f.read_error;
        return f.inner.vtable.get_range(f.inner.ctx, key, offset, out);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const f = cast(ctx);
        defer f.puts += 1;
        if (f.fail_put) |n| if (f.puts >= n) return error.Unavailable;
        return f.inner.vtable.put_create_only(f.inner.ctx, key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, tag: gs.object_store.Tag) anyerror!void {
        return cast(ctx).inner.vtable.put_replace(cast(ctx).inner.ctx, key, bytes, tag);
    }
};
