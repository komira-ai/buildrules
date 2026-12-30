//! `dynamic_actions(impl, attrs)`, the `DynamicActionCallable` it makes and `ctx.actions.dynamic_output_new`: the shape this
//! repository's own rules use (cli/version.bzl, rules/cxx/defs.bzl), `DynamicValue`s read by a later step, and the refusals.

const std = @import("std");
const kit = @import("kit_test.zig");
const eval = @import("starlark_eval");
const dynamic = @import("dynamic.zig");

/// A callable of the shape cli/version.bzl uses: it reads a file and writes one from it.
const stamp =
    \\def _stamp_impl(actions, version_file, who, out):
    \\    actions.write(out, "{}: {}".format(who, version_file.read_string().strip()))
    \\    return []
    \\
    \\Stamp = dynamic_actions(
    \\    impl = _stamp_impl,
    \\    attrs = {
    \\        "out": dynattrs.output(),
    \\        "version_file": dynattrs.artifact_value(),
    \\        "who": dynattrs.value(str),
    \\    },
    \\)
    \\
;

test "dynamic_output_new: the implementation is given the content of an artifact, a value and the output to write, and its step writes it (defect: an attribute given the wrong value)" {
    try kit.expectBody(stamp,
        \\    v = ctx.actions.write("VERSION", "0.7\n")
        \\    res = ctx.actions.declare_output("version.zig")
        \\    out = ctx.actions.dynamic_output_new(Stamp(version_file = v, who = "t", out = res.as_output()))
    , &.{},
        \\<dynamic value 0 of root//:t ({L})>
        \\write VERSION [] -> [{t}/VERSION]: "0.7\n"
        \\dynamic 0 _stamp_impl of root//defs.bzl reads [{t}/VERSION] waits [] binds [{t}/version.zig] captures []
        \\step 0:
        \\  write version.zig [] -> [{t}/version.zig]: "t: 0.7"
    );
}

test "dynamic_output_new: a source file of the package is read as an artifact the step reads" {
    const fs = comptime kit.pkg(stamp ++
        \\def _impl(ctx):
        \\    res = ctx.actions.declare_output("version.zig")
        \\    ctx.actions.dynamic_output_new(Stamp(version_file = ctx.attrs.file, who = ctx.label.name, out = res.as_output()))
        \\    return [DefaultInfo(default_output = res)]
        \\
        \\r = rule(impl = _impl, attrs = {"file": attrs.source()})
        \\
    , "r(name = \"t\", file = \"VERSION\")\n");
    const files = fs ++ [_][2][]const u8{.{ "VERSION", "0.8\n" }};
    try kit.expectOutcome(&files, "//:t", &.{.{ "root//VERSION", "0.8\n" }},
        \\ok
        \\dynamic 0 _stamp_impl of root//defs.bzl reads [root//VERSION] waits [] binds [{t}/version.zig] captures []
        \\step 0:
        \\  write version.zig [] -> [{t}/version.zig]: "t: 0.8"
    );
}

const two =
    \\def _a_impl(actions, out):
    \\    actions.write(out, "a")
    \\    return [P(x = 7)]
    \\
    \\A = dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})
    \\
    \\def _b_impl(actions, v, out):
    \\    actions.write(out, "{} {} {} {} {}".format(v.providers[P].x, repr(v), type(v), dir(v), [hasattr(v, "providers"), hasattr(v, "nope")]))
    \\    return []
    \\
    \\B = dynamic_actions(impl = _b_impl, attrs = {"v": dynattrs.dynamic_value(), "out": dynattrs.output()})
    \\
;

