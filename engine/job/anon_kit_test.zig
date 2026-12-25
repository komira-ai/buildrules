//! What the tests of anon_results.zig share: a repository in memory (`Repo`), each target's analysis one job with its own anon cache whose
//! `results` are an `AnonResults` over a store in memory that every job of a test shares (`World`, `World.job`); a job's anon targets
//! built, each action of each anon target it analysed run by the executor, and stored in the order their analyses ended (`Job.build`);
//! and the providers of a stored result read back from a table (`World.read`) that `Job.build` fills with each analysis's providers by
//! the digest of the blob it stored. The store keeps the bytes of the provider format; reading values back from them is not this module's.
//! And each run again with allocations refused, one call stack at a time (`sweepRuns`), as engine/anon's kit does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const anon = @import("anon");
const key = @import("key");
const store = @import("store");
const executor = @import("executor.zig");
const anon_results = @import("anon_results.zig");
const kit = @import("kit_test.zig");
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
    \\    "deps": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
    \\})
    \\
;

pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// `defs.bzl` of every test: the anon rule `u` (a unit), the rule `r` whose analysis asks for units, and the rule `tool`.
///
/// `u`: `v` a string, `deps` a list of dependencies, `src` an optional source, `tool` an optional dependency, `bad` whether its providers
/// hold a lambda (which a store cannot keep). It writes `<v>.txt`, holding its name too (so a unit asked for under two names writes two
/// blobs), and gives `P(x = "<v>(<x of each dep>)")`; its mapping `out` is that
/// output.
///
/// `r`: asks for `u` with `v`, under the name `unit` when it is not empty, `src` and `tool` passed on; with `chain`, `u` with `v = "dep"`
/// first, as a dependency of the other (`chain = "dep"`) or as the `src` of the other by its promise artifact (`chain = "promise"`); with
/// `twice`, the same `u` again under the name `//:twin`. It gives `OutInfo(out = <x of the unit>)`.
pub const defs_bzl =
    \\P = provider(fields = ["x"])
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _u_impl(ctx):
    \\    deps = ",".join([d[P].x for d in ctx.attrs.deps])
    \\    out = ctx.actions.write(ctx.attrs.v + ".txt", ctx.attrs.v + "<-" + deps + " " + ctx.label.name, has_content_based_path = False)
    \\    if ctx.attrs.bad:
    \\        return [DefaultInfo(default_output = out), P(x = lambda: 1)]
    \\    return [DefaultInfo(default_output = out), P(x = ctx.attrs.v + "(" + deps + ")")]
    \\
    \\u = anon_rule(impl = _u_impl, attrs = {
    \\    "v": attrs.string(),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "src": attrs.option(attrs.source(), default = None),
    \\    "tool": attrs.option(attrs.dep(), default = None),
    \\    "bad": attrs.bool(default = False),
    \\}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
    \\def _r_impl(ctx):
    \\    kw = {"v": ctx.attrs.v, "src": ctx.attrs.src, "tool": ctx.attrs.tool, "bad": ctx.attrs.bad}
    \\    if ctx.attrs.unit != "":
    \\        kw["name"] = ctx.attrs.unit
    \\    if ctx.attrs.chain == "dep":
    \\        kw["deps"] = [ctx.actions.anon_target(u, {"v": "dep"})]
    \\    if ctx.attrs.chain == "promise":
    \\        kw["src"] = ctx.actions.anon_target(u, {"v": "dep"}).artifact("out")
    \\    x = ctx.actions.anon_target(u, kw)
    \\    if ctx.attrs.twice:
    \\        kw["name"] = "//:twin"
    \\        ctx.actions.anon_target(u, kw)
    \\    return x.promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    \\
    \\r = rule(impl = _r_impl, attrs = {
    \\    "v": attrs.string(),
    \\    "unit": attrs.string(default = ""),
    \\    "chain": attrs.string(default = ""),
    \\    "twice": attrs.bool(default = False),
    \\    "bad": attrs.bool(default = False),
    \\    "src": attrs.option(attrs.source(), default = None),
    \\    "tool": attrs.option(attrs.dep(), default = None),
    \\})
    \\
    \\def _tool_impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\tool = rule(impl = _tool_impl, attrs = {})
    \\
;

var no_ctx: u8 = 0;

/// Where the tests' artifacts are: a source below its cell's directory (the cell `root` at the project's root), an output at its path
/// below the project's root.
const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

pub const options: actions.Options = .{ .resolver = resolver, .project_root = "/project" };

/// A repository in memory: RULES.toml, the prelude, the platforms, `defs.bzl` and the package `RULES` (`build`) with `more` files. Its
/// targets are configured for `//cfg:linux`. It does not move once `init` made it.
pub const Repo = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,

    pub fn init(r: *Repo, a: Allocator, build: []const u8, more: []const [2][]const u8) !void {
        r.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try r.mem.addFile("RULES.toml", rules_src);
        try r.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try r.mem.addFile("cfg/RULES", cfg_build);
        try r.mem.addFile("defs.bzl", defs_bzl);
        try r.mem.addFile("RULES", try std.mem.concat(a, u8, &.{ "load(\":defs.bzl\", \"r\", \"tool\")\n", build }));
        for (more) |x| try r.mem.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        r.graph = config.Graph.init(a, .{ .gpa = a, .rules = r.rules, .resolver = r.resolver, .repository = r.mem.tree(), .natives = try anon.natives(a) });
        r.targets = config.configured.Targets.init(&r.graph);
        const l = try r.resolver.label(a, "//cfg:linux", .absolute, .{ .cell = "root" }, &lf);
        r.cfg.* = try config.platform.configurationOf(&r.graph, l);
    }

    pub fn deinit(r: *Repo) void {
        r.graph.deinit();
    }

    /// The target `text`, configured for `//cfg:linux`.
    pub fn node(r: *Repo, text: []const u8) !*const config.configured.Node {
        var lf: labels.Failure = .{};
        const n = try r.graph.node(try r.resolver.label(r.a, text, .absolute, .{ .cell = "root" }, &lf));
        return (try r.targets.requested(n, r.cfg, .named)).?;
    }
};

