//! The rows of an overlay (overlay.zig): for each table, the rows the evaluations of the packages evaluated again at the tree T change, and a
//! tombstone for each row of the base graph they take away, made from point reads and prefix scans of the base graph and never from a whole
//! table of it (docs/graph-delta.md, "The rows of an overlay").
//!
//! - `targets`, `attrs`, `edges`, `edges_rev` and `validity` rows are a package's own: its `validity` row, its `attrs` package row, and the
//!   `targets` row, the `attrs` node row and the `edges` and `edges_rev` rows of each of its targets. The old rows of a package evaluated
//!   again or removed are read from the base graph (its package row names its targets, each target's `targets` row its dependencies); the
//!   new ones are graphstore's builder's (`from_buck2.rows`) over the new evaluations. A new row equal to the base's is left out; an old row
//!   with no new one gets a tombstone.
//! - `files`: the rows of each source path a target of such a package names, before or after, and of each edited path. A path's row is
//!   made again as graphstore's builder makes it (the targets that name the path, and, for a file, those that name a directory above it):
//!   the targets of the new evaluations, and those of each package of the base graph that is not evaluated again and may name the path, which
//!   are the packages of the owners the base's row of the path lists and the deepest package of the base graph above the path (Buck2's
//!   sources are files of their own package). The state of a path an edit affects is read from T, any other's is the base row's. A path
//!   that no target names has no row.
//! - `loads`: each edge of a `load()` the new evaluations followed is a row; an edge that only the old evaluations followed gets a tombstone,
//!   unless a package of the base graph that is not evaluated again still follows it, which is so when the edge's loader is a rule file
//!   that the build file of such a package loads, directly or through other rule files (one scan of table `loads` over each file's prefix).
//!
//! A label, a package or a path of the new rows whose h64 is that of another one of the base graph, which the overlay keeps, is refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const bg = @import("buck2_graph");
const edit = @import("edits.zig");
const paths = @import("paths.zig");
const produce = @import("produce.zig");
const fb = bg.from_buck2;
const vt = bg.validity;
const at = bg.attrs;
const gt = bg.tables;
const gs = bg.graph;
const table = gs.table;
const h64 = table.keys.h64;

pub const Error = error{ OutOfMemory, Refused };

/// The tables an overlay writes rows of, sorted by name.
pub const names = [_][]const u8{ "attrs", "edges", "edges_rev", "files", gt.loads_name, "targets", vt.name };
pub const Id = enum { attrs, edges, edges_rev, files, loads, targets, validity };

/// Each table's rows of the overlay, sorted by key, a tombstone's value `table.tombstone`; and how many of each.
pub const Rows = struct {
    rows: [names.len][]const table.Entry,
    counts: [names.len]fb.Count,
};

/// A package of the base graph evaluated again, or removed: `cell//dir` and its `validity` row in the base.
pub const Old = struct { package: []const u8, validity: []const u8 };

pub const Input = struct {
    /// The base graph.
    reader: *gs.GraphReader,
    edits: *const edit.Edits,
    /// The edited paths, as given.
    edited: []const []const u8,
    /// The tree T, external cells mounted: where the state of a path an edit affects is read.
    tree: tree.Tree,
    /// The packages of the base graph evaluated again or removed, sorted by package.
    old: []const Old,
    /// The evaluations of the packages evaluated again or added.
    new: []const produce.Evaluation,
    /// The name of a build file (`BUCK`).
    build_file: []const u8,
    /// The cells of the checkout: the packages of the base graph are of its root cell.
    resolver: *const labels.Resolver,
};