test "dynamic_output_new: a step reads the providers another step returned, through its DynamicValue, once that step ran (defect: a step run before the one it reads)" {
    try kit.expectBody(two,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    b = ctx.actions.declare_output("b.txt")
        \\    va = ctx.actions.dynamic_output_new(A(out = a.as_output()))
        \\    ctx.actions.dynamic_output_new(B(v = va, out = b.as_output()))
        \\    out = [type(va), va]
    , &.{},
        \\["DynamicValue", <dynamic value 0 of root//:t ({L})>]
        \\dynamic 0 _a_impl of root//defs.bzl reads [] waits [] binds [{t}/a.txt] captures []
        \\dynamic 1 _b_impl of root//defs.bzl reads [] waits [0] binds [{t}/b.txt] captures []
        \\step 0:
        \\  write a.txt [] -> [{t}/a.txt]: "a"
        \\  providers Providers([P(x=7)])
        \\step 1:
        \\  write b.txt [] -> [{t}/b.txt]: "7 ResolvedDynamicValue<Providers([P(x=7)])> ResolvedDynamicValue [\"providers\"] [True, False]"
    );
}

test "dynamic_output_new: a provider of the target may hold a DynamicValue, which a store keeps" {
    try kit.expectBody(two,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    out = ctx.actions.dynamic_output_new(A(out = a.as_output()))
    , &.{},
        \\<dynamic value 0 of root//:t ({L})>
        \\dynamic 0 _a_impl of root//defs.bzl reads [] waits [] binds [{t}/a.txt] captures []
        \\step 0:
        \\  write a.txt [] -> [{t}/a.txt]: "a"
        \\  providers Providers([P(x=7)])
    );
}

const kinds =
    \\def _impl(actions, xs, t, d, o, n, out):
    \\    actions.write(o, "o")
    \\    actions.write(out, repr([xs, t[0], t[1].read_string(), d, n, type(t[1]), o]))
    \\    return []
    \\
    \\C = dynamic_actions(impl = _impl, attrs = {
    \\    "xs": dynattrs.list(dynattrs.value(int)),
    \\    "t": dynattrs.tuple(dynattrs.value(str), dynattrs.artifact_value()),
    \\    "d": dynattrs.dict(str, dynattrs.option(dynattrs.value(int))),
    \\    "o": dynattrs.option(dynattrs.output()),
    \\    "n": dynattrs.option(dynattrs.value(int)),
    \\    "out": dynattrs.output(),
    \\})
    \\
;

const kinds_body =
    \\    src = ctx.actions.write("in.txt", "i")
    \\    res = ctx.actions.declare_output("out.txt")
    \\    o = ctx.actions.declare_output("o.txt")
    \\
;

test "dynamic_output_new: lists, tuples, dicts and options of attributes are given as such, each element as its type says" {
    try kit.expectBody(kinds, kinds_body ++
        \\    ctx.actions.dynamic_output_new(C(xs = [1, 2], t = ("s", src), d = {"k": None, "l": 3}, o = o.as_output(), n = None, out = res.as_output()))
    , &.{},
        \\ok
        \\write in.txt [] -> [{t}/in.txt]: "i"
        \\dynamic 0 _impl of root//defs.bzl reads [{t}/in.txt] waits [] binds [{t}/o.txt, {t}/out.txt] captures []
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "o"
        \\  write out.txt [] -> [{t}/out.txt]: "[[1, 2], \"s\", \"i\", {\"k\": None, \"l\": 3}, None, \"ArtifactValue\", <output artifact for o.txt>]"
    );
}

test "dynamic_output_new: a dict of lists of artifacts is given as a dict of lists of their contents, each artifact read once (defect: an artifact inside a dict not read)" {
    const top =
        \\def _dl(actions, d, out):
        \\    actions.write(out, repr({k: [x.read_string() for x in xs] for k, xs in d.items()}))
        \\    return []
        \\
        \\DL = dynamic_actions(impl = _dl, attrs = {"d": dynattrs.dict(str, dynattrs.list(dynattrs.artifact_value())), "out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    a = ctx.actions.write("a.txt", "x")
        \\    res = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.dynamic_output_new(DL(d = {"k": [a, a]}, out = res.as_output()))
    , &.{},
        \\ok
        \\write a.txt [] -> [{t}/a.txt]: "x"
        \\dynamic 0 _dl of root//defs.bzl reads [{t}/a.txt] waits [] binds [{t}/out.txt] captures []
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "{\"k\": [\"x\", \"x\"]}"
    );
}

test "dynattrs: each attribute type is written as the call that made it" {
    try kit.expectBody("",
        \\    out = [
        \\        dynattrs.output(),
        \\        dynattrs.artifact_value(),
        \\        dynattrs.dynamic_value(),
        \\        dynattrs.value(str),
        \\        dynattrs.list(dynattrs.value(int)),
        \\        dynattrs.tuple(dynattrs.value(str), dynattrs.output()),
        \\        dynattrs.tuple(),
        \\        dynattrs.dict(str, dynattrs.option(dynattrs.artifact_value())),
        \\        type(dynattrs.output()),
        \\    ]
    , &.{},
        \\[dynattrs.output(), dynattrs.artifact_value(), dynattrs.dynamic_value(), dynattrs.value(str), dynattrs.list(dynattrs.value(int)), dynattrs.tuple(dynattrs.value(str), dynattrs.output()), dynattrs.tuple(), dynattrs.dict(str, dynattrs.option(dynattrs.artifact_value())), "DynamicAttrType"]
    );
}

test "dynattrs: an attribute type is written by writes each of which can fail" {
    const T = dynamic.attrs.AttrType;
    const str: eval.types.Type = .str;
    const out: T = .output;
    const av: T = .artifact_value;
    const v: T = .{ .value = &str };
    const Case = struct { t: T, text: []const u8 };
    const cases = [_]Case{
        .{ .t = out, .text = "dynattrs.output()" },
        .{ .t = av, .text = "dynattrs.artifact_value()" },
        .{ .t = .dynamic_value, .text = "dynattrs.dynamic_value()" },
        .{ .t = v, .text = "dynattrs.value(str)" },
        .{ .t = .{ .list = &v }, .text = "dynattrs.list(dynattrs.value(str))" },
        .{ .t = .{ .tuple = &.{ &out, &av } }, .text = "dynattrs.tuple(dynattrs.output(), dynattrs.artifact_value())" },
        .{ .t = .{ .option = &out }, .text = "dynattrs.option(dynattrs.output())" },
        .{ .t = .{ .dict = .{ .key = &str, .value = &av } }, .text = "dynattrs.dict(str, dynattrs.artifact_value())" },
    };
    for (&cases) |*c| try kit.expectWritten(c.t.toValue(), c.text);
}

test "dynattrs: a constructor given what it does not take is refused" {
    try kit.expectBodyRefused("", "    dynattrs.output(1)", "output: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("", "    dynattrs.artifact_value(1)", "artifact_value: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("", "    dynattrs.dynamic_value(1)", "dynamic_value: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("", "    dynattrs.value()", "value: missing argument for ty");
    try kit.expectBodyRefused("", "    dynattrs.value(\"str\")", "String literals are not allowed in type expressions: `str`");
    try kit.expectBodyRefused("", "    dynattrs.list()", "list: missing argument for ty");
    try kit.expectBodyRefused("", "    dynattrs.list(str)", "list: for parameter ty: got function, want DynamicAttrType");
    try kit.expectBodyRefused("", "    dynattrs.option()", "option: missing argument for ty");
    try kit.expectBodyRefused("", "    dynattrs.dict(str)", "dict: missing argument for value");
    try kit.expectBodyRefused("", "    dynattrs.option(1)", "option: for parameter ty: got int, want DynamicAttrType");
    try kit.expectBodyRefused("", "    dynattrs.option(ctx.actions)", "option: for parameter ty: got AnalysisActions, want DynamicAttrType");
    try kit.expectBodyRefused("", "    dynattrs.dict(str, int)", "dict: for parameter value: got function, want DynamicAttrType");
    try kit.expectBodyRefused("", "    dynattrs.dict(1, dynattrs.output())", "Type `1` is not a valid type annotation");
    try kit.expectBodyRefused("", "    dynattrs.tuple(dynattrs.output(), 1)", "tuple: for parameter args: got int, want DynamicAttrType");
    try kit.expectBodyRefused("", "    dynattrs.tuple(x = dynattrs.output())", "tuple: unexpected keyword argument \"x\"");
}

test "dynamic_output_new: an argument its attribute's type refuses is refused, naming the attribute (defect: a value of another type given to the implementation)" {
    const Case = struct { xs: []const u8 = "[1]", t: []const u8 = "(\"s\", src)", d: []const u8 = "{}", o: []const u8 = "None", message: []const u8 };
    const cases = [_]Case{
        .{ .xs = "\"a\"", .message = "Error coercing attribute `xs`\n\nCaused by:\n    Expected value of type `list`, got value of type `string`" },
        .{ .xs = "[\"a\"]", .message = "Error coercing attribute `xs`\n\nCaused by:\n    Expecting a value of type `int`, got: \"a\"" },
        .{ .t = "[\"s\", src]", .message = "Error coercing attribute `t`\n\nCaused by:\n    Expected value of type `tuple`, got value of type `list`" },
        .{ .t = "(\"s\",)", .message = "Error coercing attribute `t`\n\nCaused by:\n    Expecting a tuple of length 2, got: 1" },
        .{ .t = "(\"s\", \"in.txt\")", .message = "Error coercing attribute `t`\n\nCaused by:\n    Expected value of type `Artifact`, got value of type `string`" },
        .{ .t = "(\"s\", res)", .message = "Error coercing attribute `t`\n\nCaused by:\n    Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/out.txt" },
        .{ .d = "[]", .message = "Error coercing attribute `d`\n\nCaused by:\n    Expected value of type `dict`, got value of type `list`" },
        .{ .d = "{1: 2}", .message = "Error coercing attribute `d`\n\nCaused by:\n    Expecting a key of type `str`, got: 1" },
        .{ .d = "{\"k\": \"v\"}", .message = "Error coercing attribute `d`\n\nCaused by:\n    Expecting a value of type `int`, got: \"v\"" },
        .{ .o = "o", .message = "Error coercing attribute `o`\n\nCaused by:\n    Expected value of type `OutputArtifact`, got value of type `Artifact`" },
        .{ .o = "src.as_output()", .message = "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/in.txt`, action: (target: `root//:t ({L})`, id: `0`)" },
    };
    inline for (cases) |c| {
        const body = comptime kinds_body ++ "    ctx.actions.dynamic_output_new(C(xs = " ++ c.xs ++ ", t = " ++ c.t ++ ", d = " ++ c.d ++ ", o = " ++ c.o ++
            ", n = None, out = res.as_output()))\n";
        try kit.expectBodyRefused(kinds, body, c.message);
    }
}

test "dynamic_output_new: a DynamicValue attribute given another value, and a call missing or adding an argument, are refused" {
    try kit.expectBodyRefused(two, "    ctx.actions.dynamic_output_new(B(v = None, out = None))", "Error coercing attribute `v`\n\nCaused by:\n    Expected value of type `DynamicValue`, got value of type `NoneType`");
    try kit.expectBodyRefused(two, "    ctx.actions.dynamic_output_new(B(v = ctx.actions, out = None))", "Error coercing attribute `v`\n\nCaused by:\n    Expected value of type `DynamicValue`, got value of type `AnalysisActions`");
    try kit.expectBodyRefused(two, "    A()", "A: missing argument for out");
    try kit.expectBodyRefused(two, "    A(1)", "A: got 1 arguments, want at most 0");
    try kit.expectBodyRefused(two, "    A(out = None, other = 1)", "A: unexpected keyword argument \"other\"");
}

test "dynamic_output_new: a DynamicAction registered twice, or a value that is no DynamicAction, is refused" {
    try kit.expectBodyRefused(two,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    d = A(out = a.as_output())
        \\    ctx.actions.dynamic_output_new(d)
        \\    ctx.actions.dynamic_output_new(d)
    , "dynamic_action data can be used only in one `dynamic_output_new` call");
    try kit.expectBodyRefused(two, "    ctx.actions.dynamic_output_new(1)", "dynamic_output_new: for parameter dynamic_actions: got int, want DynamicAction");
    try kit.expectBodyRefused(two, "    ctx.actions.dynamic_output_new(ctx.actions)", "dynamic_output_new: for parameter dynamic_actions: got AnalysisActions, want DynamicAction");
    try kit.expectBodyRefused(two, "    ctx.actions.dynamic_output_new()", "dynamic_output_new: missing argument for dynamic_actions");
}

test "dynamic_actions: a callable is written with its name, frozen or not, and its call as DynamicActions<...>" {
    try kit.expectBody(two ++
        \\L = [dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})]
        \\S = [repr(A), repr(L[0])]
        \\
    ,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    d = A(out = a.as_output())
        \\    out = S + [repr(A), type(A), repr(L[0]), repr(dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})), d, type(d)]
        \\    ctx.actions.dynamic_output_new(d)
    , &.{},
        \\["DynamicActionCallable[A]", "DynamicActionCallable[(unbound)]", "DynamicActionsCallable[A]", "DynamicActionCallable", "DynamicActionsCallable[(unbound)]", "DynamicActionCallable[(unbound)]", DynamicActions<...>, "DynamicAction"]
        \\dynamic 0 _a_impl of root//defs.bzl reads [] waits [] binds [{t}/a.txt] captures []
        \\step 0:
        \\  write a.txt [] -> [{t}/a.txt]: "a"
        \\  providers Providers([P(x=7)])
    );
}

