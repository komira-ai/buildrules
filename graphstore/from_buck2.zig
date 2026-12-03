//! The first producer of the build graph tables (docs/build-graph-tables.md): Buck2's graph of one commit, read from the output of
//! `buck2 uquery '//...' --output-all-attributes --json`, written as the four tables of graph_tables.zig, a manifest and the head.
//!
//! `build` turns the uquery output into the rows of the four tables, sorted by key: one `targets` row per target of the graph's cell, one
//! `edges` and one `edges_rev` row per entry of a target's `buck.deps`, and one `files` row per source file a target names (its digest read
//! from the checkout). It refuses two different labels or paths with one h64 (`error.HashCollision`): a key names one thing.
//!
//! `writeBase` writes the rows as one base set (a table per name) for trunk N; `writeDelta` reads the graph of a base manifest and writes only
//! the rows that changed, with a tombstone for each row that is gone, as a delta on it for a later trunk. Both write the manifest and move the
//! head. The same input gives the same bytes: rows are sorted, and nothing depends on time or on the order of a hash map.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const table = @import("table.zig");
const keys = @import("keys.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const hd = @import("head.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const Bulk = @import("bulk.zig").Bulk;

pub const Options = struct {
    /// The cell whose targets make the graph: the repository's root cell, whose directory is the root of the checkout. Targets of other cells
    /// are left out (a dependency on one is still an edge).
    cell: []const u8,
    /// The hash of labels and paths. Only a test sets it, to force two names onto one h64.
    hash: gt.HashFn = keys.h64,
};

/// What the producer refuses, by name. `BadUquery`: the input is not JSON, not an object of targets, or a target's attributes are not an
/// object or its `buck.deps` holds something other than strings. `BadLabel`: a label without `//` or `:`. `MissingAttribute`: a target with no
/// `buck.type` string or no `buck.deps` list. `HashCollision`: two labels, or two paths, with one h64. `TrunkOrder`: a delta whose trunk is not
/// the one after its base's (the head moves one trunk at a time). `BaseSchema`: a base manifest that does not list the four tables at version 1.
pub const Error = error{ BadUquery, BadLabel, MissingAttribute, HashCollision, TrunkOrder, BaseSchema };

/// What a refusal names (a label, an attribute, the two names of a collision), for the message.
pub const Problem = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    pub fn text(p: *const Problem) []const u8 {
        return p.buf[0..p.len];
    }

    /// Sets the text, the parts one after another; one too long for the room is left empty, and the error name alone is the message.
    fn set(p: ?*Problem, parts: []const []const u8) void {
        const q = p orelse return;
        var w = std.Io.Writer.fixed(&q.buf);
        for (parts) |s| w.writeAll(s) catch {
            q.len = 0;
            return;
        };
        q.len = w.end;
    }
};

/// A label as Buck2 prints it: `cell//package:name`.
pub const Label = struct { cell: []const u8, pkg: []const u8, name: []const u8 };

/// The parts of `s`, or null when it has no `//`, nothing before it, no `:` after it, or nothing after the `:`.
pub fn parseLabel(s: []const u8) ?Label {
    const sep = std.mem.indexOf(u8, s, "//") orelse return null;
    const rest = s[sep + 2 ..];
    const colon = std.mem.indexOfScalar(u8, rest, ':') orelse return null;
    if (sep == 0 or colon + 1 == rest.len) return null;
    return .{ .cell = s[0..sep], .pkg = rest[0..colon], .name = rest[colon + 1 ..] };
}

/// The path from the repository root of a source file of a target in package `pkg` of `cell`, or null when `s` is not one. Buck2 prints a
/// source file as `cell//package/relative` (`cell///relative` in the root package); a label (`:`), a pattern (`...`) or a string that does not
/// start with the package is not a source file.
pub fn sourcePath(cell: []const u8, pkg: []const u8, s: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, s, cell)) return null;
    const after = s[cell.len..];
    if (!std.mem.startsWith(u8, after, "//")) return null;
    const in_cell = after[2..];
    if (!std.mem.startsWith(u8, in_cell, pkg) or in_cell.len == pkg.len or in_cell[pkg.len] != '/') return null;
    const rel = in_cell[pkg.len + 1 ..];
    if (rel.len == 0 or std.mem.indexOfScalar(u8, rel, ':') != null) return null;
    if (std.mem.eql(u8, rel, "...") or std.mem.endsWith(u8, rel, "/...")) return null;
    return if (pkg.len == 0) rel else in_cell;
}

