//! What the tests of the predicted keys share: a repository in memory whose graph the engine writes (engine/client's `local_graph.write`,
//! with table `configured`) into a directory store in a scratch directory; the keys engine/key makes of the same configured nodes in the
//! same process (`engineKeys`: `key.of` before an analysis, each target after its dependencies); and the key the C ABI gives.
//!
//! The repository, of cell `root`, its targets configured for `//cfg:linux`, `//cfg:exec` its one execution platform:
//!
//! - `defs.bzl`: `lib` (a source, dependencies and flags), `group` (sources), `tool` (a toolchain rule), and `gen`, with a toolchain
//!   dependency on `//p:tc` and an execution dependency on `//p:base`, which moves `//p:base` to the execution platform's configuration:
//!   one target in two configurations.
//! - `p` (RULES): `base` (lib), `lib` (lib, on `base`), `g` (group), `tc` (tool), `gen` (gen), and `never` (lib, compatible with `mac_os`
//!   only, so it has no configured node for `//cfg:linux`).
//! - `q` (RULES): `solo` (lib) and `top` (lib, on `//p:lib`, which is visible to every package).

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const config = @import("config");
const analyze = @import("analyze");
const key = @import("key");
const bg = @import("buck2_graph");
const client = @import("client");
const capi = @import("capi.zig");
const gs = bg.graph;
const ct = bg.configured;
const t = std.testing;

pub const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
    \\[config]
    \\mode = { type = "string", default = "opt", doc = "mode" }
    \\
;

pub const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
;

pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\constraint_value(name = "mac_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

pub const defs_bzl =
    \\def _lib(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.copy_file(ctx.label.name + ".o", ctx.attrs.src)])]
    \\lib = rule(impl = _lib, attrs = {
    \\    "src": attrs.source(),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "flags": attrs.list(attrs.string(), default = []),
    \\})
    \\def _group(ctx):
    \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs)]
    \\group = rule(impl = _group, attrs = {"srcs": attrs.list(attrs.source())})
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\tool = rule(impl = _none, attrs = {}, is_toolchain_rule = True)
    \\gen = rule(impl = _none, attrs = {
    \\    "tc": attrs.toolchain_dep(default = "//p:tc"),
    \\    "runner": attrs.exec_dep(default = "//p:base"),
    \\})
    \\
;

pub const p_build =
    \\load("//:defs.bzl", "gen", "group", "lib", "tool")
    \\lib(name = "base", src = "base.c")
    \\lib(name = "lib", src = "lib.c", deps = [":base"], visibility = ["PUBLIC"])
    \\group(name = "g", srcs = ["g.txt"])
    \\tool(name = "tc")
    \\gen(name = "gen")
    \\lib(name = "never", src = "never.c", target_compatible_with = ["//cfg:mac_os"])
    \\
;

pub const q_build =
    \\load("//:defs.bzl", "lib")
    \\lib(name = "solo", src = "solo.c")
    \\lib(name = "top", src = "top.c", deps = ["//p:lib"])
    \\
;

pub const repo = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "defs.bzl", defs_bzl },
    .{ "p/RULES", p_build },
    .{ "p/base.c", "int base;\n" },
    .{ "p/lib.c", "int lib;\n" },
    .{ "p/g.txt", "g\n" },
    .{ "p/never.c", "int never;\n" },
    .{ "q/RULES", q_build },
    .{ "q/solo.c", "int solo;\n" },
    .{ "q/top.c", "int top;\n" },
};

/// Every target of the repository that has a configured node for `//cfg:linux`, by its label.
pub const targets = [_][]const u8{ "root//p:base", "root//p:lib", "root//p:g", "root//p:tc", "root//p:gen", "root//q:solo", "root//q:top" };

/// The engine's version every key of the tests is made with.
pub const engine = "engine 1";

/// The platform the tests configure every target for.
pub const linux: labels.Label = .{ .cell = "root", .package = "cfg", .name = "linux" };

/// `fs` with the text `from` of the file `path` replaced by `to`, made in `a`.
pub fn edited(a: Allocator, fs: []const [2][]const u8, path: []const u8, from: []const u8, to: []const u8) ![]const [2][]const u8 {
    const out = try a.dupe([2][]const u8, fs);
    for (out) |*x| {
        if (!std.mem.eql(u8, x[0], path)) continue;
        if (std.mem.indexOf(u8, x[1], from) == null) return error.EditNotFound;
        x[1] = try std.mem.replaceOwned(u8, a, x[1], from, to);
    }
    return out;
}

