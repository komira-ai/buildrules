//! The producers of the build graph tables (docs/build-graph-tables.md): the rows of the five tables of graph_tables.zig, sorted by key, and
//! their write as a manifest and the head.
//!
//! `rows` is the one builder of the rows; every producer gives it what it knows and it makes each table. A producer gives the targets (each
//! with its `targets` fields and the value of its `attrs` node row), the package rows of `attrs`, the state of each path a target names
//! (`Paths`) and, when it records them, the `loads` edges, the rows of `validity` and the rows of `configured`. It makes one `targets` row per
//! target, one `edges` and one `edges_rev` row per entry of a target's deps, one `files` row per source file a target names, the `attrs` rows
//! and, from the loads and the rows given, `loads`, `validity` and `configured`. It refuses two different labels, paths, packages or loaded
//! files with one h64 (`error.HashCollision`): a key names one thing.
//!
//! `build` is the first producer: it reads Buck2's graph of one commit, the output of `buck2 uquery '//...' --output-all-attributes --json`,
//! gives `rows` one target per target of the graph's cell with its files' digests read from the checkout, and records no loads, no validity and
//! no configured target. What a node row holds that the uquery output does not order or does not give: the rule's attributes are sorted by name
//! and the keys of a dict or a select by their bytes (a JSON object's members have no order); a package's targets are sorted by name; the
//! kinds of the dependencies are not known (Buck2's output names `buck.deps` alone), so the row has none; a number that is not an integer (no
//! Buck2 attribute holds one) is kept as its text; with no `buck.package` string the build file is `BUCK`. A list keeps its order. The other
//! producer, `buildrules graph build`, is engine/graph_use's.
//!
//! `writeBase` writes the rows as one base set (a table per name) for trunk N; `writeDelta` reads the graph of a base manifest and writes only
//! the rows that changed, with a tombstone for each row that is gone, as a delta on it for a later trunk. Both write the manifest and move the
//! head. The same input gives the same bytes: rows are sorted, and nothing depends on time or on the order of a hash map.
//!
//! A graph may also carry the rows of the optional tables `configured` (configured_table.zig), `loads` and `validity` (validity_table.zig): a
//! table is listed at version 1 in the schema of each write of a graph that carries it, with rows or without.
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
const at = @import("attrs_table.zig");
const ct = @import("configured_table.zig");
const vt = @import("validity_table.zig");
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
/// `buck.type` string or no `buck.deps` list. `HashCollision`: two labels, paths, packages or loaded files with one h64. `DuplicateRow`: one
/// package given two `validity` rows. `TrunkOrder`: a delta whose trunk is not the one after its base's (the head moves one trunk at a time).
/// `BaseSchema`: a base manifest that does not list `targets`, `edges`, `edges_rev` and `files` at version 1, or lists `attrs`, `configured`,
/// `loads` or `validity` at another version (a base written before `attrs` was added does not list it).
pub const Error = error{ BadUquery, BadLabel, MissingAttribute, HashCollision, DuplicateRow, TrunkOrder, BaseSchema };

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

/// The value of an attribute as Buck2's JSON gives it (`CoercedAttr::to_json`, engine/query output.zig): `null`, a boolean, an integer, a
/// string, a list, an object (a dict, its keys sorted), or the objects Buck2 writes for a select (`{"__type":"selector","entries":{...}}`,
/// `DEFAULT` its default), a concatenation (`{"__type":"concat","items":[...]}`) and a failed or incompatible select
/// (`{"__type":"select_fail","message":...}`). A number that is not an integer is kept as its text.
fn valueOf(a: Allocator, v: std.json.Value) Allocator.Error!at.Value {
    return switch (v) {
        .null => .none,
        .bool => |b| .{ .bool = b },
        .integer => |n| .{ .int = n },
        .float => |f| .{ .string = try std.fmt.allocPrint(a, "{d}", .{f}) },
        .number_string, .string => |s| .{ .string = s },
        .array => |arr| .{ .list = try valuesOf(a, arr.items) },
        .object => |o| try special(a, o) orelse .{ .dict = try dictOf(a, o) },
    };
}

fn valuesOf(a: Allocator, items: []const std.json.Value) Allocator.Error![]const at.Value {
    const out = try a.alloc(at.Value, items.len);
    for (items, out) |x, *y| y.* = try valueOf(a, x);
    return out;
}