/// Attributes whose strings are never source files: Buck2's own (`buck.*`), and the visibility patterns (`cell//package/...` is a pattern).
fn skipAttribute(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "buck.") or std.mem.eql(u8, name, "visibility") or std.mem.eql(u8, name, "within_view");
}

/// Every source file of the target among the strings of `v` (keys of objects included), appended to `out`.
fn collectSources(a: Allocator, out: *std.ArrayList([]const u8), l: Label, v: std.json.Value) Allocator.Error!void {
    switch (v) {
        .string => |s| if (sourcePath(l.cell, l.pkg, s)) |p| try out.append(a, p),
        .array => |arr| for (arr.items) |x| try collectSources(a, out, l, x),
        .object => |o| for (o.keys(), o.values()) |k, x| {
            if (sourcePath(l.cell, l.pkg, k)) |p| try out.append(a, p);
            try collectSources(a, out, l, x);
        },
        else => {},
    }
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Sorts `items` and drops repeats; returns the distinct items.
fn sortUnique(items: [][]const u8) [][]const u8 {
    std.mem.sort([]const u8, items, {}, lessStr);
    var n: usize = 0;
    for (items) |s| {
        if (n > 0 and std.mem.eql(u8, items[n - 1], s)) continue;
        items[n] = s;
        n += 1;
    }
    return items[0..n];
}

/// The h64 of every name seen, so two names with one h64 are found.
const Names = struct {
    map: std.AutoHashMapUnmanaged(gt.H64, []const u8) = .empty,

    fn add(n: *Names, a: Allocator, hash: gt.HashFn, s: []const u8, what: []const u8, problem: ?*Problem) (Allocator.Error || Error)!gt.H64 {
        const h = hash(s);
        const gop = try n.map.getOrPut(a, h);
        if (!gop.found_existing) {
            gop.value_ptr.* = s;
        } else if (!std.mem.eql(u8, gop.value_ptr.*, s)) {
            const hex = std.fmt.bytesToHex(h, .lower);
            Problem.set(problem, &.{ "the ", what, " ", gop.value_ptr.*, " and ", s, " have one h64, ", &hex });
            return error.HashCollision;
        }
        return h;
    }
};

/// The rows of the four tables, sorted by key, in the arena.
pub const Graph = struct {
    arena: Bulk,
    rows: [names_len][]table.Entry,

    const names_len = gt.names.len;

    pub fn deinit(g: *Graph) void {
        g.arena.deinit();
    }

    pub fn of(g: *const Graph, id: gt.Id) []const table.Entry {
        return g.rows[@intFromEnum(id)];
    }
};

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// The state and digest of `path` in the checkout `repo` (graph_tables.zig `FileState`). The file is read whole, with `gpa`, and freed.
pub fn hashPath(gpa: Allocator, repo: std.fs.Dir, path: []const u8) !struct { state: gt.FileState, sha256: [32]u8 } {
    const none: [32]u8 = @splat(0);
    const data = repo.readFileAlloc(gpa, path, std.math.maxInt(usize)) catch |e| switch (e) {
        error.FileNotFound, error.NotDir => return .{ .state = .absent, .sha256 = none },
        error.IsDir => return .{ .state = .directory, .sha256 = none },
        else => return e,
    };
    defer gpa.free(data);
    var d: [32]u8 = undefined;
    Sha256.hash(data, &d, .{});
    return .{ .state = .file, .sha256 = d };
}

/// The rows of the graph of `opts.cell` in `json` (the uquery output), the files' digests read from the checkout `repo`. On a refusal,
/// `problem` (when given) says what was refused.
pub fn build(gpa: Allocator, json: []const u8, repo: std.fs.Dir, opts: Options, problem: ?*Problem) anyerror!Graph {
    var arena = Bulk.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        Problem.set(problem, &.{ "the uquery output is not JSON (", @errorName(e), ")" });
        return error.BadUquery;
    };
    if (root != .object) {
        Problem.set(problem, &.{"the uquery output is not an object of targets"});
        return error.BadUquery;
    }

    var targets: std.ArrayList(gt.Target) = .empty;
    // Path -> the targets that name it, in the order met (sorted below).
    var owners: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    for (root.object.keys(), root.object.values()) |label, attrs| {
        const l = parseLabel(label) orelse {
            Problem.set(problem, &.{ label, " is not a label" });
            return error.BadLabel;
        };
        if (!std.mem.eql(u8, l.cell, opts.cell)) continue;
        if (attrs != .object) {
            Problem.set(problem, &.{ "the attributes of ", label, " are not an object" });
            return error.BadUquery;
        }
        const kind = attrs.object.get("buck.type") orelse .null;
        if (kind != .string) {
            Problem.set(problem, &.{ label, " has no buck.type string" });
            return error.MissingAttribute;
        }
        const deps_v = attrs.object.get("buck.deps") orelse .null;
        if (deps_v != .array) {
            Problem.set(problem, &.{ label, " has no buck.deps list" });
            return error.MissingAttribute;
        }
        const deps = try a.alloc([]const u8, deps_v.array.items.len);
        for (deps_v.array.items, deps) |d, *out| {
            if (d != .string) {
                Problem.set(problem, &.{ "a buck.deps entry of ", label, " is not a string" });
                return error.BadUquery;
            }
            if (parseLabel(d.string) == null) {
                Problem.set(problem, &.{ d.string, " (a buck.deps entry of ", label, ") is not a label" });
                return error.BadLabel;
            }
            out.* = d.string;
        }
        var srcs: std.ArrayList([]const u8) = .empty;
        for (attrs.object.keys(), attrs.object.values()) |name, v| {
            if (!skipAttribute(name)) try collectSources(a, &srcs, l, v);
        }
        const t = gt.Target{ .label = label, .kind = kind.string, .deps = sortUnique(deps), .srcs = sortUnique(srcs.items) };
        try targets.append(a, t);
        for (t.srcs) |p| {
            const gop = try owners.getOrPut(a, p);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, label);
        }
    }

    var rows: [Graph.names_len]std.ArrayList(table.Entry) = @splat(.empty);
    var labels: Names = .{};
    for (targets.items) |t| {
        const h = try labels.add(a, opts.hash, t.label, "labels", problem);
        try rows[@intFromEnum(gt.Id.targets)].append(a, .{ .key = try a.dupe(u8, &h), .value = try gt.encodeTarget(a, t) });
        for (t.deps) |d| {
            const dh = try labels.add(a, opts.hash, d, "labels", problem);
            try rows[@intFromEnum(gt.Id.edges)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, h, dh)), .value = try gt.encodeEdge(a, d) });
            try rows[@intFromEnum(gt.Id.edges_rev)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, dh, h)), .value = try gt.encodeEdge(a, t.label) });
        }
    }
    var paths: Names = .{};
    for (owners.keys(), owners.values()) |p, *by| {
        const h = try paths.add(a, opts.hash, p, "paths", problem);
        const st = try hashPath(gpa, repo, p);
        const f = gt.File{ .path = p, .owners = sortUnique(by.items), .language = gt.language(p), .state = st.state, .sha256 = st.sha256, .symbols = 0 };
        try rows[@intFromEnum(gt.Id.files)].append(a, .{ .key = try a.dupe(u8, &h), .value = try gt.encodeFile(a, f) });
    }

    var g = Graph{ .arena = undefined, .rows = undefined };
    for (&rows, &g.rows) |*r, *out| {
        std.mem.sort(table.Entry, r.items, {}, lessEntry);
        out.* = r.items;
    }
    g.arena = arena;
    return g;
}