/// A tree in memory holding `fs`, made in `a`.
pub fn memTree(a: Allocator, fs: []const [2][]const u8) !*tree.MemTree {
    const m = try a.create(tree.MemTree);
    m.* = try tree.MemTree.init(a);
    for (fs) |x| try m.addFile(x[0], x[1]);
    return m;
}

/// A directory store in a scratch directory holding the graph of a repository as trunk 1 of space `main`, written by the engine.
pub const Store = struct {
    tmp: t.TmpDir,
    /// The absolute path of the store.
    path: []u8,

    /// The graph of `fs`, its targets configured for `//cfg:linux` (table `configured`) when `configure`.
    pub fn init(s: *Store, fs: []const [2][]const u8, configure: bool) !void {
        s.tmp = t.tmpDir(.{});
        errdefer s.tmp.cleanup();
        s.path = try s.tmp.dir.realpathAlloc(t.allocator, ".");
        errdefer t.allocator.free(s.path);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const m = try memTree(arena.allocator(), fs);
        var objects = gs.DirStore.init(t.allocator, s.tmp.dir);
        var why: []const u8 = "";
        const options: ?client.configured_rows.Options = if (configure) .{ .platform = linux, .engine = engine } else null;
        _ = client.local_graph.write(arena.allocator(), t.allocator, m.tree(), objects.store(), .{ .configure = options }, &why) catch |e| {
            std.debug.print("the graph was not written: {s}\n", .{why});
            return e;
        };
    }

    pub fn deinit(s: *Store) void {
        t.allocator.free(s.path);
        s.tmp.cleanup();
    }
};

/// The keys engine/key makes of the configured nodes of `names` (labels), each configured for `//cfg:linux` as a pattern names it, over
/// the repository `fs`: `key.of` before an analysis, each dependency contributing the key made of it first. In `a`.
pub fn engineKeys(a: Allocator, fs: []const [2][]const u8, names: []const []const u8) ![]const key.Digest {
    const m = try memTree(a, fs);
    var tf: tree.Failure = .{};
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = try rules_toml.load(a, "RULES.toml", try m.tree().read(a, "RULES.toml", &tf), &refusal);
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = try labels.Resolver.init(a, rules, &lf);
    var g = config.Graph.init(a, .{ .gpa = a, .rules = rules, .resolver = resolver, .repository = m.tree(), .natives = try analyze.natives(a) });
    defer g.deinit();
    var targets_of = config.configured.Targets.init(&g);
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, linux);
    var made: Made = .{ .a = a, .ctx = .{ .tree = m.tree(), .resolver = resolver, .config_keys = rules_toml.configKeysDigest(rules), .engine = engine } };
    const out = try a.alloc(key.Digest, names.len);
    for (names, out) |name, *o| {
        const l = try resolver.label(a, name, .absolute, .{ .cell = "root" }, &lf);
        const node = (try targets_of.requested(try g.node(l), cfg, .named)).?;
        o.* = try made.keyOf(node);
    }
    return out;
}

/// The keys made so far, by configured label.
const Made = struct {
    a: Allocator,
    ctx: key.Context,
    done: std.StringHashMapUnmanaged(key.Digest) = .empty,
    failure: key.Failure = .{},

    /// The key of `n`, made after its dependencies'. Its error set is named, since it calls itself.
    fn keyOf(m: *Made, n: *const config.configured.Node) anyerror!key.Digest {
        const text = try n.label.text(m.a);
        if (m.done.get(text)) |d| return d;
        for (n.deps) |d| _ = try m.keyOf(d);
        const g = try key.of(m.a, m.ctx, n, null, .{ .ctx = m, .get = get }, &m.failure);
        try t.expect(!g.key.final);
        try m.done.put(m.a, text, g.key.digest);
        return g.key.digest;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?key.DepKey {
        const m: *Made = @ptrCast(@alignCast(ctx));
        return .{ .key = m.done.get(try l.text(m.a)) orelse return null };
    }
};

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
