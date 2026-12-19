//! `load`: the graph `buck2 uquery EXPR --output-all-attributes --json` prints, read into a `Memory` view and a `labels.Resolver` for it,
//! so that a program holds a query's answer in memory and evaluates further queries over it with this module, as `buck2 uquery` would
//! over the same targets. A check that ran as a BXL script (docs/design/bxl-replacements.md) reads its graph this way.
//!
//! The input is one JSON object from each label (`cell//package:name`) to the object of its attributes. Every cell a label names is a cell
//! of the resolver; the cell `root` names is the one `//` means. A node is read as graphstore's producer reads it (graphstore/from_buck2.zig),
//! but for the targets of every cell: its rule type (`buck.type`), its dependencies in their order (`buck.deps`, kinds unknown), its
//! configuration dependencies, its build file's name (from `buck.package`), its oncall, its tree modifiers, its tests (the labels of a
//! `tests` list), its input files (the source files among its attributes' strings) and every attribute not named `buck.*`, sorted by name,
//! a JSON value read as Buck2's `CoercedAttr::to_json` writes it. A package holds its targets in the order the input lists them.
//!
//! A dependency that the input holds no node for is refused: a traversal would stop there where Buck2's would not, so the input must be
//! closed under dependencies (`deps(EXPR)`). Each refusal fills the `Failure` (class `graph`) with what was refused.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const graph = @import("graph.zig");
const memory = @import("memory.zig");
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const Node = graph.Node;
const Value = graph.Value;
const Failure = graph.Failure;
const Error = graph.Error;
const fb = bg.from_buck2;

/// A graph read from the output of a query: the view over its packages and the resolver of its cells.
pub const Loaded = struct {
    memory: memory.Memory,
    resolver: labels.Resolver,

    /// The query options of this graph: its view and resolver, a literal read in the root cell.
    pub fn options(self: *const Loaded) @import("query.zig").Options {
        return .{ .view = self.memory.view(), .resolver = &self.resolver };
    }
};

/// The graph of `json`, the output of `buck2 uquery ... --output-all-attributes --json`, with `root` the cell `//` names. Everything is
/// allocated from `a`, an arena the caller frees as a whole, and the result points into `json`, which must outlive it.
pub fn load(a: Allocator, json: []const u8, root: []const u8, failure: *Failure) Error!Loaded {
    const top = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return graph.fail(a, failure, .graph, &.{ "the query output is not JSON (", @errorName(e), ")" });
    };
    if (top != .object) return graph.fail(a, failure, .graph, &.{"the query output is not an object of targets"});

    var cells: std.ArrayList([]const u8) = .empty;
    try addCell(a, &cells, root);
    // `cell//package` -> its nodes, in the order the input lists them.
    var packages: std.StringArrayHashMapUnmanaged(std.ArrayList(Node)) = .empty;
    for (top.object.keys(), top.object.values()) |key, attrs| {
        const l = try labelOf(a, key, failure);
        try addCell(a, &cells, l.cell);
        if (attrs != .object) return graph.fail(a, failure, .graph, &.{ "the attributes of ", key, " are not an object" });
        const n = try nodeOf(a, key, l, attrs.object, top.object, failure);
        const in = try packages.getOrPut(a, key[0 .. key.len - l.name.len - 1]);
        if (!in.found_existing) in.value_ptr.* = .empty;
        try in.value_ptr.append(a, n);
    }

    const out = try a.alloc(memory.Package, packages.count());
    for (packages.values(), out) |nodes, *p| p.* = .{ .dir = nodes.items[0].label.packagePath(), .nodes = nodes.items };
    return .{ .memory = .{ .packages = out }, .resolver = try resolverOf(a, cells.items, root) };
}

fn addCell(a: Allocator, cells: *std.ArrayList([]const u8), name: []const u8) Allocator.Error!void {
    for (cells.items) |c| {
        if (std.mem.eql(u8, c, name)) return;
    }
    try cells.append(a, name);
}

