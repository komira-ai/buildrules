//! What the tests of the module share: a repository in memory (RULES.toml, a prelude of the configuration rules, the platforms of
//! `cfg/RULES` and the files a test gives) whose targets are analysed, after their dependencies, with this module's `ctx.actions`
//! (`Fixture`); what one analysis gives as text, its collection and its action records (`outcome`); and each run again with allocations
//! refused, one call stack at a time (`sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions.zig");
const record = actions.record;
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

/// The absolute path the tests give as the project's root (`absolute = True`).
pub const project_root = "/project";

/// Where the tests' artifacts are: the cell `root` at the project's root and any other at a directory of its name; a source artifact
/// below its cell's directory, an output at its path below the project's root (out_path.zig).
pub const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };
var no_ctx: u8 = 0;

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

/// A graph over a repository in memory, evaluated with the natives of analysis and `test_artifact`, `test_write_macros`; its targets
/// configured for `//cfg:linux`, each analysed with this module's `ctx.actions`. It does not move once `init` made it.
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

    const Done = struct { node: *const config.configured.Node, collection: *const analysis.Collection, actions: *actions.Actions };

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

    /// The target `text` configured for `//cfg:linux`.
    pub fn node(f: *Fixture, text: []const u8) !*const config.configured.Node {
        const n = try f.graph.node(try f.label(text));
        return (try f.targets.requested(n, f.cfg, .named)).?;
    }

    /// The analysis of the target `text`, after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !Done {
        return f.analyseNode(try f.node(text));
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node) !Done {
        for (f.done.items) |d| if (d.node == n) return d;
        for (n.deps) |d| _ = try f.analyseNode(d);
        const o = try f.a.create(analysis.Outputs);
        o.* = try analysis.Outputs.init(f.a, n.label);
        const x = try actions.Actions.make(f.a, o, .{ .resolver = resolver, .project_root = project_root, .groups = try groupsOf(f.a, n) });
        const c = try analysis.run(f.a, .{ .node = n, .deps = .{ .ctx = f, .get = get }, .actions = x.value(), .outputs = o, .finish = x.finishHook() }, &f.failure);
        const d: Done = .{ .node = n, .collection = c, .actions = x };
        try f.done.append(f.a, d);
        return d;
    }

    /// The execution groups of the configured target `n`, as engine/analyze gives them: null when its rule declares no named group.
    fn groupsOf(a: Allocator, n: *const config.configured.Node) Allocator.Error!?actions.Groups {
        if (n.groups.len == 0) return null;
        const named = try a.alloc(actions.Groups.Named, n.groups.len);
        for (n.groups, named) |g, *o| o.* = .{ .id = g.id, .platform = g.execution != null };
        return .{ .default = n.node.rule.default_exec_group, .named = named };
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }

    /// `text` with the path of each target's outputs (`out/root/<package>/<name>__<hash>`) written `{<name>}`, and the configuration of
    /// `//cfg:linux` written `{L}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        var s = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        for (f.done.items) |d| {
            const dir = try analysis.out_path.output(f.a, d.node.label, "");
            s = try std.mem.replaceOwned(u8, f.a, s, dir, try std.fmt.allocPrint(f.a, "{{{s}}}", .{d.node.label.label.name}));
        }
        return s;
    }
};