/// The rows of one table written: live rows and tombstones.
pub const Count = struct { rows: usize = 0, tombstones: usize = 0 };

/// What a write made: the manifest's digest and, per table (graph_tables.zig `names` order), the rows of the table it wrote (none when it wrote
/// no table of that name).
pub const Written = struct { digest: mf.Digest, counts: [gt.names.len]Count };

/// The table is written into memory, whose writer fails only when an allocation does (as `WriteFailed`): that is `OutOfMemory`.
fn oomOf(e: anyerror) anyerror {
    return if (e == error.WriteFailed) error.OutOfMemory else e;
}

/// Writes `entries` (keys ascending) as one table under `cas/l/<sha256>` and returns its manifest entry, its strings allocated with `a`.
fn putTable(gpa: Allocator, a: Allocator, store: os.ObjectStore, name: []const u8, kind: mf.TableKind, level: u32, entries: []const table.Entry) anyerror!mf.TableRef {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    var w = table.TableWriter.init(gpa, &aw.writer, .{});
    defer w.deinit();
    for (entries) |e| w.add(e.key, e.value) catch |err| return oomOf(err);
    w.finish() catch |err| return oomOf(err);
    const bytes = aw.written();
    const d = os.tagOf(bytes);
    const key = try std.fmt.allocPrint(a, "cas/l/{x}", .{d[0..]});
    // The key is the hash of the bytes: a table already there is this one.
    store.put_create_only(key, bytes) catch |e| if (e != error.Exists) return e;
    return .{
        .name = name,
        .level = level,
        .key = key,
        .sha256 = d,
        .size = bytes.len,
        .first_key = entries[0].key,
        .last_key = entries[entries.len - 1].key,
        .kind = kind,
    };
}