/// The keys of `o`, sorted.
fn sortedKeys(a: Allocator, o: std.json.ObjectMap) Allocator.Error![][]const u8 {
    const ks = try a.dupe([]const u8, o.keys());
    std.mem.sort([]const u8, ks, {}, lessStr);
    return ks;
}

fn dictOf(a: Allocator, o: std.json.ObjectMap) Allocator.Error![]const at.Entry {
    const ks = try sortedKeys(a, o);
    const out = try a.alloc(at.Entry, ks.len);
    for (ks, out) |k, *e| e.* = .{ .key = .{ .string = k }, .value = try valueOf(a, o.get(k).?) };
    return out;
}

/// The select, concatenation or select failure `o` is, or null when it is none of them (a dict).
fn special(a: Allocator, o: std.json.ObjectMap) Allocator.Error!?at.Value {
    const ty = o.get("__type") orelse return null;
    if (ty != .string or o.count() != 2) return null;
    if (std.mem.eql(u8, ty.string, "selector")) {
        const entries = o.get("entries") orelse return null;
        if (entries != .object) return null;
        var conds: std.ArrayList(at.Condition) = .empty;
        var default: ?*const at.Value = null;
        for (try sortedKeys(a, entries.object)) |k| {
            const x = try valueOf(a, entries.object.get(k).?);
            if (std.mem.eql(u8, k, "DEFAULT")) {
                const d = try a.create(at.Value);
                d.* = x;
                default = d;
            } else try conds.append(a, .{ .key = k, .value = x });
        }
        return .{ .select = .{ .entries = conds.items, .default = default } };
    }
    if (std.mem.eql(u8, ty.string, "concat")) {
        const items = o.get("items") orelse return null;
        if (items != .array) return null;
        return .{ .concat = try valuesOf(a, items.array.items) };
    }
    const fail = std.mem.eql(u8, ty.string, "select_fail");
    if (!fail and !std.mem.eql(u8, ty.string, "select_incompatible")) return null;
    const m = o.get("message") orelse return null;
    if (m != .string) return null;
    return if (fail) .{ .select_fail = m.string } else .{ .select_incompatible = m.string };
}

/// The labels among the strings of the list `v` (none when `v` is not a list).
fn labelsOf(a: Allocator, v: ?std.json.Value) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const list = v orelse return out.items;
    if (list != .array) return out.items;
    for (list.array.items) |x| {
        if (x == .string and parseLabel(x.string) != null) try out.append(a, x.string);
    }
    return out.items;
}

/// The name of the build file `buck.package` names (`cell//dir/BUCK`), or `BUCK` when there is no such string.
fn buildfileOf(v: ?std.json.Value) []const u8 {
    const p = v orelse return "BUCK";
    if (p != .string) return "BUCK";
    const i = std.mem.lastIndexOfScalar(u8, p.string, '/') orelse return "BUCK";
    return p.string[i + 1 ..];
}