test "dynamic_actions: a callable is called only once frozen, and only when a global names it" {
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = _a_impl, attrs = {\"out\": dynattrs.output()})()", "DynamicActionCallable can be called only if frozen");
    try kit.expectBodyRefused(two ++ "L = [dynamic_actions(impl = _a_impl, attrs = {\"out\": dynattrs.output()})]\n", "    L[0]()", "DynamicActionCallable must be exported (assigned to global variable)");
}

test "dynamic_actions: impl and attrs of other kinds are refused" {
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = 1, attrs = {})", "dynamic_actions: `impl` must be a function made by `def` or `lambda`, got 1");
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = _a_impl, attrs = [])", "dynamic_actions: for parameter attrs: got list, want dict[str, DynamicAttrType]");
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = _a_impl, attrs = {1: dynattrs.output()})", "dynamic_actions: for parameter attrs: got dict, want dict[str, DynamicAttrType]");
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = _a_impl, attrs = {\"out\": 1})", "dynamic_actions: for parameter attrs: got dict, want dict[str, DynamicAttrType]");
    try kit.expectBodyRefused(two, "    dynamic_actions(impl = _a_impl, attrs = {\"actions\": dynattrs.output()})", "Cannot define `actions` attribute");
    try kit.expectBodyRefused(two, "    dynamic_actions(attrs = {})", "dynamic_actions: missing argument for impl");
    try kit.expectBodyRefused(two, "    dynamic_actions(_a_impl, {})", "dynamic_actions: got 2 arguments, want at most 0");
}

