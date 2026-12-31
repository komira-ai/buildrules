//! An anon target's attributes: the name, each type's coercion and refusal, defaults, and the checks of the dict.

const std = @import("std");
const analysis = @import("analysis");
const kit = @import("kit_test.zig");

/// An anon rule `echo` whose attribute `v` has the type `ty`; it gives `P(x = ctx.attrs.v)`.
fn echo(comptime ty: []const u8) []const u8 {
    return
    \\def _echo_impl(ctx):
    \\    return [DefaultInfo(), P(x = ctx.attrs.v)]
    \\
    \\echo = anon_rule(impl = _echo_impl, attrs = {"v":
    ++ ty ++
        \\}, artifact_promise_mappings = {})
        \\
    ;
}

/// The body that asks for `echo` with `v = <value>` and gives the `x` it got.
fn given(comptime value: []const u8) []const u8 {
    return "    return ctx.actions.anon_target(echo, {\"v\": " ++ value ++ "}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])";
}

/// Expects `echo` of type `ty` given `value` to give `want` (its repr).
fn expectGiven(comptime ty: []const u8, comptime value: []const u8, want: []const u8) !void {
    try kit.expectBody(comptime echo(ty), comptime given(value), want);
}

/// Expects `echo` of type `ty` given `value` to be refused, the attribute named, with `why`.
fn expectRefused(comptime ty: []const u8, comptime value: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const message = try std.mem.concat(arena.allocator(), u8, &.{ "Error coercing attribute `v`\n\nCaused by:\n    ", why });
    try kit.expectBodyRefused(comptime echo(ty), comptime given(value), message);
}

test "anon attr: any takes None, bools, ints, strings, and lists, tuples and dicts of those (defect: one of them refused)" {
    try expectGiven("attrs.any()", "None", "None");
    try expectGiven("attrs.any()", "[True, 1, \"s\", (False, -2), {\"k\": [None]}]", "[True, 1, \"s\", (False, -2), {\"k\": [None]}]");
}

test "anon attr: any takes a value it has no literal for as its str text, as Buck2 does (defect: the value refused)" {
    try expectGiven("attrs.any()", "[struct(a = 1)]", "[\"struct(a=1)\"]");
}

test "anon attr: bool, int and string take their values and refuse others in Buck2's words (defect: a string taken as an int)" {
    try expectGiven("attrs.bool()", "True", "True");
    try expectGiven("attrs.int()", "7", "7");
    try expectGiven("attrs.string()", "\"s\"", "\"s\"");
    try expectRefused("attrs.bool()", "1", "Expected value of type `bool`, got value with type `int` (value was `1`)");
    try expectRefused("attrs.int()", "\"7\"", "Expected value of type `int`, got value with type `string` (value was `\"7\"`)");
    try expectRefused("attrs.string()", "1", "Expected value of type `string`, got value with type `int` (value was `1`)");
}

test "anon attr: an enum takes a variant in any case, lowercased, and refuses another naming the variants (defect: case kept)" {
    try expectGiven("attrs.enum([\"a\", \"b\"])", "\"B\"", "\"b\"");
    try expectRefused("attrs.enum([\"a\", \"b\"])", "\"C\"", "enum called with `c`, only allowed: `a`, `b`");
    try expectRefused("attrs.enum([\"a\"])", "1", "Expected value of type `string`, got value with type `int` (value was `1`)");
}

test "anon attr: a list takes a list or a tuple, each item coerced (defect: a tuple refused)" {
    try expectGiven("attrs.list(attrs.int())", "(1, 2)", "[1, 2]");
    try expectRefused("attrs.list(attrs.int())", "1", "Expected value of type `list`, got value with type `int` (value was `1`)");
    try expectRefused("attrs.list(attrs.int())", "[\"x\"]", "Expected value of type `int`, got value with type `string` (value was `\"x\"`)");
}