/// The node row of the target `label` (`l` its parts) with attributes `o`, dependencies `deps` in their order and source files `srcs`
/// (paths from the repository root, which is the root of its cell).
fn nodeOf(a: Allocator, label: []const u8, l: Label, o: std.json.ObjectMap, deps: []const []const u8, srcs: []const []const u8) Allocator.Error!at.Node {
    const inputs = try a.alloc([]const u8, srcs.len);
    for (srcs, inputs) |p, *i| i.* = try std.mem.concat(a, u8, &.{ l.cell, "//", p });
    const oncall = o.get("buck.oncall") orelse .null;
    const modifiers = o.get("buck.tree_modifiers") orelse .null;
    var names: std.ArrayList([]const u8) = .empty;
    for (o.keys()) |k| {
        if (!std.mem.startsWith(u8, k, "buck.")) try names.append(a, k);
    }
    std.mem.sort([]const u8, names.items, {}, lessStr);
    const attrs = try a.alloc(at.Attr, names.items.len);
    for (names.items, attrs) |k, *x| x.* = .{ .name = k, .value = try valueOf(a, o.get(k).?) };
    return .{
        .label = label,
        .buildfile = buildfileOf(o.get("buck.package")),
        .deps = deps,
        .configuration_deps = try labelsOf(a, o.get("buck.configuration_deps")),
        .tests = try labelsOf(a, o.get("tests")),
        .inputs = inputs,
        .oncall = if (oncall == .string) oncall.string else null,
        .tree_modifiers = if (modifiers == .null) null else try valueOf(a, modifiers),
        .attrs = attrs,
    };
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

/// The rows of the five tables, sorted by key, in the arena; and the rows of each optional table, sorted by key, which a producer that records
/// it sets (null: the graph does not record it, and the table is not listed in the schema): `configured`, from a producer that configures
/// its targets, `loads` and `validity`.
pub const Graph = struct {
    arena: Bulk,
    rows: [names_len][]table.Entry,
    configured: ?[]const table.Entry = null,
    loads: ?[]const table.Entry = null,
    validity: ?[]const table.Entry = null,

    const names_len = gt.names.len;

    pub fn deinit(g: *Graph) void {
        g.arena.deinit();
    }

    pub fn of(g: *const Graph, id: gt.Id) []const table.Entry {
        return g.rows[@intFromEnum(id)];
    }
};

/// The owners of the named path `p` as Buck2's `owner()` answers them, sorted: a directory has none, even the targets that name it; a file has
/// the targets that name it (`by`) and those that name a directory above it, which stands for the files in it; a path missing from the
/// checkout has the targets that name it alone. `named` maps each named path to its targets; only a named path has a row, so a file below
/// a source directory that no target names has none. A named path above a file of the checkout is a directory: a file has nothing below
/// it, and a path below a missing one is missing too.
fn pathOwners(a: Allocator, named: *const std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)), p: []const u8, by: [][]const u8, state: gt.FileState) Allocator.Error![]const []const u8 {
    switch (state) {
        .directory => return &.{},
        .absent => return sortUnique(by),
        .file => {},
    }
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(a, by);
    var end = p.len;
    while (std.mem.lastIndexOfScalar(u8, p[0..end], '/')) |slash| : (end = slash) {
        if (named.get(p[0..slash])) |above| try all.appendSlice(a, above.items);
    }
    return sortUnique(all.items);
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// The state and digest of a path of the checkout.
pub const PathState = struct { state: gt.FileState, sha256: [32]u8 };

/// Where a producer reads the state of a named path: a checkout, a tree, or nothing.
pub const Paths = struct {
    ctx: *anyopaque,
    state: *const fn (ctx: *anyopaque, gpa: Allocator, path: []const u8) anyerror!PathState,
};

var unread_anchor: u8 = 0;

fn unreadState(_: *anyopaque, _: Allocator, _: []const u8) anyerror!PathState {
    return .{ .state = .file, .sha256 = @splat(0) };
}

/// Every path a file with no digest (32 zero bytes): the graph of no checkout (engine/query's graphs in memory).
pub const unread: Paths = .{ .ctx = &unread_anchor, .state = unreadState };

/// The state and digest of `path` in the checkout `repo` (graph_tables.zig `FileState`). The file is read whole, with `gpa`, and freed.
pub fn hashPath(gpa: Allocator, repo: std.fs.Dir, path: []const u8) !PathState {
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

fn dirState(ctx: *anyopaque, gpa: Allocator, path: []const u8) anyerror!PathState {
    const repo: *const std.fs.Dir = @ptrCast(@alignCast(ctx));
    return hashPath(gpa, repo.*, path);
}

/// A target: its `targets` row (its deps and srcs in any order, repeats allowed: `rows` sorts them, each once) and the value of its node row
/// in `attrs` (attrs_table.zig `encodeNode`).
pub const Node = struct { target: gt.Target, attrs: []const u8 };

/// A package row of `attrs`: the package (`cell//dir`) and its value (attrs_table.zig `encodePackage`).
pub const Package = struct { package: []const u8, value: []const u8 };

/// A package's validity row: the package (`cell//dir`) and its value (validity_table.zig `encodePackage`).
pub const Validity = struct { package: []const u8, value: []const u8 };

pub const Load = vt.Load;

/// What `rows` makes the tables of.
pub const Input = struct {
    nodes: []const Node = &.{},
    packages: []const Package = &.{},
    paths: Paths = unread,
    /// null: the graph records no loads, and `loads` is not listed. Each edge once in the table, whatever the repeats here.
    loads: ?[]const Load = null,
    /// null: `validity` is not listed.
    validity: ?[]const Validity = null,
    /// Rows of table `configured`, in any order (sorted here); null: not listed.
    configured: ?[]const table.Entry = null,
    hash: gt.HashFn = keys.h64,
};

fn sortEntries(items: []table.Entry) []table.Entry {
    std.mem.sort(table.Entry, items, {}, lessEntry);
    return items;
}

/// `items`, sorted, each key once (a key twice names one value: names with one h64 are refused before).
fn sortedOnce(items: []table.Entry) []table.Entry {
    _ = sortEntries(items);
    var n: usize = 0;
    for (items) |e| {
        if (n > 0 and std.mem.eql(u8, items[n - 1].key, e.key)) continue;
        items[n] = e;
        n += 1;
    }
    return items[0..n];
}

/// The rows of every table of `in`, sorted by key, each byte copied into the graph's own arena (nothing of `in` is kept). The `files` rows hold
/// the state `in.paths` gives each source path some target names, read with `gpa`. On a refusal, `problem` (when given) says what was refused:
/// two names with one h64 (`error.HashCollision`), or a package with two `validity` rows (`error.DuplicateRow`).
pub fn rows(gpa: Allocator, in: Input, problem: ?*Problem) anyerror!Graph {
    var arena = Bulk.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    var out: [Graph.names_len]std.ArrayList(table.Entry) = @splat(.empty);
    // Path -> the targets that name it, in the order met (sorted below).
    var owners: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
    var labels: Names = .{};
    for (in.nodes) |n| {
        const label = n.target.label;
        const deps = sortUnique(try a.dupe([]const u8, n.target.deps));
        const srcs = sortUnique(try a.dupe([]const u8, n.target.srcs));
        const t = gt.Target{ .label = label, .kind = n.target.kind, .deps = deps, .srcs = srcs };
        const h = try labels.add(a, in.hash, label, "labels", problem);
        try out[@intFromEnum(gt.Id.targets)].append(a, .{ .key = try a.dupe(u8, &h), .value = try gt.encodeTarget(a, t) });
        try out[@intFromEnum(gt.Id.attrs)].append(a, .{ .key = try a.dupe(u8, &at.key(at.node_row, h)), .value = try a.dupe(u8, n.attrs) });
        for (deps) |d| {
            const dh = try labels.add(a, in.hash, d, "labels", problem);
            try out[@intFromEnum(gt.Id.edges)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, h, dh)), .value = try gt.encodeEdge(a, d) });
            try out[@intFromEnum(gt.Id.edges_rev)].append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_dep, dh, h)), .value = try gt.encodeEdge(a, label) });
        }
        for (srcs) |p| {
            const gop = try owners.getOrPut(a, p);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, label);
        }
    }
    var dirs: Names = .{};
    for (in.packages) |p| {
        const h = try dirs.add(a, in.hash, p.package, "packages", problem);
        try out[@intFromEnum(gt.Id.attrs)].append(a, .{ .key = try a.dupe(u8, &at.key(at.package_row, h)), .value = try a.dupe(u8, p.value) });
    }
    var paths: Names = .{};
    for (owners.keys(), owners.values()) |p, by| {
        const h = try paths.add(a, in.hash, p, "paths", problem);
        const st = try in.paths.state(in.paths.ctx, gpa, p);
        const f = gt.File{ .path = p, .owners = try pathOwners(a, &owners, p, by.items, st.state), .language = gt.language(p), .state = st.state, .sha256 = st.sha256, .symbols = 0 };
        try out[@intFromEnum(gt.Id.files)].append(a, .{ .key = try a.dupe(u8, &h), .value = try gt.encodeFile(a, f) });
    }

    var g = Graph{ .arena = undefined, .rows = undefined };
    if (in.loads) |ls| {
        var files: Names = .{};
        var found: std.ArrayList(table.Entry) = .empty;
        for (ls) |l| {
            const loader = try files.add(a, in.hash, l.loader, "files", problem);
            const loaded = try files.add(a, in.hash, l.loaded, "files", problem);
            try found.append(a, .{ .key = try a.dupe(u8, &gt.edgeKey(gt.edge_load, loaded, loader)), .value = try gt.encodeEdge(a, l.loader) });
        }
        g.loads = sortedOnce(found.items);
    }
    if (in.validity) |vs| {
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var found: std.ArrayList(table.Entry) = .empty;
        for (vs) |v| {
            const h = try dirs.add(a, in.hash, v.package, "packages", problem);
            if ((try seen.getOrPut(a, v.package)).found_existing) {
                Problem.set(problem, &.{ "the package ", v.package, " has two validity rows" });
                return error.DuplicateRow;
            }
            try found.append(a, .{ .key = try a.dupe(u8, &vt.key(h)), .value = try a.dupe(u8, v.value) });
        }
        g.validity = sortEntries(found.items);
    }
    if (in.configured) |cs| {
        const copy = try a.alloc(table.Entry, cs.len);
        for (cs, copy) |e, *c| c.* = .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) };
        g.configured = sortEntries(copy);
    }
    for (&out, &g.rows) |*r, *dst| dst.* = sortEntries(r.items);
    g.arena = arena;
    return g;
}