test "dynamic_actions: impl must take actions and each attribute by name, and need nothing else (defect: a step whose call cannot bind its arguments)" {
    const refused = "`impl` function must be callable with given params";
    const Case = struct { def: []const u8, ok: bool };
    const cases = [_]Case{
        .{ .def = "def i(actions, a): pass", .ok = true },
        .{ .def = "def i(a, actions, b = 1): pass", .ok = true },
        .{ .def = "def i(actions, **kw): pass", .ok = true },
        .{ .def = "def i(**kw): pass", .ok = true },
        .{ .def = "def i(actions, a, *args): pass", .ok = true },
        .{ .def = "def i(*, actions, a): pass", .ok = true },
        .{ .def = "def i(actions): pass", .ok = false },
        .{ .def = "def i(a): pass", .ok = false },
        .{ .def = "def i(actions, a, extra): pass", .ok = false },
        .{ .def = "def i(a, *actions): pass", .ok = false },
        .{ .def = "def i(a, **actions): pass", .ok = false },
    };
    inline for (cases) |c| {
        const body = "    " ++ c.def ++ "\n    out = repr(dynamic_actions(impl = i, attrs = {\"a\": dynattrs.value(int)}))";
        if (c.ok) try kit.expectBody("", body, &.{}, "\"DynamicActionCallable[(unbound)]\"") else try kit.expectBodyRefused("", body, refused);
    }
}