/// The natives of analysis and: `test_artifact(path)`, the source artifact of the file `path` of the root package;
/// `test_associated(artifact)`, the list of the artifacts it carries (artifact.zig, `associated`);
/// `test_write_macros(actions, output, content, macros, allow_args = False, exec_group = None)`, `ctx.actions.write` of a content that
/// holds `macros` macros that write to a file (the engine resolves none yet: write.zig, `writeOf`); and `test_extend(actions)`, which adds to
/// `actions` the methods of a later module (`Actions.extension`): `bind_dynamic(output, n)`, the output bound to the dynamic step `n`
/// (artifact.zig, `bindDynamic`), and `step_output(n, name)`, an output `name` the dynamic step `n` declares, bound to its action 0;
/// `test_in_step(actions, n)`, `actions` made those of the dynamic step `n`; and `test_tag_id(tag)`, the text that keys a tag.
pub fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try analysis.natives(a);
    const added = [_]eval.value.Named{
        .{ .name = "test_artifact", .value = .{ .builtin = &test_artifact } },
        .{ .name = "test_associated", .value = .{ .builtin = &test_associated } },
        .{ .name = "test_extend", .value = .{ .builtin = &test_extend } },
        .{ .name = "test_in_step", .value = .{ .builtin = &test_in_step } },
        .{ .name = "test_json_projection", .value = .{ .builtin = &test_json_projection } },
        .{ .name = "test_tag_id", .value = .{ .builtin = &test_tag_id } },
        .{ .name = "test_write_macros", .value = .{ .builtin = &test_write_macros } },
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
const test_associated: eval.value.Builtin = .{ .name = "test_associated", .call = associated };
const test_write_macros: eval.value.Builtin = .{ .name = "test_write_macros", .call = writeMacros };
const test_extend: eval.value.Builtin = .{ .name = "test_extend", .call = extend };
const test_in_step: eval.value.Builtin = .{ .name = "test_in_step", .call = inStep };
const test_tag_id: eval.value.Builtin = .{ .name = "test_tag_id", .call = tagId };

/// `test_in_step(actions, n)`: `actions` made the actions of the dynamic step `n` of its target, its outputs then the step's
/// (analysis' outputs.zig, `initStep`).
fn inStep(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_in_step", 2, 2);
    const x: *actions.Actions = @ptrCast(@alignCast(@constCast(args.positional[0].host.ptr)));
    const o = try ev.arena.create(analysis.Outputs);
    o.* = try analysis.Outputs.initStep(ev.arena, x.outputs.owner.label, @intCast(args.positional[1].int.small));
    x.outputs = o;
    return .none;
}

/// `test_tag_id(tag)`: the text that keys the artifact tag `tag`, `<owner>#<number>` (analysis' tag.zig, `Tag.id`).
fn tagId(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_tag_id", 1, 1);
    return .{ .string = analysis.tag.Tag.fromValue(args.positional[0]).?.id };
}

/// The methods `test_extend` adds, sorted by name.
const extension_methods = [_]eval.value.Builtin{
    .{ .name = "bind_dynamic", .call = bindDynamic },
    .{ .name = "step_output", .call = stepOutput },
};

fn extend(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_extend", 1, 1);
    const x: *actions.Actions = @ptrCast(@alignCast(@constCast(args.positional[0].host.ptr)));
    x.extension = .{ .ctx = x, .methods = &extension_methods };
    return .none;
}

fn bindDynamic(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "bind_dynamic", 2, 2);
    return (try analysis.artifact.bindDynamic(ev, analysis.Artifact.fromValue(args.positional[0]).?, @intCast(args.positional[1].int.small))).toValue();
}

fn stepOutput(ev: *eval.interp.Eval, self: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "step_output", 2, 2);
    const x: *const actions.Actions = @ptrCast(@alignCast(self.?.host.ptr));
    const o = try ev.arena.create(analysis.Outputs);
    o.* = try analysis.Outputs.initStep(ev.arena, x.outputs.owner.label, @intCast(args.positional[0].int.small));
    const v = try o.declare(ev, null, args.positional[1].string, false, false);
    _ = try analysis.artifact.bindOutput(ev, v, 0);
    return v;
}

const test_json_projection: eval.value.Builtin = .{ .name = "test_json_projection", .call = jsonProjection };

/// What `test_json_projection(values)` makes: a transitive set's json projection (engine/tset) standing for `values`.
const JsonProjection = struct {
    p: analysis.cmd_args.Projection,
    held: []const eval.value.Value,

    const kind: eval.value.HostKind = .{ .name = "TransitiveSetJsonProjection", .repr = write };

    fn write(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
        try w.writeAll("test_json_projection(...)");
    }

    fn values(p: *const analysis.cmd_args.Projection, _: *eval.interp.Eval) eval.interp.Error![]const eval.value.Value {
        return @as(*const JsonProjection, @fieldParentPtr("p", p)).held;
    }
};

