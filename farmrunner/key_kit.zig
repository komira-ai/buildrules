//! What the tests of the predicted keys share: rows of table `configured` for the targets of plan_kit.zig's graph, made by hand and written
//! with graphstore's encoder (configured_table.zig, whose bytes graphstore's configured_rows_test.zig holds to docs/build-graph-tables.md);
//! the key each configured node has, made from its row with engine/key's encoding alone (`want`), each dependency contributing the key made
//! of it first; and the key the C ABI gives.
//!
//! The rows of `chain` (each configured for `root//cfg:l`, unless said):
//!
//! - `//lib:base`, with no execution platform; and a second node of it, configured for the execution platform's `root//cfg:e`, which no
//!   target row names: `//tool:gen` depends on it, as a build's execution dependency does.
//! - `//lib:util` on base; `//lib:util_test` on util; `//app:bin` on util and base; `//app:bin_test` on bin.
//! - `//tool:gen`, on base for the execution platform; `//rules:defs_export` and `//deep:d`, on nothing.
//!
//! `//cyc:x` and `//cyc:y`, targets of the graph, have no rows: a target the producer could not configure.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const key = @import("key");
const bg = @import("buck2_graph");
const capi = @import("capi.zig");
const gs = bg.graph;
const ct = bg.configured;
const target_key = key.target_key;
const t = std.testing;

/// A configuration a node is made for: the target platform's, or the execution platform's.
pub const Cfg = enum {
    target,
    exec,

    /// The text a configured label ends with.
    pub fn suffix(c: Cfg) []const u8 {
        return switch (c) {
            .target => " (root//cfg:l#00)",
            .exec => " (root//cfg:e#01)",
        };
    }

    fn configuration(c: Cfg) ct.Configuration {
        return switch (c) {
            .target => .{ .name = "root//cfg:l", .hash = "00" },
            .exec => .{ .name = "root//cfg:e", .hash = "01" },
        };
    }
};

/// A dependency of a node: a target, in a configuration.
pub const Dep = struct { label: []const u8, cfg: Cfg = .target };

/// What a node row is made from.
pub const Spec = struct {
    label: []const u8,
    cfg: Cfg = .target,
    deps: []const Dep = &.{},
    /// Whether the node has an execution platform.
    execution: bool = true,
    /// The canonical text of its attribute `flags`.
    flags: []const u8 = "[]",
};

/// The text of the configured label of `label` in `c`, in `a`.
pub fn configured(a: Allocator, label: []const u8, c: Cfg) ![]const u8 {
    return std.mem.concat(a, u8, &.{ label, c.suffix() });
}

