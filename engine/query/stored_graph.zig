//! `Stored`, a `GraphView` over the build graph tables of an object store at one trunk (graphstore/docs/build-graph-tables.md), read
//! through graphstore's `GraphReader`: the object store is the only thing it calls.
//!
//! - `node`: the node row of the label in `attrs` and the label's `targets` row (its rule type). A label with no node row is missing: its
//!   package's row in `attrs` says whether the package is, and the message is the one `Memory` gives.
//! - `deps`: the node's dependencies, in the order of its node row.
//! - `rdeps`: one scan of `edges_rev` over the label's prefix; each value names the target that depends on it.
//! - `owner`: the deepest package above the path (package rows of `attrs`, from the path's directory up), then the owners of the path's
//!   `files` row that are targets of that package, in the package's order.
//! - `byPattern`: a target's node row; a package's row; for a recursive pattern, one scan of the package rows of `attrs`.
//!
//! Beyond `GraphView`, for affected.zig: `packageTargets`, a package's row; `loaders`, one scan of table `loads` over a rule file's prefix,
//! read when `loadsVersion` says the manifest lists that table (a producer that records no loads does not).
//!
//! `open` reads the head, or walks from the head down the parents of its manifests to the trunk asked for, or takes a manifest's digest,
//! and refuses a manifest whose schema does not list one of the tables read (`attrs`, `edges_rev`, `files`, `targets`) at version 1, by
//! the table's name. A read that fails, or a row that does not decode, is a failure of class `graph` naming the table.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const graph = @import("graph.zig");
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const Id = graph.Id;
const CellPath = labels.CellPath;
const Node = graph.Node;
const Value = graph.Value;
const Failure = graph.Failure;
const Error = graph.Error;
const gs = bg.graph;
const gt = bg.tables;
const at = bg.attrs;
const h64 = gs.table.keys.h64;

/// The trunk a view reads: the head's, trunk `n` (on the chain of parents from the head), or the manifest with this digest.
pub const At = union(enum) { head, trunk: u64, manifest: gs.Digest };

/// The tables the view reads, each at version 1; a manifest that does not list one is refused by its name.
pub const tables_read = [_][]const u8{ "attrs", "edges_rev", "files", "targets" };

/// `NoHead`: the space has no head (no graph was written to it). `NoTrunk`: no manifest of the asked trunk is on the chain from the head.
/// `MissingTable`: the manifest's schema does not list a table the view reads. `TableVersion`: it lists one at a version other than 1.
pub const OpenError = error{ NoHead, NoTrunk, MissingTable, TableVersion };

