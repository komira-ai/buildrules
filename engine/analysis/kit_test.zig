//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules, the platforms of
//! `cfg/RULES` and the files a test gives) whose packages are evaluated with the module's natives (`Fixture`), each target analysed
//! after its dependencies, their providers kept in a table (`DepProviders`); what one analysis gives as text (`outcome`); a `ctx.actions`
//! whose `run` reads and binds artifacts as the module of actions will (`Acting`); and each run again with allocations refused, one
//! call stack at a time (`sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const attrs = @import("attrs");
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
    /// Each analysis's `ctx.actions` is an `Acting`, which binds outputs; else the analysis's own.
    acting: bool = false,
    /// What each analysis calls once it is done (`Inputs.finish`).
    finish: ?analysis.Finish = null,
    /// The queries each analysis can evaluate (`Inputs.queries`), by text; null: it is given none.
    queries: ?[]const FakeQuery = null,
    /// The text of each query evaluated, in order.
    evaluated: std.ArrayList([]const u8) = .empty,
    /// Where each analysis writes its `ctx` (`Inputs.context`).
    context: ?*analysis.context.Context = null,
    /// What each analysis calls once its implementation returned (`Inputs.promises`).
    promises: ?analysis.context.Promises = null,

    /// A query the fake evaluator knows: the targets of its result (absolute labels, configured as `//cfg:linux`), or the refusal it gives.
    pub const FakeQuery = struct {
        text: []const u8,
        results: []const []const u8 = &.{},
        refusal: ?[]const u8 = null,
    };

    const Done = struct { node: *const config.configured.Node, collection: *const analysis.Collection };

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        return f.initOn(a, files, null);
    }

    /// `init`, the packages read from `repository` when it is given (a checkout holding the files `writeRepo` writes) instead of from
    /// the repository in memory.
    pub fn initOn(f: *Fixture, a: Allocator, files: []const [2][]const u8, repository: ?tree.Tree) !void {
        f.* = .{ .a = a, .repo = try Repo.init(a, files), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration), .exec = try a.create(config.Configuration) };
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.repo.rules, .resolver = f.repo.resolver, .repository = repository orelse f.repo.mem.tree(), .natives = try natives(a) });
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
        var in: analysis.Inputs = .{ .node = n, .deps = f.depProviders(), .finish = f.finish, .context = f.context, .promises = f.promises };
        if (f.queries != null) in.queries = .{ .ctx = f, .resolve = evaluateQuery };
        if (f.acting) {
            const o = try f.a.create(analysis.Outputs);
            o.* = try analysis.Outputs.init(f.a, n.label);
            in.outputs = o;
            in.actions = try Acting.make(f.a, o);
        }
        const c = try analysis.run(f.a, in, &f.failure);
        try f.done.append(f.a, .{ .node = n, .collection = c });
        return c;
    }

    fn evaluateQuery(ctx: *anyopaque, a: Allocator, _: *const config.configured.Node, query: *const attrs.node_value.Query, refusal: *[]const u8) error{ OutOfMemory, Refused }![]const labels.ConfiguredLabel {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        f.evaluated.append(f.a, query.text) catch return error.OutOfMemory;
        for (f.queries.?) |q| {
            if (!std.mem.eql(u8, q.text, query.text)) continue;
            if (q.refusal) |r| {
                refusal.* = r;
                return error.Refused;
            }
            const out = try a.alloc(labels.ConfiguredLabel, q.results.len);
            for (q.results, out) |text, *o| o.* = (f.node(text) catch return error.OutOfMemory).label;
            return out;
        }
        refusal.* = "the fake evaluator knows no such query";
        return error.Refused;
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

/// The module's natives and `test_artifact(path)`, which makes the source artifact of the file `path` of the root package, as an
/// `attrs.source` value of it gives (artifact.zig, `source`), without the file being read; and the globals the tests of command lines
/// call, as Buck2's tests of `cmd_args` have them (app/buck2_build_api_tests/src/interpreter/rule_defs/cmd_args/testing.rs):
/// `get_args(x)`, the argument list of `x` rendered through `resolver`; `render_args(x, env = {})`, all of what render.zig gives, as a
/// struct of `argv`, `env` (a list of `(name, value)`), `inputs`, `requires` (what the command needs of each input), `outputs` and
/// `hidden` (lists of paths); `make_inputs([x, ...])`, the `CommandLineInputs` of the arguments given; `check_written(x)`, the
/// repr of `x` once each writer shorter than it has refused it; `test_projection(values, index = 0, like = None)`, a transitive set's
/// arguments projection standing for `values` (cmd_args.zig, `Projection`), of the set of the projection `like` when one is given, else
/// of a set of its own; `test_json_projection(values)`, a transitive set's json projection standing for `values`; and what the module of actions does with this module:
/// `test_associate(artifact, [artifact, ...])`, the artifact carrying those (artifact.zig, `withAssociated`); `test_json_args(artifact,
/// content)`, a `WriteJsonCliArgs` (cmd_args.zig, `jsonArgs`); `test_freeze(x)`, `x` frozen as an analysis freezes what it returns, and
/// then returned; `test_argv(x, root = None)`, the argument list of `x` with each path
/// below `root` when given (render.zig, `argv`); `test_walk_json(content, lenient = False)`, the artifacts the JSON content reads
/// (cmd_args.zig, `walkJson`); and `test_from_dynamic(x)`, the collection of the providers a dynamic step returned
/// (collection.zig, `fromDynamic`); `test_promise(id, short_path = None, content_based = False)`, a promise artifact of a new promise
/// `id`, made where it is called, asserting those (artifact.zig, `promiseValue`); `test_fulfil(p, artifact)`, the promise of `p`
/// fulfilled with `artifact` (`fulfil`), then None; `test_check(p, short_path = None, content_based = False, source = False)`, the
/// artifact the promise of `p` was fulfilled with checked (`check`), then None; and `test_anon(output, digits)`, the analysis that owns
/// `output` made an anon target's, whose digits are `digits` (`Owner.anon`), then None; `test_tag(n)`, the artifact tag number `n` of
/// `root//pkg:t` (tag.zig, `make`); and `test_tags(x)`, the tags render.zig gives each input and output of `x`, a list of strings
/// `in <path>: <n> ...` for the inputs, then `out <path>: <n> ...` for the outputs, each tag written by its number; and
/// `test_clash(x, watch)`, a walk of `x` that watches the tags of the list `watch` as a run's dep files do (cmd_args.zig, `clashOf`):
/// None, or `[<the input>, "<n>", "<n>"]` for the first input met with two of them at once, with the numbers of those two; and
/// `test_builtin_label()`, the `ConfiguredTargetLabel` of `root//pkg:t` in Buck2's built-in configuration `<unbound>` (label.zig, `make`).
pub fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try analysis.natives(a);
    const added = [_]eval.value.Named{
        .{ .name = "test_artifact", .value = .{ .builtin = &test_artifact } },
        .{ .name = "get_args", .value = .{ .builtin = &b_get_args } },
        .{ .name = "render_args", .value = .{ .builtin = &b_render_args } },
        .{ .name = "make_inputs", .value = .{ .builtin = &b_make_inputs } },
        .{ .name = "check_written", .value = .{ .builtin = &b_check_written } },
        .{ .name = "test_associate", .value = .{ .builtin = &b_associate } },
        .{ .name = "test_json_args", .value = .{ .builtin = &b_json_args } },
        .{ .name = "test_argv", .value = .{ .builtin = &b_argv } },
        .{ .name = "test_freeze", .value = .{ .builtin = &b_freeze } },
        .{ .name = "test_from_dynamic", .value = .{ .builtin = &b_from_dynamic } },
        .{ .name = "test_walk_json", .value = .{ .builtin = &b_walk_json } },
        .{ .name = "test_json_projection", .value = .{ .builtin = &b_test_json_projection } },
        .{ .name = "test_projection", .value = .{ .builtin = &b_test_projection } },
        .{ .name = "test_promise", .value = .{ .builtin = &b_test_promise } },
        .{ .name = "test_fulfil", .value = .{ .builtin = &b_test_fulfil } },
        .{ .name = "test_check", .value = .{ .builtin = &b_test_check } },
        .{ .name = "test_anon", .value = .{ .builtin = &b_test_anon } },
        .{ .name = "test_tag", .value = .{ .builtin = &b_test_tag } },
        .{ .name = "test_tags", .value = .{ .builtin = &b_test_tags } },
        .{ .name = "test_clash", .value = .{ .builtin = &b_test_clash } },
        .{ .name = "test_builtin_label", .value = .{ .builtin = &b_test_builtin_label } },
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

const test_artifact: eval.value.Builtin = .{ .name = "test_artifact", .call = makeArtifact };

fn makeArtifact(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_artifact", 1, 1);
    return sourceArtifact(ev.arena, args.positional[0].string);
}

/// The source artifact of the file `path` of the root package, written `<source artifact path>`.
pub fn sourceArtifact(a: Allocator, path: []const u8) Allocator.Error!eval.value.Value {
    return analysis.artifact.source(a, .{ .package = .{ .cell = "root", .path = "" }, .path = path });
}

/// Writes RULES.toml, the prelude, `cfg/RULES` and `files` below `root`: the repository of `Repo` as a checkout.
pub fn writeRepo(root: std.fs.Dir, files: []const [2][]const u8) !void {
    const base = [_][2][]const u8{ .{ "RULES.toml", rules_src }, .{ "prelude/prelude.bzl", prelude_bzl }, .{ "cfg/RULES", cfg_build } };
    for ([_][]const [2][]const u8{ &base, files }) |list| {
        for (list) |f| {
            if (std.fs.path.dirname(f[0])) |d| try root.makePath(d);
            try root.writeFile(.{ .sub_path = f[0], .data = f[1] });
        }
    }
}

/// A `ctx.actions` that binds outputs, standing for the module of actions: `declare_output` as an analysis has it (outputs.zig),
/// `run(inputs = [...], outputs = [...])`, one action, which reads each input (artifact.zig, `input`) and binds each output to its
/// number, counted from 0 in the analysis (`bindOutput`), anything else in either list refused as no artifact; and `write(path,
/// content, has_content_based_path = ...)`, one action, which declares the output `path` and binds it (its content is not read);
/// `bind_dynamic(output, n)`, the output (an `Artifact` or an `OutputArtifact`) bound to the dynamic step `n` (artifact.zig,
/// `bindDynamic`); and `step_outputs(n, [output, ...])`, the outputs of the dynamic step `n` (outputs.zig, `initStep`): each output given
/// declared again in them (`redeclare`), then `d/x` declared in them, the artifacts in that order.
pub const Acting = struct {
    outputs: *analysis.Outputs,
    actions: u32 = 0,

    const kind: eval.value.HostKind = .{ .name = "AnalysisActions", .repr = write, .attr = attr, .attr_names = attrNames };
    const b_declare_output: eval.value.Builtin = .{ .name = "declare_output", .call = declareOutput };
    const b_run: eval.value.Builtin = .{ .name = "run", .call = run };
    const b_write: eval.value.Builtin = .{ .name = "write", .call = writeAction };
    const b_bind_dynamic: eval.value.Builtin = .{ .name = "bind_dynamic", .call = bindDynamic };
    const b_step_outputs: eval.value.Builtin = .{ .name = "step_outputs", .call = stepOutputs };

    pub fn make(a: Allocator, o: *analysis.Outputs) Allocator.Error!eval.value.Value {
        const x = try a.create(Acting);
        x.* = .{ .outputs = o };
        return .{ .host = .{ .kind = &kind, .ptr = x } };
    }

    fn of(v: eval.value.Value) *Acting {
        return @ptrCast(@alignCast(@constCast(v.host.ptr)));
    }

    fn write(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
        return w.writeAll("<ctx.actions>");
    }

    fn attr(ev: *eval.interp.Eval, ptr: *const anyopaque, name: []const u8) eval.interp.Error!?eval.value.Value {
        const method = if (std.mem.eql(u8, name, "run")) &b_run else if (std.mem.eql(u8, name, "declare_output")) &b_declare_output else if (std.mem.eql(u8, name, "write")) &b_write else if (std.mem.eql(u8, name, "bind_dynamic")) &b_bind_dynamic else if (std.mem.eql(u8, name, "step_outputs")) &b_step_outputs else return null;
        const b = try ev.arena.create(eval.value.Bound);
        b.* = .{ .receiver = .{ .host = .{ .kind = &kind, .ptr = ptr } }, .method = method };
        return .{ .bound = b };
    }

    fn attrNames(_: *eval.interp.Eval, _: *const anyopaque) eval.interp.Error![]const []const u8 {
        return &.{ "bind_dynamic", "declare_output", "run", "step_outputs", "write" };
    }

    fn bindDynamic(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
        try args.count(ev, "bind_dynamic", 2, 2);
        const v = args.positional[0];
        const x = if (analysis.OutputArtifact.fromValue(v)) |o| o.artifact else analysis.Artifact.fromValue(v).?;
        return (try analysis.artifact.bindDynamic(ev, x, @intCast(args.positional[1].int.small))).toValue();
    }

    fn stepOutputs(ev: *eval.interp.Eval, self: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
        try args.count(ev, "step_outputs", 2, 2);
        const o = try ev.arena.create(analysis.Outputs);
        o.* = try analysis.Outputs.initStep(ev.arena, of(self.?).outputs.owner.label, @intCast(args.positional[0].int.small));
        const given = args.positional[1].list.items.items;
        const l = try eval.ops.newList(ev, given.len + 1);
        for (given) |v| l.items.appendAssumeCapacity(try o.redeclare(ev, analysis.Artifact.fromValue(v).?.output().?));
        l.items.appendAssumeCapacity(try o.declare(ev, "d", "x", false, false));
        return .{ .list = l };
    }

    fn declareOutput(ev: *eval.interp.Eval, self: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
        return analysis.outputs.declareOutput(ev, of(self.?).outputs, args);
    }

    fn writeAction(ev: *eval.interp.Eval, self: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
        const x = of(self.?);
        const params = [_]eval.args.Param{ .{ .name = "output", .required = true, .positional_only = true }, .{ .name = "content", .required = true, .positional_only = true }, .{ .name = "has_content_based_path", .named_only = true } };
        var given: [3]?eval.value.Value = undefined;
        try eval.args.bind(ev, "write", args, &params, &given);
        const content_based = if (given[2]) |v| v == .bool and v.bool else true;
        const out = try x.outputs.declare(ev, null, given[0].?.string, false, content_based);
        _ = try analysis.artifact.bindOutput(ev, out, x.actions);
        x.actions += 1;
        return out;
    }

    fn run(ev: *eval.interp.Eval, self: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
        const x = of(self.?);
        const params = [_]eval.args.Param{ .{ .name = "inputs", .named_only = true }, .{ .name = "outputs", .named_only = true } };
        var given: [2]?eval.value.Value = undefined;
        try eval.args.bind(ev, "run", args, &params, &given);
        const number = x.actions;
        x.actions += 1;
        if (given[0]) |l| {
            for (l.list.items.items) |v| {
                _ = try analysis.artifact.input(ev, v) orelse return eval.args.wrongType(ev, "run", "inputs", v, "Artifact");
            }
        }
        if (given[1]) |l| {
            for (l.list.items.items) |v| {
                _ = try analysis.artifact.bindOutput(ev, v, number) orelse return eval.args.wrongType(ev, "run", "outputs", v, "OutputArtifact");
            }
        }
        return .none;
    }
};

/// What `test_projection` makes: the projection whose host value points at `p`, standing for `held`.
const TestProjection = struct {
    p: analysis.cmd_args.Projection,
    held: []const eval.value.Value,

    const kind: eval.value.HostKind = .{ .name = "TransitiveSetArgsProjection", .repr = write };
    const json_kind: eval.value.HostKind = .{ .name = "TransitiveSetJsonProjection", .repr = write };

    fn values(p: *const analysis.cmd_args.Projection, _: *eval.interp.Eval) eval.interp.Error![]const eval.value.Value {
        const x: *const TestProjection = @fieldParentPtr("p", p);
        return x.held;
    }

    /// `test_projection(<the list it stands for>)`.
    fn write(ptr: *const anyopaque, w: *std.Io.Writer, depth: usize) std.Io.Writer.Error!void {
        const p: *const analysis.cmd_args.Projection = @ptrCast(@alignCast(ptr));
        const x: *const TestProjection = @fieldParentPtr("p", p);
        try w.writeAll("test_projection([");
        for (x.held, 0..) |v, i| {
            if (i != 0) try w.writeAll(", ");
            try eval.value.writeRepr(w, v, depth + 1);
        }
        try w.writeAll("])");
    }
};

const b_test_projection: eval.value.Builtin = .{ .name = "test_projection", .call = testProjection };
const b_test_json_projection: eval.value.Builtin = .{ .name = "test_json_projection", .call = testJsonProjection };

fn testJsonProjection(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_json_projection", 1, 1);
    const x = try ev.arena.create(TestProjection);
    x.* = .{ .p = .{ .set = x, .index = 0, .values = TestProjection.values }, .held = args.positional[0].list.items.items };
    return .{ .host = .{ .kind = &TestProjection.json_kind, .ptr = &x.p } };
}

fn testProjection(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [3]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_projection", args, &.{ .{ .name = "values", .required = true, .positional_only = true }, .{ .name = "index", .named_only = true }, .{ .name = "like", .named_only = true } }, &given);
    const x = try ev.arena.create(TestProjection);
    const set: *const anyopaque = if (given[2]) |l| analysis.cmd_args.Projection.fromValue(l).?.set else x;
    const index: usize = if (given[1]) |i| @intCast(eval.int.toI64(i.int).?) else 0;
    x.* = .{ .p = .{ .set = set, .index = index, .values = TestProjection.values }, .held = given[0].?.list.items.items };
    return .{ .host = .{ .kind = &TestProjection.kind, .ptr = &x.p } };
}

const b_test_promise: eval.value.Builtin = .{ .name = "test_promise", .call = testPromise };
const b_test_fulfil: eval.value.Builtin = .{ .name = "test_fulfil", .call = testFulfil };
const b_test_check: eval.value.Builtin = .{ .name = "test_check", .call = testCheck };
const b_test_anon: eval.value.Builtin = .{ .name = "test_anon", .call = testAnon };

fn testAnon(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_anon", 2, 2);
    @constCast(analysis.Artifact.fromValue(args.positional[0]).?.output().?.owner).anon = args.positional[1].string;
    return .none;
}

fn testPromise(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [3]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_promise", args, &.{ .{ .name = "id", .required = true }, .{ .name = "short_path" }, .{ .name = "content_based" } }, &given);
    const p = try ev.arena.create(analysis.artifact.Promise);
    p.* = .{ .id = given[0].?.string };
    return analysis.artifact.promiseValue(ev.arena, .{
        .promise = p,
        .declared_at = try analysis.out_path.callSite(ev),
        .short_path = if (given[1]) |s| (if (s == .string) s.string else null) else null,
        .content_based = if (given[2]) |c| c.bool else false,
    });
}

fn testFulfil(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_fulfil", 2, 2);
    const p = analysis.Artifact.fromValue(args.positional[0]).?.base.promise.promise;
    try analysis.artifact.fulfil(ev.arena, p, analysis.Artifact.fromValue(args.positional[1]).?);
    return .none;
}

fn testCheck(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [4]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_check", args, &.{ .{ .name = "p", .required = true }, .{ .name = "short_path" }, .{ .name = "content_based" }, .{ .name = "source" } }, &given);
    const p = analysis.Artifact.fromValue(given[0].?).?.base.promise.promise;
    const short: ?[]const u8 = if (given[1]) |s| (if (s == .string) s.string else null) else null;
    try analysis.artifact.check(ev, p, short, if (given[2]) |c| c.bool else false, if (given[3]) |s| s.bool else false);
    return .none;
}

const b_associate: eval.value.Builtin = .{ .name = "test_associate", .call = associate };
const b_json_args: eval.value.Builtin = .{ .name = "test_json_args", .call = jsonArgs };
const b_argv: eval.value.Builtin = .{ .name = "test_argv", .call = argvOf };
const b_freeze: eval.value.Builtin = .{ .name = "test_freeze", .call = freezeOf };
const b_walk_json: eval.value.Builtin = .{ .name = "test_walk_json", .call = walkJson };
const b_from_dynamic: eval.value.Builtin = .{ .name = "test_from_dynamic", .call = fromDynamic };
const b_test_builtin_label: eval.value.Builtin = .{ .name = "test_builtin_label", .call = builtinLabel };

fn builtinLabel(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_builtin_label", 0, 0);
    return analysis.label.make(ev.arena, .configured_target, .{ .label = .{ .cell = "root", .package = "pkg", .name = "t" }, .cfg = .{ .name = "<unbound>" } });
}

fn fromDynamic(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_from_dynamic", 1, 1);
    return (try analysis.collection.fromDynamic(ev, args.positional[0])).toValue();
}

fn associate(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_associate", 2, 2);
    const items = args.positional[1].list.items.items;
    const xs = try ev.arena.alloc(*const analysis.Artifact, items.len);
    for (items, xs) |v, *x| x.* = analysis.Artifact.fromValue(v).?;
    return (try analysis.artifact.withAssociated(ev.arena, analysis.Artifact.fromValue(args.positional[0]).?, xs)).toValue();
}

fn jsonArgs(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_json_args", 2, 2);
    return analysis.cmd_args.jsonArgs(ev.arena, args.positional[0], args.positional[1]);
}

fn freezeOf(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_freeze", 1, 1);
    eval.value.freeze(args.positional[0]);
    return args.positional[0];
}

fn argvOf(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [2]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_argv", args, &.{ .{ .name = "x", .required = true, .positional_only = true }, .{ .name = "root", .named_only = true } }, &given);
    const root: ?[]const u8 = if (given[1]) |r| r.string else null;
    return stringList(ev, try analysis.render.argv(ev, given[0].?, resolver, root));
}

fn walkJson(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [2]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_walk_json", args, &.{ .{ .name = "content", .required = true, .positional_only = true }, .{ .name = "lenient", .named_only = true } }, &given);
    var c: analysis.cmd_args.Collected = .{ .lenient = if (given[1]) |l| l.bool else false };
    try analysis.cmd_args.walkJson(ev, given[0].?, &c);
    const l = try eval.ops.newList(ev, c.inputs.items.len);
    for (c.inputs.items) |m| l.items.appendAssumeCapacity(m.artifact.toValue());
    return .{ .list = l };
}

const b_get_args: eval.value.Builtin = .{ .name = "get_args", .call = getArgs };
const b_render_args: eval.value.Builtin = .{ .name = "render_args", .call = renderArgs };
const b_make_inputs: eval.value.Builtin = .{ .name = "make_inputs", .call = makeInputs };
const b_check_written: eval.value.Builtin = .{ .name = "check_written", .call = checkWritten };

fn checkWritten(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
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

/// Where the tests' artifacts are: the cell `root` at the sandbox's root and any other at a directory of its name; a source artifact
/// below its cell's directory, an output at `out/<its target's name>/<its declared path>`.
pub const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };
var no_ctx: u8 = 0;

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => std.mem.concat(a, u8, &.{ "out/", x.output().?.owner.label.label.name, "/", x.full }),
    };
}

