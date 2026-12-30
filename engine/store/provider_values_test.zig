//! What analyses give in the provider format (provider_values.zig), each analysed by the kit's fixture (provider_kit_test.zig) and
//! written: every builtin provider read back with each of its fields; Buck2's values of data, transitive sets, projections, dynamic
//! values and definitions as the reader reads them; a diamond's shared node written once; two writes of one analysis equal; a dict's
//! order kept; a chain of ten thousand sets on a small stack; a promise artifact kept as the artifact it resolved to; each value a
//! store cannot keep refused with its path and the rule to change, exactly when the analysis marked the providers not storable; and
//! every allocation refused in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = eval.value.Value;
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const format = @import("provider_format.zig");
const values = @import("provider_values.zig");
const kit = @import("provider_kit_test.zig");
const format_test = @import("provider_format_test.zig");
const t = std.testing;

/// Analyses `target` over `files` in `a` and gives the document its providers are written as, as text (`kit.describe`, `Fixture.plain`),
/// after checking the bytes read back are written to the same bytes again.
fn shown(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    defer f.deinit();
    const d = try f.analyse(target);
    try t.expect(d.collection.storable);
    var refusal: values.Refusal = .{};
    const bytes = values.write(a, d.in(), &refusal) catch |e| {
        if (e == error.Unstorable) std.debug.print("refused: {s}\n", .{refusal.message});
        return e;
    };
    var diag: format.Diagnostic = .{};
    const doc = try format.decode(a, bytes, &diag);
    try t.expectEqualSlices(u8, bytes, try format.encode(a, doc));
    return f.plain(try kit.describe(a, doc));
}