pub const Stored = struct {
    reader: gs.GraphReader,
    resolver: *const labels.Resolver,

    /// The view of the graph of `space` at `at` in `store`. `resolver` turns a file into its path from the root of the repository, the key
    /// of its `files` row. A refusal (`OpenError`) sets `why` to its message, allocated with `a`; any other error is the store's or the
    /// manifest's.
    pub fn open(gpa: Allocator, a: Allocator, store: gs.ObjectStore, space: []const u8, at_: At, resolver: *const labels.Resolver, why: *[]const u8) anyerror!Stored {
        const digest: gs.Digest = switch (at_) {
            .head => (try head(a, gpa, store, space, why)).manifest,
            .trunk => |n| try trunkDigest(gpa, a, store, space, n, why),
            .manifest => |d| d,
        };
        var r = try gs.GraphReader.open(gpa, store, space, .{ .manifest = digest });
        errdefer r.deinit();
        const m = r.manifest();
        for (tables_read) |name| {
            const v = gs.manifest.schemaVersion(m, name) orelse {
                why.* = try std.fmt.allocPrint(a, "the graph of {s} at trunk {d} has no table `{s}`", .{ space, m.trunk, name });
                return error.MissingTable;
            };
            if (v != 1) {
                why.* = try std.fmt.allocPrint(a, "the graph of {s} at trunk {d} has table `{s}` at version {d}, which this reader does not read", .{ space, m.trunk, name, v });
                return error.TableVersion;
            }
        }
        return .{ .reader = r, .resolver = resolver };
    }

    pub fn deinit(self: *Stored) void {
        self.reader.deinit();
    }

    /// The trunk of the manifest read.
    pub fn trunk(self: *const Stored) u64 {
        return self.reader.manifest().trunk;
    }

    /// The version at which the manifest's schema lists table `loads`, or null when it does not: the producer recorded no loads.
    pub fn loadsVersion(self: *const Stored) ?u32 {
        return gs.manifest.schemaVersion(self.reader.manifest(), "loads");
    }

    /// The files whose `load()` names the rule file `file`: one scan of table `loads` over its prefix, each value naming a loader. Read only
    /// when `loadsVersion` is 1.
    pub fn loaders(self: *Stored, a: Allocator, file: CellPath, failure: *Failure) Error![]const CellPath {
        const text = try file.text(a);
        const p = gt.edgePrefix(gt.edge_load, h64(text));
        var buf: [gt.edge_prefix_len]u8 = undefined;
        var s = self.reader.scan("loads", &p, gt.prefixEnd(&buf, &p)) catch |err| return readFailed(a, failure, "loads", err);
        defer s.deinit();
        var out: std.ArrayList(CellPath) = .empty;
        while (s.next() catch |err| return readFailed(a, failure, "loads", err)) |e| {
            const other = gt.decodeEdge(e.value) catch |err| return rowFailed(a, failure, "loads", text, err);
            try out.append(a, try cellPathOf(a, try a.dupe(u8, other), failure));
        }
        return out.items;
    }

    /// The targets of the package `dir`, in its order; null when the graph has no package there.
    pub fn packageTargets(self: *Stored, a: Allocator, dir: CellPath, failure: *Failure) Error!?[]const Id {
        const p = try self.package(a, dir, failure) orelse return null;
        return try namesOf(a, p);
    }

    pub fn view(self: *Stored) graph.GraphView {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: graph.GraphView.VTable = .{ .node = node, .deps = deps, .rdeps = rdeps, .owner = owner, .by_pattern = byPattern };

    fn cast(ptr: *anyopaque) *Stored {
        return @ptrCast(@alignCast(ptr));
    }

    /// The value of `key` in table `name`, copied into `a`; null when there is no row.
    fn get(self: *Stored, a: Allocator, name: []const u8, key: []const u8, failure: *Failure) Error!?[]const u8 {
        const v = self.reader.get(name, key) catch |err| return readFailed(a, failure, name, err);
        return if (v) |x| try a.dupe(u8, x) else null;
    }

    /// The package row of `dir`, or null.
    fn package(self: *Stored, a: Allocator, dir: CellPath, failure: *Failure) Error!?at.Package {
        const text = try dir.text(a);
        const row = try self.get(a, "attrs", &at.key(at.package_row, h64(text)), failure) orelse return null;
        return at.decodePackage(a, row) catch |err| return rowFailed(a, failure, "attrs", text, err);
    }

    fn find(self: *Stored, a: Allocator, id: Id, failure: *Failure) Error!*const Node {
        const label = id.label;
        const text = try (Label{ .cell = label.cell, .package = label.package, .name = label.name }).text(a);
        const h = h64(text);
        const row = try self.get(a, "attrs", &at.key(at.node_row, h), failure) orelse {
            const dir = label.packagePath();
            if (try self.package(a, dir, failure) == null) return missingPackage(a, dir, failure);
            return graph.fail(a, failure, .missing, &.{ "Unknown target `", label.name, "` from package `", try dir.text(a), "`." });
        };
        const n = at.decodeNode(a, row) catch |err| return rowFailed(a, failure, "attrs", text, err);
        if (!std.mem.eql(u8, n.label, text)) return graph.fail(a, failure, .graph, &.{ "the row of `", text, "` in table `attrs` is the row of `", n.label, "`" });
        const trow = try self.get(a, "targets", &h, failure) orelse
            return graph.fail(a, failure, .graph, &.{ "table `targets` has no row for `", text, "`, which table `attrs` holds" });
        const t = gt.decodeTarget(a, trow) catch |err| return rowFailed(a, failure, "targets", text, err);
        const out = try a.create(Node);
        out.* = .{
            .label = try labelOf(a, n.label, failure),
            .rule_type = t.kind,
            .buildfile = n.buildfile,
            .deps = try idsOf(a, n.deps, failure),
            .configuration_deps = try idsOf(a, n.configuration_deps, failure),
            .tests = try idsOf(a, n.tests, failure),
            .oncall = n.oncall,
            .tree_modifiers = if (n.tree_modifiers) |v| try valueOf(a, v) else null,
        };
        if (n.kinds) |k| {
            out.target_deps = try idsOf(a, k.target, failure);
            out.exec_deps = try idsOf(a, k.exec, failure);
            out.toolchain_deps = try idsOf(a, k.toolchain, failure);
        } else out.dep_kinds = false;
        const inputs = try a.alloc(CellPath, n.inputs.len);
        for (n.inputs, inputs) |s, *p| p.* = try cellPathOf(a, s, failure);
        out.inputs = inputs;
        const attrs = try a.alloc(graph.Attr, n.attrs.len);
        for (n.attrs, attrs) |x, *y| y.* = .{ .name = x.name, .value = try valueOf(a, x.value) };
        out.attrs = attrs;
        return out;
    }

    fn node(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error!*const Node {
        return cast(ptr).find(a, id, failure);
    }

    fn deps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return (try cast(ptr).find(a, id, failure)).deps;
    }

    fn rdeps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        const self = cast(ptr);
        const text = try id.label.text(a);
        const p = gt.edgePrefix(gt.edge_dep, h64(text));
        var buf: [gt.edge_prefix_len]u8 = undefined;
        var s = self.reader.scan("edges_rev", &p, gt.prefixEnd(&buf, &p)) catch |err| return readFailed(a, failure, "edges_rev", err);
        defer s.deinit();
        var out: std.ArrayList(Id) = .empty;
        while (s.next() catch |err| return readFailed(a, failure, "edges_rev", err)) |e| {
            const other = gt.decodeEdge(e.value) catch |err| return rowFailed(a, failure, "edges_rev", text, err);
            try out.append(a, .{ .label = try labelOf(a, try a.dupe(u8, other), failure) });
        }
        return out.items;
    }

    /// The package of `path` is the deepest package of its cell above it; its targets that the path's `files` row names own it.
    fn owner(ptr: *anyopaque, a: Allocator, path: CellPath, failure: *Failure) Error![]const Id {
        const self = cast(ptr);
        var out: std.ArrayList(Id) = .empty;
        var rest = path.path;
        const p = while (rest.len > 0) {
            rest = if (std.mem.lastIndexOfScalar(u8, rest, '/')) |i| rest[0..i] else "";
            if (try self.package(a, .{ .cell = path.cell, .path = rest }, failure)) |found| break found;
        } else return out.items;
        // A cell the resolver does not know has no path in the repository, so no row.
        var lf: labels.Failure = .{};
        const key = self.resolver.projectPath(a, path, &lf) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return out.items,
        };
        const row = try self.get(a, "files", &h64(key), failure) orelse return out.items;
        const f = gt.decodeFile(a, row) catch |err| return rowFailed(a, failure, "files", key, err);
        for (p.names) |name| {
            const l: Label = .{ .cell = p.cell, .package = p.path, .name = name };
            const text = try l.text(a);
            for (f.owners) |o| {
                if (!std.mem.eql(u8, o, text)) continue;
                try out.append(a, .{ .label = l });
                break;
            }
        }
        return out.items;
    }

    fn byPattern(ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Id {
        const self = cast(ptr);
        var out: std.ArrayList(Id) = .empty;
        switch (pattern) {
            .target => |t| try out.append(a, .{ .label = (try self.find(a, .{ .label = t }, failure)).label }),
            .package => |dir| {
                const p = try self.package(a, dir, failure) orelse return missingPackage(a, dir, failure);
                return namesOf(a, p);
            },
            .recursive => |dir| {
                const lo = [_]u8{at.package_row};
                const hi = [_]u8{at.package_row + 1};
                var s = self.reader.scan("attrs", &lo, &hi) catch |err| return readFailed(a, failure, "attrs", err);
                defer s.deinit();
                var under: std.ArrayList(at.Package) = .empty;
                while (s.next() catch |err| return readFailed(a, failure, "attrs", err)) |e| {
                    const p = at.decodePackage(a, try a.dupe(u8, e.value)) catch |err| return rowFailed(a, failure, "attrs", "a package row", err);
                    if ((CellPath{ .cell = p.cell, .path = p.path }).startsWith(dir)) try under.append(a, p);
                }
                std.mem.sort(at.Package, under.items, {}, byDir);
                for (under.items) |p| try out.appendSlice(a, try namesOf(a, p));
            },
        }
        return out.items;
    }
};