fn stringList(ev: *eval.interp.Eval, xs: []const []const u8) eval.interp.Error!eval.value.Value {
    const l = try eval.ops.newList(ev, xs.len);
    for (xs) |x| l.items.appendAssumeCapacity(.{ .string = x });
    return .{ .list = l };
}

fn getArgs(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "get_args", 1, 1);
    return stringList(ev, (try analysis.render.render(ev, args.positional[0], &.{}, resolver)).argv);
}

fn renderArgs(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [2]?eval.value.Value = undefined;
    try eval.args.bind(ev, "render_args", args, &.{ .{ .name = "x", .required = true, .positional_only = true }, .{ .name = "env", .named_only = true } }, &given);
    var env: std.ArrayList(analysis.render.EnvArg) = .empty;
    if (given[1]) |d| {
        for (d.dict.map.keys(), d.dict.map.values()) |k, v| try env.append(ev.arena, .{ .name = k.value.string, .value = v });
    }
    const r = try analysis.render.render(ev, given[0].?, env.items, resolver);
    const vars = try eval.ops.newList(ev, r.env.len);
    for (r.env) |v| vars.items.appendAssumeCapacity(.{ .tuple = try ev.arena.dupe(eval.value.Value, &.{ .{ .string = v.name }, .{ .string = v.value } }) });
    const paths = struct {
        fn of(e: *eval.interp.Eval, xs: anytype) eval.interp.Error!eval.value.Value {
            const l = try eval.ops.newList(e, xs.len);
            for (xs) |x| l.items.appendAssumeCapacity(.{ .string = x.path });
            return .{ .list = l };
        }
    };
    const needs = try eval.ops.newList(ev, r.inputs.len);
    for (r.inputs) |x| needs.items.appendAssumeCapacity(.{ .string = @tagName(x.requires) });
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{
        .names = &.{ "argv", "env", "inputs", "requires", "outputs", "hidden" },
        .values = try ev.arena.dupe(eval.value.Value, &.{ try stringList(ev, r.argv), .{ .list = vars }, try paths.of(ev, r.inputs), .{ .list = needs }, try paths.of(ev, r.outputs), try paths.of(ev, r.hidden) }),
    };
    return .{ .structure = s };
}