test "anon attr: a tuple is padded with None and refuses one longer than its type (defect: the short one refused)" {
    try expectGiven("attrs.tuple(attrs.int(), attrs.option(attrs.int()))", "[1]", "(1, None)");
    try expectRefused("attrs.tuple(attrs.int())", "(1, 2)", "Expected value of type `Tuple of at most length 1`, got value with type `tuple` (value was `(1, 2)`)");
    try expectRefused("attrs.tuple(attrs.int())", "1", "Expected value of type `tuple`, got value with type `int` (value was `1`)");
}

test "anon attr: a dict keeps its order, and a sorted one is sorted by key (defect: the sorted one kept in order)" {
    try expectGiven("attrs.dict(attrs.string(), attrs.int())", "{\"b\": 1, \"a\": 2}", "{\"b\": 1, \"a\": 2}");
    try expectGiven("attrs.dict(attrs.string(), attrs.int(), sorted = True)", "{\"b\": 1, \"c\": 3, \"a\": 2}", "{\"a\": 2, \"b\": 1, \"c\": 3}");
    try expectRefused("attrs.dict(attrs.string(), attrs.int())", "[]", "Expected value of type `dict`, got value with type `list` (value was `[]`)");
}

test "anon attr: one_of takes the first alternative that takes the value, else names each refusal (defect: the last tried kept)" {
    try expectGiven("attrs.one_of(attrs.int(), attrs.string())", "\"s\"", "\"s\"");
    try expectRefused("attrs.one_of(attrs.int(), attrs.bool())", "\"s\"", "one_of fails, the errors against each alternative in turn were:\nExpected value of type `int`, got value with type `string` (value was `\"s\"`)\nExpected value of type `bool`, got value with type `string` (value was `\"s\"`)");
    try expectRefused("attrs.one_of(attrs.int())", "\"s\"", "Expected value of type `int`, got value with type `string` (value was `\"s\"`)");
    try expectRefused("attrs.one_of()", "\"s\"", "Used one_of with an empty list.");
}

test "anon attr: an option takes None or what its type takes (defect: None refused)" {
    try expectGiven("attrs.option(attrs.int())", "None", "None");
    try expectGiven("attrs.option(attrs.int())", "3", "3");
}

test "anon attr: a label takes a TargetLabel or a ProvidersLabel, and gives a ProvidersLabel (defect: a configured Label taken)" {
    try expectGiven("attrs.label()", "ctx.label.raw_target()", "root//:t");
    try expectRefused("attrs.label()", "ctx.label", "Expected value of type `providers_label or target_label`, got value with type `Label` (value was `root//:t ({L})`)");
    try expectRefused("attrs.label()", "1", "Expected value of type `providers_label or target_label`, got value with type `int` (value was `1`)");
}