/// The refusal `write` gives for `target` over `files`, with the configuration written `{L}`; checks the analysis marked the providers
/// not storable.
fn refused(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: kit.Fixture = undefined;
    try f.init(a, files);
    defer f.deinit();
    const d = try f.analyse(target);
    try t.expect(!d.collection.storable);
    var refusal: values.Refusal = .{};
    try t.expectError(error.Unstorable, values.write(a, d.in(), &refusal));
    return f.plain(refusal.message);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What is kept.

const builtins_bzl =
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _impl(ctx):
    \\    t = ctx.label.raw_target()
    \\    cfg = ConfigurationInfo(constraints = {}, values = {"a.b": "1"})
    \\    plain = ConfigurationInfo(constraints = {}, values = {})
    \\    s = ConstraintSettingInfo(label = t)
    \\    v = ConstraintValueInfo(setting = s, label = t)
    \\    executor = CommandExecutorConfig(local_enabled = True, remote_enabled = False)
    \\    p = ExecutionPlatformInfo(label = t, configuration = plain, executor_config = executor)
    \\    rollout = DepOnlyIncompatibleRollout(target_patterns = ["root//foo/..."], exclusions = [])
    \\    worker = WorkerInfo(exe = ["w"])
    \\    return [
    \\        DefaultInfo(default_output = test_artifact("x"), sub_targets = {"s": [DefaultInfo()]}),
    \\        RunInfo(args = ["r", test_artifact("y")]),
    \\        TemplatePlaceholderInfo(unkeyed_variables = {"cc": "gcc"}),
    \\        LocalResourceInfo(setup = ["s"], resource_env_vars = {"A": "B"}, setup_timeout_seconds = 1.5),
    \\        worker,
    \\        WorkerRunInfo(worker = worker, exe = ["e"]),
    \\        ValidationInfo(validations = [ValidationSpec(name = "v", validation_result = test_artifact("r"))]),
    \\        InstallInfo(installer = ctx.label, files = {"f": test_artifact("i")}),
    \\        ExternalRunnerTestInfo(type = "custom", command = ["c"], local_resources = {"r": None}, required_local_resources = [RequiredTestLocalResource("r")], default_executor = executor),
    \\        s,
    \\        v,
    \\        cfg,
    \\        PlatformInfo(label = "p", configuration = plain),
    \\        p,
    \\        ExecutionPlatformRegistrationInfo(platforms = [p], fallback = "error"),
    \\        rollout,
    \\        DepOnlyIncompatibleInfo(custom_soft_errors = {"e": rollout}),
    \\    ]
    \\
    \\r = rule(impl = _impl, attrs = {})
    \\
;

test "provider values: every builtin provider is written and read back, each with every field it has, and to the same bytes again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.pkg(builtins_bzl, "r(name = \"t\")\n"));
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    var refusal: values.Refusal = .{};
    const bytes = try values.write(a, d.in(), &refusal);
    var diag: format.Diagnostic = .{};
    const doc = try format.decode(a, bytes, &diag);
    try t.expectEqualSlices(u8, bytes, try format.encode(a, doc));
    // One provider read back for each builtin, by its name, with its fields in its order.
    try t.expectEqual(analysis.builtin.all.len, doc.providers.len);
    for (analysis.builtin.all) |p| {
        const i = for (doc.providers) |i| {
            if (std.mem.eql(u8, i.name, p.name.?)) break i;
        } else return error.TestUnexpectedResult;
        try t.expectEqualStrings("", i.module);
        try t.expectEqual(p.fields.len, i.fields.len);
        for (p.fields, i.fields) |x, y| try t.expectEqualStrings(x.name, y.name);
    }
    // And the values each holds.
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={"s": collection[:DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])]} default_outputs=[artifact <src root// x>] other_outputs=[]
        \\provider :RunInfo args=cmd_args(["r", artifact <src root// y>], hidden=[])
        \\provider :TemplatePlaceholderInfo unkeyed_variables={"cc": "gcc"} keyed_variables={}
        \\provider :LocalResourceInfo setup=cmd_args(["s"], hidden=[]) resource_env_vars={"A": "B"} setup_timeout_seconds=float(3ff8000000000000)
        \\provider :WorkerInfo exe=cmd_args(["w"], hidden=[]) env=None concurrency=None streaming=None supports_bazel_remote_persistent_worker_protocol=False
        \\provider :WorkerRunInfo worker=:WorkerInfo(exe=cmd_args(["w"], hidden=[]), env=None, concurrency=None, streaming=None, supports_bazel_remote_persistent_worker_protocol=False) remote_worker=None exe=cmd_args(["e"], hidden=[])
        \\provider :ValidationInfo validations=[validation_spec{name="v", validation_result=artifact <src root// r>, optional=False}]
        \\provider :InstallInfo installer=label/providers root//pkg:t ({L}) files={"f": artifact <src root// i>}
        \\provider :ExternalRunnerTestInfo test_type="custom" command=["c"] env=None labels=None contacts=None use_project_relative_paths=None run_from_project_root=None default_executor=command_executor_config{local_enabled=True, remote_enabled=False} exec_group=None executor_overrides=None local_resources={"r": None} required_local_resources=[required_test_local_resource{name="r", listing=True, execution=True}] worker=None supports_test_execution_caching=None
        \\provider :ConstraintSettingInfo label=label/target root//pkg:t ({L}) default=None
        \\provider :ConstraintValueInfo setting=:ConstraintSettingInfo(label=label/target root//pkg:t ({L}), default=None) label=label/unconfigured root//pkg:t ({L})
        \\provider :ConfigurationInfo constraints={} values={"a.b": "1"} root_values={}
        \\provider :PlatformInfo label="p" configuration=:ConfigurationInfo(constraints={}, values={}, root_values={})
        \\provider :ExecutionPlatformInfo label=label/target root//pkg:t ({L}) configuration=:ConfigurationInfo(constraints={}, values={}, root_values={}) executor_config=command_executor_config{local_enabled=True, remote_enabled=False}
        \\provider :ExecutionPlatformRegistrationInfo platforms=[:ExecutionPlatformInfo(label=label/target root//pkg:t ({L}), configuration=:ConfigurationInfo(constraints={}, values={}, root_values={}), executor_config=command_executor_config{local_enabled=True, remote_enabled=False})] fallback="error" exec_marker_constraint=None
        \\provider :DepOnlyIncompatibleRollout target_patterns=["root//foo/..."] exclusions=[]
        \\provider :DepOnlyIncompatibleInfo custom_soft_errors={"e": :DepOnlyIncompatibleRollout(target_patterns=["root//foo/..."], exclusions=[])}
        \\
    , try f.plain(try kit.describe(a, doc)));
}

const data_bzl =
    \\R = record(a = int)
    \\E = enum("x", "y")
    \\
    \\def _project(v):
    \\    return v
    \\
    \\def _count(children, v):
    \\    n = 1
    \\    for c in children:
    \\        n += c
    \\    return n
    \\
    \\S = transitive_set(args_projections = {"p": _project}, json_projections = {"j": _project}, reductions = {"n": _count})
    \\
    \\def helper(ctx):
    \\    return []
    \\
    \\b = rule(impl = helper, attrs = {})
    \\
    \\OutInfo = provider(fields = ["out"])
    \\DepInfo = provider(fields = ["d"])
    \\
    \\def _dep(ctx):
    \\    return [DefaultInfo(), DepInfo(d = 1)]
    \\
    \\d = rule(impl = _dep, attrs = {})
    \\
    \\def _impl(ctx):
    \\    leaf = ctx.actions.tset(S, value = "v")
    \\    s = ctx.actions.tset(S, value = "w", children = [leaf])
    \\    o = ctx.actions.declare_output("o")
    \\    w = ctx.actions.write("w.txt", "hi")
    \\    dir = ctx.actions.copied_dir("dir", {"f": test_artifact("x")})
    \\    late = ctx.actions.declare_output("late")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [late.as_output()], f = _step)
    \\    n = ctx.actions.declare_output("n")
    \\    value = ctx.actions.dynamic_output_new(_new(out = n.as_output()))
    \\    c = cmd_args("a", test_artifact("y"), hidden = [o], delimiter = ",", format = "--x={}", prepend = "-I", quote = "shell", absolute_prefix = "/p/", absolute_suffix = ".s", ignore_artifacts = True, relative_to = (test_artifact("z"), 1), parent = 2, replace_regex = [("a+", "b")])
    \\    ctx.actions.run(["tool", o.as_output()], category = "make")
    \\    assoc = ctx.actions.write("assoc.txt", cmd_args(test_artifact("a")), with_inputs = True)
    \\    out = [
    \\        None, True, 1, -(1 << 70), 0.5, "s", (1, 2), {"k": [1]}, set([2, 1]), struct(z = 1, a = 2),
    \\        R(a = 1), E("y"), range(1, 10, 3),
    \\        OutInfo(out = 1),
    \\        ctx.label, ctx.label.configured_target(), ctx.label.raw_target(), ctx.label.path, ctx.attrs.dep, ctx.attrs.dep.label,
    \\        test_artifact("x").project("inc/x.h", hide_prefix = True), o, w, dir, late, o.as_output(), assoc,
    \\        c, cmd_args(), cmd_args(test_artifact("y"), o, test_artifact("z")).inputs, cmd_args(s.project_as_args("p")).inputs, ctx.actions.write_json("j.json", {"a": o}, with_inputs = True),
    \\        s, s.project_as_args("p"), s.project_as_args("p", ordering = "postorder"), s.project_as_args("p", ordering = "topological"),
    \\        s.project_as_args("p", ordering = "bfs"), s.project_as_json("j", ordering = "dfs"), s.reduce("n"),
    \\        helper, b, S, value,
    \\        ValidationSpec(name = "v", validation_result = test_artifact("r"), optional = True),
    \\        CommandExecutorConfig(local_enabled = True, remote_enabled = False),
    \\        RequiredTestLocalResource("r", listing = False),
    \\    ]
    \\    return [DefaultInfo(), OutInfo(out = out)]
    \\
    \\def _step(ctx, artifacts, outputs):
    \\    return []
    \\
    \\def _new_impl(actions, out):
    \\    actions.write(out, "n")
    \\    return []
    \\
    \\_new = dynamic_actions(impl = _new_impl, attrs = {"out": dynattrs.output()})
    \\
    \\r = rule(impl = _impl, attrs = {"dep": attrs.dep()})
    \\
;

test "provider values: Buck2's values of data, artifacts, command lines, sets, projections, definitions and dynamic values are kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try shown(a, &kit.pkg(data_bzl, "load(\":defs.bzl\", \"d\")\nr(name = \"t\", dep = \":dep\")\nd(name = \"dep\")\n"), "//pkg:t");
    try t.expectEqualStrings(
        \\node 0 root//pkg/defs.bzl:S by root//pkg:t ({L}) #0 children [] value "v" projections ["v", "v"] reductions [1]
        \\node 1 root//pkg/defs.bzl:S by root//pkg:t ({L}) #1 children [0] value "w" projections ["w", "w"] reductions [2]
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[None, True, 1, big(-400000000000000000), float(3fe0000000000000), "s", (1, 2), {"k": [1]}, set(2, 1), struct(z=1, a=2), record R(a=1), enum E[1]=y, range(1, 10, 3), root//pkg/defs.bzl:OutInfo(out=1), label/providers root//pkg:t ({L}), label/configured_target root//pkg:t ({L}), label/target root//pkg:t ({L}), cellpath root//pkg, dep root//pkg:dep ({L}), label/providers root//pkg:dep ({L}), artifact <src root// x projected inc/x.h hidden 1>, artifact <out root//pkg:t ({L}) o hidden 0 file_or_directory content_based action 2>, artifact <out root//pkg:t ({L}) w.txt hidden 0 file content_based action 0>, artifact <out root//pkg:t ({L}) dir hidden 0 directory content_based action 1>, artifact <out root//pkg:t ({L}) late hidden 0 file_or_directory content_based dynamic 0>, output <out root//pkg:t ({L}) o hidden 0 file_or_directory content_based action 2>, artifact <out root//pkg:t ({L}) assoc.txt hidden 0 file content_based action 3 with artifact <src root// a>>, cmd_args(["a", artifact <src root// y>], hidden=[artifact <out root//pkg:t ({L}) o hidden 0 file_or_directory content_based action 2>], options=<relative_to=artifact <src root// z> parent=2 relative_to_parent=1 ignore_artifacts=true salt_hidden=false quote=true absolute_prefix="/p/" absolute_suffix=".s" delimiter="," format="--x={}" prepend="-I" replace("a+", "b")>), cmd_args([], hidden=[]), command_line_inputs{artifacts=[artifact <src root// y>, artifact <out root//pkg:t ({L}) o hidden 0 file_or_directory content_based action 2>, artifact <src root// z>], groups=[]}, command_line_inputs{artifacts=[], groups=[]}, write_json_cli_args{artifact=artifact <out root//pkg:t ({L}) j.json hidden 0 file content_based action 4>, content={"a": artifact <out root//pkg:t ({L}) o hidden 0 file_or_directory content_based action 2>}}, tset #1, projection args #1[0] preorder, projection args #1[0] postorder, projection args #1[0] topological, projection args #1[0] bfs, projection json #1[1] dfs, 2, fn def root//pkg/defs.bzl:helper, fn rule root//pkg/defs.bzl:b, fn transitive_set root//pkg/defs.bzl:S, dynamic root//pkg:t ({L}) #1, validation_spec{name="v", validation_result=artifact <src root// r>, optional=True}, command_executor_config{local_enabled=True, remote_enabled=False}, required_test_local_resource{name="r", listing=False, execution=True}]
        \\action write w.txt
        \\action symlinked_dir dir
        \\action make -
        \\action write assoc.txt
        \\action write_json j.json
        \\
    , text);
}

const diamond_bzl =
    \\S = transitive_set()
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _impl(ctx):
    \\    d = ctx.actions.tset(S, value = "d")
    \\    b = ctx.actions.tset(S, value = "b", children = [d])
    \\    c = ctx.actions.tset(S, value = "c", children = [d])
    \\    a = ctx.actions.tset(S, value = "a", children = [b, c])
    \\    return [DefaultInfo(), OutInfo(out = [a, d])]
    \\
    \\r = rule(impl = _impl, attrs = {})
    \\
;

test "provider values: a diamond of sets writes the node both arms share once, and each node after the nodes it refers to" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        \\node 0 root//pkg/defs.bzl:S by root//pkg:t ({L}) #0 children [] value "d" projections [] reductions []
        \\node 1 root//pkg/defs.bzl:S by root//pkg:t ({L}) #1 children [0] value "b" projections [] reductions []
        \\node 2 root//pkg/defs.bzl:S by root//pkg:t ({L}) #2 children [0] value "c" projections [] reductions []
        \\node 3 root//pkg/defs.bzl:S by root//pkg:t ({L}) #3 children [1, 2] value "a" projections [] reductions []
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[tset #3, tset #0]
        \\
    , try shown(a, &kit.pkg(diamond_bzl, "r(name = \"t\")\n"), "//pkg:t"));
}

const deps_bzl =
    \\S = transitive_set()
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _impl(ctx):
    \\    children = [d[OutInfo].out for d in ctx.attrs.deps]
    \\    return [DefaultInfo(), OutInfo(out = ctx.actions.tset(S, value = ctx.label.name, children = children))]
    \\
    \\r = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
    \\
;

test "provider values: sets of other targets are written with the target's own, each once, a dependency's providers by its label" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = "r(name = \"t\", deps = [\":b\", \":c\"])\nr(name = \"b\", deps = [\":d\"])\nr(name = \"c\", deps = [\":d\"])\nr(name = \"d\")\n";
    try t.expectEqualStrings(
        \\node 0 root//pkg/defs.bzl:S by root//pkg:d ({L}) #0 children [] value "d" projections [] reductions []
        \\node 1 root//pkg/defs.bzl:S by root//pkg:b ({L}) #0 children [0] value "b" projections [] reductions []
        \\node 2 root//pkg/defs.bzl:S by root//pkg:c ({L}) #0 children [0] value "c" projections [] reductions []
        \\node 3 root//pkg/defs.bzl:S by root//pkg:t ({L}) #0 children [1, 2] value "t" projections [] reductions []
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=tset #3
        \\
    , try shown(a, &kit.pkg(deps_bzl, build), "//pkg:t"));
}

test "provider values: two analyses of one target, in two graphs, give equal bytes" {
    var one = std.heap.ArenaAllocator.init(t.allocator);
    defer one.deinit();
    var two = std.heap.ArenaAllocator.init(t.allocator);
    defer two.deinit();
    const files = kit.pkg(data_bzl, "load(\":defs.bzl\", \"d\")\nr(name = \"t\", dep = \":dep\")\nd(name = \"dep\")\n");
    try t.expectEqualSlices(u8, try kit.written(one.allocator(), &files, "//pkg:t"), try kit.written(two.allocator(), &files, "//pkg:t"));
    const diamond = kit.pkg(diamond_bzl, "r(name = \"t\")\n");
    try t.expectEqualSlices(u8, try kit.written(one.allocator(), &diamond, "//pkg:t"), try kit.written(two.allocator(), &diamond, "//pkg:t"));
}

test "provider values: a dict keeps the order its entries were put in, and a struct its fields' order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[{"b": 1, "a": 2, "c": 3}, {"a": 2, "b": 1, "c": 3}, struct(b=1, a=2)]
        \\
    , try shown(a, &kit.one("", "    x = {\"b\": 1, \"a\": 2}\n    x[\"c\"] = 3\n    out = [x, {\"a\": 2, \"b\": 1, \"c\": 3}, struct(b = 1, a = 2)]"), "//pkg:t"));
}