const b_test_tag: eval.value.Builtin = .{ .name = "test_tag", .call = testTag };
const b_test_tags: eval.value.Builtin = .{ .name = "test_tags", .call = testTags };
const b_test_clash: eval.value.Builtin = .{ .name = "test_clash", .call = testClash };

fn testClash(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_clash", 2, 2);
    const items = args.positional[1].list.items.items;
    const watch = try ev.arena.alloc(*const analysis.tag.Tag, items.len);
    for (items, watch) |v, *w| w.* = analysis.tag.Tag.fromValue(v) orelse return ev.fail("test_clash: {} is no tag", &.{.{ .v = v }});
    var c: analysis.cmd_args.Collected = .{ .watch = watch };
    try analysis.cmd_args.walk(ev, args.positional[0], &c);
    const clash = c.clash orelse return .none;
    const l = try eval.ops.newList(ev, 3);
    l.items.appendAssumeCapacity(clash.artifact.toValue());
    for (clash.tags) |g| l.items.appendAssumeCapacity(.{ .string = try std.fmt.allocPrint(ev.arena, "{d}", .{g.index}) });
    return .{ .list = l };
}

fn testTag(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_tag", 1, 1);
    return analysis.tag.make(ev.arena, "root//pkg:t", @intCast(args.positional[0].int.small));
}

