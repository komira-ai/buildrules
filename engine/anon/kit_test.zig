//! What the tests of the module share: a repository in memory whose targets are analysed with engine/actions's `ctx.actions`, `tset`
//! and this module's methods, each target's analysis a job with its own `Cache` (`Fixture`), with engine/dynamic's methods too and its
//! steps given this module's (`Fixture.steps`); what an analysis gives as text (`outcome`), and with its steps run (`stepsOutcome`);
//! and each run again with allocations refused, one call stack at a time (`sweepRuns`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const dynamic = @import("dynamic");
const anon = @import("anon.zig");
const record = actions.record;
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

const options: actions.Options = .{ .resolver = resolver, .project_root = "/project" };

/// A graph over a repository in memory, evaluated with this module's natives; its targets configured for `//cfg:linux`, each analysed
/// as one job. It does not move once `init` made it.
pub const Fixture = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    done: std.ArrayList(Done) = .empty,
    /// The cache of each analysis begun, in order (one that failed too).
    caches: std.ArrayList(*anon.Cache) = .empty,
    failure: analysis.Failure = .{},
    /// Whether each analysis has engine/dynamic's methods, each step it registers this module's (`registry.stepActions`).
    steps: bool = false,
    /// The `results` each job's cache is given.
    results: ?anon.Results = null,

    pub const Done = struct {
        node: *const config.configured.Node,
        collection: *const analysis.Collection,
        actions: *actions.Actions,
        cache: *anon.Cache,
        /// The steps it registered, with `Fixture.steps`.
        pending: []const *dynamic.Pending = &.{},
    };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        return f.initWith(a, files, false);
    }

    /// `init`, with engine/dynamic's natives and methods when `steps` is true.
    pub fn initWith(f: *Fixture, a: Allocator, files: []const [2][]const u8, steps: bool) !void {
        return f.initRules(a, rules_src, files, steps);
    }

    /// `initWith`, the repository's RULES.toml `rules` (which declares the platforms of `rules_src`) instead of `rules_src`.
    pub fn initRules(f: *Fixture, a: Allocator, rules: []const u8, files: []const [2][]const u8, steps: bool) !void {
        f.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try f.mem.addFile("RULES.toml", rules);
        try f.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try f.mem.addFile("cfg/RULES", cfg_build);
        for (files) |x| try f.mem.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules.* = try rules_toml.load(a, "RULES.toml", rules, &refusal);
        var lf: labels.Failure = .{};
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.steps = steps;
        const natives = if (steps) try withDynamic(a) else try anon.natives(a);
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.mem.tree(), .natives = natives });
        errdefer f.graph.deinit();
        f.targets = config.configured.Targets.init(&f.graph);
        const l = try f.resolver.label(a, "//cfg:linux", .absolute, .{ .cell = "root" }, &lf);
        f.cfg.* = try config.platform.configurationOf(&f.graph, l);
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    /// The analysis of the target `text`, configured for `//cfg:linux`, after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !Done {
        var lf: labels.Failure = .{};
        const n = try f.graph.node(try f.resolver.label(f.a, text, .absolute, .{ .cell = "root" }, &lf));
        return f.analyseNode((try f.targets.requested(n, f.cfg, .named)).?);
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node) !Done {
        for (f.done.items) |d| if (d.node == n) return d;
        for (n.deps) |d| _ = try f.analyseNode(d);
        const o = try f.a.create(analysis.Outputs);
        o.* = try analysis.Outputs.init(f.a, n.label);
        const x = try actions.Actions.make(f.a, o, options);
        const cache = try f.a.create(anon.Cache);
        cache.* = .{ .options = options, .storable_kinds = tset.storable_kinds, .results = f.results };
        try f.caches.append(f.a, cache);
        const exec: labels.Configuration = if (n.execution) |e| e.configuration.name() else .{ .name = "<unspecified>" };
        const dr: ?*dynamic.Registry = if (f.steps) try dynamic.Registry.make(f.a, x, .{
            .storable_kinds = tset.storable_kinds,
            .step_actions = try anon.registry.stepActions(f.a, cache, exec),
        }) else null;
        const r = try anon.Registry.make(f.a, cache, try tset.actions(f.a, try n.label.text(f.a), x.value()), exec);
        const c = try analysis.run(f.a, .{
            .node = n,
            .deps = .{ .ctx = f, .get = get },
            .actions = r.value(),
            .outputs = o,
            .finish = try r.finishHook(f.a, if (dr) |y| y.finishHook() else x.finishHook(), x),
            .promises = r.promisesHook(),
            .context = if (dr) |y| &y.context else null,
            .storable_kinds = if (f.steps) @as([]const analysis.storable.Kind, &step_storable_kinds) else tset.storable_kinds,
        }, &f.failure);
        const d: Done = .{ .node = n, .collection = c, .actions = x, .cache = cache, .pending = if (dr) |y| y.pending else &.{} };
        try f.done.append(f.a, d);
        return d;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }

    /// `text` with the output directory of each target analysed (`out/root/<package>/<name>__<hash>`) written `{<name>}`, the digits of
    /// the anon target number `i` of a job's cache `{#<i>}`, the configuration of `//cfg:linux` `{L}` and that of `//cfg:exec` `{X}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        var s = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        for (f.caches.items) |cache| for (cache.entries.items, 0..) |e, i| {
            s = try std.mem.replaceOwned(u8, f.a, s, &e.digits, try std.fmt.allocPrint(f.a, "{{#{d}}}", .{i}));
        };
        for (f.done.items) |d| {
            const dir = try analysis.out_path.output(f.a, d.node.label, "");
            s = try std.mem.replaceOwned(u8, f.a, s, dir, try std.fmt.allocPrint(f.a, "{{{s}}}", .{d.node.label.label.name}));
            if (d.node.execution) |e| s = try std.mem.replaceOwned(u8, f.a, s, try e.configuration.name().text(f.a), "{X}");
        }
        return s;
    }
};