test "dynamic_output_new: an attribute holding a value a store cannot keep is refused, naming the attribute, at any depth (defect: an unstorable value kept in the step)" {
    const top =
        \\def _i(actions, v):
        \\    return []
        \\
        \\V = dynamic_actions(impl = _i, attrs = {"v": dynattrs.value(typing.Any)})
        \\VL = dynamic_actions(impl = _i, attrs = {"v": dynattrs.list(dynattrs.value(typing.Any))})
        \\VT = dynamic_actions(impl = _i, attrs = {"v": dynattrs.tuple(dynattrs.value(typing.Any))})
        \\VD = dynamic_actions(impl = _i, attrs = {"v": dynattrs.dict(typing.Any, dynattrs.value(typing.Any))})
        \\VO = dynamic_actions(impl = _i, attrs = {"v": dynattrs.option(dynattrs.value(typing.Any))})
        \\
    ;
    const Case = struct { call: []const u8, callable: []const u8 };
    const cases = [_]Case{
        .{ .call = "V(v = lambda: 1)", .callable = "V" },
        .{ .call = "VL(v = [1, lambda: 1])", .callable = "VL" },
        .{ .call = "VT(v = (lambda: 1,))", .callable = "VT" },
        .{ .call = "VD(v = {1: lambda: 1})", .callable = "VD" },
        .{ .call = "VD(v = {(lambda: 1): 1})", .callable = "VD" },
        .{ .call = "VO(v = lambda: 1)", .callable = "VO" },
    };
    inline for (cases) |c| {
        try kit.expectBodyRefused(top, "    ctx.actions.dynamic_output_new(" ++ c.call ++ ")", "dynamic_output_new: the attribute `v` of `DynamicActionsCallable[" ++ c.callable ++ "]` holds a value of type `function`, which a store cannot keep");
    }
    // Storable values at every depth, None for an option, and a value of the type that is plain data: the step runs.
    try kit.expectBody(top,
        \\    ctx.actions.dynamic_output_new(V(v = [1, "a", (None,)]))
        \\    ctx.actions.dynamic_output_new(VL(v = [1, 2]))
        \\    ctx.actions.dynamic_output_new(VT(v = ({"k": 1},)))
        \\    ctx.actions.dynamic_output_new(VD(v = {"k": struct(x = 1)}))
        \\    ctx.actions.dynamic_output_new(VO(v = None))
        \\    ctx.actions.dynamic_output_new(VO(v = 3))
    , &.{},
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\dynamic 1 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\dynamic 2 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\dynamic 3 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\dynamic 4 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\dynamic 5 _i of root//defs.bzl reads [] waits [] binds [] captures []
        \\step 0:
        \\step 1:
        \\step 2:
        \\step 3:
        \\step 4:
        \\step 5:
    );
}

