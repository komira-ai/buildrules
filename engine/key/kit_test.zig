//! What the tests of the module share: a repository whose packages are evaluated with engine/analyze's natives, its targets configured
//! for `//cfg:linux` and each keyed after its dependencies (`Fixture`): predicted (no analysis; each dependency contributes its key) or
//! final (each target analysed, each dependency contributing the digest of its result); the repository in memory or written to a
//! directory (`files`, `writeFiles`); a tree that fails one call (`FaultTree`); and each run again with allocations refused, one call
//! stack at a time (`sweepRuns`), as the other modules' kits do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const analysis = @import("analysis");
const analyze = @import("analyze");
const key = @import("key.zig");
const t = std.testing;

/// RULES.toml: the prelude, the cell `root` and the cell `sub` below it (at `sub/`), `//cfg:exec` the one execution platform, and two config keys: `jobs` (4) and `mode`
/// (`"opt"`).
pub const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\sub = "sub"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
    \\[config]
    \\jobs = { type = "int", default = 4, doc = "jobs" }
    \\mode = { type = "string", default = "opt", doc = "mode" }
    \\
;

/// The configuration rules, as Buck2's nano prelude declares them.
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

/// Two platforms: `//cfg:linux`, the configuration every test keys for, and `//cfg:exec`, the execution platform.
pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// The rules every repository of the tests has: `RULES.toml` (`rules`), the prelude and the platforms, then `more`.
pub fn files(comptime rules: []const u8, comptime more: []const [2][]const u8) [3 + more.len][2][]const u8 {
    return [_][2][]const u8{ .{ "RULES.toml", rules }, .{ "prelude/prelude.bzl", prelude_bzl }, .{ "cfg/RULES", cfg_build } } ++ more[0..more.len].*;
}

/// A tree in memory holding `fs`, made in `a`.
pub fn memTree(a: Allocator, fs: []const [2][]const u8) !*tree.MemTree {
    const m = try a.create(tree.MemTree);
    m.* = try tree.MemTree.init(a);
    for (fs) |x| try m.addFile(x[0], x[1]);
    return m;
}

/// Writes `fs` below `dir`, making the directories they are in.
pub fn writeFiles(dir: std.fs.Dir, fs: []const [2][]const u8) !void {
    for (fs) |x| {
        if (std.fs.path.dirname(x[0])) |d| try dir.makePath(d);
        try dir.writeFile(.{ .sub_path = x[0], .data = x[1] });
    }
}

var no_ctx: u8 = 0;

/// Where the tests' artifacts are: a source below its cell's directory (the cell `root` at the project's root), an output at its path
/// below the project's root.
pub const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

pub const Mode = enum { predicted, final };

/// The digest of a result the test gives in place of the digest of its bytes: what a dependency built again stored.
pub const Stored = struct { label: []const u8, digest: key.Digest };

pub const Options = struct {
    mode: Mode = .final,
    engine: []const u8 = "engine 1",
    /// The project's root, which the analysis renders an absolute path with.
    project_root: []const u8 = "/project",
    /// Results given by target label (`root//:x`) instead of the digest of their bytes.
    results: []const Stored = &.{},
    /// Target labels whose keys `DepKeys` does not give.
    withheld: []const []const u8 = &.{},
};