const chain_bzl =
    \\S = transitive_set()
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _impl(ctx):
    \\    s = ctx.actions.tset(S, value = 0)
    \\    for i in range(1, 10000):
    \\        s = ctx.actions.tset(S, value = i, children = [s])
    \\    return [DefaultInfo(), OutInfo(out = s)]
    \\
    \\r = rule(impl = _impl, attrs = {})
    \\
;

test "provider values: a chain of 10,000 sets is written and read on a 256 KiB stack, each node once, each after its child" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.pkg(chain_bzl, "r(name = \"t\")\n"));
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    const Run = struct {
        a: Allocator,
        in: values.In,
        fn run(r: @This()) anyerror!void {
            var refusal: values.Refusal = .{};
            const bytes = try values.write(r.a, r.in, &refusal);
            var diag: format.Diagnostic = .{};
            const doc = try format.decode(r.a, bytes, &diag);
            try t.expectEqual(10_000, doc.nodes.len);
            for (doc.nodes, 0..) |n, k| {
                try t.expectEqual(@as(i64, @intCast(k)), n.value.?.int);
                try t.expectEqual(@min(k, 1), n.children.len);
            }
        }
    };
    try format_test.onSmallStack(Run{ .a = a, .in = d.in() }, Run.run);
}

test "provider values: every allocation of a write refused in turn gives out of memory, then the bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &kit.pkg(data_bzl, "load(\":defs.bzl\", \"d\")\nr(name = \"t\", dep = \":dep\")\nd(name = \"dep\")\n"));
    defer f.deinit();
    const Run = struct {
        in: values.In,
        pub fn run(r: @This(), a: Allocator) !void {
            var refusal: values.Refusal = .{};
            _ = try values.write(a, r.in, &refusal);
        }
    };
    try kit.everyAllocationFails(Run{ .in = (try f.analyse("//pkg:t")).in() });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What is refused.

