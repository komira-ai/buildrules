//! What the tests of the module share: a repository in memory whose packages are evaluated with the module's natives and `count()`, its
//! targets configured for `//cfg:linux` and each analysed with `analyze` after its dependencies, their providers given back from a
//! table, a transition a target defines read from that target's analysis (`Fixture`, transitions.zig's `Host`); a result as text (`Fixture.shown`, `outcome`); and each run again with allocations refused, one call stack at a time
//! (`sweepRuns`), as the other modules' kits do.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const analyze = @import("analyze.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const t = std.testing;

/// RULES.toml: the prelude, the cell `root`, `//cfg:exec` the one execution platform, and three config keys: `jobs` (4), `level` (1) and
/// `mode` (`"opt"`).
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
    \\jobs = { type = "int", default = 4, doc = "jobs" }
    \\level = { type = "int", default = 1, doc = "level" }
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

/// What a fixture changes of the analyses it runs.
pub const Options = struct {
    /// Pairs `[dependency, stand-in]` of target labels: the providers given for the dependency are those of the stand-in, analysed in
    /// its place; the dependency itself is never analysed.
    stand_ins: []const [2][]const u8 = &.{},
    /// Target labels whose providers are not given: `DepProviders` has none for them, and they are never analysed.
    withheld: []const []const u8 = &.{},
    /// A platform: when set, the target is analysed as the forward node that stands for it in this platform's configuration, as
    /// engine/config makes one for a rule's incoming transition (its values and its one dependency the target for `//cfg:linux`).
    forward_from: ?[]const u8 = null,
    limits: analyze.Limits = .{},
    /// What evaluates the queries of each target analysed (`Inputs.queries`); null: none is given.
    queries: ?analysis.context.Queries = null,
};

/// A graph over a repository in memory, evaluated with the module's natives and `count()`, which counts its calls in `calls`; its
/// targets configured for `//cfg:linux`, each analysed once. It does not move once `init` made it.
pub const Fixture = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    options: Options,
    calls: u32 = 0,
    done: std.ArrayList(Done) = .empty,
    /// Pairs `[dependency, configured label of its stand-in]` of the stand-ins analysed.
    subs: std.ArrayList([2][]const u8) = .empty,
    failure: analyze.Failure = .{},
    /// The configuration of `Options.forward_from`, once `top` made the forward node.
    from: ?*const config.Configuration = null,

    pub const Done = struct { label: []const u8, result: analyze.Result, digest: [32]u8 };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8, options: Options) !void {
        f.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration), .options = options };
        try f.mem.addFile("RULES.toml", rules_src);
        try f.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try f.mem.addFile("cfg/RULES", cfg_build);
        for (files) |x| try f.mem.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.mem.tree(), .natives = try f.natives() });
        errdefer f.graph.deinit();
        f.targets = config.configured.Targets.init(&f.graph);
        f.targets.transition_targets = analyze.transitions.Host(Fixture, "graph", "failure", analyseTransition).targets(f);
        f.cfg.* = try config.platform.configurationOf(&f.graph, try f.label("//cfg:linux"));
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    fn natives(f: *Fixture) !@import("rule").package.Natives {
        var n = try analyze.natives(f.a);
        const globals = try f.a.alloc(eval.value.Named, n.globals.len + 1);
        @memcpy(globals[0..n.globals.len], n.globals);
        globals[n.globals.len] = .{ .name = "count", .value = .{ .host = .{ .kind = &count_kind, .ptr = &f.calls } } };
        std.mem.sort(eval.value.Named, globals, {}, struct {
            fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
                return std.mem.lessThan(u8, x.name, y.name);
            }
        }.less);
        n.globals = globals;
        return n;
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

    /// The target `text` as `outcome` analyses it: its configured node (`node`), or the forward node `Options.forward_from` names.
    pub fn top(f: *Fixture, text: []const u8) !*const config.configured.Node {
        const n = try f.node(text);
        const from = f.options.forward_from orelse return n;
        const cfg = try f.a.create(config.Configuration);
        cfg.* = try config.platform.configurationOf(&f.graph, try f.label(from));
        f.from = cfg;
        const deps = try f.a.alloc(*const config.configured.Node, 1);
        deps[0] = n;
        const fwd = try f.a.create(config.configured.Node);
        fwd.* = .{ .label = config.data.configured(n.label.label, cfg), .node = n.node, .values = n.values, .execution = null, .deps = deps, .forward = n };
        return fwd;
    }

    /// The result of `top(text)`, analysed as `analyseNode` does.
    pub fn analyseTop(f: *Fixture, text: []const u8) anyerror!analyze.Result {
        return f.analyseNode(try f.top(text));
    }

    /// The result of the target `text`, analysed after each of its dependencies (each once; a stand-in in the place of its dependency, a
    /// withheld one not at all).
    pub fn analyse(f: *Fixture, text: []const u8) !analyze.Result {
        return f.analyseNode(try f.node(text));
    }

    /// `analyse` over a configured node. Its error set is named (`anyerror`), since it and `analyse` call each other and an inferred set
    /// cannot depend on itself.
    pub fn analyseNode(f: *Fixture, n: *const config.configured.Node) anyerror!analyze.Result {
        const key = try n.label.text(f.a);
        for (f.done.items) |d| if (std.mem.eql(u8, d.label, key)) return d.result;
        for (n.deps) |d| {
            const raw = try d.label.label.text(f.a);
            if (f.standIn(raw)) |s| {
                const r = try f.analyse(s);
                try f.subs.append(f.a, .{ raw, try r.label.text(f.a) });
                continue;
            }
            if (f.isWithheld(raw)) continue;
            _ = try f.analyseNode(d);
        }
        const r = try analyze.analyze(f.a, .{
            .node = n,
            .deps = .{ .ctx = f, .get = get },
            .actions = .{ .resolver = resolver, .project_root = "/project" },
            .limits = f.options.limits,
            .queries = f.options.queries,
        }, &f.failure);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(try r.bytes(f.a), &digest, .{});
        try f.done.append(f.a, .{ .label = key, .result = r, .digest = digest });
        return r;
    }

    /// `analyseNode` for a transition target (transitions.zig's `Host`): an error but running out of memory is the analysis's failure.
    fn analyseTransition(f: *Fixture, n: *const config.configured.Node) analyze.driver.Error!analyze.Result {
        return f.analyseNode(n) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.AnalysisFailed,
        };
    }

    fn standIn(f: *const Fixture, raw: []const u8) ?[]const u8 {
        for (f.options.stand_ins) |s| if (std.mem.eql(u8, s[0], raw)) return s[1];
        return null;
    }

    fn isWithheld(f: *const Fixture, raw: []const u8) bool {
        for (f.options.withheld) |w| if (std.mem.eql(u8, w, raw)) return true;
        return false;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?analyze.Stored {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        const raw = try l.label.text(f.a);
        if (f.isWithheld(raw)) return null;
        var key = try l.text(f.a);
        for (f.subs.items) |s| {
            if (std.mem.eql(u8, s[0], raw)) key = s[1];
        }
        for (f.done.items) |d| if (std.mem.eql(u8, d.label, key)) return .{ .collection = d.result.providers, .digest = d.digest };
        return null;
    }

    /// `text` with the output directory of each target analysed (`out/root/<package>/<name>__<hash>`) written `{<name>}`, and the
    /// configuration of `//cfg:linux` written `{L}`, and that of `Options.forward_from` written `{F}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        var s = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        if (f.from) |c| s = try std.mem.replaceOwned(u8, f.a, s, try c.text(f.a), "{F}");
        for (f.done.items) |d| {
            const dir = try analysis.out_path.output(f.a, d.result.label, "");
            s = try std.mem.replaceOwned(u8, f.a, s, dir, try std.fmt.allocPrint(f.a, "{{{s}}}", .{d.result.label.label.name}));
        }
        return s;
    }

    /// The bytes of `r` (`Result.bytes`), `plain`, each `action` line written `action <category> <identifier | -> -> [<output>, ...]`
    /// and each digest of a file `<digest>`.
    pub fn shown(f: *Fixture, r: analyze.Result) ![]const u8 {
        const bytes = try r.bytes(f.a);
        var out: std.Io.Writer.Allocating = .init(f.a);
        const w = &out.writer;
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        var i: usize = 0;
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "action ")) {
                const x = r.actions[i];
                i += 1;
                try w.print("action {s} {s} ->", .{ x.category, x.identifier orelse "-" });
                for (x.outputs) |o| try w.print(" {s}", .{o.path});
                try w.writeByte('\n');
            } else if (std.mem.startsWith(u8, line, "file ") and std.mem.lastIndexOfScalar(u8, line, ' ').? + 65 == line.len) {
                try w.print("{s}<digest>\n", .{line[0 .. line.len - 64]});
            } else if (line.len != 0) {
                try w.print("{s}\n", .{line});
            }
        }
        return f.plain(out.written());
    }
};