/// A graph over a tree, its targets configured for `//cfg:linux`, each keyed once, after its dependencies. It does not move once
/// `init` made it.
pub const Fixture = struct {
    a: Allocator,
    repository: tree.Tree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    options: Options,
    done: std.ArrayList(Done) = .empty,
    failure: analyze.Failure = .{},
    key_failure: key.Failure = .{},

    pub const Done = struct {
        /// The configured label and the label.
        label: []const u8,
        raw: []const u8,
        result: ?*const analyze.Result,
        /// The digest of its result: of its bytes, or the one `Options.results` gives.
        result_digest: ?key.Digest,
        gathered: key.Gathered,
    };

    /// A fixture over the tree `tr`, which holds RULES.toml.
    pub fn init(f: *Fixture, a: Allocator, tr: tree.Tree, options: Options) !void {
        f.* = .{ .a = a, .repository = tr, .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration), .options = options };
        var tf: tree.Failure = .{};
        var refusal: rules_toml.Refusal = .{};
        f.rules.* = try rules_toml.load(a, "RULES.toml", try tr.read(a, "RULES.toml", &tf), &refusal);
        var lf: labels.Failure = .{};
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = tr, .natives = try analyze.natives(a) });
        errdefer f.graph.deinit();
        f.targets = config.configured.Targets.init(&f.graph);
        f.cfg.* = try config.platform.configurationOf(&f.graph, try f.label("//cfg:linux"));
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    fn label(f: *Fixture, text: []const u8) !labels.Label {
        var lf: labels.Failure = .{};
        return f.resolver.label(f.a, text, .absolute, .{ .cell = "root" }, &lf);
    }

    /// The configured node of the target `text`, configured for `//cfg:linux`.
    pub fn node(f: *Fixture, text: []const u8) !*const config.configured.Node {
        const n = try f.graph.node(try f.label(text));
        return (try f.targets.requested(n, f.cfg, .named)).?;
    }

    /// What the key reads: the fixture's tree and resolver, the digest of its RULES.toml's config keys, and the engine's version.
    pub fn context(f: *const Fixture) key.Context {
        return .{ .tree = f.repository, .resolver = f.resolver, .config_keys = rules_toml.configKeysDigest(f.rules), .engine = f.options.engine };
    }

    /// The key of the target `text`, made after its dependencies'.
    pub fn keyOf(f: *Fixture, text: []const u8) !key.Gathered {
        return (try f.doneOf(try f.node(text))).gathered;
    }

    /// The digest of the key of `text`.
    pub fn digestOf(f: *Fixture, text: []const u8) !key.Digest {
        return (try f.keyOf(text)).key.digest;
    }

    /// The target `n` keyed (and analysed, in the mode `final`) after each of its dependencies, once each. Its error set is named, since
    /// it calls itself.
    pub fn doneOf(f: *Fixture, n: *const config.configured.Node) anyerror!Done {
        const text = try n.label.text(f.a);
        for (f.done.items) |d| if (std.mem.eql(u8, d.label, text)) return d;
        for (n.deps) |d| _ = try f.doneOf(d);
        const raw = try n.label.label.text(f.a);
        var result: ?*analyze.Result = null;
        var result_digest: ?key.Digest = null;
        if (f.options.mode == .final) {
            const r = try f.a.create(analyze.Result);
            r.* = try analyze.analyze(f.a, .{
                .node = n,
                .deps = .{ .ctx = f, .get = providersOf },
                .actions = .{ .resolver = resolver, .project_root = f.options.project_root },
            }, &f.failure);
            result = r;
            result_digest = f.given(raw) orelse try resultDigest(f.a, r);
        }
        const g = try key.of(f.a, f.context(), n, result, .{ .ctx = f, .get = keysOf }, &f.key_failure);
        const d: Done = .{ .label = text, .raw = raw, .result = result, .result_digest = result_digest, .gathered = g };
        try f.done.append(f.a, d);
        return d;
    }

    fn given(f: *const Fixture, raw: []const u8) ?key.Digest {
        for (f.options.results) |s| if (std.mem.eql(u8, s.label, raw)) return s.digest;
        return null;
    }

    fn find(f: *const Fixture, l: labels.ConfiguredLabel) !?Done {
        const text = try l.text(f.a);
        for (f.done.items) |d| if (std.mem.eql(u8, d.label, text)) return d;
        return null;
    }

    fn providersOf(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?analyze.Stored {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        const d = (try f.find(l)) orelse return null;
        return .{ .collection = d.result.?.providers, .digest = d.result_digest.? };
    }

    fn keysOf(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?key.DepKey {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        const raw = try l.label.text(f.a);
        for (f.options.withheld) |w| if (std.mem.eql(u8, w, raw)) return null;
        const d = (try f.find(l)) orelse return null;
        return .{ .key = d.gathered.key.digest, .result = d.result_digest };
    }
};

/// The digest of the result `r` as a store would keep it: its bytes (`Result.bytes`) without the lines of its validity set (`file`,
/// `module`, `toolchain`, `config`): the target, its providers, its actions and its dynamic steps.
pub fn resultDigest(a: Allocator, r: *const analyze.Result) ![32]u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var lines = std.mem.splitScalar(u8, try r.bytes(a), '\n');
    while (lines.next()) |line| {
        for ([_][]const u8{ "file ", "module ", "toolchain ", "config " }) |p| {
            if (std.mem.startsWith(u8, line, p)) break;
        } else {
            h.update(line);
            h.update("\n");
        }
    }
    return h.finalResult();
}

pub fn sha256(bytes: []const u8) key.Digest {
    var d: key.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

/// The digests of the keys of `targets` over the repository `fs` in memory, keyed with `options`.
pub fn digestsIn(a: Allocator, fs: []const [2][]const u8, targets: []const []const u8, options: Options) ![]const key.Digest {
    const m = try memTree(a, fs);
    var f: Fixture = undefined;
    try f.init(a, m.tree(), options);
    defer f.deinit();
    const out = try a.alloc(key.Digest, targets.len);
    for (targets, out) |x, *o| o.* = try f.digestOf(x);
    return out;
}

/// `fs` with the file at `path` holding `bytes` instead, made in `a`.
pub fn edited(a: Allocator, fs: []const [2][]const u8, path: []const u8, bytes: []const u8) ![]const [2][]const u8 {
    const out = try a.dupe([2][]const u8, fs);
    for (out) |*x| {
        if (std.mem.eql(u8, x[0], path)) x[1] = bytes;
    }
    return out;
}

/// A tree that answers as `inner` does, but fails the call `op` of `path` with the class `class`.
pub const FaultTree = struct {
    inner: tree.Tree,
    op: tree.Recording.Op,
    path: []const u8,
    class: tree.Class = .unreadable,

    pub fn view(self: *FaultTree) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn hit(self: *FaultTree, op: tree.Recording.Op, path: []const u8, a: Allocator, failure: *tree.Failure) tree.Error!void {
        if (op == self.op and std.mem.eql(u8, path, self.path)) return tree.fail(a, failure, self.class, path, &.{"refused by the test"});
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *FaultTree = @ptrCast(@alignCast(ptr));
        try self.hit(.read, path, a, failure);
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const self: *FaultTree = @ptrCast(@alignCast(ptr));
        try self.hit(.list, path, a, failure);
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *FaultTree = @ptrCast(@alignCast(ptr));
        try self.hit(.stat, path, a, failure);
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *FaultTree = @ptrCast(@alignCast(ptr));
        try self.hit(.digest, path, a, failure);
        return self.inner.digest(a, path, failure);
    }
};

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A run that
/// hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass. `f` is told whether an allocation was
/// refused in its run.
pub fn sweepRuns(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    return sweepShare(ctx, f, 1, 1);
}

/// `sweepRuns` over the `k`-th of `n` shares of those allocations, every `n`-th from the `k`-th on: `n` cases, one per share, refuse them all.
pub fn sweepShare(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void, k: usize, n: usize) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(ctx, r.allocator(), false);
        if (r.failed) return error.OutOfMemory;
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        if ((seen.count() - 1) % n != k - 1) continue;
        betweenRuns();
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

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under
/// zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
