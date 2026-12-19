//! What the tests of the module share: a repository in memory whose targets are analysed with engine/actions's `ctx.actions` and this
//! module's methods (`Fixture`); a fake executor in this process (`Executor`), which gives a step the content each earlier write made
//! and the content a test says an action made; what an analysis and its steps, run in turn, give as text (`outcome`); and each run
//! again with allocations refused, one call stack at a time (`sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const dynamic = @import("dynamic.zig");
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

/// A graph over a repository in memory, evaluated with this module's natives; its targets configured for `//cfg:linux`, each analysed
/// with engine/actions's `ctx.actions` and a `Registry`. It does not move once `init` made it.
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
    /// Whether each step's `ctx.actions` has what `Hooked` adds (`Options.step_actions`), and what that saw, in order.
    hooked: bool = false,
    log: std.ArrayList([]const u8) = .empty,

    pub const Done = struct {
        node: *const config.configured.Node,
        collection: *const analysis.Collection,
        actions: *actions.Actions,
        registry: *dynamic.Registry,
    };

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
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.mem.tree(), .natives = try dynamic.natives(a) });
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
        const x = try actions.Actions.make(f.a, o, .{ .resolver = resolver, .project_root = "/project" });
        const hook: dynamic.StepActions = .{ .ctx = f, .make = Hooked.make };
        const r = try dynamic.Registry.make(f.a, x, .{ .storable_kinds = &.{}, .step_actions = if (f.hooked) hook else null });
        const c = try analysis.run(f.a, .{
            .node = n,
            .deps = .{ .ctx = f, .get = get },
            .actions = x.value(),
            .outputs = o,
            .finish = r.finishHook(),
            .context = &r.context,
            .storable_kinds = &dynamic.storable_kinds,
        }, &f.failure);
        const d: Done = .{ .node = n, .collection = c, .actions = x, .registry = r };
        try f.done.append(f.a, d);
        return d;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }

    /// `text` with the output directory of each target analysed (`out/root/<package>/<name>__<hash>`) written `{<name>}`, and the
    /// configuration of `//cfg:linux` written `{L}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        var s = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        for (f.done.items) |d| {
            const dir = try analysis.out_path.output(f.a, d.node.label, "");
            s = try std.mem.replaceOwned(u8, f.a, s, dir, try std.fmt.allocPrint(f.a, "{{{s}}}", .{d.node.label.label.name}));
        }
        return s;
    }
};

/// What a module after this one adds to a step's `ctx.actions` in a test (`Fixture.hooked`): the attribute `hooked`, the string
/// `"yes"`; what the step's function returned, a function called with no arguments and what it gives read in its place (as a promise
/// is read), each logged `returned <repr>`; and, once the step's own finish ran, `finish after <n> records`.
const Hooked = struct {
    f: *Fixture,
    x: *actions.Actions,
    then: analysis.Finish,

    fn make(ctx: *anyopaque, ev: *eval.interp.Eval, x: *actions.Actions, then: analysis.Finish) eval.interp.Error!dynamic.Added {
        const h = try ev.arena.create(Hooked);
        h.* = .{ .f = @ptrCast(@alignCast(ctx)), .x = x, .then = then };
        return .{
            .actions = .{ .host = .{ .kind = &kind, .ptr = h } },
            .promises = .{ .ctx = h, .call = promises },
            .finish = .{ .ctx = h, .call = finish },
        };
    }

    const kind: eval.value.HostKind = .{ .name = "HookedActions", .repr = write, .attr = attr };

    fn of(ptr: *const anyopaque) *Hooked {
        return @ptrCast(@alignCast(@constCast(ptr)));
    }

    fn write(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
        return w.writeAll("<hooked actions>");
    }

    fn attr(ev: *eval.interp.Eval, ptr: *const anyopaque, name: []const u8) eval.interp.Error!?eval.value.Value {
        if (std.mem.eql(u8, name, "hooked")) return .{ .string = "yes" };
        return try eval.ops.attr(ev, of(ptr).x.value(), name);
    }

    fn promises(ctx: *anyopaque, ev: *eval.interp.Eval, returned: eval.value.Value) eval.interp.Error!eval.value.Value {
        const h = of(ctx);
        try h.f.log.append(h.f.a, try std.fmt.allocPrint(h.f.a, "returned {s}", .{try eval.value.toRepr(ev, returned)}));
        if (returned != .function) return returned;
        return eval.call.callValue(ev, returned, .{ .positional = &.{} });
    }

    fn finish(ctx: *anyopaque, ev: *eval.interp.Eval) eval.interp.Error!void {
        const h = of(ctx);
        try h.then.call(h.then.ctx, ev);
        try h.f.log.append(h.f.a, try std.fmt.allocPrint(h.f.a, "finish after {d} records", .{h.x.records.len}));
    }
};

