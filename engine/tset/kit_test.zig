//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules, the platforms of
//! `cfg/RULES` and the files a test gives) whose packages are evaluated with the module's natives and the test globals below
//! (`Fixture`), each target analysed after its dependencies with a `ctx.actions` that has `tset` (tset.zig, `actions`) and the module's
//! storable kinds; what one analysis gives as text (`outcome`); and each run again with allocations refused, one call stack at a time
//! (`sweepRuns`), as engine/analysis's kit does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const tset = @import("tset.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const t = std.testing;

/// RULES.toml: the prelude, the cell `root`, and `//cfg:exec` the one execution platform.
const rules_src =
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

/// The configuration rules, as Buck2's nano prelude declares them.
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
    \\    "deps": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
    \\})
    \\
;

/// Two platforms: `//cfg:linux`, the configuration every test analyses for, and `//cfg:exec`, the execution platform.
const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// What `DefaultInfo()` is written as.
pub const default_info = "DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])";

/// A graph over a repository in memory, evaluated with the module's natives and the test globals, its targets configured for
/// `//cfg:linux`, and the providers of each target analysed so far. It does not move once `init` made it.
pub const Fixture = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    done: std.ArrayList(Done) = .empty,
    failure: analysis.Failure = .{},

    const Done = struct { node: *const config.configured.Node, collection: *const analysis.Collection };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        f.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try f.mem.addFile("RULES.toml", rules_src);
        try f.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try f.mem.addFile("cfg/RULES", cfg_build);
        for (files) |x| try f.mem.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.mem.tree(), .natives = try natives(a) });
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

    /// The providers of the target `text`, configured for `//cfg:linux` and analysed after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !*const analysis.Collection {
        const n = try f.graph.node(try f.label(text));
        return f.analyseNode((try f.targets.requested(n, f.cfg, .named)).?);
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node) !*const analysis.Collection {
        for (f.done.items) |d| {
            if (d.node == n) return d.collection;
        }
        for (n.deps) |d| _ = try f.analyseNode(d);
        const o = try f.a.create(analysis.Outputs);
        o.* = try analysis.Outputs.init(f.a, n.label);
        const in: analysis.Inputs = .{
            .node = n,
            .deps = .{ .ctx = f, .get = get },
            .outputs = o,
            .actions = try tset.actions(f.a, try n.label.text(f.a), try analysis.outputs.handle(f.a, o)),
            .storable_kinds = tset.storable_kinds,
        };
        const c = try analysis.run(f.a, in, &f.failure);
        try f.done.append(f.a, .{ .node = n, .collection = c });
        return c;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| {
            if (d.node.label.label.eql(l.label)) return d.collection;
        }
        return null;
    }

    /// `text` with the configuration of `//cfg:linux` written `{L}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        return std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
    }
};

/// The module's natives and the globals the tests call:
///
/// - `test_artifact(path)`, the source artifact of the file `path` of the root package, not read;
/// - `get_args(x)`, the argument list of the command line `x` (engine/analysis's render.zig), the source `p` at `p` and an output of
///   the target `t` at `out/t/<its declared path>`;
/// - `store_dag(sets)`, the graph a store keeps of the sets of the list `sets` (dag.zig): a list of `(value, [index of each child])`,
///   one per node, each after the nodes it refers to;
/// - `store_digests(sets)`, the digest of each node of that graph, in hex;
/// - `check_written(x)`, the repr of `x` once each writer shorter than it has refused it;
/// - `walk_json(content)`, the artifacts `write_json` of the JSON content `content` reads (engine/analysis's cmd_args.zig, `walkJson`).
pub fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try tset.natives(a);
    const added = [_]eval.value.Named{
        .{ .name = "check_written", .value = .{ .builtin = &b_check_written } },
        .{ .name = "get_args", .value = .{ .builtin = &b_get_args } },
        .{ .name = "store_dag", .value = .{ .builtin = &b_store_dag } },
        .{ .name = "store_digests", .value = .{ .builtin = &b_store_digests } },
        .{ .name = "test_artifact", .value = .{ .builtin = &b_test_artifact } },
        .{ .name = "walk_json", .value = .{ .builtin = &b_walk_json } },
    };
    const globals = try a.alloc(eval.value.Named, n.globals.len + added.len);
    @memcpy(globals[0..n.globals.len], n.globals);
    @memcpy(globals[n.globals.len..], &added);
    std.mem.sort(eval.value.Named, globals, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals;
    return n;
}

const b_check_written: eval.value.Builtin = .{ .name = "check_written", .call = checkWritten };
const b_test_artifact: eval.value.Builtin = .{ .name = "test_artifact", .call = testArtifact };
const b_walk_json: eval.value.Builtin = .{ .name = "walk_json", .call = walkJson };

fn walkJson(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "walk_json", 1, 1);
    var c: analysis.cmd_args.Collected = .{};
    try analysis.cmd_args.walkJson(ev, args.positional[0], &c);
    const l = try eval.ops.newList(ev, c.inputs.items.len);
    for (c.inputs.items) |m| l.items.appendAssumeCapacity(m.artifact.toValue());
    return .{ .list = l };
}