const step_storable_kinds = dynamic.storable_kinds ++ tset.storable_kinds.*;

/// This module's natives with engine/dynamic's (`dynamic_actions`, `dynattrs`), sorted by name, each once.
fn withDynamic(a: Allocator) !@import("rule").package.Natives {
    var n = try anon.natives(a);
    const d = try dynamic.natives(a);
    var globals: std.ArrayList(eval.value.Named) = .empty;
    try globals.appendSlice(a, n.globals);
    for (d.globals) |g| {
        for (n.globals) |h| {
            if (std.mem.eql(u8, g.name, h.name)) break;
        } else try globals.append(a, g);
    }
    std.mem.sort(eval.value.Named, globals.items, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals.items;
    return n;
}

/// The record `r` as text, one line: `<category> <identifier | -> [<input>, ...] -> [<output>, ...]: <payload>`, an input written
/// `src <cell>//<path>` or `out <path> (<owner>) #<action>`; the bytes of a write as a Zig string, a run's arguments as a list.
pub fn describe(a: Allocator, r: record.Record) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.print("{s} {s} [", .{ r.category, r.identifier orelse "-" });
    for (r.inputs, 0..) |in, i| {
        if (i != 0) try w.writeAll(", ");
        switch (in.base) {
            .source => |s| try w.print("src {s}//{s}", .{ s.cell, s.path }),
            .output => |o| try w.print("out {s} ({s}) #{d}", .{ o.path, o.owner, o.action }),
            .dynamic => |o| try w.print("out {s} dynamic {d}", .{ o.path, o.step }),
        }
    }
    try w.writeAll("] -> [");
    for (r.outputs, 0..) |o, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", o.path });
    try w.writeAll("]: ");
    switch (r.payload) {
        .write => |x| try w.print("\"{f}\"", .{std.zig.fmtString(x.content)}),
        .run => |x| for (x.arguments, 0..) |s, i| try w.print("{s}\"{f}\"", .{ if (i == 0) "" else " ", std.zig.fmtString(s) }),
        else => try w.writeAll(@tagName(r.payload)),
    }
    return out.written();
}