/// A fake executor in this process: the content of each file by its path (an output's below the project's root, a source's
/// `cell//path`). Running a record writes what a write or a `write_json` writes; any other action writes what `made` says for an output
/// path written `{<target>}/<path>` (`Fixture.plain`), and nothing for one `made` does not name. A path of `made` that starts with
/// `root//` is a source file the executor has from the start (`outcome`).
pub const Executor = struct {
    fixture: *Fixture,
    files: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    made: []const [2][]const u8 = &.{},
    /// The inputs a step asked for, in order, as their paths.
    asked: std.ArrayList([]const u8) = .empty,

    pub fn contents(e: *Executor) dynamic.Contents {
        return .{ .ctx = e, .get = getContent };
    }

    fn getContent(ctx: *anyopaque, a: Allocator, in: record.Input) Allocator.Error!?[]const u8 {
        const e: *Executor = @ptrCast(@alignCast(ctx));
        const path = try inputPath(a, in);
        try e.asked.append(e.fixture.a, path);
        return e.files.get(path);
    }

    /// Runs each record of `rs`: writes what it writes.
    pub fn runAll(e: *Executor, rs: []const record.Record) !void {
        for (rs) |r| switch (r.payload) {
            .write => |w| try e.files.put(e.fixture.a, r.outputs[0].path, w.content),
            .write_json => |w| try e.files.put(e.fixture.a, r.outputs[0].path, w.content),
            else => for (r.outputs) |o| {
                const shown = try e.fixture.plain(o.path);
                for (e.made) |m| if (std.mem.eql(u8, m[0], shown)) try e.files.put(e.fixture.a, o.path, m[1]);
            },
        };
    }
};

/// The path of the input `in`: below the project's root, `cell//path` for a source.
pub fn inputPath(a: Allocator, in: record.Input) Allocator.Error![]const u8 {
    return switch (in.base) {
        .source => |s| std.mem.concat(a, u8, &.{ s.cell, "//", s.path }),
        .output => |o| o.path,
        .dynamic => |o| o.path,
    };
}

/// The record `r` as text, one line: `<category> <identifier | -> [<input>, ...] -> [<output>, ...]: <payload>`, an input written
/// `src <cell>//<path>`, `out <path> #<action>` or `out <path> dynamic <step>` (` #<action>` once the step ran); the bytes of a write
/// as a Zig string, a run's arguments as a list.
pub fn describe(a: Allocator, r: record.Record) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.print("{s} {s} [", .{ r.category, r.identifier orelse "-" });
    for (r.inputs, 0..) |in, i| {
        if (i != 0) try w.writeAll(", ");
        switch (in.base) {
            .source => |s| try w.print("src {s}//{s}", .{ s.cell, s.path }),
            .output => |o| try w.print("out {s} #{d}", .{ o.path, o.action }),
            .dynamic => |o| {
                try w.print("out {s} dynamic {d}", .{ o.path, o.step });
                if (o.action) |n| try w.print(" #{d}", .{n});
            },
        }
    }
    try w.writeAll("] -> [");
    for (r.outputs, 0..) |o, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", o.path });
    try w.writeAll("]: ");
    switch (r.payload) {
        .write => |x| try w.print("\"{f}\"", .{std.zig.fmtString(x.content)}),
        .write_json => |x| try w.print("\"{f}\"", .{std.zig.fmtString(x.content)}),
        .run => |x| for (x.arguments, 0..) |s, i| try w.print("{s}\"{f}\"", .{ if (i == 0) "" else " ", std.zig.fmtString(s) }),
        else => try w.writeAll(@tagName(r.payload)),
    }
    return out.written();
}