/// The resolver of `names`: each a cell known by its own name alone, `root` at the root of the repository and every other at a directory
/// of its name (no file literal of a check reads a cell's directory).
fn resolverOf(a: Allocator, names: []const []const u8, root: []const u8) Allocator.Error!labels.Resolver {
    const cells = try a.alloc(labels.cells.Cell, names.len);
    // The root cell, whose directory is above every other's, last.
    var i: usize = 0;
    for (names) |n| {
        if (std.mem.eql(u8, n, root)) continue;
        cells[i] = .{ .name = n, .path = n };
        i += 1;
    }
    cells[i] = .{ .name = root, .path = "" };
    const aliases = try a.alloc(labels.cells.Alias, names.len);
    for (names, aliases) |n, *x| x.* = .{ .name = n, .cell = n };
    std.mem.sort(labels.cells.Alias, aliases, {}, byName);
    return .{ .root = root, .cells = cells, .aliases = aliases, .ignore = .{} };
}

fn byName(_: void, x: labels.cells.Alias, y: labels.cells.Alias) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

fn labelOf(a: Allocator, s: []const u8, failure: *Failure) Error!labels.Label {
    const l = fb.parseLabel(s) orelse return graph.fail(a, failure, .graph, &.{ "`", s, "` in the query output is not a label" });
    return .{ .cell = l.cell, .package = l.pkg, .name = l.name };
}

/// The ids of the label strings of the list `v`; a member that is not a string, or a string that is not a label, is refused as `what`
/// of `key`.
fn idsOf(a: Allocator, v: ?std.json.Value, key: []const u8, what: []const u8, failure: *Failure) Error![]const Id {
    const list = v orelse return &.{};
    if (list != .array) return graph.fail(a, failure, .graph, &.{ what, " of ", key, " is not a list" });
    const out = try a.alloc(Id, list.array.items.len);
    for (list.array.items, out) |x, *id| {
        if (x != .string) return graph.fail(a, failure, .graph, &.{ "an entry of ", what, " of ", key, " is not a string" });
        id.* = .{ .label = try labelOf(a, x.string, failure) };
    }
    return out;
}

/// The labels among the strings of the list `v`, which may hold other values (a `tests` attribute).
fn labelsIn(a: Allocator, v: ?std.json.Value) Allocator.Error![]const Id {
    var out: std.ArrayList(Id) = .empty;
    const list = v orelse return out.items;
    if (list != .array) return out.items;
    for (list.array.items) |x| {
        if (x != .string) continue;
        const l = fb.parseLabel(x.string) orelse continue;
        try out.append(a, .{ .label = .{ .cell = l.cell, .package = l.pkg, .name = l.name } });
    }
    return out.items;
}

/// Every source file of the target `l` among the strings of `v` (keys of objects included), as `cell//path`, appended to `out`.
fn collectSources(a: Allocator, out: *std.ArrayList(labels.CellPath), l: labels.Label, v: std.json.Value) Allocator.Error!void {
    switch (v) {
        .string => |s| try addSource(a, out, l, s),
        .array => |arr| for (arr.items) |x| try collectSources(a, out, l, x),
        .object => |o| for (o.keys(), o.values()) |k, x| {
            try addSource(a, out, l, k);
            try collectSources(a, out, l, x);
        },
        else => {},
    }
}

