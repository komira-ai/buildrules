//! The predicted key of a target of a graph the engine's own producer writes (engine/graph_use, `buildrules graph build --configure`), through
//! the C ABI's `fr_graph_predicted_key`, against the key engine/key's `of` (gather.zig) gives the same target: configured by engine/config for
//! the same platform, each dependency keyed first and contributing its key (no result: a predicted key). The two never read each other's rows,
//! so a producer that writes a part of a key wrongly, or a reader that makes the key of a row wrongly, is a key that differs from the real one;
//! the key of a row made from the same row (key_kit.zig's `want`) could not tell. The checkout holds a target with a source, a target with a
//! dependency, a target of another package that depends on it, and a target with an execution dependency, whose node has an execution platform
//! and a dependency configured for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph_use = @import("graph_use");
const analyze = @import("analyze");
const config = @import("config");
const key = @import("key");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const tree = @import("tree");
const bg = @import("buck2_graph");
const kit = @import("key_kit.zig");
const gs = bg.graph;
const t = std.testing;

const engine = "engine 1";

const File = [2][]const u8;

const rules_text =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\
;

const prelude_bzl =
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

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

const defs_bzl =
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _none, attrs = {
    \\    "mode": attrs.string(default = "a"),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\gen = rule(impl = _none, attrs = {"runner": attrs.exec_dep(default = "//p:base")})
    \\
;

/// `p`: `base` (a source), `lib` (on `base`) and `gen` (an execution dependency on `base`), each with the attribute `mode` the edits change.
fn pBuild(a: Allocator, base_mode: []const u8, lib_mode: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\load("//:defs.bzl", "gen", "lib")
        \\lib(name = "base", mode = "{s}", srcs = ["base.c"], visibility = ["PUBLIC"])
        \\lib(name = "lib", mode = "{s}", deps = [":base"], visibility = ["PUBLIC"])
        \\gen(name = "gen")
        \\
    , .{ base_mode, lib_mode });
}

const q_build =
    \\load("//:defs.bzl", "lib")
    \\lib(name = "top", deps = ["//p:lib"])
    \\
;

/// The checkout: the packages `cfg`, `p` and `q`.
fn checkout(a: Allocator, base_mode: []const u8, lib_mode: []const u8) ![]const File {
    const files = [_]File{
        .{ "RULES.toml", rules_text },
        .{ "cfg/BUCK", cfg_build },
        .{ "defs.bzl", defs_bzl },
        .{ "p/BUCK", try pBuild(a, base_mode, lib_mode) },
        .{ "p/base.c", "int base;\n" },
        .{ "prelude/prelude.bzl", prelude_bzl },
        .{ "q/BUCK", q_build },
    };
    return a.dupe(File, &files);
}

/// The configured targets of the checkout whose keys are compared.
const names = [_][]const u8{ "root//p:base", "root//p:lib", "root//p:gen", "root//q:top" };

/// A checkout in memory, and what both sides read of it: RULES.toml and the resolver.
const Setup = struct {
    repo: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,

    fn init(s: *Setup, a: Allocator, files: []const File) !void {
        s.repo = try tree.MemTree.init(a);
        for (files) |f| try s.repo.addFile(f[0], f[1]);
        var tf: tree.Failure = .{};
        var refusal: rules_toml.Refusal = .{};
        s.rules = try a.create(rules_toml.Rules);
        s.rules.* = try rules_toml.load(a, "RULES.toml", try s.repo.tree().read(a, "RULES.toml", &tf), &refusal);
        s.rules.build_file_name = .BUCK;
        var lf: labels.Failure = .{};
        s.resolver = try a.create(labels.Resolver);
        s.resolver.* = try labels.Resolver.init(a, s.rules, &lf);
    }

    fn label(s: *Setup, a: Allocator, text: []const u8) !labels.Label {
        var lf: labels.Failure = .{};
        return s.resolver.label(a, text, .absolute, .{ .cell = "root" }, &lf);
    }
};