/// The rows of the overlay `in` describes, allocated from `a`, where graphstore's builder runs too. A read of the base graph that fails, a
/// row of it that does not decode, two names with one h64 and a path of T that cannot be read are refused, `why` saying which.
pub fn make(a: Allocator, in: Input, why: *[]const u8) Error!Rows {
    var m: Maker = .{ .a = a, .in = in, .why = why };
    try m.readOld();
    var problem: fb.Problem = .{};
    var g = fb.rows(a, .{ .nodes = m.new_nodes.items, .packages = m.new_packages.items, .loads = m.new_loads.items, .validity = m.new_validity.items }, &problem) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(a, why, &.{ problem.text() }),
    };
    defer g.deinit();
    inline for (.{ .attrs, .edges, .edges_rev, .targets }) |id| try m.owned(id, g.of(@field(gt.Id, @tagName(id))));
    try m.owned(.validity, g.validity.?);
    try m.files();
    try m.loads(g.loads.?);
    var out: Rows = undefined;
    for (&m.out, &out.rows, &out.counts) |*list, *rows, *count| {
        std.mem.sort(table.Entry, list.items, {}, lessEntry);
        count.* = .{};
        for (list.items) |e| {
            if (std.mem.eql(u8, e.value, &table.tombstone)) count.tombstones += 1 else count.rows += 1;
        }
        rows.* = list.items;
    }
    return out;
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// A target of the base graph: its label and its `targets` row.
const Target = struct { label: []const u8, row: gt.Target };