/// The message for the target `//pkg:t` of `kit.one(top, body)`, whose providers a store cannot keep: `path` holds `what`.
fn message(comptime path: []const u8, comptime what: []const u8) []const u8 {
    return "the rule `r` of `root//pkg/defs.bzl` returned providers a store cannot keep: `" ++ path ++ "` holds " ++ what ++
        ". Change `r` so that its providers hold data, or a function defined at the top level of a module, in its place";
}

test "provider values: a lambda is refused with its path inside the collection and the rule to change" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = kit.pkg(
        \\MyInfo = provider(fields = ["field"])
        \\
        \\def _impl(ctx):
        \\    return [DefaultInfo(), MyInfo(field = struct(name = "n", callback = lambda x: x))]
        \\
        \\r = rule(impl = _impl, attrs = {})
        \\
    , "r(name = \"t\")\n");
    try t.expectEqualStrings(message("providers[MyInfo].field.callback", "a lambda of `root//pkg/defs.bzl`"), try refused(a, &files, "//pkg:t"));
}

test "provider values: each function a store cannot keep by reference, and each other value it cannot keep, is refused by what it is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top =
        \\def redefined():
        \\    return 1
        \\
        \\first = redefined
        \\
        \\def redefined():
        \\    return 2
        \\
        \\
        \\def _p(v):
        \\    return "x"
        \\
        \\S = transitive_set(args_projections = {"p": _p})
        \\
    ;
    const Case = struct { body: []const u8, want: []const u8 };
    const cases = comptime [_]Case{
        .{ .body = "    def inner():\n        return 1\n    out = [inner]", .want = message("providers[OutInfo].out[0]", "the function `inner` of `root//pkg/defs.bzl`, defined inside another function (a closure)") },
        .{ .body = "    out = {\"k\": first}", .want = message("providers[OutInfo].out[\"k\"]", "the function `redefined` of `root//pkg/defs.bzl`, which no global of its module holds") },
        .{ .body = "    out = {len: 1}", .want = message("providers[OutInfo].out.keys()[0]", "the builtin function `len`") },
        .{ .body = "    out = (1, \"\".join)", .want = message("providers[OutInfo].out[1]", "the method `join`, bound to a value") },
        .{ .body = "    out = set([partial(redefined)])", .want = message("providers[OutInfo].out[0]", "a `partial`") },
        .{ .body = "    out = transitive_set()", .want = message("providers[OutInfo].out", "a transitive set definition no global named") },
        .{ .body = "    out = struct(t = typing.Any)", .want = message("providers[OutInfo].out.t", "a value of type `type`") },
        .{ .body = "    out = json", .want = message("providers[OutInfo].out", "a value of type `namespace`") },
        .{ .body = "    out = ctx.actions", .want = message("providers[OutInfo].out", "a value of type `AnalysisActions`") },
        .{ .body = "    s = ctx.actions.tset(S, value = lambda: 1)\n    out = cmd_args(\"a\", hidden = [s.project_as_args(\"p\")])", .want = message("providers[OutInfo].out.hidden[0].value", "a lambda of `root//pkg/defs.bzl`") },
    };
    inline for (cases) |c| {
        var f: kit.Fixture = undefined;
        const files = kit.one(top, c.body);
        try f.init(a, &files);
        defer f.deinit();
        const d = try f.analyse("//pkg:t");
        try t.expect(!d.collection.storable);
        var refusal: values.Refusal = .{};
        try t.expectError(error.Unstorable, values.write(a, d.in(), &refusal));
        try t.expectEqualStrings(c.want, refusal.message);
    }
}