fn jsonProjection(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_json_projection", 1, 1);
    const x = try ev.arena.create(JsonProjection);
    x.* = .{ .p = .{ .set = x, .index = 0, .values = JsonProjection.values }, .held = args.positional[0].list.items.items };
    return .{ .host = .{ .kind = &JsonProjection.kind, .ptr = &x.p } };
}

fn makeArtifact(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_artifact", 1, 1);
    return analysis.artifact.source(ev.arena, .{ .package = .{ .cell = "root", .path = "" }, .path = args.positional[0].string });
}

fn associated(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    try args.count(ev, "test_associated", 1, 1);
    const x = analysis.Artifact.fromValue(args.positional[0]).?;
    const l = try eval.ops.newList(ev, x.associated.len);
    for (x.associated) |y| l.items.appendAssumeCapacity(y.toValue());
    return .{ .list = l };
}

fn writeMacros(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    var given: [6]?eval.value.Value = undefined;
    try eval.args.bind(ev, "test_write_macros", args, &.{
        .{ .name = "actions", .required = true },
        .{ .name = "output", .required = true },
        .{ .name = "content", .required = true },
        .{ .name = "macros", .required = true },
        .{ .name = "allow_args", .named_only = true },
        .{ .name = "exec_group", .named_only = true },
    }, &given);
    const x = actions.registry.self(given[0]);
    const group = try actions.registry.execGroup(ev, "write", given[5]);
    const out = try actions.registry.output(ev, x, given[1].?, .file, null);
    const macros: u32 = @intCast(given[3].?.int.small);
    return actions.write.writeOf(ev, x, out, given[2].?, .{ .allow_args = actions.registry.flag(given[4]), .group = group }, macros);
}

/// The record `r` as text, one line: `<category> <identifier | -> [<input>, ...] -> [<output> <type>, ...]: <payload>`, then
/// ` in <group>` for a record with an execution group; an input
/// written `src <cell>//<path>`, `out <path> #<action>`, or `out <path> dynamic <step>` (` #<action>` once the step ran) (with ` tree <path>` for the edge to a directory output), the bytes of a
/// write as a Zig string.
pub fn describe(a: Allocator, r: record.Record) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.print("{s} {s} [", .{ r.category, r.identifier orelse "-" });
    for (r.inputs, 0..) |in, i| {
        if (i != 0) try w.writeAll(", ");
        switch (in.base) {
            .source => |s| try w.print("src {s}//{s}", .{ s.cell, s.path }),
            .output => |o| try w.print("out {s} #{d}", .{ o.path, o.action }),
            .dynamic => |o| if (o.action) |n| try w.print("out {s} dynamic {d} #{d}", .{ o.path, o.step, n }) else try w.print("out {s} dynamic {d}", .{ o.path, o.step }),
        }
        if (in.tree) |p| try w.print(" tree {s}", .{p});
    }
    try w.writeAll("] -> [");
    for (r.outputs, 0..) |o, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("{s} {s}{s}", .{ o.path, @tagName(o.type), if (o.content_based) "" else " fixed" });
    }
    try w.writeAll("]: ");
    switch (r.payload) {
        .write => |x| {
            try w.print("\"{f}\"", .{std.zig.fmtString(x.content)});
            if (x.is_executable) try w.writeAll(" executable");
            if (x.absolute) try w.writeAll(" absolute");
            if (x.macro_files) |files| {
                try w.writeAll(" macro_files [");
                for (files, 0..) |f, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", f });
                try w.writeAll("]");
            }
        },
        .write_json => |x| {
            try w.print("\"{f}\"", .{std.zig.fmtString(x.content)});
            if (x.pretty) try w.writeAll(" pretty");
            if (x.absolute) try w.writeAll(" absolute");
        },
        .write_macros_to_file => |x| try w.print("{d} macros", .{x.contents.len}),
        .copy => |x| {
            try w.writeAll(@tagName(x.mode));
            if (x.executable) |e| try w.print(" executable {}", .{e});
        },
        .symlinked_dir => |x| {
            try w.writeAll(@tagName(x.mode));
            if (x.executable) |e| try w.print(" executable {}", .{e});
            for (x.entries) |e| try w.print(" {s}=#{d}", .{ e.path, e.input });
        },
        .download_file => |x| {
            try w.print("{s}", .{x.url});
            for (x.pins) |p| try w.print(" {f}", .{p});
            if (x.size) |n| try w.print(" size {d}", .{n});
            if (x.is_executable) try w.writeAll(" executable");
        },
        .cas_artifact => |x| {
            try w.print("{f} size {d}", .{ x.pin, x.size });
            if (x.is_executable) try w.writeAll(" executable");
        },
        .run => |x| try describeRun(w, x),
        .npm_unpack => |x| try w.print("{s}@{s}", .{ x.name, x.version }),
        .npm_tree => |x| {
            for (x.packages, 0..) |p, i| {
                try w.print("{s}{s}=", .{ if (i == 0) "" else " ", p.path });
                if (p.input) |n| try w.print("#{d}", .{n}) else try w.writeAll("bundled");
                if (p.bin.len != 0) try pairs(w, p.bin);
            }
            for (x.links) |l| try w.print(" {s}->{s}", .{ l.path, l.target });
        },
        .npm_scripts => |x| try w.print("{s} {s}@{s}", .{ x.path, x.name, x.version }),
    }
    if (r.exec_group) |g| try w.print(" in {s}", .{g});
    return out.written();
}