/// The node row of `s`, made in `a`: its dependencies sorted by configured label, as the table's layout lists them; a read of each kind among its
/// sources; one module.
pub fn nodeOf(a: Allocator, s: Spec) !ct.Node {
    const deps = try a.alloc([]const u8, s.deps.len);
    for (s.deps, deps) |d, *y| y.* = try configured(a, d.label, d.cfg);
    std.mem.sort([]const u8, deps, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    const attributes = try a.dupe(ct.Attribute, &.{ .{ .name = "flags", .canonical = s.flags }, .{ .name = "name", .canonical = "\"x\"" }, .{ .name = "srcs", .canonical = "[]" } });
    return .{
        .configured = try configured(a, s.label, s.cfg),
        .label = s.label,
        .rule = "root//rules/defs.bzl:r",
        .attributes = attributes,
        .sources = &.{ .{ .path = "lib/a.c", .seen = .{ .file = @splat(1) } }, .{ .path = "lib/d", .seen = .{ .directory = @splat(2) } }, .{ .path = "lib/gone", .seen = .{ .failed = "not_found" } }, .{ .path = "lib/l", .seen = .{ .other = @splat(3) } } },
        .modules = &.{.{ .path = "rules/defs.bzl", .seen = .{ .file = @splat(4) } }},
        .config_keys = @splat(5),
        .configuration = s.cfg.configuration(),
        .engine = "engine 1",
        .execution = if (s.execution) .{ .name = "exec", .configuration = Cfg.exec.configuration() } else null,
        .deps = deps,
    };
}

/// The rows of `chain` (the module comment).
pub const chain = [_]Spec{
    .{ .label = "root//lib:base", .execution = false },
    .{ .label = "root//lib:base", .cfg = .exec, .execution = false },
    .{ .label = "root//lib:util", .deps = &.{.{ .label = "root//lib:base" }} },
    .{ .label = "root//lib:util_test", .deps = &.{.{ .label = "root//lib:util" }} },
    .{ .label = "root//app:bin", .deps = &.{ .{ .label = "root//lib:util" }, .{ .label = "root//lib:base" } } },
    .{ .label = "root//app:bin_test", .deps = &.{.{ .label = "root//app:bin" }} },
    .{ .label = "root//tool:gen", .deps = &.{.{ .label = "root//lib:base", .cfg = .exec }} },
    .{ .label = "root//rules:defs_export" },
    .{ .label = "root//deep:d" },
};

/// Every target of `chain` with a target row, by its label.
pub const chain_targets = [_][]const u8{ "root//lib:base", "root//lib:util", "root//lib:util_test", "root//app:bin", "root//app:bin_test", "root//tool:gen", "root//rules:defs_export", "root//deep:d" };

/// `specs` with the attribute `flags` of the node of `label` in `c` given another value, in `a`.
pub fn edited(a: Allocator, specs: []const Spec, label: []const u8, c: Cfg) ![]const Spec {
    const out = try a.dupe(Spec, specs);
    var found = false;
    for (out) |*s| {
        if (!std.mem.eql(u8, s.label, label) or s.cfg != c) continue;
        s.flags = "[\"-O2\"]";
        found = true;
    }
    try t.expect(found);
    return out;
}

/// The rows of table `configured` for `specs`, sorted by key, in `a`: a node row of each, and a target row of each made for the target
/// platform, naming it.
pub fn rowsOfSpecs(a: Allocator, specs: []const Spec) ![]const gs.table.Entry {
    var nodes: std.ArrayList(ct.Node) = .empty;
    var targets: std.ArrayList(ct.Target) = .empty;
    for (specs) |s| {
        const n = try nodeOf(a, s);
        try nodes.append(a, n);
        if (s.cfg == .target) try targets.append(a, .{ .label = s.label, .configured = n.configured });
    }
    return rowsOf(a, nodes.items, targets.items);
}

/// The rows of table `configured` for `nodes` and `targets`, sorted by key, in `a`: what a test writes into a graph by hand.
pub fn rowsOf(a: Allocator, nodes: []const ct.Node, target_rows: []const ct.Target) ![]const gs.table.Entry {
    var out: std.ArrayList(gs.table.Entry) = .empty;
    for (nodes) |n| try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.node_row, gs.table.keys.h64(n.configured))), .value = try ct.encodeNode(a, n) });
    for (target_rows) |x| try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.target_row, gs.table.keys.h64(x.label))), .value = try ct.encodeTarget(a, x) });
    std.mem.sort(gs.table.Entry, out.items, {}, struct {
        fn less(_: void, x: gs.table.Entry, y: gs.table.Entry) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
    return out.items;
}

/// The predicted key of the node row `n` when each of its dependencies contributes the key `deps` gives it (sorted by label), made with
/// engine/key's encoding alone (docs/target-key.md): every field of the row as an input, no toolchains, before an analysis.
pub fn keyOf(a: Allocator, n: ct.Node, deps: []const target_key.Dep) !key.Digest {
    const attributes = try a.alloc(target_key.Attribute, n.attributes.len);
    for (n.attributes, attributes) |x, *y| y.* = .{ .name = x.name, .canonical = x.canonical };
    const k = try target_key.key(a, .{
        .label = n.label,
        .rule = n.rule,
        .attributes = attributes,
        .sources = try readsOf(a, n.sources),
        .modules = try readsOf(a, n.modules),
        .toolchains = &.{},
        .config_keys = n.config_keys,
        .configuration = .{ .name = n.configuration.name, .hash = n.configuration.hash },
        .engine = n.engine,
        .execution = if (n.execution) |x| .{ .name = x.name, .configuration = .{ .name = x.configuration.name, .hash = x.configuration.hash } } else null,
        .deps = deps,
    }, false);
    try t.expect(!k.final);
    return k.digest;
}

fn readsOf(a: Allocator, rs: []const ct.Read) ![]const key.validity.Read {
    const out = try a.alloc(key.validity.Read, rs.len);
    for (rs, out) |x, *y| y.* = .{ .path = x.path, .seen = switch (x.seen) {
        .file => |v| .{ .file = v },
        .directory => |v| .{ .directory = v },
        .other => |v| .{ .other = v },
        .failed => |c| .{ .failed = std.meta.stringToEnum(tree.Class, c) orelse return error.TestUnexpectedResult },
    } };
    return out;
}

/// The predicted key of the node `configured_label` of `specs`, each dependency's made first and contributing it. In `a`. Its error set is
/// named, since it calls itself.
pub fn want(a: Allocator, specs: []const Spec, configured_label: []const u8) anyerror!key.Digest {
    for (specs) |s| {
        const n = try nodeOf(a, s);
        if (!std.mem.eql(u8, n.configured, configured_label)) continue;
        const deps = try a.alloc(target_key.Dep, n.deps.len);
        for (n.deps, deps) |d, *y| y.* = .{ .label = d, .key = try want(a, specs, d) };
        return keyOf(a, n, deps);
    }
    return error.TestUnexpectedResult;
}

/// `want` of each target `names` of `specs`, configured for the target platform, in `a`.
pub fn wantKeys(a: Allocator, specs: []const Spec, names: []const []const u8) ![]const key.Digest {
    const out = try a.alloc(key.Digest, names.len);
    for (names, out) |name, *o| o.* = try want(a, specs, try configured(a, name, .target));
    return out;
}

pub fn expectOk(got: i32) !void {
    if (got != 0) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@as(i32, 0), got);
}

/// The key the C ABI gives of `target` in `graph`.
pub fn cKey(api: *capi.Api, graph: u64, target: []const u8) !key.Digest {
    var d: key.Digest = undefined;
    try expectOk(api.graphPredictedKey(graph, target.ptr, target.len, &d));
    return d;
}

/// The keys the C ABI gives of `names` in the graph of the store at `path`, in `a`.
pub fn cKeys(a: Allocator, path: []const u8, names: []const []const u8) ![]const key.Digest {
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try open(&api, path);
    defer _ = api.close(g);
    const out = try a.alloc(key.Digest, names.len);
    for (names, out) |name, *o| o.* = try cKey(&api, g, name);
    return out;
}

/// A graph handle of `api` over the store at `path`, space `main`, cell `root`, at its head.
pub fn open(api: *capi.Api, path: []const u8) !u64 {
    var g: u64 = 0;
    try expectOk(api.graphOpen(capi.abi_version, .{ .store = path.ptr, .store_len = path.len, .space = "main", .space_len = 4, .cell = "root", .cell_len = 4 }, .head, &g));
    return g;
}

/// The text of the message of `handle`.
pub fn message(api: *capi.Api, handle: u64) ![]const u8 {
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    try expectOk(api.message(handle, &p, &n));
    return p.?[0..n];
}