fn checkWritten(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "check_written", 1, 1);
    const v = args.positional[0];
    const text = try eval.value.toRepr(ev, v);
    const buf = try ev.arena.alloc(u8, text.len);
    for (0..text.len) |k| {
        var w: std.Io.Writer = .fixed(buf[0..k]);
        if (eval.value.writeRepr(&w, v, 0)) |_| return ev.fail("check_written: written in {} bytes", &.{.{ .u = k }}) else |_| {}
    }
    return .{ .string = text };
}
const b_get_args: eval.value.Builtin = .{ .name = "get_args", .call = getArgs };
const b_store_dag: eval.value.Builtin = .{ .name = "store_dag", .call = storeDag };
const b_store_digests: eval.value.Builtin = .{ .name = "store_digests", .call = storeDigests };

fn testArtifact(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "test_artifact", 1, 1);
    return analysis.artifact.source(ev.arena, .{ .package = .{ .cell = "root", .path = "" }, .path = args.positional[0].string });
}

const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };
var no_ctx: u8 = 0;

fn cellPath(_: *anyopaque, _: []const u8) []const u8 {
    return "";
}

fn artifactPath(_: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| a.dupe(u8, s.path),
        .output => std.mem.concat(a, u8, &.{ "out/", x.output().?.owner.label.label.name, "/", x.full }),
    };
}

fn getArgs(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "get_args", 1, 1);
    const argv = (try analysis.render.render(ev, args.positional[0], &.{}, resolver)).argv;
    const l = try eval.ops.newList(ev, argv.len);
    for (argv) |x| l.items.appendAssumeCapacity(.{ .string = x });
    return .{ .list = l };
}

/// The graph of the sets of the list given.
fn dagOf(ev: *Eval, args: eval.value.Args, name: []const u8) Error![]const tset.dag.Entry {
    try args.count(ev, name, 1, 1);
    const xs = args.positional[0].list.items.items;
    const roots = try ev.arena.alloc(*const tset.Set, xs.len);
    for (xs, roots) |x, *r| r.* = tset.Set.fromValue(x).?;
    return tset.dag.of(ev.arena, roots);
}

fn storeDag(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    const entries = try dagOf(ev, args, "store_dag");
    const l = try eval.ops.newList(ev, entries.len);
    for (entries) |e| {
        const children = try eval.ops.newList(ev, e.children.len);
        for (e.children) |c| children.items.appendAssumeCapacity(.{ .int = eval.int.fromI64(c) });
        l.items.appendAssumeCapacity(.{ .tuple = try ev.arena.dupe(Value, &.{ e.set.value orelse .none, .{ .list = children } }) });
    }
    return .{ .list = l };
}

fn storeDigests(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    const entries = try dagOf(ev, args, "store_digests");
    const l = try eval.ops.newList(ev, entries.len);
    for (entries) |e| l.items.appendAssumeCapacity(.{ .string = try std.fmt.allocPrint(ev.arena, "{x}", .{e.digest}) });
    return .{ .list = l };
}

/// `v` as `repr` writes it.
pub fn repr(a: Allocator, v: Value) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try eval.value.writeRepr(&out.writer, v, 0);
    return out.written();
}

/// What analysing `target` over `files` gives, as text: `storable <true|false>: <repr of the collection>`, or `error: <message>` (the
/// analysis's, or the graph's refusal), the configuration written `{L}`. Everything is allocated from `a`.
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: Fixture = undefined;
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

/// `pkg/defs.bzl` holding `defs` and the rule `t`, whose implementation runs `body` (lines indented by four spaces) and returns
/// `DefaultInfo()` and `OutInfo(out = <out>)`; `pkg/RULES` holding the target `//pkg:t`; and `pkg/sets.bzl`, which `defs` may load:
/// `FooSet = transitive_set()` and `by_set = {FooSet: 1}`.
pub fn pkgFiles(comptime defs: []const u8, comptime body: []const u8, comptime out: []const u8) [3][2][]const u8 {
    return .{
        .{ "pkg/sets.bzl", "FooSet = transitive_set()\nby_set = {FooSet: 1}\n" },
        .{ "pkg/defs.bzl", defs ++ "\nOutInfo = provider(fields = [\"out\"])\ndef _t(ctx):\n" ++ body ++ "    return [DefaultInfo(), OutInfo(out = " ++ out ++ ")]\nt = rule(impl = _t, attrs = {})\n" },
        .{ "pkg/RULES", "load(\"//pkg:defs.bzl\", \"t\")\nt(name = \"t\")\n" },
    };
}

/// Expects the analysis of `//pkg:t` of `pkgFiles(defs, body, out)` to be storable and to return `OutInfo(out = <want>)`.
pub fn expectOut(comptime defs: []const u8, comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    const fs = pkgFiles(defs, body, out);
    try expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

/// Expects the analysis of `//pkg:t` of `pkgFiles(defs, body, "None")` to fail with `message`.
pub fn expectFails(comptime defs: []const u8, comptime body: []const u8, comptime message: []const u8) !void {
    const fs = pkgFiles(defs, body, "None");
    try expectOutcome(&fs, "//pkg:t", "error: " ++ message);
}

/// Runs `f(ctx, a, refused)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each
/// allocation that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`).
/// Every resize is refused, so a growing buffer allocates anew and that allocation is counted. A run that hits a refused allocation
/// must fail with `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or pass; any other error fails the
/// test.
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