/// The step `p` as text: `dynamic <n> <function> of <file> reads [<path>, ...] waits [<n>, ...] binds [<path>, ...] captures [<name>,
/// ...]`.
pub fn describePending(a: Allocator, p: *const dynamic.Pending) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.print("dynamic {d} {s} of {s} reads [", .{ p.index, p.name(), p.module() });
    for (p.inputs, 0..) |x, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", try pathOf(a, x) });
    try w.writeAll("] waits [");
    for (p.waits, 0..) |x, i| try w.print("{s}{d}", .{ if (i == 0) "" else ", ", x.index });
    try w.writeAll("] binds [");
    for (p.outputs, 0..) |x, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", try pathOf(a, x) });
    try w.writeAll("] captures [");
    for (p.captures, 0..) |c, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", c.name });
    try w.writeAll("]");
    return out.written();
}

fn pathOf(a: Allocator, x: *const analysis.Artifact) ![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| std.mem.concat(a, u8, &.{ s.cell, "//", s.path }),
        .output => |p| p,
    };
}

/// What analysing `target` over `files` gives, then running each step it registered in turn (and each step those register), as text
/// (`Fixture.plain`): the repr of the field `out` of the `OutInfo` it returns (`ok` when it returns none), a line for each record of the analysis's actions and each step it registered (`describePending`); then, for
/// each step run, `step <n>:` and a line for each of its records, each step it registered, and `providers <repr>` when it returned
/// some; or `step <n> waits for <path>` (`step <m>`). When `steps` is false no step runs. A failure of the analysis or of a step is
/// the whole outcome: `error: <message>`. `made`: what the executor writes for an action that is no write (`Executor`).
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8, made: []const [2][]const u8, steps: bool) ![]const u8 {
    return outcomeOf(a, files, target, made, steps, false);
}

/// `outcome`, each step given what `Hooked` adds when `hooked` is true, and what that saw in a step written after its records, each
/// line `hook: <what>`.
pub fn outcomeOf(a: Allocator, files: []const [2][]const u8, target: []const u8, made: []const [2][]const u8, steps: bool, hooked: bool) ![]const u8 {
    var f: Fixture = undefined;
    f.init(a, files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    f.hooked = hooked;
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
    for (d.registry.pending) |p| try w.print("\n{s}", .{try describePending(a, p)});
    if (!steps) return f.plain(out.written());
    var exec: Executor = .{ .fixture = &f, .made = made };
    for (made) |m| if (std.mem.startsWith(u8, m[0], "root//")) try exec.files.put(a, m[0], m[1]);
    try exec.runAll(d.actions.records);
    var queue: std.ArrayList(*dynamic.Pending) = .empty;
    try queue.appendSlice(a, d.registry.pending);
    var i: usize = 0;
    while (i < queue.items.len) : (i += 1) {
        const p = queue.items[i];
        const o = dynamic.step(a, p, exec.contents(), &f.failure) catch |e| switch (e) {
            error.AnalysisFailed => return f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})),
            else => return e,
        };
        switch (o) {
            .waiting => |x| switch (x) {
                .artifact => |in| try w.print("\nstep {d} waits for {s}", .{ p.index, try inputPath(a, in) }),
                .step => |s| try w.print("\nstep {d} waits for step {d}", .{ p.index, s.index }),
            },
            .done => |done| {
                try w.print("\nstep {d}:", .{p.index});
                for (done.records) |r| try w.print("\n  {s}", .{try describe(a, r)});
                for (done.pending) |q| try w.print("\n  {s}", .{try describePending(a, q)});
                if (done.providers.providers.len != 0) try w.print("\n  providers {s}", .{try reprOf(a, done.providers.toValue())});
                for (f.log.items) |l| try w.print("\n  hook: {s}", .{l});
                f.log.clearRetainingCapacity();
                try exec.runAll(done.records);
                try queue.appendSlice(a, done.pending);
            },
        }
    }
    return f.plain(out.written());
}