fn addSource(a: Allocator, out: *std.ArrayList(labels.CellPath), l: labels.Label, s: []const u8) Allocator.Error!void {
    const p = fb.sourcePath(l.cell, l.package, s) orelse return;
    // sourcePath gives the path below the root package's cell directly, and the path with its package otherwise; both are paths in the cell.
    for (out.items) |x| {
        if (std.mem.eql(u8, x.path, p)) return;
    }
    try out.append(a, .{ .cell = l.cell, .path = p });
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn nodeOf(a: Allocator, key: []const u8, l: labels.Label, o: std.json.ObjectMap, all: std.json.ObjectMap, failure: *Failure) Error!Node {
    const kind = o.get("buck.type") orelse .null;
    if (kind != .string) return graph.fail(a, failure, .graph, &.{ key, " has no buck.type string" });
    if (o.get("buck.deps") == null) return graph.fail(a, failure, .graph, &.{ key, " has no buck.deps list" });
    const deps = try idsOf(a, o.get("buck.deps"), key, "buck.deps", failure);
    for (o.get("buck.deps").?.array.items) |d| {
        if (!all.contains(d.string))
            return graph.fail(a, failure, .graph, &.{ "the query output has no node for ", d.string, ", a dependency of ", key, ": query deps(...) of what it holds" });
    }
    const configuration_deps = try idsOf(a, o.get("buck.configuration_deps"), key, "buck.configuration_deps", failure);

    var names: std.ArrayList([]const u8) = .empty;
    var inputs: std.ArrayList(labels.CellPath) = .empty;
    for (o.keys(), o.values()) |k, v| {
        if (std.mem.startsWith(u8, k, "buck.")) continue;
        try names.append(a, k);
        if (!std.mem.eql(u8, k, "visibility") and !std.mem.eql(u8, k, "within_view")) try collectSources(a, &inputs, l, v);
    }
    std.mem.sort([]const u8, names.items, {}, lessStr);
    const attrs = try a.alloc(graph.Attr, names.items.len);
    for (names.items, attrs) |k, *x| x.* = .{ .name = k, .value = try valueOf(a, o.get(k).?) };

    const oncall = o.get("buck.oncall") orelse .null;
    const modifiers = o.get("buck.tree_modifiers") orelse .null;
    return .{
        .label = l,
        .rule_type = kind.string,
        .buildfile = buildfileOf(o.get("buck.package")),
        .deps = deps,
        .dep_kinds = false,
        .configuration_deps = configuration_deps,
        .tests = try labelsIn(a, o.get("tests")),
        .inputs = inputs.items,
        .oncall = if (oncall == .string) oncall.string else null,
        .tree_modifiers = if (modifiers == .null) null else try valueOf(a, modifiers),
        .attrs = attrs,
    };
}

/// The name of the build file `buck.package` names (`cell//dir:BUCK`, as Buck2 prints it), or `BUCK` when there is no such string or it
/// has no `:` or `/` before the name.
fn buildfileOf(v: ?std.json.Value) []const u8 {
    const p = v orelse return "BUCK";
    if (p != .string) return "BUCK";
    const i = std.mem.lastIndexOfAny(u8, p.string, ":/") orelse return "BUCK";
    return p.string[i + 1 ..];
}

/// The value of an attribute as Buck2's JSON gives it, read as graphstore's producer reads it: `null`, a boolean, an integer, a string,
/// a list, an object (a dict, its keys sorted), or the objects Buck2 writes for a select (`{"__type":"selector","entries":{...}}`,
/// `DEFAULT` its default), a concatenation (`{"__type":"concat","items":[...]}`) and a failed or incompatible select. A number that is not
/// an integer is kept as its text.
pub fn valueOf(a: Allocator, v: std.json.Value) Allocator.Error!Value {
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

fn valuesOf(a: Allocator, items: []const std.json.Value) Allocator.Error![]const Value {
    const out = try a.alloc(Value, items.len);
    for (items, out) |x, *y| y.* = try valueOf(a, x);
    return out;
}

fn sortedKeys(a: Allocator, o: std.json.ObjectMap) Allocator.Error![][]const u8 {
    const ks = try a.dupe([]const u8, o.keys());
    std.mem.sort([]const u8, ks, {}, lessStr);
    return ks;
}

fn dictOf(a: Allocator, o: std.json.ObjectMap) Allocator.Error![]const graph.Entry {
    const ks = try sortedKeys(a, o);
    const out = try a.alloc(graph.Entry, ks.len);
    for (ks, out) |k, *e| e.* = .{ .key = .{ .string = k }, .value = try valueOf(a, o.get(k).?) };
    return out;
}

/// The select, concatenation or select failure `o` is, or null when it is none of them (a dict).
fn special(a: Allocator, o: std.json.ObjectMap) Allocator.Error!?Value {
    const ty = o.get("__type") orelse return null;
    if (ty != .string or o.count() != 2) return null;
    if (std.mem.eql(u8, ty.string, "selector")) {
        const entries = o.get("entries") orelse return null;
        if (entries != .object) return null;
        var conds: std.ArrayList(graph.Condition) = .empty;
        var default: ?*const Value = null;
        for (try sortedKeys(a, entries.object)) |k| {
            const x = try valueOf(a, entries.object.get(k).?);
            if (std.mem.eql(u8, k, "DEFAULT")) {
                const d = try a.create(Value);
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
    const failed = std.mem.eql(u8, ty.string, "select_fail");
    if (!failed and !std.mem.eql(u8, ty.string, "select_incompatible")) return null;
    const m = o.get("message") orelse return null;
    if (m != .string) return null;
    return if (failed) .{ .select_fail = m.string } else .{ .select_incompatible = m.string };
}