/// What analysing `target` over `files` gives, as text (`Fixture.plain`): the repr of the field `out` of the `OutInfo` it returns (`ok`
/// when it returns none), then a line for each record of its job's action list; or `error: <message>` when the analysis fails.
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: Fixture = undefined;
    f.init(a, files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const d = f.analyse(target) catch |e| switch (e) {
        error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
        error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{f.graph.message}),
        else => return e,
    };
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    for (d.collection.providers) |p| {
        if (std.mem.eql(u8, p.provider.name orelse "", "OutInfo")) break try eval.value.writeRepr(w, p.values[0], 0);
    } else try w.writeAll("ok");
    for (d.actions.records) |r| try w.print("\n{s}", .{try describe(a, r)});
    return f.plain(out.written());
}

/// The content of what a step reads: what each write of the job wrote, by its path below the project's root.
const Written = struct {
    a: Allocator,
    files: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

    fn add(w: *Written, rs: []const record.Record) !void {
        for (rs) |r| switch (r.payload) {
            .write => |x| try w.files.put(w.a, r.outputs[0].path, x.content),
            else => {},
        };
    }

    fn contents(w: *Written) dynamic.Contents {
        return .{ .ctx = w, .get = get };
    }

    fn get(ctx: *anyopaque, _: Allocator, in: record.Input) Allocator.Error!?[]const u8 {
        const w: *Written = @ptrCast(@alignCast(ctx));
        return switch (in.base) {
            .output => |o| w.files.get(o.path),
            .dynamic => |o| w.files.get(o.path),
            .source => null,
        };
    }
};

/// What analysing `target` over `files` with engine/dynamic's methods gives, then running each step it registered, and each step those
/// register, in turn, as text (`Fixture.plain`): `outcome`'s lines, then for each step `step <n>:` and a line for each of its records
/// (`describe`), indented, and `providers <repr>` when it returned some; or `error: <message>` when the analysis or a step fails. A
/// step reads what the job's writes wrote; one that reads anything else waits, `step <n> waits`.
pub fn stepsOutcome(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: Fixture = undefined;
    f.initWith(a, files, true) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const d = f.analyse(target) catch |e| switch (e) {
        error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
        error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{f.graph.message}),
        else => return e,
    };
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    for (d.collection.providers) |p| {
        if (std.mem.eql(u8, p.provider.name orelse "", "OutInfo")) break try eval.value.writeRepr(w, p.values[0], 0);
    } else try w.writeAll("ok");
    for (d.actions.records) |r| try w.print("\n{s}", .{try describe(a, r)});
    var written: Written = .{ .a = a };
    try written.add(d.actions.records);
    var queue: std.ArrayList(*dynamic.Pending) = .empty;
    try queue.appendSlice(a, d.pending);
    var i: usize = 0;
    while (i < queue.items.len) : (i += 1) {
        const p = queue.items[i];
        const o = dynamic.step(a, p, written.contents(), &f.failure) catch |e| switch (e) {
            error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
            else => return e,
        };
        switch (o) {
            .waiting => try w.print("\nstep {d} waits", .{p.index}),
            .done => |done| {
                try w.print("\nstep {d}:", .{p.index});
                for (done.records) |r| try w.print("\n  {s}", .{try describe(a, r)});
                if (done.providers.providers.len != 0) {
                    try w.writeAll("\n  providers ");
                    try eval.value.writeRepr(w, done.providers.toValue(), 0);
                }
                try written.add(done.records);
                try queue.appendSlice(a, done.pending);
            },
        }
    }
    return f.plain(out.written());
}

/// Expects `stepsOutcome` over `one(top, body)` for `//:t` to be `want`, each `@` of `want` replaced by the place in `defs.bzl` of the
/// next of `needles` (as `expectBodyAt`); and, with allocations refused (`sweepRuns`), to fail with `error.OutOfMemory` or to give an
/// error or `want`.
pub fn expectSteps(comptime top: []const u8, comptime body: []const u8, want: []const u8, needles: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = comptime one(top, body);
    const Run = struct {
        files: []const [2][]const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try stepsOutcome(a, r.files, "//:t");
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = &fs, .want = try sited(arena.allocator(), fs[0][1], want, needles) }, Run.run);
}