fn namesOf(a: Allocator, p: at.Package) Allocator.Error![]const Id {
    const out = try a.alloc(Id, p.names.len);
    for (p.names, out) |name, *id| id.* = .{ .label = .{ .cell = p.cell, .package = p.path, .name = name } };
    return out;
}

/// The packages under one directory are of one cell, so their directories order them.
fn byDir(_: void, x: at.Package, y: at.Package) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

fn missingPackage(a: Allocator, dir: CellPath, failure: *Failure) Error {
    const text = dir.text(a) catch return error.OutOfMemory;
    return graph.fail(a, failure, .missing, &.{ "No package `", text, "`: no build file in its directory." });
}

/// A read of table `name` failed with `err`.
fn readFailed(a: Allocator, failure: *Failure, name: []const u8, err: anyerror) Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return graph.fail(a, failure, .graph, &.{ "cannot read table `", name, "` of the graph: ", @errorName(err) });
}

/// The row of `what` in table `name` did not decode.
fn rowFailed(a: Allocator, failure: *Failure, name: []const u8, what: []const u8, err: at.Error) Error {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    return graph.fail(a, failure, .graph, &.{ "the row of `", what, "` in table `", name, "` does not decode: ", @errorName(err) });
}

/// The label `s` (`cell//package:name`) names.
fn labelOf(a: Allocator, s: []const u8, failure: *Failure) Error!Label {
    const l = bg.from_buck2.parseLabel(s) orelse return graph.fail(a, failure, .graph, &.{ "`", s, "` in the graph is not a label" });
    return .{ .cell = l.cell, .package = l.pkg, .name = l.name };
}

