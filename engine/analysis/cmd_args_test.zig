//! `cmd_args` (cmd_args.zig) as an implementation makes and changes it (provider_test `expectShows`, each also run with allocations
//! refused); and, in the analysis of `//pkg:t` of artifact_test.zig's repository, the inputs and outputs it gives and its arguments
//! rendered (render.zig): there `src` is the source `pkg/a.c` and `dep` the `FileInfo` of `//pkg:b`: `dep.f` its bound output
//! `o/out.txt`, `dep.p` that projected to `x`, `dep.o` its output artifact. The kit's resolver puts an output of `//pkg:b` at
//! `out/b/<declared path>`. A test that reads no artifact runs in provider_test.zig's smaller repository (`expectShows`), whose
//! analysis costs less each time it is repeated with an allocation refused.

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const typing = @import("typing.zig");
const at = @import("artifact_test.zig");
const expectShows = pt.expectShows;
const expectShowsRefused = pt.expectShowsRefused;

test "cmd_args: arguments flattened from lists, hidden ones and each option written as Buck2 writes them" {
    try expectShows("", "cmd_args(\"foo\", hidden = [\"bar\"], format = \"x{}y\", quote = \"shell\")", "cmd_args(\"foo\", hidden=[\"bar\"], format=\"x{}y\", quote=\"shell\")");
    try expectShows("", "cmd_args(\"a\", [\"b\", [test_artifact(\"c\")]], ctx.label, ctx.label.raw_target(), ctx.label.path, cmd_args(\"d\"), RunInfo())", "cmd_args(\"a\", \"b\", <source artifact c>, root//pkg:t ({L}), root//pkg:t, root//pkg, cmd_args(\"d\"), RunInfo(args=cmd_args()))");
    try expectShows("", "cmd_args(\"a\", hidden = \"h\", delimiter = \",\", format = \"{}\", prepend = \"p\", quote = \"shell\", ignore_artifacts = True, experimental_salt_hidden = True, absolute_prefix = \"ap\", absolute_suffix = \"as\", parent = 2, relative_to = (test_artifact(\"d\"), 1), replace_regex = [])", "cmd_args(\"a\", hidden=[\"h\"], relative_to=<source artifact d>, relative_to_parent=1, absolute_prefix=\"ap\", absolute_suffix=\"as\", parent=2, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", prepend=\"p\", quote=\"shell\")");
    try expectShows("", "[cmd_args(relative_to = test_artifact(\"d\")), cmd_args(format = \"{}\"), cmd_args(ignore_artifacts = False, parent = 0)]", "[cmd_args(relative_to=<source artifact d>), cmd_args(), cmd_args()]");
    try expectShows("", "[type(cmd_args()), dir(cmd_args()), hasattr(cmd_args(), \"inputs\")]", "[\"cmd_args\", [\"add\", \"copy\", \"inputs\", \"outputs\", \"relative_to\"], True]");
}