test "provider values: a value in a set is refused with the path to the set, through each set above it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const top =
        \\def _reduce(children, v):
        \\    return len
        \\
        \\S = transitive_set(reductions = {"r": _reduce})
        \\T = transitive_set()
        \\
    ;
    const in_value = kit.one(top, "    x = ctx.actions.tset(T, value = [lambda: 1])\n    out = struct(s = ctx.actions.tset(T, children = [ctx.actions.tset(T), x]))");
    try t.expectEqualStrings(message("providers[OutInfo].out.s.children[1].value[0]", "a lambda of `root//pkg/defs.bzl`"), try refused(a, &in_value, "//pkg:t"));
    const in_reduction = kit.one(top, "    out = ctx.actions.tset(S, value = 1)");
    try t.expectEqualStrings(message("providers[OutInfo].out.reductions[\"r\"]", "the builtin function `len`"), try refused(a, &in_reduction, "//pkg:t"));
}

test "provider values: a dependency whose own providers a store cannot keep is refused by its label" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = kit.pkg(
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _impl(ctx):
        \\    return [DefaultInfo(), OutInfo(out = ctx.attrs.dep)]
        \\
        \\def _bad(ctx):
        \\    return [DefaultInfo(), OutInfo(out = lambda: 1)]
        \\
        \\r = rule(impl = _impl, attrs = {"dep": attrs.dep()})
        \\bad = rule(impl = _bad, attrs = {})
        \\
    , "load(\":defs.bzl\", \"bad\")\nr(name = \"t\", dep = \":b\")\nbad(name = \"b\")\n");
    try t.expectEqualStrings(message("providers[OutInfo].out", "the dependency `root//pkg:b ({L})`, whose providers a store cannot keep"), try refused(a, &files, "//pkg:t"));
}

/// The flag the analysis of `//pkg:t` gave its providers, whose field `out` holds `None` inside `n` lists, and what `write` gives.
fn nested(a: Allocator, comptime n: []const u8) !struct { storable: bool, refusal: ?[]const u8 } {
    const files = kit.one("", "    out = None\n    for i in range(" ++ n ++ "):\n        out = [out]");
    var f: kit.Fixture = undefined;
    try f.init(a, &files);
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    var refusal: values.Refusal = .{};
    _ = values.write(a, d.in(), &refusal) catch |e| switch (e) {
        error.Unstorable => return .{ .storable = d.collection.storable, .refusal = refusal.message },
        else => return e,
    };
    return .{ .storable = d.collection.storable, .refusal = null };
}

test "provider values: a value nested as deep as a store reads is refused at the depth, one a level less is written, as the analysis marked them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A field's value is at depth 1: None inside 998 lists is at 999, read; inside 999 lists, at 1000, which a reader refuses.
    const fits = try nested(a, "998");
    try t.expect(fits.storable);
    try t.expectEqual(null, fits.refusal);
    const deep = try nested(a, "999");
    try t.expect(!deep.storable);
    try t.expectEqualStrings(message("providers[OutInfo].out" ++ "[0]" ** 999, "a value nested deeper than 1000"), deep.refusal.?);
}

test "provider values: an artifact whose associated artifacts nest as deep as a store reads is refused, as the analysis marks it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    const files = kit.one("", "    out = test_artifact(\"x\")");
    try f.init(a, &files);
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    // Buck2's methods that nest associated artifacts are not here (engine/analysis's artifact.zig): the chain is made in place of
    // `out`, 999 artifacts below the one the field holds, the last at depth 1000.
    const out = d.collection.providers[1];
    const leaf = analysis.Artifact.fromValue(out.values[0]).?;
    var x = leaf;
    for (0..999) |_| x = try analysis.artifact.withAssociated(a, leaf, try a.dupe(*const analysis.Artifact, &.{x}));
    var held = out.*;
    held.values = try a.dupe(eval.value.Value, &.{x.toValue()});
    var c = d.collection.*;
    c.providers = try a.dupe(*analysis.Instance, &.{ d.collection.providers[0], &held });
    analysis.storable.mark(&c, &.{});
    try t.expect(!c.storable);
    var in = d.in();
    in.providers = &c;
    var refusal: values.Refusal = .{};
    try t.expectError(error.Unstorable, values.write(a, in, &refusal));
    try t.expectEqualStrings(message("providers[OutInfo].out", "a value nested deeper than 1000"), refusal.message);
}