/// The keys engine/key gives: each configured node keyed after its dependencies, once each, the dependency contributing its key.
const Keyer = struct {
    a: Allocator,
    ctx: key.Context,
    done: std.StringHashMapUnmanaged(key.Digest) = .empty,
    failure: key.Failure = .{},

    /// The key of `n`. Its error set is named, since it calls itself.
    fn of(k: *Keyer, n: *const config.configured.Node) anyerror!key.Digest {
        const text = try n.label.text(k.a);
        if (k.done.get(text)) |d| return d;
        for (n.deps) |d| _ = try k.of(d);
        const gathered = try key.of(k.a, k.ctx, n, null, .{ .ctx = k, .get = depKey }, &k.failure);
        try k.done.put(k.a, text, gathered.key.digest);
        return gathered.key.digest;
    }

    fn depKey(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?key.DepKey {
        const k: *Keyer = @ptrCast(@alignCast(ctx));
        const d = k.done.get(try l.text(k.a)) orelse return null;
        return .{ .key = d };
    }
};

/// What a test compares of a checkout.
const Keys = struct {
    /// The key of each of `names` by engine/key's `of`, configured for `//cfg:linux`.
    real: []const key.Digest,
    /// The key of each of `names` by the C ABI over the graph the producer wrote of the checkout, configured for `//cfg:linux`.
    stored: []const key.Digest,
    /// The node of `root//p:gen`: its execution platform and the labels of its dependencies.
    gen_execution: []const u8,
    gen_deps: []const []const u8,
};

/// The keys of `names` in the checkout of `files`, both ways.
fn keysOf(a: Allocator, files: []const File) !Keys {
    var s: Setup = undefined;
    try s.init(a, files);
    const linux = try s.label(a, "//cfg:linux");

    var g = config.Graph.init(a, .{ .gpa = a, .rules = s.rules, .resolver = s.resolver, .repository = s.repo.tree(), .natives = try analyze.natives(a) });
    defer g.deinit();
    var targets = config.configured.Targets.init(&g);
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, linux);
    const ctx: key.Context = .{ .tree = s.repo.tree(), .resolver = s.resolver, .config_keys = rules_toml.configKeysDigest(s.rules), .engine = engine };
    var keyer: Keyer = .{ .a = a, .ctx = ctx };
    const real = try a.alloc(key.Digest, names.len);
    var gen_execution: []const u8 = "";
    var gen_deps: []const []const u8 = &.{};
    for (names, real) |name, *r| {
        const n = try g.node(try s.label(a, name));
        const node = (try targets.requested(n, cfg, .named)).?;
        r.* = try keyer.of(node);
        if (!std.mem.eql(u8, name, "root//p:gen")) continue;
        var kf: key.Failure = .{};
        const parts = try key.gather.parts(a, ctx, node, null, &kf);
        gen_execution = parts.inputs.execution.?.name;
        const deps = try a.alloc([]const u8, parts.deps.len);
        for (parts.deps, deps) |d, *out| out.* = try d.label.text(a);
        gen_deps = deps;
    }

    // The graph the engine's producer writes of the checkout, with table `configured`, in a directory store.
    var why: []const u8 = "";
    var made = try graph_use.produce.full(a, .{
        .gpa = t.allocator,
        .rules = s.rules,
        .resolver = s.resolver,
        .repository = s.repo.tree(),
        .configure = .{ .platform = linux, .engine = engine },
    }, &why);
    defer made.graph.deinit();
    try t.expectEqual(@as(usize, 0), made.failed.len);
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var objects = gs.DirStore.init(t.allocator, tmp.dir);
    _ = try bg.from_buck2.writeBase(t.allocator, objects.store(), "main", 1, &made.graph);
    const path = try tmp.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(path);
    return .{ .real = real, .stored = try kit.cKeys(a, path, &names), .gen_execution = gen_execution, .gen_deps = gen_deps };
}

/// The labels of `names` whose keys differ between `x` and `y`, joined by spaces.
fn changed(a: Allocator, x: []const key.Digest, y: []const key.Digest) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (names, x, y) |name, p, q| {
        if (std.mem.eql(u8, &p, &q)) continue;
        if (out.items.len != 0) try out.append(a, ' ');
        try out.appendSlice(a, name);
    }
    return out.items;
}

test "graph_key_equals_gather: the key of each target of the produced graph is the key engine/key's gather gives that target, each dependency contributing its key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const k = try keysOf(a, try checkout(a, "a", "a"));
    for (names, k.real, k.stored) |name, r, s| {
        if (!std.mem.eql(u8, &r, &s)) std.debug.print("{s}: by gather {x}, by the stored graph {x}\n", .{ name, r, s });
        try t.expectEqualSlices(u8, &r, &s);
    }
    // Each target has a key of its own, so that the equalities are not the equality of one constant.
    for (k.real, 0..) |x, i| for (k.real[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, &x, &y));
}

test "graph_key_equals_gather: a target with an execution dependency has an execution platform and a dependency configured for it, and its stored key is gather's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const k = try keysOf(a, try checkout(a, "a", "a"));
    try t.expectEqualStrings("exec", k.gen_execution);
    try t.expectEqual(@as(usize, 1), k.gen_deps.len);
    try t.expect(std.mem.startsWith(u8, k.gen_deps[0], "root//p:base (root//cfg:exec#"));
    // `gen`'s dependency is `base` for the execution platform, whose node is not the target's `base`.
    try t.expectEqualSlices(u8, &k.real[2], &k.stored[2]);
    try t.expect(!std.mem.eql(u8, &k.stored[0], &k.stored[2]));
}

test "graph_key_equals_gather: one changed attribute changes the real key and the stored key together, of that target and of each that depends on it, and of no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try keysOf(a, try checkout(a, "a", "a"));

    // `base`'s mode: base, lib on it, top on lib, and gen, whose execution dependency is base.
    const base = try keysOf(a, try checkout(a, "b", "a"));
    try t.expectEqualStrings("root//p:base root//p:lib root//p:gen root//q:top", try changed(a, before.real, base.real));
    try t.expectEqualStrings("root//p:base root//p:lib root//p:gen root//q:top", try changed(a, before.stored, base.stored));
    for (base.real, base.stored) |r, s| try t.expectEqualSlices(u8, &r, &s);

    // `lib`'s mode: lib and top on it, and not base below it nor gen beside it.
    const lib = try keysOf(a, try checkout(a, "a", "b"));
    try t.expectEqualStrings("root//p:lib root//q:top", try changed(a, before.real, lib.real));
    try t.expectEqualStrings("root//p:lib root//q:top", try changed(a, before.stored, lib.stored));
    for (lib.real, lib.stored) |r, s| try t.expectEqualSlices(u8, &r, &s);
}