const Maker = struct {
    a: Allocator,
    in: Input,
    why: *[]const u8,
    out: [names.len]std.ArrayList(table.Entry) = @splat(.empty),
    /// The packages evaluated again or removed, and their targets' labels in the base graph.
    old_packages: std.StringHashMapUnmanaged(void) = .empty,
    old_labels: std.StringHashMapUnmanaged(void) = .empty,
    /// The keys of the old rows of the packages of `old`, per table of `Id`.
    old_keys: [names.len]std.StringArrayHashMapUnmanaged(void) = @splat(.empty),
    /// The source paths their targets named in the base graph, and the `load()` edges their evaluations followed.
    old_srcs: std.StringArrayHashMapUnmanaged(void) = .empty,
    old_loads: std.ArrayList(vt.Load) = .empty,
    new_nodes: std.ArrayList(fb.Node) = .empty,
    new_packages: std.ArrayList(fb.Package) = .empty,
    new_validity: std.ArrayList(fb.Validity) = .empty,
    new_loads: std.ArrayList(fb.Load) = .empty,
    /// The label of each new `targets` key.
    new_names: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The targets of each package of the base graph not evaluated again whose targets were read, by package.
    clean: std.StringHashMapUnmanaged([]const Target) = .empty,

    fn list(m: *Maker, id: Id) *std.ArrayList(table.Entry) {
        return &m.out[@intFromEnum(id)];
    }

    /// The value of `key` in table `name` of the base graph, copied into the arena; null when it has none.
    fn get(m: *Maker, name: []const u8, key: []const u8) Error!?[]const u8 {
        const v = m.in.reader.get(name, key) catch |e| return readFailed(m.a, m.why, name, e);
        return if (v) |x| try m.a.dupe(u8, x) else null;
    }

    /// Reads the old rows of each package of `in.old`, and gathers the new ones of `in.new`.
    fn readOld(m: *Maker) Error!void {
        for (m.in.old) |o| {
            try m.old_packages.put(m.a, o.package, {});
            const h = h64(o.package);
            try m.oldKey(.validity, &vt.key(h));
            const v = vt.decodePackage(m.a, o.validity) catch |e| return rowFailed(m.a, m.why, vt.name, o.package, e);
            const e = switch (v.outcome) {
                .failed => continue,
                .evaluated => |e| e,
            };
            try m.old_loads.appendSlice(m.a, e.loads);
            try m.oldKey(.attrs, &at.key(at.package_row, h));
            const targets = try m.targetsOf(o.package) orelse return refuse(m.a, m.why, &.{ "the base graph has no `attrs` row of the package `", o.package, "`" });
            for (targets) |t| {
                try m.old_labels.put(m.a, t.label, {});
                const th = h64(t.label);
                try m.oldKey(.targets, &th);
                try m.oldKey(.attrs, &at.key(at.node_row, th));
                for (t.row.deps) |d| {
                    try m.oldKey(.edges, &gt.edgeKey(gt.edge_dep, th, h64(d)));
                    try m.oldKey(.edges_rev, &gt.edgeKey(gt.edge_dep, h64(d), th));
                }
                for (t.row.srcs) |s| try m.old_srcs.put(m.a, s, {});
            }
        }
        for (m.in.new) |e| {
            try m.new_validity.append(m.a, e.validity);
            if (e.row) |row| try m.new_packages.append(m.a, row);
            try m.new_nodes.appendSlice(m.a, e.nodes);
            for (e.nodes) |n| try m.new_names.put(m.a, try m.a.dupe(u8, &h64(n.target.label)), n.target.label);
            try m.new_loads.appendSlice(m.a, e.loads);
        }
    }

    fn oldKey(m: *Maker, id: Id, key: []const u8) Error!void {
        try m.old_keys[@intFromEnum(id)].put(m.a, try m.a.dupe(u8, key), {});
    }

    /// The targets of the package `package` (`cell//dir`) in the base graph, in the order of its package row; null when it has no package
    /// row. A row that names a target with no `targets` row, or that does not decode, is refused.
    fn targetsOf(m: *Maker, package: []const u8) Error!?[]const Target {
        const row = try m.get("attrs", &at.key(at.package_row, h64(package))) orelse return null;
        const p = at.decodePackage(m.a, row) catch |e| return rowFailed(m.a, m.why, "attrs", package, e);
        const out = try m.a.alloc(Target, p.names.len);
        for (p.names, out) |name, *t| {
            const label = try std.fmt.allocPrint(m.a, "{s}//{s}:{s}", .{ p.cell, p.path, name });
            const value = try m.get("targets", &h64(label)) orelse return refuse(m.a, m.why, &.{ "the base graph has no `targets` row of `", label, "`, which its package row names" });
            t.* = .{ .label = label, .row = gt.decodeTarget(m.a, value) catch |e| return rowFailed(m.a, m.why, "targets", label, e) };
        }
        return out;
    }

    /// The rows of table `id`, one of a package's own, that `new` (sorted) holds and the base graph does not hold as they are; and a tombstone
    /// for each old key `new` does not hold.
    fn owned(m: *Maker, id: Id, new: []const table.Entry) Error!void {
        const name = names[@intFromEnum(id)];
        var held: std.StringHashMapUnmanaged(void) = .empty;
        for (new) |e| {
            try held.put(m.a, e.key, {});
            const old = try m.get(name, e.key);
            if (old) |v| {
                if (std.mem.eql(u8, v, e.value)) continue;
                if (id == .targets) try m.collision(e.key, v);
            }
            try m.list(id).append(m.a, .{ .key = try m.a.dupe(u8, e.key), .value = try m.a.dupe(u8, e.value) });
        }
        for (m.old_keys[@intFromEnum(id)].keys()) |k| {
            if (held.contains(k)) continue;
            try m.list(id).append(m.a, .{ .key = k, .value = &table.tombstone });
        }
    }

    /// Refuses the new `targets` row under `key` when the base's row `old` under it is of another label, one the overlay keeps. (A new
    /// package's `validity` key is checked when the package is picked, overlay.zig.)
    fn collision(m: *Maker, key: []const u8, old: []const u8) Error!void {
        const other = (gt.decodeTarget(m.a, old) catch |x| return rowFailed(m.a, m.why, "targets", "a target", x)).label;
        // Every new `targets` row is made of a node of `new`, whose label `new_names` holds under its h64: the key is there.
        const mine = m.new_names.get(key).?;
        if (std.mem.eql(u8, mine, other) or m.old_labels.contains(other)) return;
        return refuse(m.a, m.why, &.{ "`", mine, "` and `", other, "` of the base graph have one h64" });
    }

    /// The rows of table `files` (the file comment).
    fn files(m: *Maker) Error!void {
        // Each path a new target names, and the new targets that name it.
        var named: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty;
        for (m.new_nodes.items) |n| {
            for (n.target.srcs) |s| {
                const gop = try named.getOrPut(m.a, s);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(m.a, n.target.label);
            }
        }
        var all: std.StringArrayHashMapUnmanaged(void) = .empty;
        try all.ensureTotalCapacity(m.a, m.old_srcs.count() + named.count() + m.in.edited.len);
        for (m.old_srcs.keys()) |p| all.putAssumeCapacity(p, {});
        for (named.keys()) |p| all.putAssumeCapacity(p, {});
        for (m.in.edited) |p| all.putAssumeCapacity(p, {});
        const sorted = try m.a.dupe([]const u8, all.keys());
        std.mem.sort([]const u8, sorted, {}, lessString);
        var problem: fb.Problem = .{};
        var reader: paths.Reader = .{ .t = m.in.tree, .problem = &problem };
        for (sorted) |p| try m.fileRow(p, &named, &reader);
    }

    fn fileRow(m: *Maker, p: []const u8, named: *const std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)), reader: *paths.Reader) Error!void {
        const key = h64(p);
        var old: ?gt.File = null;
        const value = try m.get("files", &key);
        if (value) |v| {
            const f = gt.decodeFile(m.a, v) catch |e| return rowFailed(m.a, m.why, "files", p, e);
            if (std.mem.eql(u8, f.path, p)) old = f;
        }
        // The targets that name `p` or a path above it: (the path they name, the target).
        var namers: std.ArrayList([2][]const u8) = .empty;
        try namersIn(m.a, &namers, named, p);
        for (try m.cleanPackages(p, old)) |package| {
            for (try m.cleanTargets(package)) |t| {
                for (t.row.srcs) |s| {
                    if (std.mem.eql(u8, s, p) or isAbove(s, p)) try namers.append(m.a, .{ s, t.label });
                }
            }
        }
        const exact = for (namers.items) |n| {
            if (std.mem.eql(u8, n[0], p)) break true;
        } else false;
        if (!exact) {
            if (old != null) try m.list(.files).append(m.a, .{ .key = try m.a.dupe(u8, &key), .value = &table.tombstone });
            return;
        }
        if (value != null and old == null) return refuse(m.a, m.why, &.{ "the path `", p, "` and a path of the base graph have one h64" });
        const st: fb.PathState = if (old != null and !m.in.edits.affects(p)) .{ .state = old.?.state, .sha256 = old.?.sha256 } else reader.read(m.a, p) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.PathFailed => return refuse(m.a, m.why, &.{ reader.problem.text() }),
        };
        const f: gt.File = .{ .path = p, .owners = try ownersOf(m.a, namers.items, st.state), .language = gt.language(p), .state = st.state, .sha256 = st.sha256, .symbols = 0 };
        const encoded = try gt.encodeFile(m.a, f);
        if (value) |v| if (std.mem.eql(u8, v, encoded)) return;
        try m.list(.files).append(m.a, .{ .key = try m.a.dupe(u8, &key), .value = encoded });
    }

    /// The packages of the base graph not evaluated again whose targets may name `p`: those of the owners of its base row `old`, and the
    /// deepest package of the base graph above it.
    fn cleanPackages(m: *Maker, p: []const u8, old: ?gt.File) Error![]const []const u8 {
        var out: std.StringArrayHashMapUnmanaged(void) = .empty;
        if (old) |f| for (f.owners) |label| {
            const l = fb.parseLabel(label) orelse return refuse(m.a, m.why, &.{ "the `files` row of `", p, "` in the base graph names `", label, "`, which is no label" });
            try out.put(m.a, try std.fmt.allocPrint(m.a, "{s}//{s}", .{ l.cell, l.pkg }), {});
        };
        if (try m.enclosing(p)) |package| try out.put(m.a, package, {});
        var kept: std.ArrayList([]const u8) = .empty;
        for (out.keys()) |package| {
            if (!m.old_packages.contains(package)) try kept.append(m.a, package);
        }
        return kept.items;
    }

    /// The deepest package of the base graph above the path `p` (from the root of the repository), as `cell//dir`; null when there is none.
    /// The packages of the base graph are of the root cell: a path of another cell has none.
    fn enclosing(m: *Maker, p: []const u8) Error!?[]const u8 {
        const r = m.in.resolver;
        const cp = r.locate(p);
        if (!std.mem.eql(u8, cp.cell, r.root)) return null;
        var rest = cp.path;
        while (rest.len > 0) {
            rest = if (std.mem.lastIndexOfScalar(u8, rest, '/')) |i| rest[0..i] else "";
            const package = try std.fmt.allocPrint(m.a, "{s}//{s}", .{ cp.cell, rest });
            if (try m.get("attrs", &at.key(at.package_row, h64(package))) != null) return package;
        }
        return null;
    }

    fn cleanTargets(m: *Maker, package: []const u8) Error![]const Target {
        if (m.clean.get(package)) |ts| return ts;
        // The package came from a `files` row's owners or from the package rows of the base graph: it has a package row.
        const ts = try m.targetsOf(package) orelse return refuse(m.a, m.why, &.{ "the base graph has no `attrs` row of the package `", package, "`, which a `files` row names an owner of" });
        try m.clean.put(m.a, package, ts);
        return ts;
    }

    /// The rows of table `loads` (the file comment); `new` is the builder's, sorted.
    fn loads(m: *Maker, new: []const table.Entry) Error!void {
        var held: std.StringHashMapUnmanaged(void) = .empty;
        for (new) |e| {
            try held.put(m.a, e.key, {});
            if (try m.get(gt.loads_name, e.key)) |v| if (std.mem.eql(u8, v, e.value)) continue;
            try m.list(.loads).append(m.a, .{ .key = try m.a.dupe(u8, e.key), .value = try m.a.dupe(u8, e.value) });
        }
        var done: std.StringHashMapUnmanaged(void) = .empty;
        var followed: std.StringHashMapUnmanaged(bool) = .empty;
        for (m.old_loads.items) |l| {
            const key = try m.a.dupe(u8, &gt.edgeKey(gt.edge_load, h64(l.loaded), h64(l.loader)));
            if (held.contains(key) or (try done.getOrPut(m.a, key)).found_existing) continue;
            if (try m.stillFollowed(l.loader, &followed)) continue;
            try m.list(.loads).append(m.a, .{ .key = key, .value = &table.tombstone });
        }
    }

    /// Whether a package of the base graph not evaluated again loads the file `file`: `file` is its build file, or a file that loads `file`
    /// is loaded by one, as table `loads` of the base graph records. `memo` keeps each file's answer.
    fn stillFollowed(m: *Maker, file: []const u8, memo: *std.StringHashMapUnmanaged(bool)) Error!bool {
        if (memo.get(file)) |yes| return yes;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var queue: std.ArrayList([]const u8) = .empty;
        try queue.append(m.a, file);
        try seen.put(m.a, file, {});
        var i: usize = 0;
        const yes = while (i < queue.items.len) : (i += 1) {
            const f = queue.items[i];
            if (m.packageOfBuildFile(f)) |package| {
                if (!m.old_packages.contains(package)) break true;
                continue;
            }
            for (try m.loaders(f)) |l| {
                if ((try seen.getOrPut(m.a, l)).found_existing) continue;
                try queue.append(m.a, l);
            }
        } else false;
        try memo.put(m.a, file, yes);
        return yes;
    }

    /// The package whose build file `file` (`cell//path`, as table `loads` names a file) is, as `cell//dir`; null when `file` is no build
    /// file. The root's build file `cell//BUCK` is of the package `cell//`.
    fn packageOfBuildFile(m: *const Maker, file: []const u8) ?[]const u8 {
        var segments = std.mem.splitBackwardsScalar(u8, file, '/');
        const base = segments.first();
        if (!std.mem.eql(u8, base, m.in.build_file)) return null;
        // `cell//dir/BUCK` is of `cell//dir`; `cell//BUCK`, whose directory ends in the cell's `/`, of `cell//`.
        const dir = file[0 .. (file.len - base.len) -| 1];
        return if (std.mem.endsWith(u8, dir, "/")) file[0 .. dir.len + 1] else dir;
    }

    /// The files whose `load()` names `file`, as table `loads` of the base graph records: one scan over its prefix.
    fn loaders(m: *Maker, file: []const u8) Error![]const []const u8 {
        const p = gt.edgePrefix(gt.edge_load, h64(file));
        var buf: [gt.edge_prefix_len]u8 = undefined;
        var s = m.in.reader.scan(gt.loads_name, &p, gt.prefixEnd(&buf, &p)) catch |e| return readFailed(m.a, m.why, gt.loads_name, e);
        defer s.deinit();
        var out: std.ArrayList([]const u8) = .empty;
        while (s.next() catch |e| return readFailed(m.a, m.why, gt.loads_name, e)) |e| {
            const other = gt.decodeEdge(e.value) catch |x| return rowFailed(m.a, m.why, gt.loads_name, file, x);
            try out.append(m.a, try m.a.dupe(u8, other));
        }
        return out.items;
    }
};