test "anon attr: a label takes the ProvidersLabel another anon target was given, and passes it on (defect: only a TargetLabel taken)" {
    try kit.expectBody(comptime echo("attrs.label()") ++
        \\def _relay_impl(ctx):
        \\    v = ctx.attrs.v
        \\    return ctx.actions.anon_target(echo, {"v": v}).promise.map(lambda p: [DefaultInfo(), P(x = [type(v), p[P].x == v])])
        \\
        \\relay = anon_rule(impl = _relay_impl, attrs = {"v": attrs.label()}, artifact_promise_mappings = {})
        \\
    ,
        \\    return ctx.actions.anon_target(relay, {"v": ctx.label.raw_target()}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "[\"ProvidersLabel\", True]");
}

test "anon attr: an arg takes a string (defect: refused)" {
    try expectGiven("attrs.arg()", "\"s\"", "\"s\"");
    try expectRefused("attrs.arg()", "1", "Expected value of type `resolved_macro`, got value with type `int` (value was `1`)");
}

test "anon attr: a source refuses what is no artifact, and an output not bound yet (defect: an unbound output taken)" {
    try expectRefused("attrs.source()", "1", "Expected value of type `artifact`, got value with type `int` (value was `1`)");
    try expectRefused("attrs.source()", "ctx.actions.declare_output(\"o\")", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o");
}

test "anon attr: a dep refuses what is no dependency (defect: a label taken)" {
    try expectRefused("attrs.dep()", "ctx.label", "Expected value of type `dependency`, got value with type `Label` (value was `root//:t ({L})`)");
}

test "anon attr: a type an anon rule cannot have, given through rule(), is refused by name (defect: a query taken)" {
    try kit.expectBodyRefused(
        \\def _q_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\q = rule(impl = _q_impl, attrs = {"v": attrs.query()})
        \\
    ,
        \\    ctx.actions.anon_target(q, {"v": "x"})
        \\    return [DefaultInfo()]
    , "Error coercing attribute `v`\n\nCaused by:\n    Attr value of type `attrs.query()` not supported");
}

test "anon attr: defaults of plain types are the anon target's values (defect: a default not given)" {
    try kit.expectBody(
        \\def _d_impl(ctx):
        \\    return [DefaultInfo(), P(x = [ctx.attrs.a, ctx.attrs.b, ctx.attrs.c, ctx.attrs.d, ctx.attrs.e, ctx.attrs.f, ctx.attrs.g, ctx.attrs.h, ctx.attrs.i, ctx.attrs.j])]
        \\
        \\d = anon_rule(impl = _d_impl, attrs = {
        \\    "a": attrs.any(default = [1, ("t", None)]),
        \\    "b": attrs.bool(default = True),
        \\    "c": attrs.int(default = 3),
        \\    "d": attrs.string(default = "s"),
        \\    "e": attrs.enum(["x", "y"], default = "y"),
        \\    "f": attrs.list(attrs.int(), default = [1, 2]),
        \\    "g": attrs.tuple(attrs.int(), attrs.string(), default = (1, "s")),
        \\    "h": attrs.dict(attrs.string(), attrs.int(), default = {"k": 1}),
        \\    "i": attrs.option(attrs.int(), default = None),
        \\    "j": attrs.one_of(attrs.int(), attrs.string(), default = "o"),
        \\}, artifact_promise_mappings = {})
        \\
    ,
        \\    return ctx.actions.anon_target(d, {}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "[[1, (\"t\", None)], True, 3, \"s\", \"y\", [1, 2], (1, \"s\"), {\"k\": 1}, None, \"o\"]");
}

test "anon attr: any's dict default is taken (defect: refused)" {
    try kit.expectBody(
        \\def _d_impl(ctx):
        \\    return [DefaultInfo(), P(x = [ctx.attrs.a, ctx.attrs.b])]
        \\
        \\d = anon_rule(impl = _d_impl, attrs = {
        \\    "a": attrs.option(attrs.int(), default = None),
        \\    "b": attrs.any(default = {"k": [True]}),
        \\}, artifact_promise_mappings = {})
        \\
    ,
        \\    return ctx.actions.anon_target(d, {}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "[None, {\"k\": [True]}]");
}

test "anon attr: a default an anon target cannot hold is refused, naming the type and the attribute (defect: taken)" {
    try kit.expectBodyRefused(
        \\def _d_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\d = anon_rule(impl = _d_impl, attrs = {"s": attrs.list(attrs.source(), default = ["//:x"])}, artifact_promise_mappings = {})
        \\
    ,
        \\    ctx.actions.anon_target(d, {})
        \\    return [DefaultInfo()]
    , "Anon targets do not support default values for `attrs.source()`, specify `s` explicitly");
    try kit.expectBodyRefused(
        \\def _d_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\d = anon_rule(impl = _d_impl, attrs = {"s": attrs.any(default = select({"DEFAULT": 1}))}, artifact_promise_mappings = {})
        \\
    ,
        \\    ctx.actions.anon_target(d, {})
        \\    return [DefaultInfo()]
    , "Anon targets do not support default values for `attrs.any()`, specify `s` explicitly");
}

test "anon attr: an attribute not given and with no default is refused by name (defect: None given)" {
    try kit.expectBodyRefused(comptime echo("attrs.int()"),
        \\    ctx.actions.anon_target(echo, {})
        \\    return [DefaultInfo()]
    , "Missing attribute `v`");
}

test "anon attr: an attribute the rule does not declare, or an implicit one, is refused by name (defect: ignored)" {
    try kit.expectBodyRefused(comptime echo("attrs.int()"),
        \\    ctx.actions.anon_target(echo, {"v": 1, "w": 2})
        \\    return [DefaultInfo()]
    , "Unknown attribute `w`");
    try kit.expectBodyRefused(comptime echo("attrs.int()"),
        \\    ctx.actions.anon_target(echo, {"visibility": [], "v": 1})
        \\    return [DefaultInfo()]
    , "Internal attribute `visibility` not allowed as argument to `anon_targets`");
}

test "anon attr: the name is anon//:<rule> by default, a label read with the cell anon, or ctx.label's target (defect: ignored)" {
    const top =
        \\def _n_impl(ctx):
        \\    return [DefaultInfo(), P(x = repr(ctx.label))]
        \\
        \\n = anon_rule(impl = _n_impl, attrs = {}, artifact_promise_mappings = {})
        \\
    ;
    try kit.expectBody(top,
        \\    return ctx.actions.anon_target(n, {}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "\"anon//:n (<unspecified>)\"");
    try kit.expectBody(top,
        \\    return ctx.actions.anon_target(n, {"name": "//p/q:x"}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "\"anon//p/q:x (<unspecified>)\"");
    try kit.expectBody(top,
        \\    return ctx.actions.anon_target(n, {"name": "c//p:x"}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "\"c//p:x (<unspecified>)\"");
    try kit.expectBody(top,
        \\    return ctx.actions.anon_target(n, {"name": ctx.label}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    , "\"root//:t (<unspecified>)\"");
}

test "anon attr: a name that is no target label, or no string or label, is refused (defect: taken as written)" {
    const top =
        \\def _n_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\n = anon_rule(impl = _n_impl, attrs = {}, artifact_promise_mappings = {})
        \\
    ;
    try kit.expectBodyRefused(top,
        \\    ctx.actions.anon_target(n, {"name": "x"})
        \\    return [DefaultInfo()]
    , "`name` attribute must be a valid target label, got `x`");
    try kit.expectBodyRefused(top,
        \\    ctx.actions.anon_target(n, {"name": "//p:"})
        \\    return [DefaultInfo()]
    , "`name` attribute must be a valid target label, got `//p:`");
    try kit.expectBodyRefused(top,
        \\    ctx.actions.anon_target(n, {"name": "//p:x[s]"})
        \\    return [DefaultInfo()]
    , "`name` attribute must be a valid target label, got `//p:x[s]`");
    try kit.expectBodyRefused(top,
        \\    ctx.actions.anon_target(n, {"name": 1})
        \\    return [DefaultInfo()]
    , "Invalid `name` attribute, must be a label or a string, got `1` of type `int`");
    try kit.expectBodyRefused(top,
        \\    ctx.actions.anon_target(n, {"name": ctx.label.raw_target()})
        \\    return [DefaultInfo()]
    , "Invalid `name` attribute, must be a label or a string, got `root//:t` of type `TargetLabel`");
}

test "anon attr: a sorted dict whose keys have no order keeps them as given (defect: refused)" {
    try expectGiven("attrs.dict(attrs.any(), attrs.int(), sorted = True)", "{1: 1, \"a\": 2}", "{1: 1, \"a\": 2}");
}

/// A target `//:t` whose rule `r` has the attributes `d` (a dependency, `//:dep`), `tc` (a toolchain dependency on `//:tool`, a
/// toolchain rule's target), `ok` (an `attrs.arg(anon_target_compatible = True)`) and `no` (an `attrs.arg()`), each
/// `$(location //:dep)`; its implementation's body is `body`, with the anon rule `echo` of the type `ty` in scope.
fn withDeps(comptime ty: []const u8, comptime body: []const u8) [2][2][]const u8 {
    return .{
        .{ "defs.bzl", kit.head ++ comptime echo(ty) ++
            \\def _dep_impl(ctx):
            \\    return [DefaultInfo(default_output = ctx.actions.write("dep.txt", "d"))]
            \\
            \\dep = rule(impl = _dep_impl, attrs = {})
            \\tool = rule(impl = _dep_impl, attrs = {}, is_toolchain_rule = True)
            \\
            \\def _impl(ctx):
            \\
        ++ body ++
            \\
            \\
            \\r = rule(impl = _impl, attrs = {
            \\    "d": attrs.dep(),
            \\    "tc": attrs.toolchain_dep(),
            \\    "ok": attrs.arg(anon_target_compatible = True),
            \\    "no": attrs.arg(),
            \\})
            \\
        },
        .{ "RULES",
            \\load(":defs.bzl", "dep", "r", "tool")
            \\dep(name = "dep")
            \\tool(name = "tool")
            \\r(name = "t", d = ":dep", tc = ":tool", ok = "$(location :dep)", no = "$(location :dep)")
            \\
        },
    };
}

test "anon attr: a dep takes a dependency, its label in the key (defect: refused)" {
    const fs = comptime withDeps("attrs.dep()",
        \\    return ctx.actions.anon_target(echo, {"v": ctx.attrs.d}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x.label == ctx.attrs.d.label)])
    );
    try kit.expectOutcome(&fs, "//:t", "True");
}

test "anon attr: a toolchain dependency is refused, as anon targets have no configurations (defect: taken)" {
    const fs = comptime withDeps("attrs.toolchain_dep()",
        \\    ctx.actions.anon_target(echo, {"v": ctx.attrs.tc})
        \\    return [DefaultInfo()]
    );
    try kit.expectOutcome(&fs, "//:t", "error: Error coercing attribute `v`\n\nCaused by:\n    `transition_dep`, and `toolchain_dep` are not supported. By design, anon targets do not support configurations/transitions.");
}

test "anon attr: an arg takes a resolved arg whose attribute is anon_target_compatible, and refuses another (defect: either way round)" {
    const ok = comptime withDeps("attrs.arg()",
        \\    return ctx.actions.anon_target(echo, {"v": ctx.attrs.ok}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    );
    try kit.expectOutcome(&ok, "//:t", "\"$(location <build artifact dep.txt bound to root//:dep ({L})>)\"");
    const no = comptime withDeps("attrs.arg()",
        \\    ctx.actions.anon_target(echo, {"v": ctx.attrs.no})
        \\    return [DefaultInfo()]
    );
    try kit.expectOutcome(&no, "//:t", "error: Error coercing attribute `v`\n\nCaused by:\n    Arg attribute must have `anon_target_compatible` set to `True`");
}

test "anon attr: a label takes the ProvidersLabel another anon target was given (defect: refused)" {
    try kit.expectBody(comptime echo("attrs.label()"),
        \\    def again(p):
        \\        return ctx.actions.anon_target(echo, {"v": p[P].x}).promise.map(lambda q: [DefaultInfo(), OutInfo(out = [type(p[P].x), q[P].x])])
        \\    return ctx.actions.anon_target(echo, {"v": ctx.label.raw_target()}).promise.map(again)
    , "[\"ProvidersLabel\", root//:t]");
}

test "anon attr: a source takes a bound output (defect: refused)" {
    try expectGiven("attrs.source()", "ctx.actions.write(\"w\", \"x\")", "<build artifact w bound to root//:t ({L})>\nwrite w [] -> [{t}/w]: \"x\"");
}

test "anon attr: a source given an artifact that carries associated artifacts gets it without them, as Buck2's get_bound_artifact (defect: they kept)" {
    const fs = comptime kit.one(echo("attrs.source()"), given("ctx.actions.write(\"w\", cmd_args(ctx.actions.write(\"i\", \"y\")), with_inputs = True)"));
    const Run = struct {
        fn run(files: *const [2][2][]const u8, a: std.mem.Allocator, refused: bool) !void {
            var f: kit.Fixture = undefined;
            f.init(a, files) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
            defer f.deinit();
            // A run with an allocation refused fails as the analysis reports it, or ends before the anon target is asked for; the run with
            // none is the one checked.
            _ = f.analyse("//:t") catch |e| return if (refused) error.OutOfMemory else e;
            if (refused) return;
            const v = analysis.Artifact.fromValue(f.caches.items[0].entries.items[0].coerced.values[0]).?;
            try std.testing.expectEqualStrings("w", v.short);
            try std.testing.expectEqual(0, v.associated.len);
        }
    };
    try kit.sweepRuns(&fs, Run.run);
}

test "anon attr: a dict key any has no literal for is its str text (defect: the key refused)" {
    try expectGiven("attrs.any()", "{_impl: 1}", "{\"<function _impl>\": 1}");
}

test "anon attr: a dict default whose key type an anon target cannot default is refused, naming that type (defect: the default taken)" {
    try kit.expectBodyRefused(
        \\def _d_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\d = anon_rule(impl = _d_impl, attrs = {"s": attrs.dict(attrs.label(), attrs.int(), default = {"//:x": 1})}, artifact_promise_mappings = {})
        \\
    ,
        \\    ctx.actions.anon_target(d, {})
        \\    return [DefaultInfo()]
    , "Anon targets do not support default values for `attrs.label()`, specify `s` explicitly");
}


test "anon attr: a select() default of any type is refused, naming the type and the attribute (defect: the default taken)" {
    inline for (.{
        .{ "attrs.bool(default = select({\"DEFAULT\": True}))", "attrs.bool()" },
        .{ "attrs.int(default = select({\"DEFAULT\": 1}))", "attrs.int()" },
        .{ "attrs.string(default = select({\"DEFAULT\": \"s\"}))", "attrs.string()" },
        .{ "attrs.list(attrs.int(), default = select({\"DEFAULT\": []}))", "attrs.list(attrs.int())" },
        .{ "attrs.tuple(attrs.int(), default = select({\"DEFAULT\": (1,)}))", "attrs.tuple(attrs.int())" },
        .{ "attrs.dict(attrs.string(), attrs.int(), default = select({\"DEFAULT\": {}}))", "attrs.dict(attrs.string(), attrs.int(), sorted=False)" },
        .{ "attrs.one_of(attrs.int(), default = select({\"DEFAULT\": 1}))", "attrs.one_of(attrs.int())" },
    }) |case| {
        try kit.expectBodyRefused(
            "def _d_impl(ctx):\n    return [DefaultInfo()]\n\nd = anon_rule(impl = _d_impl, attrs = {\"s\": " ++ case[0] ++ "}, artifact_promise_mappings = {})\n",
            "    ctx.actions.anon_target(d, {})\n    return [DefaultInfo()]",
            "Anon targets do not support default values for `" ++ case[1] ++ "`, specify `s` explicitly",
        );
    }
}

test "anon attr: a dep takes another anon target's request, given as a dependency on its providers (defect: a request refused, or given as the request)" {
    try kit.expectBody(comptime echo("attrs.one_of(attrs.dep(), attrs.string())"),
        \\    inner = ctx.actions.anon_target(echo, {"v": "inner"})
        \\    return ctx.actions.anon_target(echo, {"v": inner}).promise.map(lambda p: [DefaultInfo(), OutInfo(out = [repr(p[P].x), type(p[P].x), p[P].x[P].x])])
    , "[\"<dependency anon//:echo (<unspecified>)>\", \"Dependency\", \"inner\"]");
}

test "anon attr: a request given to a type that takes no dependency, or to a toolchain dependency, is refused, the attribute named (defect: taken as a plain value)" {
    const plain =
        \\def _plain_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\plain = anon_rule(impl = _plain_impl, attrs = {}, artifact_promise_mappings = {})
        \\
    ;
    const body =
        \\    ctx.actions.anon_target(echo, {"v": ctx.actions.anon_target(plain, {})})
        \\    return [DefaultInfo()]
    ;
    const site = "ctx.actions.anon_target(plain, {})";
    try kit.expectBodyAt(comptime echo("attrs.string()") ++ plain, body, "error: Error coercing attribute `v`\n\nCaused by:\n    Expected value of type `string`, got value with type `AnonTarget` (value was `<anon target declared at @>`)", &.{site});
    try kit.expectBodyRefused(comptime echo("attrs.toolchain_dep()") ++ plain, body, "Error coercing attribute `v`\n\nCaused by:\n    `transition_dep`, and `toolchain_dep` are not supported. By design, anon targets do not support configurations/transitions.");
}