/// The rows of the graph of `opts.cell` in `json` (the uquery output), the files' digests read from the checkout `repo`. On a refusal,
/// `problem` (when given) says what was refused.
pub fn build(gpa: Allocator, json: []const u8, repo: std.fs.Dir, opts: Options, problem: ?*Problem) anyerror!Graph {
    var tmp = Bulk.init(gpa);
    defer tmp.deinit();
    const a = tmp.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        Problem.set(problem, &.{ "the uquery output is not JSON (", @errorName(e), ")" });
        return error.BadUquery;
    };
    if (root != .object) {
        Problem.set(problem, &.{"the uquery output is not an object of targets"});
        return error.BadUquery;
    }

    var nodes: std.ArrayList(Node) = .empty;
    // `cell//package` -> the names of its targets, in the order met (sorted below).
    var packages: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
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
        const ordered = try a.dupe([]const u8, deps);
        const t = gt.Target{ .label = label, .kind = kind.string, .deps = sortUnique(deps), .srcs = sortUnique(srcs.items) };
        try nodes.append(a, .{ .target = t, .attrs = try at.encodeNode(a, try nodeOf(a, label, l, attrs.object, ordered, t.srcs)) });
        const pkg = label[0 .. label.len - l.name.len - 1];
        const in = try packages.getOrPut(a, pkg);
        if (!in.found_existing) in.value_ptr.* = .empty;
        try in.value_ptr.append(a, l.name);
    }

    const pkgs = try a.alloc(Package, packages.count());
    for (packages.keys(), packages.values(), pkgs) |pkg, *names, *out| {
        const sep = std.mem.indexOf(u8, pkg, "//").?;
        const p = at.Package{ .cell = pkg[0..sep], .path = pkg[sep + 2 ..], .names = sortUnique(names.items) };
        out.* = .{ .package = pkg, .value = try at.encodePackage(a, p) };
    }
    var dir = repo;
    return rows(gpa, .{ .nodes = nodes.items, .packages = pkgs, .paths = .{ .ctx = &dir, .state = dirState }, .hash = opts.hash }, problem);
}