test "provider values: every allocation of a refused write refused in turn gives out of memory, then the refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    const files = kit.one("S = transitive_set()\n", "    out = struct(s = ctx.actions.tset(S, children = [ctx.actions.tset(S, value = {\"k\": lambda: 1})]))");
    try f.init(arena.allocator(), &files);
    defer f.deinit();
    const Run = struct {
        in: values.In,
        pub fn run(r: @This(), a: Allocator) !void {
            var refusal: values.Refusal = .{};
            _ = values.write(a, r.in, &refusal) catch |e| switch (e) {
                error.Unstorable => return t.expectEqualStrings(message("providers[OutInfo].out.s.children[0].value[\"k\"]", "a lambda of `root//pkg/defs.bzl`"), refusal.message),
                else => return e,
            };
            return error.TestUnexpectedResult;
        }
    };
    try kit.everyAllocationFails(Run{ .in = (try f.analyse("//pkg:t")).in() });
}

const allocating_bzl =
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _project(v):
    \\    return [v]
    \\
    \\def _reduce(children, v):
    \\    return [v]
    \\
    \\S = transitive_set(args_projections = {"p": _project}, json_projections = {"j": _project}, reductions = {"n": _reduce})
    \\
    \\def _impl(ctx):
    \\    s = ctx.actions.tset(S, value = test_artifact("v"), children = [ctx.actions.tset(S, value = test_artifact("w"))])
    \\    out = [
    \\        s.project_as_args("p"),
    \\        cmd_args(s.project_as_args("p")).inputs,
    \\        cmd_args("a", relative_to = test_artifact("z")),
    \\        DefaultInfo(sub_targets = {"s": [DefaultInfo()]}),
    \\    ]
    \\    return [DefaultInfo(), OutInfo(out = out)]
    \\
    \\r = rule(impl = _impl, attrs = {})
    \\
;

/// Writes what `in` gives, with every allocation refused in turn (`kit.everyAllocationFails`).
const WriteRun = struct {
    in: values.In,
    pub fn run(r: @This(), a: Allocator) !void {
        var refusal: values.Refusal = .{};
        _ = try values.write(a, r.in, &refusal);
    }
};

test "provider values: every allocation of a write refused in turn gives out of memory, then the bytes, for a projection met before its set, projected and reduced lists, the inputs of a projection, a relative_to, a sub-target and an artifact whose associated artifact has its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.pkg(allocating_bzl, "r(name = \"t\")\n"));
    defer f.deinit();
    try kit.everyAllocationFails(WriteRun{ .in = (try f.analyse("//pkg:t")).in() });

    // Buck2's methods do not nest associated artifacts (engine/analysis's artifact.zig): two levels are made in place of `out`.
    var g: kit.Fixture = undefined;
    try g.init(a, &kit.one("", "    out = test_artifact(\"x\")"));
    defer g.deinit();
    const d = try g.analyse("//pkg:t");
    const out = d.collection.providers[1];
    const leaf = analysis.Artifact.fromValue(out.values[0]).?;
    const middle = try analysis.artifact.withAssociated(a, leaf, try a.dupe(*const analysis.Artifact, &.{leaf}));
    const top = try analysis.artifact.withAssociated(a, leaf, try a.dupe(*const analysis.Artifact, &.{middle}));
    var held = out.*;
    held.values = try a.dupe(eval.value.Value, &.{top.toValue()});
    var c = d.collection.*;
    c.providers = try a.dupe(*analysis.Instance, &.{ d.collection.providers[0], &held });
    analysis.storable.mark(&c, &.{});
    try t.expect(c.storable);
    var in = d.in();
    in.providers = &c;
    try kit.everyAllocationFails(WriteRun{ .in = in });
}

test "provider values: every allocation of a write refused in turn gives out of memory, then the refusal, for a value in a set ten sets below the one a field holds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    const files = kit.one("S = transitive_set()\n", "    out = ctx.actions.tset(S, value = lambda: 1)\n    for i in range(10):\n        out = ctx.actions.tset(S, children = [out])");
    try f.init(arena.allocator(), &files);
    defer f.deinit();
    const Run = struct {
        in: values.In,
        pub fn run(r: @This(), a: Allocator) !void {
            var refusal: values.Refusal = .{};
            _ = values.write(a, r.in, &refusal) catch |e| switch (e) {
                error.Unstorable => return t.expectEqualStrings(message("providers[OutInfo].out" ++ ".children[0]" ** 10 ++ ".value", "a lambda of `root//pkg/defs.bzl`"), refusal.message),
                else => return e,
            };
            return error.TestUnexpectedResult;
        }
    };
    try kit.everyAllocationFails(Run{ .in = (try f.analyse("//pkg:t")).in() });
}

/// What `//pkg:t` of `kit.one("", "    out = test_artifact(\"x\")")` writes with `out` holding what `make` gives for its artifact, or the
/// refusal, and whether the analysis marked it storable.
fn writtenHolding(a: Allocator, make: *const fn (Allocator, *const analysis.Artifact) anyerror!Value) !struct { bytes: ?[]const u8, refusal: []const u8, storable: bool } {
    var f: kit.Fixture = undefined;
    const files = kit.one("", "    out = test_artifact(\"x\")");
    try f.init(a, &files);
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    const out = d.collection.providers[1];
    var held = out.*;
    held.values = try a.dupe(Value, &.{try make(a, analysis.Artifact.fromValue(out.values[0]).?)});
    var c = d.collection.*;
    c.providers = try a.dupe(*analysis.Instance, &.{ d.collection.providers[0], &held });
    analysis.storable.mark(&c, &.{});
    var in = d.in();
    in.providers = &c;
    var refusal: values.Refusal = .{};
    const bytes = values.write(a, in, &refusal) catch |e| switch (e) {
        error.Unstorable => null,
        else => return e,
    };
    return .{ .bytes = bytes, .refusal = refusal.message, .storable = c.storable };
}

fn promised(a: Allocator, to: ?*const analysis.Artifact) !Value {
    const p = try a.create(analysis.artifact.Promise);
    p.* = .{ .id = "anon//:a (anon: 0123456789abcdef) (<unspecified>)#0", .resolved = to };
    return analysis.artifact.promiseValue(a, .{ .promise = p, .declared_at = null });
}

test "provider values: a resolved promise artifact is written as the artifact it resolved to, held or associated (defect: refused)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Make = struct {
        fn itself(_: Allocator, x: *const analysis.Artifact) anyerror!Value {
            return x.toValue();
        }
        fn promise(b: Allocator, x: *const analysis.Artifact) anyerror!Value {
            return promised(b, x);
        }
        fn carrying(b: Allocator, x: *const analysis.Artifact) anyerror!Value {
            return (try analysis.artifact.withAssociated(b, x, try b.dupe(*const analysis.Artifact, &.{x}))).toValue();
        }
        fn carryingPromise(b: Allocator, x: *const analysis.Artifact) anyerror!Value {
            return (try analysis.artifact.withAssociated(b, x, try b.dupe(*const analysis.Artifact, &.{analysis.Artifact.fromValue(try promised(b, x)).?}))).toValue();
        }
    };
    const plain = try writtenHolding(a, Make.itself);
    const via = try writtenHolding(a, Make.promise);
    try t.expect(via.storable);
    try t.expectEqualSlices(u8, plain.bytes.?, via.bytes.?);
    const carrying = try writtenHolding(a, Make.carrying);
    const carrying_promise = try writtenHolding(a, Make.carryingPromise);
    try t.expect(carrying_promise.storable);
    try t.expectEqualSlices(u8, carrying.bytes.?, carrying_promise.bytes.?);
}