pub fn reprOf(a: Allocator, v: eval.value.Value) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try eval.value.writeRepr(&out.writer, v, 0);
    return out.written();
}

/// Expects `v` written to a writer of every length short of `want` to fail with `error.WriteFailed`, and to a writer of its length to
/// give `want`: each write of each writer in it fails once.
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

/// Expects `outcome` over `files` for `target` to be `want`; and, with allocations refused (`sweepRuns`), to fail with
/// `error.OutOfMemory` or to give an error or `want`.
pub fn expectOutcome(files: []const [2][]const u8, target: []const u8, made: []const [2][]const u8, want: []const u8) !void {
    try expectOutcomeOf(files, target, made, true, want);
}

/// `expectOutcome`, with no step run when `steps` is false.
pub fn expectOutcomeOf(files: []const [2][]const u8, target: []const u8, made: []const [2][]const u8, steps: bool, want: []const u8) !void {
    try expectHookedOf(files, target, made, steps, false, want);
}

/// `expectOutcomeOf`, each step given what `Hooked` adds when `hooked` is true (`outcomeOf`).
pub fn expectHookedOf(files: []const [2][]const u8, target: []const u8, made: []const [2][]const u8, steps: bool, hooked: bool, want: []const u8) !void {
    const Run = struct {
        files: []const [2][]const u8,
        target: []const u8,
        made: []const [2][]const u8,
        steps: bool,
        hooked: bool,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try outcomeOf(a, r.files, r.target, r.made, r.steps, r.hooked);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = files, .target = target, .made = made, .steps = steps, .hooked = hooked, .want = want }, Run.run);
}

/// The files of a package `RULES` that loads `r` from `defs.bzl` (`bzl`) and declares `build`.
pub fn pkg(comptime bzl: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "defs.bzl", bzl }, .{ "RULES", "load(\":defs.bzl\", \"r\")\n" ++ build } };
}

/// The files of one target `//:t` of a rule `r` with no attributes, defined after `top` (module level), whose implementation's body
/// is `body` (indented four spaces, `ctx` in scope) and returns `[DefaultInfo()]` and `OutInfo(out = out)` when the body sets `out`.
/// The module defines the provider `OutInfo`, and `P(fields = ["x"])`.
pub fn one(comptime top: []const u8, comptime body: []const u8) [2][2][]const u8 {
    return pkg(
        "OutInfo = provider(fields = [\"out\"])\nP = provider(fields = [\"x\"])\n" ++ top ++ "\ndef _impl(ctx):\n    out = None\n" ++ body ++
            "\n    return [DefaultInfo()] + ([] if out == None else [OutInfo(out = out)])\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
}

/// Expects `//:t` of `one(top, body)`, its steps run, to give `want` (`expectOutcome`).
pub fn expectBody(comptime top: []const u8, comptime body: []const u8, made: []const [2][]const u8, want: []const u8) !void {
    const fs = comptime one(top, body);
    return expectOutcome(&fs, "//:t", made, want);
}

/// Expects `//:t` of `one(top, body)`, its steps run, each given what `Hooked` adds, to give `want`.
pub fn expectHooked(comptime top: []const u8, comptime body: []const u8, want: []const u8) !void {
    const fs = comptime one(top, body);
    return expectHookedOf(&fs, "//:t", &.{}, true, true, want);
}

/// Expects `//:t` of `one(top, body)`, its steps run, to fail with `message`.
pub fn expectBodyRefused(comptime top: []const u8, comptime body: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = comptime one(top, body);
    return expectOutcome(&fs, "//:t", &.{}, try std.mem.concat(arena.allocator(), u8, &.{ "error: ", message }));
}

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A run that
/// hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass.
pub fn sweep(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    const Run = struct {
        ctx: @TypeOf(ctx),
        fn run(r: @This(), a: Allocator, _: bool) !void {
            return f(r.ctx, a);
        }
    };
    try sweepRuns(Run{ .ctx = ctx }, Run.run);
}

/// `sweep`, with `f` also told whether an allocation was refused in its run (`refused`).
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