/// The rows of one table written: live rows and tombstones.
pub const Count = struct { rows: usize = 0, tombstones: usize = 0 };

/// What a write made: the manifest's digest and, per table (graph_tables.zig `names` order), the rows of the table it wrote (none when it wrote
/// no table of that name); and the rows of each optional table it wrote.
pub const Written = struct { digest: mf.Digest, counts: [gt.names.len]Count, configured: Count = .{}, loads: Count = .{}, validity: Count = .{} };

/// An optional table: the field of `Graph` and of `Written` that hold its rows and its count, its name and the version it is listed at.
const Optional = struct { field: [:0]const u8, name: []const u8, version: u32 };

/// The optional tables, in the order they are written.
const optionals = [_]Optional{
    .{ .field = "configured", .name = ct.name, .version = ct.version },
    .{ .field = "loads", .name = gt.loads_name, .version = gt.loads_version },
    .{ .field = "validity", .name = vt.name, .version = vt.version },
};

fn lessSchema(_: void, x: mf.SchemaEntry, y: mf.SchemaEntry) bool {
    return std.mem.lessThan(u8, x.table, y.table);
}

/// The schema of a graph: the five tables', each at version 1, and each optional table whose entry of `listed` is set, at its version. Sorted
/// by name. In `a`.
fn schemaOf(a: Allocator, listed: [optionals.len]bool) Allocator.Error![]const mf.SchemaEntry {
    var out: std.ArrayList(mf.SchemaEntry) = .empty;
    try out.appendSlice(a, &gt.schema);
    for (optionals, listed) |o, on| {
        if (on) try out.append(a, .{ .table = o.name, .version = o.version });
    }
    std.mem.sort(mf.SchemaEntry, out.items, {}, lessSchema);
    return out.items;
}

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

