//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules, the platforms of
//! `cfg/RULES` and the files a test gives) whose packages are evaluated with the module's natives (`Fixture`), each target analysed
//! after its dependencies, their providers kept in a table (`DepProviders`); what one analysis gives as text (`outcome`); and each run
//! again with allocations refused, one call stack at a time (`sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis.zig");
const t = std.testing;

/// RULES.toml: the prelude, the cells `root` and `other`, and `//cfg:exec` the one execution platform.
pub const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// The configuration rules, as Buck2's nano prelude declares them (engine/config's kit has the same).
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

/// Two platforms: `//cfg:linux`, the configuration every test analyses for, and `//cfg:exec`, the execution platform.
pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// A repository in memory: RULES.toml, the prelude, `cfg/RULES` and `files`.
pub const Repo = struct {
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,

    pub fn init(a: Allocator, files: []const [2][]const u8) !Repo {
        var r: Repo = .{ .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver) };
        try r.mem.addFile("RULES.toml", rules_src);
        try r.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try r.mem.addFile("cfg/RULES", cfg_build);
        for (files) |f| try r.mem.addFile(f[0], f[1]);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        return r;
    }

    /// The label `text` (absolute, in the root cell).
    pub fn label(r: *Repo, a: Allocator, text: []const u8) !labels.Label {
        var lf: labels.Failure = .{};
        return r.resolver.label(a, text, .absolute, .{ .cell = "root" }, &lf);
    }
};

/// A graph over a repository, evaluated with the module's natives, its targets configured for `//cfg:linux`, and the providers of each
/// target analysed so far. It does not move once `init` made it: its targets point at its graph.
pub const Fixture = struct {
    a: Allocator,
    repo: Repo,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    /// The configuration of `//cfg:exec`.
    exec: *config.Configuration,
    done: std.ArrayList(Done) = .empty,
    /// The implementations run, one count for each analysis.
    runs: usize = 0,
    /// Each label the table was asked for, in order (kept in `a`, so a lookup can run out of memory as the store's can).
    asked: std.ArrayList(labels.ConfiguredLabel) = .empty,
    failure: analysis.Failure = .{},

    const Done = struct { node: *const config.configured.Node, collection: *const analysis.Collection };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        f.* = .{ .a = a, .repo = try Repo.init(a, files), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration), .exec = try a.create(config.Configuration) };
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.repo.rules, .resolver = f.repo.resolver, .repository = f.repo.mem.tree(), .natives = try natives(a) });
        errdefer f.graph.deinit();
        f.targets = config.configured.Targets.init(&f.graph);
        f.cfg.* = try config.platform.configurationOf(&f.graph, try f.repo.label(a, "//cfg:linux"));
        f.exec.* = try config.platform.configurationOf(&f.graph, try f.repo.label(a, "//cfg:exec"));
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    /// The target `text` configured for `//cfg:linux`.
    pub fn node(f: *Fixture, text: []const u8) !*const config.configured.Node {
        const n = try f.graph.node(try f.repo.label(f.a, text));
        return (try f.targets.requested(n, f.cfg, .named)).?;
    }

    /// The providers of the target `text`, analysed after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !*const analysis.Collection {
        return f.analyseNode(try f.node(text), true);
    }

    /// The providers of the target `text`, analysed alone: the providers of a dependency not analysed before are not in the table.
    pub fn analyseAlone(f: *Fixture, text: []const u8) !*const analysis.Collection {
        return f.analyseNode(try f.node(text), false);
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node, deps_first: bool) !*const analysis.Collection {
        for (f.done.items) |d| {
            if (d.node == n) return d.collection;
        }
        if (deps_first) {
            for (n.deps) |d| _ = try f.analyseNode(d, true);
        }
        f.runs += 1;
        const c = try analysis.run(f.a, .{ .node = n, .deps = f.depProviders(), .storable_kinds = &.{&artifact_kind} }, &f.failure);
        try f.done.append(f.a, .{ .node = n, .collection = c });
        return c;
    }

    /// The table of the providers analysed so far, by configured label (a sub-target's label is none of them).
    pub fn depProviders(f: *Fixture) analysis.DepProviders {
        return .{ .ctx = f, .get = get };
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        try f.asked.append(f.a, l);
        for (f.done.items) |d| {
            if (sameConfigured(d.node.label, l)) return d.collection;
        }
        return null;
    }

    /// `x` and `y` are one configured label (sub-target and execution configuration included).
    fn sameConfigured(x: labels.ConfiguredLabel, y: labels.ConfiguredLabel) bool {
        if (!x.label.eql(y.label) or !sameConfiguration(x.cfg, y.cfg)) return false;
        if (x.exec == null or y.exec == null) return x.exec == null and y.exec == null;
        return sameConfiguration(x.exec.?, y.exec.?);
    }

    fn sameConfiguration(x: labels.Configuration, y: labels.Configuration) bool {
        return std.mem.eql(u8, x.name, y.name) and std.mem.eql(u8, x.hash orelse "", y.hash orelse "");
    }

    /// The value the module of the rule of the target `text` exports as `name` (a function of the test's .bzl a test calls).
    pub fn symbol(f: *Fixture, text: []const u8, name: []const u8) !eval.value.Value {
        return (try f.node(text)).node.rule.module.symbol(name).exported;
    }

    /// `callee(args...)` in the session of the rule of the target `text`, made in `f.a`; a failure is `error.Starlark`, its message
    /// in `f.failure`.
    pub fn call(f: *Fixture, text: []const u8, callee: eval.value.Value, args: []const eval.value.Value) !eval.value.Value {
        const r = (try f.node(text)).node.rule;
        return r.host.session.call(@constCast(r.module), f.a, callee, .{ .positional = args }) catch |e| {
            if (e == error.Starlark) f.failure = .{ .message = r.host.session.failure().message };
            return e;
        };
    }

    /// `text` with the configuration of `//cfg:linux` written `{L}`, that of `//cfg:exec` `{E}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        const l = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        return std.mem.replaceOwned(u8, f.a, l, try f.exec.text(f.a), "{E}");
    }
};