fn testTags(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_tags", 1, 1);
    const r = try analysis.render.render(ev, args.positional[0], &.{}, resolver);
    const l = try eval.ops.newList(ev, r.inputs.len + r.outputs.len);
    const line = struct {
        fn of(e: *eval.interp.Eval, lead: []const u8, path: []const u8, tags: []const *const analysis.tag.Tag) eval.interp.Error!eval.value.Value {
            var out: std.Io.Writer.Allocating = .init(e.arena);
            out.writer.print("{s} {s}:", .{ lead, path }) catch return error.OutOfMemory;
            for (tags) |g| out.writer.print(" {d}", .{g.index}) catch return error.OutOfMemory;
            return .{ .string = out.written() };
        }
    };
    for (r.inputs) |x| l.items.appendAssumeCapacity(try line.of(ev, "in", x.path, x.tags));
    for (r.outputs) |x| l.items.appendAssumeCapacity(try line.of(ev, "out", x.path, x.tags));
    return .{ .list = l };
}

fn makeInputs(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "make_inputs", 1, 1);
    var groups: std.ArrayList(eval.value.Value) = .empty;
    var c: analysis.cmd_args.Collected = .{ .groups = &groups };
    for (args.positional[0].list.items.items) |v| {
        if (!analysis.typing.isArg(v)) return analysis.builtin.expected(ev, analysis.typing.arg_text, v);
        try analysis.cmd_args.walk(ev, v, &c);
    }
    return analysis.cmd_args.inputsValue(ev, c.inputs.items, groups.items);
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
/// With `acting`, each analysis's `ctx.actions` is an `Acting`.
pub fn outcome(a: Allocator, files: []const [2][]const u8, target: []const u8, acting: bool) ![]const u8 {
    return outcomeWith(a, files, target, acting, null);
}