/// Writes the five tables of `g`, and each optional table it carries, as one base set for `trunk` (a table that would be empty is not written),
/// the manifest (no parent), and moves the head of `space` to it (head.zig `advance`).
pub fn writeBase(gpa: Allocator, store: os.ObjectStore, space: []const u8, trunk: u64, g: *const Graph) anyerror!Written {
    var arena = Bulk.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var refs: std.ArrayList(mf.TableRef) = .empty;
    var out = Written{ .digest = undefined, .counts = @splat(.{}) };
    for (gt.names, g.rows, &out.counts) |name, entries, *c| {
        if (entries.len == 0) continue;
        try refs.append(a, try putTable(gpa, a, store, name, .base, base_level, entries));
        c.rows = entries.len;
    }
    var listed: [optionals.len]bool = undefined;
    inline for (optionals, 0..) |o, i| {
        listed[i] = @field(g, o.field) != null;
        if (@field(g, o.field)) |entries| if (entries.len > 0) {
            try refs.append(a, try putTable(gpa, a, store, o.name, .base, base_level, entries));
            @field(out, o.field).rows = entries.len;
        };
    }
    const m = mf.Manifest{ .trunk = trunk, .tables = refs.items, .schema = try schemaOf(a, listed) };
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
/// of `space` to it. Each optional table (`configured`, `loads`, `validity`) is listed when the base or `g` lists it: a base that does not has
/// no rows of it (every row of `g` is new), and a `g` that does not has none (every row of the base gets a tombstone, so nothing of it is read
/// at the new trunk). A base that lists one at a version other than 1 is `error.BaseSchema`.
pub fn writeDelta(gpa: Allocator, store: os.ObjectStore, space: []const u8, trunk: u64, g: *const Graph, base: mf.Digest) anyerror!Written {
    var arena = Bulk.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try R.GraphReader.open(gpa, store, space, .{ .manifest = base });
    defer r.deinit();
    const bm = r.manifest();
    for (gt.schema) |s| {
        const v = mf.schemaVersion(bm, s.table);
        if (v == null and std.mem.eql(u8, s.table, gt.optional)) continue;
        if (v != s.version) return error.BaseSchema;
    }
    var base_lists: [optionals.len]bool = undefined;
    inline for (optionals, 0..) |o, i| {
        const v = mf.schemaVersion(bm, o.name);
        if (v != null and v != o.version) return error.BaseSchema;
        base_lists[i] = v != null;
    }
    if (trunk != bm.trunk + 1) return error.TrunkOrder;
    var refs: std.ArrayList(mf.TableRef) = .empty;
    var out = Written{ .digest = undefined, .counts = @splat(.{}) };
    for (gt.names, g.rows, &out.counts) |name, entries, *c| {
        // A base written before `attrs` was added has no rows of it: every row is new.
        const old: []const table.Entry = if (mf.schemaVersion(bm, name) == null) &.{} else try readAll(a, &r, name);
        const changed = try diff(a, old, entries, c);
        if (changed.len == 0) continue;
        try refs.append(a, try putTable(gpa, a, store, name, .delta, delta_level, changed));
    }
    var listed: [optionals.len]bool = undefined;
    inline for (optionals, 0..) |o, i| {
        const new = @field(g, o.field);
        listed[i] = base_lists[i] or new != null;
        if (listed[i]) {
            const old: []const table.Entry = if (base_lists[i]) try readAll(a, &r, o.name) else &.{};
            const changed = try diff(a, old, new orelse &.{}, &@field(out, o.field));
            if (changed.len > 0) try refs.append(a, try putTable(gpa, a, store, o.name, .delta, delta_level, changed));
        }
    }
    try refs.appendSlice(a, bm.tables);
    const m = mf.Manifest{ .trunk = trunk, .parent_trunk = bm.trunk, .parent_manifest = base, .tables = refs.items, .schema = try schemaOf(a, listed) };
    out.digest = try publish(gpa, store, space, &m);
    return out;
}