test "cmd_args: what is no command-line argument, an unknown quoting style, a parent out of range and a replace_regex of the wrong type are refused" {
    try expectShowsRefused("", "cmd_args(1)", "Type of parameter `args` doesn't match, expected `tuple[" ++ typing.arg_or_list_text ++ ", ...]`, actual `tuple (repr: (1,))`");
    try expectShowsRefused("", "cmd_args([\"a\", None])", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `NoneType (repr: None)`");
    try expectShowsRefused("", "cmd_args(hidden = [1])", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(quote = \"x\")", "Unknown quoting style `x`");
    try expectShowsRefused("", "cmd_args(parent = -1)", "Integer value is too big to fit in u32: -1");
    try expectShowsRefused("", "cmd_args(parent = 1 << 70)", "Integer value is too big to fit in u32: 1180591620717411303424");
    try expectShowsRefused("", "cmd_args(relative_to = (test_artifact(\"d\"), 4294967296))", "Integer value is too big to fit in u32: 4294967296");
    try expectShowsRefused("", "cmd_args(relative_to = \"d\")", "Type of parameter `relative_to` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot | (Artifact | CellRoot | OutputArtifact | ProjectRoot, int)`, actual `string (repr: \"d\")`");
    try expectShowsRefused("", "cmd_args(relative_to = (test_artifact(\"d\"), \"x\"))", "Type of parameter `relative_to` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot | (Artifact | CellRoot | OutputArtifact | ProjectRoot, int)`, actual `tuple (repr: (<source artifact d>, \"x\"))`");
    try expectShowsRefused("", "cmd_args(replace_regex = [(1, \"b\")])", "Type of parameter `replace_regex` doesn't match, expected `list[(BuckRegex | str, str)] | (BuckRegex | str, str)`, actual `list (repr: [(1, \"b\")])`");
    try expectShowsRefused("", "cmd_args(replace_regex = 1)", "Type of parameter `replace_regex` doesn't match, expected `list[(BuckRegex | str, str)] | (BuckRegex | str, str)`, actual `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(delimiter = 1)", "Type of parameter `delimiter` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(nope = 1)", "cmd_args: unexpected keyword argument \"nope\"");
    try expectShowsRefused("", "{cmd_args(): 1}", "Value of type `cmd_args` is not hashable");
}

/// A list that holds itself.
const looped =
    \\def looped():
    \\    l = ["a"]
    \\    l.append(l)
    \\    return cmd_args(l)
    \\
;

test "cmd_args: a list nested past the evaluator's limit is refused" {
    try expectShowsRefused(looped, "looped()", "cmd_args: a list nested more than 1000 deep");
}

test "cmd_args: add appends to the same cmd_args, copy makes another, relative_to sets the origin; each is equal only to itself" {
    try expectShows("", "(lambda c: (c.add(\"b\", [\"c\"]) == c, c, cmd_args() == cmd_args()))(cmd_args(\"a\"))", "(True, cmd_args(\"a\", \"b\", \"c\"), False)");
    try expectShows("", "(lambda c: (lambda k: (c.add(\"b\"), k, k == c))(c.copy()))(cmd_args(\"a\", hidden = \"h\", delimiter = \",\"))", "(cmd_args(\"a\", \"b\", hidden=[\"h\"], delimiter=\",\"), cmd_args(\"a\", hidden=[\"h\"], delimiter=\",\"), False)");
    try expectShows("", "cmd_args(\"a\").copy()", "cmd_args(\"a\")");
    try expectShows("", "[cmd_args(\"a\").relative_to(test_artifact(\"d\"), parent = 1), cmd_args(\"a\", delimiter = \",\").relative_to(test_artifact(\"e\")), cmd_args(relative_to = (test_artifact(\"d\"), 2)).relative_to(test_artifact(\"e\"))]", "[cmd_args(\"a\", relative_to=<source artifact d>, relative_to_parent=1), cmd_args(\"a\", relative_to=<source artifact e>, delimiter=\",\"), cmd_args(relative_to=<source artifact e>)]");
    try expectShowsRefused("", "cmd_args().relative_to()", "relative_to: missing argument for directory");
    try expectShowsRefused("", "cmd_args().relative_to(\"d\")", "Type of parameter `directory` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot`, actual `string (repr: \"d\")`");
    try expectShowsRefused("", "cmd_args().relative_to(test_artifact(\"d\"), parent = \"x\")", "Type of parameter `parent` doesn't match, expected `int`, actual `string (repr: \"x\")`");
    try expectShowsRefused("", "cmd_args().relative_to(test_artifact(\"d\"), parent = -1)", "Integer value is too big to fit in u32: -1");
    try expectShowsRefused("", "cmd_args().add(1)", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args().add(x = 1)", "add: unexpected keyword argument \"x\"");
    try expectShowsRefused("", "cmd_args().copy(1)", "copy: got 1 arguments, want at most 0");
}

test "cmd_args: written to JSON as its arguments, hidden arguments and options, each argument as it is written" {
    try expectShows("", "json.encode(cmd_args(\"a\", test_artifact(\"x\")))", "\"{\\\"items\\\":[\\\"\\\\\\\"a\\\\\\\"\\\",\\\"<source artifact x>\\\"],\\\"hidden\\\":[],\\\"options\\\":null}\"");
    try expectShows("", "json.encode(cmd_args(hidden = \"h\", relative_to = test_artifact(\"d\"), quote = \"shell\", delimiter = \",\"))", "\"{\\\"items\\\":[],\\\"hidden\\\":[\\\"\\\\\\\"h\\\\\\\"\\\"],\\\"options\\\":{\\\"relative_to\\\":[\\\"<source artifact d>\\\",0],\\\"absolute_prefix\\\":null,\\\"absolute_suffix\\\":null,\\\"parent\\\":0,\\\"ignore_artifacts\\\":false,\\\"salt_hidden\\\":false,\\\"delimiter\\\":\\\",\\\",\\\"format\\\":null,\\\"prepend\\\":null,\\\"quote\\\":\\\"Shell\\\",\\\"replacements\\\":[]}}\"");
    try expectShows("", "json.encode(cmd_args(prepend = \"p\"))", "\"{\\\"items\\\":[],\\\"hidden\\\":[],\\\"options\\\":{\\\"relative_to\\\":null,\\\"absolute_prefix\\\":null,\\\"absolute_suffix\\\":null,\\\"parent\\\":0,\\\"ignore_artifacts\\\":false,\\\"salt_hidden\\\":false,\\\"delimiter\\\":null,\\\"format\\\":null,\\\"prepend\\\":\\\"p\\\",\\\"quote\\\":null,\\\"replacements\\\":[]}}\"");
}

/// A `cmd_args` in a dependency's provider, frozen: `add` and `relative_to` refuse to change it, `copy` makes one that changes.
const frozen_defs =
    \\OutInfo = provider(fields = ["out"])
    \\def _b(ctx):
    \\    return [DefaultInfo(), OutInfo(out = cmd_args("a"))]
    \\b = rule(impl = _b, attrs = {})
    \\def _t(ctx):
    \\    c = ctx.attrs.d[OutInfo].out
    \\    if ctx.attrs.how == "add":
    \\        c.add("x")
    \\    elif ctx.attrs.how == "relative":
    \\        c.relative_to(test_artifact("d"))
    \\    return [DefaultInfo(), OutInfo(out = c.copy().add("y"))]
    \\t = rule(impl = _t, attrs = {"d": attrs.dep(), "how": attrs.string()})
    \\
;

test "cmd_args: a frozen cmd_args refuses add and relative_to, and its copy is not frozen" {
    const fs = pt.files(frozen_defs,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "add", d = ":b", how = "add")
        \\t(name = "relative", d = ":b", how = "relative")
        \\t(name = "copy", d = ":b", how = "copy")
        \\
    );
    const immutable = "Error unpacking value for parameter `this` of type `cmd_args\n\nCaused by:\n    Immutable";
    try kit.expectRefused(&fs, "//pkg:add", immutable);
    try kit.expectRefused(&fs, "//pkg:relative", immutable);
    try kit.expectOutcome(&fs, "//pkg:copy", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=cmd_args(\"a\", \"y\"))])");
}

const head =
    \\    src = ctx.attrs.src
    \\    dep = ctx.attrs.d[FileInfo]
    \\
;

/// Expects the analysis of `//pkg:t`, running `head` then `body`, to return `OutInfo(out = <out>)` written as `want`.
fn expect(comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    return at.expectOut(head ++ body, out, "//pkg:t", want, &.{});
}

/// Expects the analysis of `//pkg:t`, running `head` then `body`, to fail with `message`.
fn fails(comptime body: []const u8, comptime message: []const u8) !void {
    return at.expectFails(head ++ body, "//pkg:t", message, &.{});
}

const dep_f = "<build artifact o/out.txt bound to root//pkg:b ({L})>";

test "cmd_args: is written as Buck2 writes it, its arguments, hidden values and each option that is set, in Buck2's order" {
    try expect(
        \\    xs = [
        \\        cmd_args("foo", hidden = ["bar"], format = "x{}y", quote = "shell"),
        \\        cmd_args(format = "{}"),
        \\        cmd_args(format = "{}x"),
        \\        cmd_args("a", ["b", ["c"]], delimiter = ",", prepend = "-p", absolute_prefix = "P", absolute_suffix = "S", parent = 2, ignore_artifacts = True, experimental_salt_hidden = True, replace_regex = [("a", "b"), ("c+", "d")]),
        \\        cmd_args(src, relative_to = (dep.f, 1)),
        \\        cmd_args(src).relative_to(dep.f),
        \\        cmd_args(replace_regex = ("x", "y")),
        \\    ]
        \\
    , "[str(x) for x in xs] + [type(xs[0]), repr(cmd_args())]",
        \\["cmd_args(\"foo\", hidden=[\"bar\"], format=\"x{}y\", quote=\"shell\")", "cmd_args()", "cmd_args(format=\"{}x\")", "cmd_args(\"a\", \"b\", \"c\", absolute_prefix=\"P\", absolute_suffix=\"S\", parent=2, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", prepend=\"-p\", replacements=[(\"a\", \"b\"), (\"c+\", \"d\")])", "cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>, relative_to_parent=1)", "cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>)", "cmd_args(replacements=[(\"x\", \"y\")])", "cmd_args", "cmd_args()"]
    );
}

test "cmd_args: a cmd_args and its inputs are written whole or refused by a writer too short for them" {
    try expect(
        \\    c = cmd_args("a", ["b"], hidden = ["h", src], delimiter = ",", format = "-{}", prepend = "p", quote = "shell", absolute_prefix = "P", absolute_suffix = "S", parent = 1, relative_to = (dep.f, 2), ignore_artifacts = True, experimental_salt_hidden = True, replace_regex = [("a", "b"), ("c", "d")])
        \\
    , "[check_written(x) for x in [c, cmd_args(), cmd_args(src, dep.f).inputs, cmd_args().inputs]]",
        \\["cmd_args(\"a\", \"b\", hidden=[\"h\", <source artifact pkg/a.c>], relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>, relative_to_parent=2, absolute_prefix=\"P\", absolute_suffix=\"S\", parent=1, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", format=\"-{}\", prepend=\"p\", quote=\"shell\", replacements=[(\"a\", \"b\"), (\"c\", \"d\")])", "cmd_args()", "command_line_inputs(<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>)", "command_line_inputs()"]
    );
}


test "cmd_args: nested cmd_args, RunInfo and lists at any depth flatten in order, with every kind of argument" {
    try expect(
        \\    inner = cmd_args("b", ["c", ["d"]])
        \\    c = cmd_args("a", inner, [src, [dep.f]], ctx.label, ctx.label.raw_target(), ctx.label.path, RunInfo(args = ["r1", cmd_args("r2")]), dep.o, [], "z")
        \\
    , "get_args(c)",
        \\["a", "b", "c", "d", "pkg/a.c", "out/b/o/out.txt", "root//pkg:t ({L})", "root//pkg:t", "./pkg", "r1", "r2", "out/b/o/out.txt", "z"]
    );
}

test "cmd_args: a value that is no argument is refused at any depth, and an environment value or an input that is not one argument" {
    const want = "Expected `" ++ typing.arg_or_list_text ++ "`, but got ";
    try expectShowsRefused("", "cmd_args([\"a\", [None]])", want ++ "`NoneType (repr: None)`");
    try expectShowsRefused("", "cmd_args(ctx.label.configured_target())", "Type of parameter `args` doesn't match, expected `tuple[" ++ typing.arg_or_list_text ++ ", ...]`, actual `tuple (repr: (root//pkg:t ({L}),))`");
    try expectShowsRefused("", "cmd_args(hidden = [True])", want ++ "`bool (repr: True)`");
    try expectShowsRefused("", "cmd_args().add(\"a\", OutInfo(out = 1))", want ++ "`Provider (repr: OutInfo(out=1))`");
    const one = "Expected `" ++ typing.arg_text ++ "`, but got ";
    try expectShowsRefused("", "render_args(\"a\", env = {\"X\": 1})", one ++ "`int (repr: 1)`");
    try expectShowsRefused("", "render_args(\"a\", env = {\"X\": [\"l\"]})", one ++ "`list (repr: [\"l\"])`");
    try expectShowsRefused("", "make_inputs([1])", one ++ "`int (repr: 1)`");
}

test "cmd_args: replace_regex takes a pair or a list of pairs, written and encoded as given, and a pattern that does not parse is refused" {
    try expect(
        \\    xs = [cmd_args(replace_regex = ("x", "y")), cmd_args("a", replace_regex = [("a", "b"), ("c+", "d")]), cmd_args(replace_regex = [])]
        \\
    , "[repr(x) for x in xs] + [json.decode(json.encode(xs[1]))[\"options\"][\"replacements\"]]",
        \\["cmd_args(replacements=[(\"x\", \"y\")])", "cmd_args(\"a\", replacements=[(\"a\", \"b\"), (\"c+\", \"d\")])", "cmd_args()", [["a", "b"], ["c+", "d"]]]
    );
    try expectShowsRefused("", "cmd_args(replace_regex = (\"(\", \"x\"))", "regex parse error in `(`: " ++ open_group);
}

test "cmd_args: inputs and outputs are made with each allocation refused in turn" {
    try expectShows("", "len(cmd_args(\"a\", test_artifact(\"d\")).inputs)", "1");
    try expectShows("", "cmd_args(\"a\", test_artifact(\"d\")).outputs", "[]");
}

/// What the regex module says of the pattern `(`.
const open_group = "unclosed group";

test "cmd_args: what add() appends and what relative_to() sets is what renders" {
    try expect(
        \\    c = cmd_args("a", format = "-{}")
        \\    c.add("b", ["c"])
        \\    g = cmd_args(src)
        \\    g.relative_to(src)
        \\    g.relative_to(dep.f, parent = 1)
        \\
    , "[get_args(c), get_args(g)]",
        \\[["-a", "-b", "-c"], ["../../../pkg/a.c"]]
    );
}



test "cmd_args: inputs holds each input once, the hidden ones too, has a length and equals another of the same inputs in any order" {
    try expect(
        \\    c = cmd_args(src, dep.f, dep.p, src, "s", ctx.label, hidden = [dep.f, cmd_args(src)])
        \\    i = c.inputs
        \\
    , "[len(i), type(i), repr(cmd_args(src, dep.f).inputs), i == make_inputs([dep.p, src, dep.f]), i == make_inputs([src, dep.f]), i == make_inputs([src, dep.f, dep.o]), i == make_inputs([src, dep.f, ctx.label]), make_inputs([src]) == make_inputs([dep.f]), i == [src], len(cmd_args(\"a\").inputs), cmd_args(\"a\").inputs == make_inputs([])]",
        \\[3, "CommandLineInputs", "command_line_inputs(<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>)", True, False, False, False, False, False, 0, True]
    );
}

test "cmd_args: outputs lists each output artifact once, in the order met, and a bound output read is no output" {
    try expect(
        \\    out = ctx.actions.declare_output("o.txt")
        \\    c = cmd_args(out.as_output(), [out.as_output(), dep.o], dep.f, hidden = [dep.o])
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[repr(c.outputs), len(c.inputs), cmd_args(\"a\").outputs]",
        \\["[<output artifact for o.txt>, <output artifact for out.txt>]", 1, []]
    );
}

test "cmd_args: an output in a read position is refused until an action binds it, by inputs and by rendering" {
    const unbound = "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:t ({L}))/o.txt";
    const decl = "    out = ctx.actions.declare_output(\"o.txt\")\n";
    try fails(decl ++ "    cmd_args(out).inputs\n", unbound);
    try fails(decl ++ "    cmd_args(\"a\", hidden = [out]).inputs\n", unbound);
    try fails(decl ++ "    cmd_args(out, experimental_salt_hidden = True).outputs\n", unbound);
    try fails(decl ++ "    get_args(cmd_args(out))\n", unbound);
    try fails(decl ++ "    get_args(cmd_args(src, relative_to = out))\n", unbound);
    try fails(decl ++ "    cmd_args(out, ignore_artifacts = True).inputs\n", unbound);
    try expect(decl ++
        \\    c = cmd_args(out, "a")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[len(c.inputs), get_args(c)]",
        \\[1, ["out/t/o.txt", "a"]]
    );
}

test "cmd_args: under ignore_artifacts only an output whose path is made from its content is an input, for its path, and none from a hidden list" {
    try expect(
        \\    n = ctx.actions.declare_output("n", has_content_based_path = False)
        \\    out = ctx.actions.declare_output("o")
        \\    c = cmd_args(src, dep.f, n, out.as_output(), ignore_artifacts = True)
        \\    ctx.actions.run(outputs = [n.as_output(), out.as_output()])
        \\    r = render_args(c)
        \\
    , "[len(c.inputs), c.outputs, r.argv, r.inputs, r.requires, r.hidden, len(cmd_args(\"a\", hidden = [src, n], ignore_artifacts = True).inputs), len(cmd_args(\"a\", hidden = [cmd_args(dep.f, ignore_artifacts = True)]).inputs)]",
        \\[1, [], ["pkg/a.c", "out/b/o/out.txt", "out/t/n", "out/t/o"], ["out/b/o/out.txt"], ["path"], [], 0, 0]
    );
}

test "cmd_args: a hidden output whose path is made from its content is refused under ignore_artifacts, each named once" {
    try fails("    cmd_args(\"a\", hidden = [dep.f, dep.f, dep.p], ignore_artifacts = True).inputs\n",
        \\Artifact(s) {"<build artifact o/out.txt bound to root//pkg:b ({L})>", "<build artifact o/out.txt/x bound to root//pkg:b ({L})>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    );
    try fails("    get_args(cmd_args(cmd_args(\"a\", hidden = [dep.f]), ignore_artifacts = True))\n",
        \\Artifact(s) {"<build artifact o/out.txt bound to root//pkg:b ({L})>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    );
}

test "cmd_args: the refusal of a hidden output under ignore_artifacts writes a quote in its name escaped" {
    try at.expectFails(
        \\    q = ctx.actions.declare_output("a\"b")
        \\    cmd_args(hidden = [q], ignore_artifacts = True).inputs
        \\
    , "//pkg:plain",
        \\Artifact(s) {"<build artifact a\"b declared at @>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    , &.{"ctx.actions.declare_output(\"a\\\"b\")"});
}

test "cmd_args: experimental_salt_hidden makes the hidden values inputs for their digest, under ignore_artifacts too" {
    try expect(
        \\    salted = render_args(cmd_args("a", hidden = [dep.f, src], ignore_artifacts = True, experimental_salt_hidden = True))
        \\    plain = render_args(cmd_args(src, hidden = [src, dep.f], experimental_salt_hidden = True))
        \\    upgraded = render_args(cmd_args(cmd_args(hidden = [src], experimental_salt_hidden = True), src))
        \\
    , "[(x.inputs, x.requires, x.hidden) for x in [salted, plain, upgraded]]",
        \\[(["out/b/o/out.txt", "pkg/a.c"], ["digest", "digest"], ["out/b/o/out.txt", "pkg/a.c"]), (["out/b/o/out.txt", "pkg/a.c"], ["digest", "contents"], ["out/b/o/out.txt"]), (["pkg/a.c"], ["contents"], [])]
    );
}

test "cmd_args: a RunInfo renders as its args, and gives their inputs" {
    try expect(
        \\    c = cmd_args("a", format = "-{}")
        \\
    , "[get_args(RunInfo(args = c)), get_args(RunInfo(args = RunInfo([\"x\"]))), len(RunInfo().args.inputs), RunInfo(cmd_args(src)).args.inputs == make_inputs([src])]",
        \\[["-a"], ["x"], 0, True]
    );
}

test "cmd_args: a cmd_args and its inputs are kept in a store, with every kind of option" {
    try expect(
        \\    xs = [cmd_args("a"), cmd_args(src, format = "{}x"), cmd_args(src, relative_to = dep.f), cmd_args(dep.o, hidden = [dep.f]), RunInfo(["r"])]
        \\
    , "xs + [xs[1].inputs]",
        \\[cmd_args("a"), cmd_args(<source artifact pkg/a.c>, format="{}x"), cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>), cmd_args(<output artifact for out.txt>, hidden=[<build artifact o/out.txt bound to root//pkg:b ({L})>]), RunInfo(args=cmd_args("r")), command_line_inputs(<source artifact pkg/a.c>)]
    );
}

/// A list and a `cmd_args`, each nested 1001 deep.
const deep_defs =
    \\def deep_list():
    \\    l = []
    \\    for _ in range(1001):
    \\        l = [l]
    \\    return l
    \\def deep_args():
    \\    c = cmd_args()
    \\    for _ in range(1001):
    \\        c = cmd_args(c)
    \\    return c
    \\
;

test "cmd_args: lists and cmd_args nested past the evaluator's limit are refused, not followed" {
    try expectShowsRefused(deep_defs, "cmd_args(deep_list())", "cmd_args: a list nested more than 1000 deep");
    try expectShowsRefused(deep_defs, "deep_args().inputs", "Recursion limit exceeded: cmd_args: arguments nested more than 1000 deep");
    try expectShowsRefused(deep_defs, "get_args(deep_args())", "cmd_args: arguments nested more than 1000 deep");
}

// A transitive set's arguments projection, as engine/tset makes one: the kit's `test_projection` stands for the values it is given.

test "cmd_args: a transitive set projection is an argument, rendered as each value it stands for, a list's elements one by one, through the scopes around it" {
    try expect(
        \\    p = test_projection(["a", [src, "b"], cmd_args(dep.f, format = "-I{}")])
        \\
    , "[type(p), get_args(cmd_args(\"x\", p)), get_args(cmd_args(p, format = \"<{}>\")), render_args(cmd_args(p)).inputs, render_args(cmd_args(\"y\", hidden = [p])).hidden]",
        \\["TransitiveSetArgsProjection", ["x", "a", "pkg/a.c", "b", "-Iout/b/o/out.txt"], ["<a>", "<pkg/a.c>", "<b>", "<-Iout/b/o/out.txt>"], ["out/b/o/out.txt", "pkg/a.c"], ["out/b/o/out.txt", "pkg/a.c"]]
    );
}

test "cmd_args: in inputs a transitive set projection is one group, once per set and projection, and none when it reads nothing" {
    try expect(
        \\    p = test_projection([src, dep.f])
        \\    q = test_projection([src], like = p)
        \\    o = test_projection([dep.p], index = 1, like = p)
        \\    e = test_projection(["s"])
        \\    i = cmd_args(src, p, q, o, e, p).inputs
        \\
    , "[len(i), repr(i), i == make_inputs([src, q, o]), i == make_inputs([src, p]), i == make_inputs([src, p, test_projection([src], index = 2, like = p)]), i == make_inputs([src, p, dep.f]), len(cmd_args(e).inputs), check_written(cmd_args(p).inputs)]",
        \\[3, "command_line_inputs(<source artifact pkg/a.c>, test_projection([<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>]), test_projection([<build artifact o/out.txt/x bound to root//pkg:b ({L})>]))", True, False, False, False, 0, "command_line_inputs(test_projection([<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>]))"]
    );
}

test "cmd_args: under ignore_artifacts a transitive set projection is a group only when one of its inputs is kept, and its outputs are never the command's" {
    try expect(
        \\    n = ctx.actions.declare_output("n", has_content_based_path = False)
        \\    out = ctx.actions.declare_output("o")
        \\    ctx.actions.run(outputs = [n.as_output(), out.as_output()])
        \\    kept = test_projection([n, dep.f])
        \\    dropped = test_projection([n, src])
        \\    c = cmd_args(kept, dropped, ignore_artifacts = True)
        \\    r = render_args(c)
        \\    w = cmd_args(test_projection([out.as_output(), "a"]))
        \\
    , "[len(c.inputs), r.argv, r.inputs, r.requires, w.outputs, get_args(w)]",
        \\[1, ["out/t/n", "out/b/o/out.txt", "out/t/n", "pkg/a.c"], ["out/b/o/out.txt"], ["path"], [], ["out/t/o", "a"]]
    );
}