/// Appends to `out` each (path, target) of `named` whose path is `p` or a path above it.
fn namersIn(a: Allocator, out: *std.ArrayList([2][]const u8), named: *const std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)), p: []const u8) Allocator.Error!void {
    if (named.get(p)) |by| for (by.items) |l| try out.append(a, .{ p, l });
    var end = p.len;
    while (std.mem.lastIndexOfScalar(u8, p[0..end], '/')) |slash| : (end = slash) {
        if (named.get(p[0..slash])) |by| for (by.items) |l| try out.append(a, .{ p[0..slash], l });
    }
}

/// Whether `s` is a directory above the path `p`.
fn isAbove(s: []const u8, p: []const u8) bool {
    // `p` starts with `s` (so it is as long), and what follows is a `/`; read as one condition.
    const rest = p[@min(s.len, p.len)..];
    return (@intFromBool(std.mem.startsWith(u8, p, s)) & @intFromBool(std.mem.startsWith(u8, rest, "/"))) == 1;
}

/// The owners of the path `p` in the state `state`, as graphstore's builder makes them of `namers` (each a path that is `p` or above it, and
/// the target that names it, one of them naming `p` itself): a file has all of them, and a directory none. A path that is not there has
/// none either: a target that names a missing source fails its package, so no namer of such a path evaluated (and a clean package whose
/// target named it is evaluated again, its validity row having read the path). Sorted, each once.
fn ownersOf(a: Allocator, namers: []const [2][]const u8, state: gt.FileState) Allocator.Error![]const []const u8 {
    if (state != .file) return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    for (namers) |n| try out.append(a, n[1]);
    std.mem.sort([]const u8, out.items, {}, lessString);
    var k: usize = 0;
    for (out.items) |s| {
        if (k > 0 and std.mem.eql(u8, out.items[k - 1], s)) continue;
        out.items[k] = s;
        k += 1;
    }
    return out.items[0..k];
}

fn lessString(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Refuses, `why` the `parts` joined (one function, not one per message: its failure to allocate is one arm).
fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = try std.mem.concat(a, u8, parts);
    return error.Refused;
}

/// A read of table `name` of the base graph failed with `e`.
pub fn readFailed(a: Allocator, why: *[]const u8, name: []const u8, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return refuse(a, why, &.{ "cannot read table `", name, "` of the base graph: ", @errorName(e) });
}

/// The row of `what` in table `name` of the base graph does not decode.
pub fn rowFailed(a: Allocator, why: *[]const u8, name: []const u8, what: []const u8, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return refuse(a, why, &.{ "the row of `", what, "` in table `", name, "` of the base graph does not decode: ", @errorName(e) });
}