const count_kind: eval.value.HostKind = .{ .name = "count", .repr = writeCount, .call = callCount };

fn writeCount(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    return w.writeAll("<count>");
}

/// `count()`: counts one call, and gives None.
fn callCount(_: *Eval, ptr: *const anyopaque, _: eval.value.Args) Error!Value {
    const calls: *u32 = @ptrCast(@alignCast(@constCast(ptr)));
    calls.* += 1;
    return .none;
}

/// The text of analysing `target` over `files` (`Fixture.shown`) with its `file` lines left out; or the failure: `error: <message>`.
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8, options: Options) ![]const u8 {
    var f: Fixture = undefined;
    f.init(a, files, options) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const r = f.analyseTop(target) catch |e| switch (e) {
        error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
        error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{f.graph.message}),
        else => return e,
    };
    const all = try f.shown(r);
    var out: std.Io.Writer.Allocating = .init(a);
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or std.mem.startsWith(u8, line, "file ")) continue;
        try out.writer.print("{s}\n", .{line});
    }
    return out.written();
}

/// Expects `outcome` to be `want`; and, with allocations refused (`sweepRuns`), to fail with `error.OutOfMemory` or to give an error or
/// `want`.
pub fn expectOutcome(files: []const [2][]const u8, target: []const u8, options: Options, want: []const u8) !void {
    const Run = struct {
        files: []const [2][]const u8,
        target: []const u8,
        options: Options,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try outcome(a, r.files, r.target, r.options);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = files, .target = target, .options = options, .want = want }, Run.run);
}

/// The files of a package at the root: `defs.bzl` holding `bzl`, and `RULES`, which loads `r` from it and declares `build`.
pub fn pkg(comptime bzl: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "defs.bzl", bzl }, .{ "RULES", "load(\":defs.bzl\", \"r\")\n" ++ build } };
}

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A run that
/// hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass. `f` is told whether an allocation was
/// refused in its run.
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