/// The digest a dependency's providers were read from, by its target's name (`tool`), as the job of a test has it.
pub const DepDigest = struct { name: []const u8, digest: key.Digest };

/// What every job of a test shares: the store, the namespace each job reads and writes, the table of providers by the digest of their
/// blob, the digests of the dependencies' records, and the configuration keys' digest.
pub const World = struct {
    a: Allocator,
    mem: kit.MemStore,
    namespace: store.records.Namespace = .shared,
    table: std.ArrayList(Kept) = .empty,
    deps: []const DepDigest = &.{},
    config_keys: key.Digest = [_]u8{6} ** 32,
    /// Set: every read of `World.read` fails with `error.Unreadable`.
    unreadable: bool = false,
    /// Set: the store answers a whole read of a blob as missing, though it still answers a read of its last byte (`objectStore`).
    forget_blobs: bool = false,

    pub const Kept = struct { blob: key.Digest, collection: *const analysis.Collection };

    pub fn init(a: Allocator) World {
        return .{ .a = a, .mem = .{ .a = a } };
    }

    /// The providers a job reads back: those kept under the digest of `bytes`.
    pub fn providers(w: *World) anon_results.Providers {
        return .{ .ctx = w, .read = read };
    }

    fn read(ctx: *anyopaque, _: *eval.interp.Eval, bytes: []const u8) anyerror!*const analysis.Collection {
        const w: *World = @ptrCast(@alignCast(ctx));
        if (w.unreadable) return error.Unreadable;
        const d = kit.sha(bytes);
        for (w.table.items) |k| if (std.mem.eql(u8, &k.blob, &d)) return k.collection;
        return error.NotKept;
    }

    /// The store of the jobs: `mem`, but with `forget_blobs` a blob whose last byte it gives is missing when read whole, as a store that
    /// lost it between the two reads would answer.
    pub fn objectStore(w: *World) graph.ObjectStore {
        return .{ .ctx = w, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn inner(ctx: *anyopaque) graph.ObjectStore {
        const w: *World = @ptrCast(@alignCast(ctx));
        return w.mem.store();
    }

    fn get(ctx: *anyopaque, gpa: Allocator, k: []const u8) anyerror![]u8 {
        const w: *World = @ptrCast(@alignCast(ctx));
        if (w.forget_blobs and std.mem.startsWith(u8, k, "cas/l/")) return error.NotFound;
        return inner(ctx).get(gpa, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        return inner(ctx).get_range(k, offset, buf);
    }

    fn putCreateOnly(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        return inner(ctx).put_create_only(k, bytes);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return inner(ctx).put_replace(k, bytes, tag);
    }

    fn depResults(w: *World) key.anon_key.DepResults {
        return .{ .ctx = w, .get = depGet };
    }

    fn depGet(ctx: *anyopaque, l: labels.ConfiguredLabel) ?key.Digest {
        const w: *World = @ptrCast(@alignCast(ctx));
        for (w.deps) |d| if (std.mem.eql(u8, d.name, l.label.name)) return d.digest;
        return null;
    }

    /// The analysis of `text` in `repo` as one job, in `a`: its dependencies analysed first (not jobs of the store), then the target
    /// with its own anon cache whose `results` find in this world's store, under the key context `context` (the repository's when null).
    pub fn job(w: *World, a: Allocator, repo: *Repo, text: []const u8, context: ?key.Context, failure: *analysis.Failure) !Job {
        const n = try repo.node(text);
        var deps: std.ArrayList(Dep) = .empty;
        for (n.deps) |d| try deps.append(a, .{ .node = d, .collection = try analyse(a, d, &.{}, null, failure) });
        const cache = try a.create(anon.Cache);
        cache.* = .{ .options = options, .storable_kinds = tset.storable_kinds };
        const results = try a.create(anon_results.AnonResults);
        results.* = .{
            .store = w.objectStore(),
            .namespace = w.namespace,
            .context = context orelse .{ .tree = repo.mem.tree(), .resolver = repo.resolver, .config_keys = w.config_keys, .engine = "engine 1" },
            .cache = cache,
            .deps = w.depResults(),
            .providers = w.providers(),
        };
        cache.results = results.results();
        const x = try a.create(*actions.Actions);
        const c = try analyse(a, n, deps.items, .{ .cache = cache, .x = x }, failure);
        return .{ .world = w, .cache = cache, .results = results, .collection = c, .actions = x.* };
    }
};

pub const Dep = struct { node: *const config.configured.Node, collection: *const analysis.Collection };

const WithCache = struct { cache: *anon.Cache, x: **actions.Actions };

/// The analysis of `n` with the providers of `deps`; with `with`, over that anon cache, its actions given back.
fn analyse(a: Allocator, n: *const config.configured.Node, deps: []const Dep, with: ?WithCache, failure: *analysis.Failure) !*const analysis.Collection {
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    const x = try actions.Actions.make(a, o, options);
    const cache = if (with) |y| y.cache else c: {
        const c = try a.create(anon.Cache);
        c.* = .{ .options = options, .storable_kinds = tset.storable_kinds };
        break :c c;
    };
    if (with) |y| y.x.* = x;
    const exec: labels.Configuration = if (n.execution) |e| e.configuration.name() else .{ .name = "<unspecified>" };
    const r = try anon.Registry.make(a, cache, try tset.actions(a, try n.label.text(a), x.value()), exec);
    const held = try a.create(Held);
    held.* = .{ .deps = deps };
    return analysis.run(a, .{
        .node = n,
        .deps = .{ .ctx = held, .get = Held.get },
        .actions = r.value(),
        .outputs = o,
        .finish = try r.finishHook(a, x.finishHook(), x),
        .promises = r.promisesHook(),
        .storable_kinds = tset.storable_kinds,
    }, failure);
}

const Held = struct {
    deps: []const Dep,

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const h: *Held = @ptrCast(@alignCast(ctx));
        for (h.deps) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }
};

/// One job: its anon cache, its results, the providers its target gave and its actions.
pub const Job = struct {
    world: *World,
    cache: *anon.Cache,
    results: *anon_results.AnonResults,
    collection: *const analysis.Collection,
    actions: *actions.Actions,

    /// The `out` of the `OutInfo` the target gave.
    pub fn out(j: Job) []const u8 {
        for (j.collection.providers) |p| {
            if (std.mem.eql(u8, p.provider.name orelse "", "OutInfo")) return p.values[0].string;
        }
        return "-";
    }

    /// Builds each anon target the job analysed, in the order its analysis ended: each of its actions run by the executor (each a
    /// write, which reads no input), then its result stored (`put`); the providers it stored kept in the world's table. Gives what each
    /// `put` gave.
    pub fn build(j: Job, a: Allocator) ![]const anon_results.Stored {
        var out_list: std.ArrayList(anon_results.Stored) = .empty;
        for (j.cache.analysed.items) |e| try out_list.append(a, try j.buildOne(a, e));
        return out_list.items;
    }

    /// Builds the anon target `e` of the job and stores its result (`build`).
    pub fn buildOne(j: Job, a: Allocator, e: *anon.Entry) !anon_results.Stored {
        var outputs: std.ArrayList(anon_results.Output) = .empty;
        var keys: std.ArrayList(key.Digest) = .empty;
        var sandbox: kit.Fake = .{ .behave = kit.echo };
        for (e.actions.?.records) |rec| {
            var ef: executor.Failure = .{};
            switch (try executor.execute(a, .{ .record = rec, .inputs = &.{} }, j.world.objectStore(), j.world.namespace, sandbox.sandbox(), .{}, &ef)) {
                .ran => |x| {
                    try outputs.appendSlice(a, x.outputs);
                    try keys.append(a, x.key.digest);
                },
                .hit => |x| {
                    try outputs.appendSlice(a, x.outputs);
                    try keys.append(a, x.key.digest);
                },
                .failed => return error.ActionFailed,
            }
        }
        var failure: anon_results.Failure = .{};
        const s = try j.results.put(a, e, outputs.items, keys.items, &failure);
        try j.world.table.append(j.world.a, .{ .blob = s.providers.sha256, .collection = e.collection.? });
        return s;
    }
};

/// Runs `f(ctx, a, refused)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each
/// allocation that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A
/// run that hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass.
pub fn sweepRuns(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        kit.saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(ctx, r.allocator(), false);
        if (r.failed) return error.OutOfMemory;
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        kit.saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        f(ctx, r.allocator(), true) catch |e| {
            if (!r.refused) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        try t.expect(r.refused);
    }
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}