/// A run: `exe [<arg>, ...] ` when it has one, its arguments `[<arg>, ...]`, then each field that is not its default, by name (`env`
/// as `{NAME=value, ...}`, a dict of strings as `{k=v, ...}`).
fn describeRun(w: *std.Io.Writer, x: record.Run) !void {
    if (x.exe.len != 0) {
        try w.writeAll("exe ");
        try strings(w, x.exe);
        try w.writeAll(" ");
    }
    try strings(w, x.arguments);
    if (x.env.len != 0) {
        try w.writeAll(" env ");
        try pairs(w, x.env);
    }
    if (x.executor != .default) try w.print(" {s}", .{@tagName(x.executor)});
    if (!x.low_pass_filter) try w.writeAll(" low_pass_filter false");
    if (x.always_print_stderr) try w.writeAll(" always_print_stderr");
    switch (x.weight) {
        .permits => |n| if (n != 1) try w.print(" weight {d}", .{n}),
        .percentage => |p| try w.print(" weight_percentage {d}", .{p}),
    }
    if (x.metadata) |m| try w.print(" metadata {s}={s}", .{ m.env_var, m.path });
    if (x.no_outputs_cleanup) try w.writeAll(" no_outputs_cleanup");
    if (x.incremental_remote_outputs) try w.writeAll(" incremental_remote_outputs");
    if (x.allow_cache_upload) |b| try w.print(" allow_cache_upload {}", .{b});
    if (x.allow_dep_file_cache_upload) try w.writeAll(" allow_dep_file_cache_upload");
    if (x.allow_offline_output_cache) try w.writeAll(" allow_offline_output_cache");
    if (x.force_full_hybrid_if_capable) try w.writeAll(" force_full_hybrid_if_capable");
    if (x.unique_input_inodes) try w.writeAll(" unique_input_inodes");
    if (x.error_handler) |h| try w.print(" error_handler {s}:{s}", .{ h.module, h.name });
    for (x.remote_execution_dependencies) |d| {
        try w.writeAll(" remote_execution_dependencies ");
        try pairs(w, d);
    }
    for (x.re_gang_workers) |d| {
        try w.writeAll(" re_gang_worker ");
        try pairs(w, d);
    }
    if (x.remote_execution_dynamic_image) |j| try w.print(" remote_execution_dynamic_image {s}", .{j});
    if (x.timeout_seconds) |n| try w.print(" timeout_seconds {d}", .{n});
    if (x.meta_internal_extra_params) |j| try w.print(" meta_internal_extra_params {s}", .{j});
    if (x.outputs_for_error_handler.len != 0) {
        try w.writeAll(" outputs_for_error_handler");
        for (x.outputs_for_error_handler) |i| try w.print(" #{d}", .{i});
    }
    if (x.expect_eligible_for_dedupe) |b| try w.print(" expect_eligible_for_dedupe {}", .{b});
    for (x.dep_files) |d| {
        try w.print(" dep_file {s} #{d} [", .{ d.key, d.output });
        for (d.inputs, 0..) |i, k| try w.print("{s}{d}", .{ if (k == 0) "" else " ", i });
        try w.writeAll("]");
    }
}