test "provider values: a promise artifact no anon target resolved is refused by its id, as the analysis marks it (defect: written)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Make = struct {
        fn unresolved(b: Allocator, _: *const analysis.Artifact) anyerror!Value {
            return promised(b, null);
        }
    };
    const r = try writtenHolding(a, Make.unresolved);
    try t.expect(!r.storable);
    try t.expect(r.bytes == null);
    try t.expectEqualStrings(message("providers[OutInfo].out", "the promise artifact `anon//:a (anon: 0123456789abcdef) (<unspecified>)#0`, which no anon target resolved"), r.refusal);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Artifact tags.

const tags_body =
    \\    a = ctx.actions.artifact_tag()
    \\    b = ctx.actions.artifact_tag()
    \\    x = test_artifact("x")
    \\    out = [a, b, a, a.tag_artifacts(cmd_args("-I", x)), b.tag_inputs({"k": x}), a.tag_inputs("s"), {a: b.tag_artifacts([x]), b: [a]}, cmd_args(b.tag_artifacts(x), "y")]
;

test "provider values: artifact tags and the values they tag are kept, each tag by its owner and number: a tagged command line and value, tags in a list and as a dict's keys, a tagged artifact in a cmd_args" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try shown(a, &kit.one("", tags_body), "//pkg:t");
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[tag root//pkg:t ({L})#0, tag root//pkg:t ({L})#1, tag root//pkg:t ({L})#0, tagged command_line{value=cmd_args(["-I", artifact <src root// x>], hidden=[]), tag=root//pkg:t ({L})#0, inputs_only=false}, tagged value{value={"k": artifact <src root// x>}, tag=root//pkg:t ({L})#1, inputs_only=true}, tagged command_line{value="s", tag=root//pkg:t ({L})#0, inputs_only=true}, {tag root//pkg:t ({L})#0: tagged value{value=[artifact <src root// x>], tag=root//pkg:t ({L})#1, inputs_only=false}, tag root//pkg:t ({L})#1: [tag root//pkg:t ({L})#0]}, cmd_args([tagged command_line{value=artifact <src root// x>, tag=root//pkg:t ({L})#1, inputs_only=false}, "y"], hidden=[])]
        \\
    , text);
}

test "provider values: the tags of two analyses of one target are written alike, and the tags of two targets are two" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = kit.pkg(
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _impl(ctx):
        \\    t = ctx.actions.artifact_tag()
        \\    return [DefaultInfo(), OutInfo(out = [t, t.tag_inputs("s")] + ([ctx.attrs.dep[OutInfo].out[0]] if ctx.attrs.dep else []))]
        \\
        \\r = rule(impl = _impl, attrs = {"dep": attrs.option(attrs.dep(), default = None)})
        \\
    , "r(name = \"t\", dep = \":u\")\nr(name = \"u\")\n");
    try t.expectEqualSlices(u8, try kit.written(a, &files, "//pkg:t"), try kit.written(a, &files, "//pkg:t"));
    const text = try shown(a, &files, "//pkg:t");
    try t.expect(std.mem.indexOf(u8, text, "out=[tag root//pkg:t ({L})#0, tagged command_line{value=\"s\", tag=root//pkg:t ({L})#0, inputs_only=true}, tag root//pkg:u ({L})#0]") != null);
}

test "provider values: a value a tag tagged that a store cannot keep is refused with its path below the tagged value, as the analysis marks it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = kit.one("", "    t = ctx.actions.artifact_tag()\n    out = [t, t.tag_artifacts(struct(f = lambda: 1))]");
    try t.expectEqualStrings(message("providers[OutInfo].out[1].value.f", "a lambda of `root//pkg/defs.bzl`"), try refused(a, &files, "//pkg:t"));
    const in_list = kit.one("", "    t = ctx.actions.artifact_tag()\n    out = {\"k\": t.tag_inputs([1, len])}");
    try t.expectEqualStrings(message("providers[OutInfo].out[\"k\"].value[1]", "the builtin function `len`"), try refused(a, &in_list, "//pkg:t"));
}

test "provider values: every allocation of a write of artifact tags and tagged values refused in turn gives out of memory, then the bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &kit.one("", tags_body));
    defer f.deinit();
    try kit.everyAllocationFails(WriteRun{ .in = (try f.analyse("//pkg:t")).in() });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The project root, cell roots and attrs.arg values.

/// The target `//pkg:t`, whose `flags` (`attrs.list(attrs.arg())`) are `flags`, giving the project root, its cell's root, its flags and
/// a command line of its first flag and the project root.
fn argsFiles(comptime flags: []const u8) [2][2][]const u8 {
    return kit.pkg(
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _impl(ctx):
        \\    return [DefaultInfo(), OutInfo(out = [ctx.label.project_root, ctx.label.cell_root, ctx.attrs.flags, cmd_args(ctx.attrs.flags[0], ctx.label.project_root)])]
        \\
        \\r = rule(impl = _impl, attrs = {"flags": attrs.list(attrs.arg())})
        \\
    , "r(name = \"t\", flags = " ++ flags ++ ")\n");
}

test "provider values: the project root, a cell root and attrs.arg values whose parts are all literal are kept, as Buck2's C/C++ compile steps hold them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try shown(a, &argsFiles("[\"-O2\", \"-c\"]"), "//pkg:t");
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[project_root{}, cell_root{cell="root"}, [resolved_string_with_macros{parts=["-O2"], anon_target_compatible=False}, resolved_string_with_macros{parts=["-c"], anon_target_compatible=False}], cmd_args([resolved_string_with_macros{parts=["-O2"], anon_target_compatible=False}, project_root{}], hidden=[])]
        \\
    , text);
    // What version 2 holds only: the document is of version 2.
    try t.expectEqual(2, (try kit.written(a, &argsFiles("[\"-O2\", \"-c\"]"), "//pkg:t"))[3]);
}