test "dynamic_output_new: an attribute holding a record of an artifact tag and a command line it tagged, as the prelude's C/C++ compile step gives one, is kept and given to the step (defect: refused as a value a store cannot keep)" {
    const top =
        \\Infos = record(args = typing.Any, tag = typing.Any)
        \\
        \\def _i(actions, infos, out):
        \\    actions.write(out, infos.args)
        \\    return []
        \\
        \\C = dynamic_actions(impl = _i, attrs = {"infos": dynattrs.value(typing.Any), "out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    t = ctx.actions.artifact_tag()
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.dynamic_output_new(C(infos = Infos(args = cmd_args(t.tag_artifacts("x"), t.tag_inputs("y")), tag = t), out = o.as_output()))
    , &.{},
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures []
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "x\ny"
    );
    // What it tags is kept only when a store keeps it.
    try kit.expectBodyRefused(top,
        \\    t = ctx.actions.artifact_tag()
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.dynamic_output_new(C(infos = Infos(args = t.tag_inputs([lambda: 1]), tag = t), out = o.as_output()))
    , "dynamic_output_new: the attribute `infos` of `DynamicActionsCallable[C]` holds a value of type `record`, which a store cannot keep");
}

test "dynamic_output_new: an attribute holding a record of the project root, a cell root and a command line of them, as the prelude's C/C++ compile step gives one, is kept and given to the step (defect: refused as a value a store cannot keep)" {
    const top =
        \\Infos = record(args = typing.Any, cell = typing.Any)
        \\
        \\def _i(actions, infos, out):
        \\    actions.write(out, "x")
        \\    return []
        \\
        \\C = dynamic_actions(impl = _i, attrs = {"infos": dynattrs.value(typing.Any), "out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    infos = Infos(args = cmd_args("-fdebug-compilation-dir", cmd_args(ctx.label.project_root)), cell = ctx.label.cell_root)
        \\    ctx.actions.dynamic_output_new(C(infos = infos, out = o.as_output()))
    , &.{},
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures []
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "x"
    );
}

test "dynamic_output_new: an implementation capturing a value a store can keep is given it, and one capturing a value a store cannot keep is refused, naming the variable" {
    const top =
        \\def _outer():
        \\    bad = lambda: 1
        \\    def _i(actions):
        \\        bad()
        \\        return []
        \\    return _i
        \\
        \\V = dynamic_actions(impl = _outer(), attrs = {})
        \\
    ;
    try kit.expectBodyRefused(top, "    ctx.actions.dynamic_output_new(V())", "dynamic_output_new: the function `_i` of `root//defs.bzl` captures `bad`, a value of type `function`, which a store cannot keep");
    const good =
        \\def _outer():
        \\    n = 1
        \\    def _i(actions, out):
        \\        actions.write(out, str(n))
        \\        return []
        \\    return _i
        \\
        \\G = dynamic_actions(impl = _outer(), attrs = {"out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(good,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.dynamic_output_new(G(out = o.as_output()))
    , &.{},
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures [n]
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "1"
    );
}

test "dynamic_output_new: what the implementation returns must be a list of providers, with no DefaultInfo needed" {
    const top =
        \\def _none(actions):
        \\    return None
        \\
        \\N = dynamic_actions(impl = _none, attrs = {})
        \\
        \\def _twice(actions):
        \\    return [P(x = 1), P(x = 2)]
        \\
        \\T = dynamic_actions(impl = _twice, attrs = {})
        \\
    ;
    try kit.expectBodyRefused(top, "    ctx.actions.dynamic_output_new(N())", "expected a list of Provider objects, got None");
    try kit.expectBodyRefused(top, "    ctx.actions.dynamic_output_new(T())", "provider of type `P` specified twice (P(x=1) and P(x=2))");
}

test "dynamic_output_new: a step's implementation registers a dynamic_output, whose ctx has the target's label and no attrs" {
    const top =
        \\def _i(actions, out):
        \\    def g(ctx, artifacts, outputs):
        \\        ctx.actions.write(list(outputs.values())[0].as_output(), "{} {}".format(ctx.label.name, ctx.attrs))
        \\    actions.dynamic_output(dynamic = [], outputs = [out], f = g)
        \\    return []
        \\
        \\I = dynamic_actions(impl = _i, attrs = {"out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.dynamic_output_new(I(out = o.as_output()))
    , &.{},
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures []
        \\step 0:
        \\  dynamic 1 g of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures []
        \\step 1:
        \\  write o.txt [] -> [{t}/o.txt]: "t None"
    );
}

test "dynamic_output_new: an artifact given to two attributes is read once, and two artifacts are each given their own content (defect: an attribute given another attribute's content)" {
    const top =
        \\def _i(actions, a, b, c, out):
        \\    actions.write(out, a.read_string() + b.read_string() + c.read_string())
        \\    return []
        \\
        \\I = dynamic_actions(impl = _i, attrs = {"a": dynattrs.artifact_value(), "b": dynattrs.artifact_value(), "c": dynattrs.artifact_value(), "out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    x = ctx.actions.write("x.txt", "x")
        \\    y = ctx.actions.write("y.txt", "y")
        \\    res = ctx.actions.declare_output("out.txt")
        \\    ctx.actions.dynamic_output_new(I(a = y, b = x, c = y, out = res.as_output()))
    , &.{},
        \\ok
        \\write x.txt [] -> [{t}/x.txt]: "x"
        \\write y.txt [] -> [{t}/y.txt]: "y"
        \\dynamic 0 _i of root//defs.bzl reads [{t}/y.txt, {t}/x.txt] waits [] binds [{t}/out.txt] captures []
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "yxy"
    );
}

test "dynamic_output_new: a DynamicValue given twice, and in a list, is one step waited for, and another one more (defect: a step waiting on one step twice)" {
    const top = two ++
        \\def _b2(actions, v1, v2, vs, out):
        \\    actions.write(out, "{} {} {}".format(v1.providers[P].x, v2.providers[P].x, [v.providers[P].x for v in vs]))
        \\    return []
        \\
        \\B2 = dynamic_actions(impl = _b2, attrs = {"v1": dynattrs.dynamic_value(), "v2": dynattrs.dynamic_value(), "vs": dynattrs.list(dynattrs.dynamic_value()), "out": dynattrs.output()})
        \\
    ;
    try kit.expectBody(top,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    b = ctx.actions.declare_output("b.txt")
        \\    c = ctx.actions.declare_output("c.txt")
        \\    va = ctx.actions.dynamic_output_new(A(out = a.as_output()))
        \\    vc = ctx.actions.dynamic_output_new(A(out = c.as_output()))
        \\    ctx.actions.dynamic_output_new(B2(v1 = va, v2 = va, vs = [va, vc], out = b.as_output()))
    , &.{},
        \\ok
        \\dynamic 0 _a_impl of root//defs.bzl reads [] waits [] binds [{t}/a.txt] captures []
        \\dynamic 1 _a_impl of root//defs.bzl reads [] waits [] binds [{t}/c.txt] captures []
        \\dynamic 2 _b2 of root//defs.bzl reads [] waits [0, 1] binds [{t}/b.txt] captures []
        \\step 0:
        \\  write a.txt [] -> [{t}/a.txt]: "a"
        \\  providers Providers([P(x=7)])
        \\step 1:
        \\  write c.txt [] -> [{t}/c.txt]: "a"
        \\  providers Providers([P(x=7)])
        \\step 2:
        \\  write b.txt [] -> [{t}/b.txt]: "7 7 [7, 7]"
    );
}

test "dynamic_actions: a callable assigned to a second global keeps its first name, and one frozen unnamed stays unnamed when another module names it" {
    const defs =
        \\load(":more.bzl", "X")
        \\
        \\def _a_impl(actions, out):
        \\    return []
        \\
        \\A = dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})
        \\Alias = A
        \\LL = [A, A]
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _impl(ctx):
        \\    return [DefaultInfo(), OutInfo(out = [repr(Alias), repr(LL[1]), repr(X)])]
        \\
        \\def _bad(ctx):
        \\    o = ctx.actions.declare_output("o")
        \\    X(out = o.as_output())
        \\    return [DefaultInfo()]
        \\
        \\r = rule(impl = _impl, attrs = {})
        \\bad = rule(impl = _bad, attrs = {})
        \\
    ;
    // `U[0]` is frozen with base.bzl, unnamed; more.bzl names it `X`, which does not name it.
    const files = [_][2][]const u8{
        .{ "defs.bzl", defs },
        .{ "more.bzl", "load(\":base.bzl\", \"U\")\nX = U[0]\n" },
        .{ "base.bzl", "def _u(actions, out):\n    return []\n\nU = [dynamic_actions(impl = _u, attrs = {\"out\": dynattrs.output()})]\n" },
        .{ "RULES", "load(\":defs.bzl\", \"r\", \"bad\")\nr(name = \"t\")\nbad(name = \"b\")\n" },
    };
    try kit.expectOutcome(&files, "//:t", &.{},
        \\["DynamicActionsCallable[A]", "DynamicActionsCallable[A]", "DynamicActionsCallable[(unbound)]"]
    );
    try kit.expectOutcome(&files, "//:b", &.{}, "error: DynamicActionCallable must be exported (assigned to global variable)");
}