/// `outcome`, each analysis given the queries `queries` knows (`Fixture.queries`).
pub fn outcomeWith(a: Allocator, files: []const [2][]const u8, target: []const u8, acting: bool, queries: ?[]const Fixture.FakeQuery) ![]const u8 {
    var f: Fixture = undefined;
    // A refusal of the graph as it reads the platform is a package evaluation that ran out of memory (only a run with allocations
    // refused gets one).
    f.init(a, files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    f.acting = acting;
    f.queries = queries;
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
    return expectOutcomeOf(files, target, want, false);
}

/// `expectOutcome`, each analysis's `ctx.actions` an `Acting` when `acting`.
pub fn expectOutcomeOf(files: []const [2][]const u8, target: []const u8, want: []const u8, acting: bool) !void {
    return expectOutcomeWith(files, target, want, acting, null);
}

/// `expectOutcomeOf`, each analysis given the queries `queries` knows.
pub fn expectOutcomeWith(files: []const [2][]const u8, target: []const u8, want: []const u8, acting: bool, queries: ?[]const Fixture.FakeQuery) !void {
    const Run = struct {
        files: []const [2][]const u8,
        target: []const u8,
        want: []const u8,
        acting: bool,
        queries: ?[]const Fixture.FakeQuery,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try outcomeWith(a, r.files, r.target, r.acting, r.queries);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try sweepRuns(Run{ .files = files, .target = target, .want = want, .acting = acting, .queries = queries }, Run.run);
}

/// Expects the analysis of `target` to fail with exactly `message` (`expectOutcome`).
pub fn expectRefused(files: []const [2][]const u8, target: []const u8, message: []const u8) !void {
    return expectRefusedOf(files, target, message, false);
}

/// `expectRefused`, each analysis's `ctx.actions` an `Acting` when `acting`.
pub fn expectRefusedOf(files: []const [2][]const u8, target: []const u8, message: []const u8, acting: bool) !void {
    return expectRefusedWith(files, target, message, acting, null);
}

/// `expectRefusedOf`, each analysis given the queries `queries` knows.
pub fn expectRefusedWith(files: []const [2][]const u8, target: []const u8, message: []const u8, acting: bool, queries: ?[]const Fixture.FakeQuery) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectOutcomeWith(files, target, try std.mem.concat(arena.allocator(), u8, &.{ "error: ", message }), acting, queries);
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