/// `want`, each `@` replaced by the place in `text` (`root//defs.bzl`) of the next of `needles`, each of which `text` holds once.
fn sited(a: Allocator, text: []const u8, want: []const u8, needles: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var next: usize = 0;
    for (want) |c| {
        if (c != '@') {
            try out.append(a, c);
            continue;
        }
        const needle = needles[next];
        next += 1;
        const i = std.mem.indexOf(u8, text, needle).?;
        try t.expect(std.mem.indexOfPos(u8, text, i + 1, needle) == null);
        try out.appendSlice(a, try analysis.out_path.site(a, "root//defs.bzl", text, i, i + needle.len));
    }
    try t.expectEqual(needles.len, next);
    return out.items;
}

/// Expects `outcome` over `files` for `target` to be `want`; and, with allocations refused (`sweepRuns`), to fail with
/// `error.OutOfMemory` or to give an error or `want`.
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

/// The files of a package `RULES` that loads `r` from `defs.bzl` (`bzl`) and declares `build`.
pub fn pkg(comptime bzl: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "defs.bzl", bzl }, .{ "RULES", "load(\":defs.bzl\", \"r\")\n" ++ build } };
}

/// The module every test's `defs.bzl` starts with: the providers `OutInfo(out)` and `P(x)`.
pub const head = "OutInfo = provider(fields = [\"out\"])\nP = provider(fields = [\"x\"])\n";

/// The files of one target `//:t` of a rule `r` with no attributes, defined after `top` (after `head`, at module level), whose
/// implementation's body is `body` (indented four spaces, `ctx` in scope), which returns what the implementation returns.
pub fn one(comptime top: []const u8, comptime body: []const u8) [2][2][]const u8 {
    return pkg(head ++ top ++ "\ndef _impl(ctx):\n" ++ body ++ "\n\nr = rule(impl = _impl, attrs = {})\n", "r(name = \"t\")\n");
}

/// Expects `//:t` of `one(top, body)` to give `want` (`expectOutcome`).
pub fn expectBody(comptime top: []const u8, comptime body: []const u8, want: []const u8) !void {
    const fs = comptime one(top, body);
    return expectOutcome(&fs, "//:t", want);
}

/// Expects `//:t` of `one(top, body)` to fail with `message`.
pub fn expectBodyRefused(comptime top: []const u8, comptime body: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = comptime one(top, body);
    return expectOutcome(&fs, "//:t", try std.mem.concat(arena.allocator(), u8, &.{ "error: ", message }));
}

/// Expects `v` written to a writer of every length short of `want` to fail with `error.WriteFailed`, and to a writer of its length to
/// give `want`.
pub fn expectWritten(v: eval.value.Value, want: []const u8) !void {
    const buf = try t.allocator.alloc(u8, want.len);
    defer t.allocator.free(buf);
    for (0..want.len) |k| {
        var w: std.Io.Writer = .fixed(buf[0..k]);
        try t.expectError(error.WriteFailed, eval.value.writeRepr(&w, v, 0));
    }
    var w: std.Io.Writer = .fixed(buf);
    try eval.value.writeRepr(&w, v, 0);
    try t.expectEqualStrings(want, w.buffered());
}

/// Runs `f(ctx, a, refused)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each
/// allocation that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A
/// run that hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass.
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

/// Expects `//:t` of `one(top, body)` to give `want` (`expectOutcome`), each `@` of `want` replaced by the place in `defs.bzl` of the
/// next of `needles` (engine/analysis's out_path.zig, `site`), each of which `defs.bzl` holds once.
pub fn expectBodyAt(comptime top: []const u8, comptime body: []const u8, want: []const u8, needles: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime one(top, body);
    return expectOutcome(&fs, "//:t", try sited(a, fs[0][1], want, needles));
}