/// The module's natives and `test_artifact(path)`, which makes a value of type `Artifact` written `<source path>` (the artifacts are
/// made by the modules after this one; the module knows one by its type).
pub fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try analysis.natives(a);
    const globals = try a.alloc(eval.value.Named, n.globals.len + 1);
    @memcpy(globals[0..n.globals.len], n.globals);
    globals[n.globals.len] = .{ .name = "test_artifact", .value = .{ .builtin = &test_artifact } };
    std.mem.sort(eval.value.Named, globals, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals;
    return n;
}

const test_artifact: eval.value.Builtin = .{ .name = "test_artifact", .call = makeArtifact };

/// The kind of what `test_artifact` makes: its path, written `<source path>`.
pub const artifact_kind: eval.value.HostKind = .{ .name = "Artifact", .repr = writeArtifact };

/// What `test_artifact` makes.
pub const Artifact = struct { path: []const u8 };

fn makeArtifact(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_artifact", 1, 1);
    const path = try ev.arena.create(Artifact);
    path.* = .{ .path = args.positional[0].string };
    return .{ .host = .{ .kind = &artifact_kind, .ptr = path } };
}

fn writeArtifact(ptr: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    const artifact: *const Artifact = @ptrCast(@alignCast(ptr));
    try w.print("<source {s}>", .{artifact.path});
}

/// Expects `v` written to a writer of every length short of its text to fail with `error.WriteFailed`, and to a writer of its
/// text's length to give the text: each write of each writer in it fails once.
pub fn expectWritten(v: eval.value.Value) !void {
    var full: std.Io.Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    try eval.value.writeRepr(&full.writer, v, 0);
    const text = full.written();
    const buf = try t.allocator.alloc(u8, text.len);
    defer t.allocator.free(buf);
    for (0..text.len) |k| {
        var w: std.Io.Writer = .fixed(buf[0..k]);
        try t.expectError(error.WriteFailed, eval.value.writeRepr(&w, v, 0));
    }
    var w: std.Io.Writer = .fixed(buf);
    try eval.value.writeRepr(&w, v, 0);
    try t.expectEqualStrings(text, w.buffered());
}

/// `v` as `repr` writes it.
pub fn repr(a: Allocator, v: eval.value.Value) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try eval.value.writeRepr(&out.writer, v, 0);
    return out.written();
}

/// What analysing `target` over `files` gives, as text: `storable <true|false>: <repr of the collection>`, or `error: <message>` (the
/// analysis's, or the graph's refusal), with the configurations written `{L}` and `{E}` (`plain`). Everything is allocated from `a`.
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: Fixture = undefined;
    // A refusal of the graph as it reads the platform is a package evaluation that ran out of memory (only a run with allocations
    // refused gets one).
    f.init(a, files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const c = f.analyse(target) catch |e| switch (e) {
        error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
        error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{f.graph.message}),
        else => return e,
    };
    return f.plain(try std.fmt.allocPrint(a, "storable {}: {s}", .{ c.storable, try repr(a, c.toValue()) }));
}

/// Expects `outcome` over `files` for `target` to be `want`; and, with allocations refused (`sweepRuns`), to fail with
/// `error.OutOfMemory` or to give an error (a package whose evaluation ran out of memory is refused) or `want`.
pub fn expectOutcome(files: []const [2][]const u8, target: []const u8, want: []const u8) !void {
    const Run = struct {
        files: []const [2][]const u8,
        target: []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try outcome(a, r.files, r.target);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = files, .target = target, .want = want }, Run.run);
}

/// Expects the analysis of `target` to fail with exactly `message` (`expectOutcome`).
pub fn expectRefused(files: []const [2][]const u8, target: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectOutcome(files, target, try std.mem.concat(arena.allocator(), u8, &.{ "error: ", message }));
}

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). Every resize
/// is refused, so a growing buffer allocates anew and that allocation is counted. A run that hits a refused allocation must fail with
/// `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or pass; any other error fails the test.
pub fn sweep(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    const Run = struct {
        ctx: @TypeOf(ctx),
        fn run(r: @This(), a: Allocator, _: bool) !void {
            return f(r.ctx, a);
        }
    };
    try sweepRuns(Run{ .ctx = ctx }, Run.run);
}

/// `sweep`, with `f` also told whether an allocation was refused in its run (`refused`), for a result it checks only when none was.
pub fn sweepRuns(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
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
    /// The record of a call stack could not be kept.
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