fn strings(w: *std.Io.Writer, xs: []const []const u8) !void {
    try w.writeAll("[");
    for (xs, 0..) |s, i| try w.print("{s}\"{f}\"", .{ if (i == 0) "" else ", ", std.zig.fmtString(s) });
    try w.writeAll("]");
}

fn pairs(w: *std.Io.Writer, xs: []const record.Pair) !void {
    try w.writeAll("{");
    for (xs, 0..) |p, i| try w.print("{s}{s}={s}", .{ if (i == 0) "" else ", ", p.key, p.value });
    try w.writeAll("}");
}

/// What analysing `target` over `files` gives, as text (`Fixture.plain`): the repr of the field `out` of the `OutInfo` it returns
/// (`ok` when it returns none), then one line for each record of its actions (`describe`); or `error: <message>`.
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
    for (d.collection.providers) |p| {
        if (std.mem.eql(u8, p.provider.name orelse "", "OutInfo")) break try eval.value.writeRepr(&out.writer, p.values[0], 0);
    } else try out.writer.writeAll("ok");
    for (d.actions.records) |r| try out.writer.print("\n{s}", .{try describe(a, r)});
    return f.plain(out.written());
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

/// Expects the analysis of `target` to fail with exactly `message` (`expectOutcome`).
pub fn expectRefused(files: []const [2][]const u8, target: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectOutcome(files, target, try std.mem.concat(arena.allocator(), u8, &.{ "error: ", message }));
}

/// The files of a package `RULES` that loads `defs.bzl` (`bzl`) and declares `build`.
pub fn pkg(comptime bzl: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "defs.bzl", bzl }, .{ "RULES", "load(\":defs.bzl\", \"r\")\n" ++ build } };
}

/// The files of one target `//:t` of a rule `r` whose implementation's body is `body` (indented four spaces, `ctx` in scope), with no
/// attributes; it returns `OutInfo(out = out)` when the body sets `out`. The module defines the record type `R(b = int, a = str)`, the
/// enum type `E("x", "y")` and the provider `P(fields = ["b", "a"])`, which must be globals.
pub fn one(comptime body: []const u8) [2][2][]const u8 {
    return pkg(
        "OutInfo = provider(fields = [\"out\"])\nR = record(b = int, a = str)\nE = enum(\"x\", \"y\")\nP = provider(fields = [\"b\", \"a\"])\n\ndef _impl(ctx):\n    out = None\n" ++ body ++
            "\n    return [DefaultInfo()] + ([] if out == None else [OutInfo(out = out)])\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
}

/// Expects the analysis of `//:t` of `one(body)` to give `want` (`expectOutcome`).
pub fn expectBody(comptime body: []const u8, want: []const u8) !void {
    const fs = comptime one(body);
    return expectOutcome(&fs, "//:t", want);
}

/// Expects the analysis of `//:t` of `one(body)` to fail with `message`.
pub fn expectBodyRefused(comptime body: []const u8, message: []const u8) !void {
    const fs = comptime one(body);
    return expectRefused(&fs, "//:t", message);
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