test "provider values: an attrs.arg value's source macro is kept as a macro object of the artifact it resolved to (defect: refused as a value a store cannot keep)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try shown(a, &argsFiles("[\"-O2\", \"-I$(source defs.bzl)\"]"), "//pkg:t");
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=[project_root{}, cell_root{cell="root"}, [resolved_string_with_macros{parts=["-O2"], anon_target_compatible=False}, resolved_string_with_macros{parts=["-I", macro{write_to_file=False, source=artifact <src root//pkg defs.bzl>}], anon_target_compatible=False}], cmd_args([resolved_string_with_macros{parts=["-O2"], anon_target_compatible=False}, project_root{}], hidden=[])]
        \\
    , text);
}

test "provider values: an attrs.arg value's macros are kept with what each resolved to: a location its target's DefaultInfo, an exe or a placeholder its value, a query its result's labels and outputs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    const files = argsFiles("[\"-O2\"]");
    try f.init(a, &files);
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    // The value is made in place of `out`: a location of the target's own `DefaultInfo`, written to a file; a placeholder's value; a
    // query's result. The conversion reads what each macro resolved to, not the macro: each here is `$(cc)`.
    const x = try analysis.artifact.source(a, .{ .package = .{ .cell = "root", .path = "" }, .path = "x" });
    const outputs = [_]Value{x};
    const results = [_][]const Value{&outputs};
    const q: analysis.macros.QueryValue = .{ .expansion = .outputs, .separator = ",", .targets = &.{"root//pkg:t"}, .outputs = &results };
    const parts = [_]analysis.macros.Part{
        .{ .literal = "-I" },
        .{ .macro = .{ .macro = .{ .write_to_file = true, .what = .{ .unkeyed = "cc" } }, .value = .{ .location = d.collection.providers[0] } } },
        .{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .arg = .{ .string = "clang" } } } },
        .{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .query = &q } } },
    };
    const r = try a.create(analysis.macros.Resolved);
    r.* = .{ .parts = &parts };
    var held = d.collection.providers[1].*;
    held.values = try a.dupe(Value, &.{r.toValue()});
    var c = d.collection.*;
    c.providers = try a.dupe(*analysis.Instance, &.{ d.collection.providers[0], &held });
    analysis.storable.mark(&c, &.{});
    try t.expect(c.storable);
    var in = d.in();
    in.providers = &c;
    var refusal: values.Refusal = .{};
    const bytes = try values.write(a, in, &refusal);
    try t.expectEqual(2, bytes[3]);
    var diag: format.Diagnostic = .{};
    const doc = try format.decode(a, bytes, &diag);
    try t.expectEqualSlices(u8, bytes, try format.encode(a, doc));
    try t.expectEqualStrings(
        \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
        \\provider root//pkg/defs.bzl:OutInfo out=resolved_string_with_macros{parts=["-I", macro{write_to_file=True, location=:DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])}, macro{write_to_file=False, arg="clang"}, macro{write_to_file=False, query=query_result{expansion="query_outputs", separator=",", targets=["root//pkg:t"], outputs=[[artifact <src root// x>]]}}], anon_target_compatible=False}
        \\
    , try kit.describe(a, doc));
    // Every allocation of the same write refused in turn gives out of memory, then the bytes: each macro's value and each part of the
    // query's result.
    try kit.everyAllocationFails(WriteRun{ .in = in });
}

/// The flag the analysis of `//pkg:t` gave its providers, whose field `out` holds its `attrs.arg` value `flag` inside `n` lists, and
/// the refusal `write` gives, if any.
fn argNested(a: Allocator, comptime flag: []const u8, comptime n: []const u8) !struct { storable: bool, refusal: ?[]const u8 } {
    const files = kit.pkg(
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _impl(ctx):
        \\    out = ctx.attrs.flag
        \\    for i in range(
    ++ n ++ "):\n        out = [out]\n    return [DefaultInfo(), OutInfo(out = out)]\n\nr = rule(impl = _impl, attrs = {\"flag\": attrs.arg()})\n", "r(name = \"t\", flag = " ++ flag ++ ")\n");
    var f: kit.Fixture = undefined;
    try f.init(a, &files);
    defer f.deinit();
    const d = try f.analyse("//pkg:t");
    var refusal: values.Refusal = .{};
    _ = values.write(a, d.in(), &refusal) catch |e| switch (e) {
        error.Unstorable => return .{ .storable = d.collection.storable, .refusal = try f.plain(refusal.message) },
        else => return e,
    };
    return .{ .storable = d.collection.storable, .refusal = null };
}

test "provider values: an attrs.arg value is refused as deep where a reader would not read its parts, or what a macro resolved to, as the analysis marks it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Inside 996 lists the value is at depth 997 and its parts at 999, read; inside 997 they would be at 1000.
    const literal = "\"-O2\"";
    const fits = try argNested(a, literal, "996");
    try t.expect(fits.storable);
    try t.expectEqual(null, fits.refusal);
    const deep = try argNested(a, literal, "997");
    try t.expect(!deep.storable);
    try t.expectEqualStrings(message("providers[OutInfo].out" ++ "[0]" ** 997, "a value nested deeper than 1000"), deep.refusal.?);
    // A macro's object is two levels below the value, and the outputs of a query four below that: a macro is refused at its object
    // where that would be at 1000, whatever it resolved to.
    const macro = "\"-I$(source defs.bzl)\"";
    const macro_fits = try argNested(a, macro, "992");
    try t.expect(macro_fits.storable);
    try t.expectEqual(null, macro_fits.refusal);
    const macro_deep = try argNested(a, macro, "993");
    try t.expect(!macro_deep.storable);
    try t.expectEqualStrings(message("providers[OutInfo].out" ++ "[0]" ** 993 ++ ".parts[1]", "a value nested deeper than 1000"), macro_deep.refusal.?);
}

test "provider values: every allocation of a write of the roots and attrs.arg values refused in turn gives out of memory, then the bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &argsFiles("[\"-O2\", \"-I$(source defs.bzl)\"]"));
    defer f.deinit();
    try kit.everyAllocationFails(WriteRun{ .in = (try f.analyse("//pkg:t")).in() });
}