/// The level of a base set written from scratch, and of a delta on it.
pub const base_level: u32 = 1;
pub const delta_level: u32 = 0;

/// Writes the four tables of `g` as one base set for `trunk` (a table that would be empty is not written), the manifest (no parent), and moves
/// the head of `space` to it (head.zig `advance`).
pub fn writeBase(gpa: Allocator, store: os.ObjectStore, space: []const u8, trunk: u64, g: *const Graph) anyerror!Written {
    var arena = Bulk.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var refs: std.ArrayList(mf.TableRef) = .empty;
    var out = Written{ .digest = undefined, .counts = @splat(.{}) };
    for (gt.names, g.rows, &out.counts) |name, rows, *c| {
        if (rows.len == 0) continue;
        try refs.append(a, try putTable(gpa, a, store, name, .base, base_level, rows));
        c.rows = rows.len;
    }
    const m = mf.Manifest{ .trunk = trunk, .tables = refs.items, .schema = &gt.schema };
    out.digest = try publish(gpa, store, space, &m);
    return out;
}

/// Writes the manifest and moves the head to it.
fn publish(gpa: Allocator, store: os.ObjectStore, space: []const u8, m: *const mf.Manifest) anyerror!mf.Digest {
    const d = try mf.put(gpa, store, space, m);
    _ = try hd.advance(gpa, store, space, .{ .trunk = m.trunk, .manifest = d });
    return d;
}

/// The rows of `old` and `new` (both sorted) that differ: a row of `new` whose key `old` lacks or holds with another value, and a tombstone for
/// a key of `old` that `new` lacks. Allocated with `a`.
fn diff(a: Allocator, old: []const table.Entry, new: []const table.Entry, c: *Count) Allocator.Error![]table.Entry {
    var out: std.ArrayList(table.Entry) = .empty;
    var i: usize = 0;
    var j: usize = 0;
    while (i < old.len or j < new.len) {
        const order: std.math.Order = if (i == old.len) .gt else if (j == new.len) .lt else std.mem.order(u8, old[i].key, new[j].key);
        switch (order) {
            .lt => {
                try out.append(a, .{ .key = old[i].key, .value = &table.tombstone });
                c.tombstones += 1;
                i += 1;
            },
            .gt => {
                try out.append(a, new[j]);
                c.rows += 1;
                j += 1;
            },
            .eq => {
                if (!std.mem.eql(u8, old[i].value, new[j].value)) {
                    try out.append(a, new[j]);
                    c.rows += 1;
                }
                i += 1;
                j += 1;
            },
        }
    }
    return out.items;
}

/// Every live row of table `name` that `r` reads, copied into `a`.
fn readAll(a: Allocator, r: *R.GraphReader, name: []const u8) anyerror![]table.Entry {
    var s = try r.scan(name, "", null);
    defer s.deinit();
    var out: std.ArrayList(table.Entry) = .empty;
    while (try s.next()) |e| try out.append(a, .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) });
    return out.items;
}

/// Writes the rows that differ between the graph of the manifest `base` and `g` as one delta per table (a table with no change gets none) for
/// `trunk`, above the base's; the manifest lists the deltas, then every table of the base, and names the base as its parent. Moves the head
/// of `space` to it.
pub fn writeDelta(gpa: Allocator, store: os.ObjectStore, space: []const u8, trunk: u64, g: *const Graph, base: mf.Digest) anyerror!Written {
    var arena = Bulk.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try R.GraphReader.open(gpa, store, space, .{ .manifest = base });
    defer r.deinit();
    const bm = r.manifest();
    for (gt.schema) |s| {
        if (mf.schemaVersion(bm, s.table) != s.version) return error.BaseSchema;
    }
    if (trunk != bm.trunk + 1) return error.TrunkOrder;
    var refs: std.ArrayList(mf.TableRef) = .empty;
    var out = Written{ .digest = undefined, .counts = @splat(.{}) };
    for (gt.names, g.rows, &out.counts) |name, rows, *c| {
        const changed = try diff(a, try readAll(a, &r, name), rows, c);
        if (changed.len == 0) continue;
        try refs.append(a, try putTable(gpa, a, store, name, .delta, delta_level, changed));
    }
    try refs.appendSlice(a, bm.tables);
    const m = mf.Manifest{ .trunk = trunk, .parent_trunk = bm.trunk, .parent_manifest = base, .tables = refs.items, .schema = &gt.schema };
    out.digest = try publish(gpa, store, space, &m);
    return out;
}