fn idsOf(a: Allocator, items: []const []const u8, failure: *Failure) Error![]const Id {
    const out = try a.alloc(Id, items.len);
    for (items, out) |s, *l| l.* = .{ .label = try labelOf(a, s, failure) };
    return out;
}

/// The file `s` (`cell//path`) names.
fn cellPathOf(a: Allocator, s: []const u8, failure: *Failure) Error!CellPath {
    const i = std.mem.indexOf(u8, s, "//") orelse return graph.fail(a, failure, .graph, &.{ "`", s, "` in the graph is not a file of a cell" });
    return .{ .cell = s[0..i], .path = s[i + 2 ..] };
}

/// The query's value of a stored attribute value: the same shape.
fn valueOf(a: Allocator, v: at.Value) Allocator.Error!Value {
    return switch (v) {
        .none => .none,
        .bool => |b| .{ .bool = b },
        .int => |n| .{ .int = n },
        .string => |s| .{ .string = s },
        .text => |s| .{ .text = s },
        .select_fail => |s| .{ .select_fail = s },
        .select_incompatible => |s| .{ .select_incompatible = s },
        .list => |items| .{ .list = try valuesOf(a, items) },
        .tuple => |items| .{ .tuple = try valuesOf(a, items) },
        .concat => |items| .{ .concat = try valuesOf(a, items) },
        .dict => |entries| blk: {
            const out = try a.alloc(graph.Entry, entries.len);
            for (entries, out) |x, *y| y.* = .{ .key = try valueOf(a, x.key), .value = try valueOf(a, x.value) };
            break :blk .{ .dict = out };
        },
        .select => |s| blk: {
            const out = try a.alloc(graph.Condition, s.entries.len);
            for (s.entries, out) |x, *y| y.* = .{ .key = x.key, .value = try valueOf(a, x.value) };
            var default: ?*const Value = null;
            if (s.default) |d| {
                const p = try a.create(Value);
                p.* = try valueOf(a, d.*);
                default = p;
            }
            break :blk .{ .select = .{ .entries = out, .default = default } };
        },
    };
}

fn valuesOf(a: Allocator, items: []const at.Value) Allocator.Error![]const Value {
    const out = try a.alloc(Value, items.len);
    for (items, out) |x, *y| y.* = try valueOf(a, x);
    return out;
}

/// The head of `space`; a space with none is `error.NoHead`.
fn head(a: Allocator, gpa: Allocator, store: gs.ObjectStore, space: []const u8, why: *[]const u8) anyerror!gs.Head {
    const r = gs.head.read(gpa, store, space) catch |err| {
        if (err != error.NotFound) return err;
        why.* = try std.fmt.allocPrint(a, "{s} has no head: no graph was written to it", .{space});
        return error.NoHead;
    };
    return r.head;
}

/// The digest of the manifest of trunk `n`: the head's, or one of its parents', followed down from the head.
fn trunkDigest(gpa: Allocator, a: Allocator, store: gs.ObjectStore, space: []const u8, n: u64, why: *[]const u8) anyerror!gs.Digest {
    const h = try head(a, gpa, store, space, why);
    var d = h.manifest;
    while (true) {
        var m = try gs.manifest.read(gpa, store, space, d);
        defer m.deinit();
        if (m.manifest.trunk == n) return d;
        const parent = m.manifest.parent_manifest orelse break;
        if (m.manifest.trunk < n) break;
        d = parent;
    }
    why.* = try std.fmt.allocPrint(a, "no manifest of {s} is at trunk {d} (the head is at trunk {d}, and its parents end above or skip it)", .{ space, n, h.trunk });
    return error.NoTrunk;
}
