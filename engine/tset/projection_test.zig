//! A set's projections and traversals (projection.zig): what a command line and a JSON file make of them, how they are written, and
//! each refusal, as Buck2's tests of transitive sets have them (app/buck2_build_api_tests/src/interpreter/transitive_set.rs and
//! tests/core/transitive_sets at the commit tset.zig names).

const std = @import("std");
const kit = @import("kit_test.zig");

const args_defs =
    \\def project(val):
    \\    if val == 1:
    \\        return "foo"
    \\    if val == 2:
    \\        return cmd_args("bar")
    \\    if val == 3:
    \\        return ["baz"]
    \\    return val
    \\FooSet = transitive_set(args_projections = {"project": project})
    \\
;

test "projection: an arguments projection renders each node's projected value, a list's elements one by one" {
    try kit.expectOut(args_defs,
        \\    f3 = ctx.actions.tset(FooSet, value = 3)
        \\    f2 = ctx.actions.tset(FooSet, value = 2)
        \\    f1 = ctx.actions.tset(FooSet, value = 1, children = [f2, f3])
        \\
    , "[get_args(f1.project_as_args(\"project\")), get_args(cmd_args(\"x\", f1.project_as_args(\"project\", ordering = \"postorder\"), format = \"-{}\"))]",
        \\[["foo", "bar", "baz"], ["-x", "-bar", "-baz", "-foo"]]
    );
}

test "projection: a diamond projected as arguments gives its bottom once" {
    try kit.expectOut(args_defs,
        \\    bottom = ctx.actions.tset(FooSet, value = "bottom")
        \\    left = ctx.actions.tset(FooSet, value = "left", children = [bottom])
        \\    right = ctx.actions.tset(FooSet, value = "right", children = [bottom])
        \\    top = ctx.actions.tset(FooSet, value = "top", children = [left, right])
        \\
    , "[get_args(top.project_as_args(\"project\", ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[["top", "left", "bottom", "right"], ["bottom", "left", "right", "top"], ["top", "left", "right", "bottom"], ["top", "left", "right", "bottom"], ["top", "left", "bottom", "right"]]
    );
}

test "projection: Buck2's six-node graph projected in topological order" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"lower\": lambda v: v.lower()})\n",
        \\    f = ctx.actions.tset(FooSet, value = "F")
        \\    e = ctx.actions.tset(FooSet, value = "E")
        \\    d = ctx.actions.tset(FooSet, value = "D", children = [e, f])
        \\    c = ctx.actions.tset(FooSet, value = "C", children = [e])
        \\    b = ctx.actions.tset(FooSet, value = "B", children = [d, e])
        \\    a = ctx.actions.tset(FooSet, value = "A", children = [b, c])
        \\
    , "get_args(a.project_as_args(\"lower\", ordering = \"topological\"))",
        \\["a", "b", "d", "f", "c", "e"]
    );
}

test "projection: in a command line's inputs an arguments projection is one input, whatever it holds; with no artifact, none" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"project\": lambda v: v})\n",
        \\    f2 = ctx.actions.tset(FooSet, value = [test_artifact("a2.h"), test_artifact("a3.h")])
        \\    f1 = ctx.actions.tset(FooSet, value = [test_artifact("a1.h")], children = [f2])
        \\    p1 = f1.project_as_args("project")
        \\    words = ctx.actions.tset(FooSet, value = ["x"])
        \\
    , "[len(cmd_args().add(f2.project_as_args(\"project\")).inputs), len(cmd_args().add(p1).inputs), len(cmd_args(p1, p1, f1.project_as_args(\"project\")).inputs), len(cmd_args(words.project_as_args(\"project\")).inputs), get_args(p1)]",
        \\[1, 1, 1, 0, ["./a1.h", "./a2.h", "./a3.h"]]
    );
}

test "projection: a projection's traversal gives each node's projected value, in its order" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"project\": lambda v: v})\n",
        \\    f3 = ctx.actions.tset(FooSet, value = "baz")
        \\    f2 = ctx.actions.tset(FooSet, value = "bar", children = [f3])
        \\    f1 = ctx.actions.tset(FooSet, value = "foo", children = [f3, f2])
        \\
    , "[[get_args(x) for x in f1.project_as_args(\"project\").traverse()], list(f1.project_as_args(\"project\", ordering = \"topological\").traverse())]",
        \\[[["foo"], ["baz"], ["bar"]], ["foo", "bar", "baz"]]
    );
}

test "projection: a json projection is written by json.encode as the list of projected values, a nested projection as its own list" {
    try kit.expectOut("FooSet = transitive_set(json_projections = {\"project\": lambda v: struct(value = v)})\nBarSet = transitive_set(json_projections = {\"j\": lambda v: v})\n",
        \\    f3 = ctx.actions.tset(FooSet, value = "baz")
        \\    f2 = ctx.actions.tset(FooSet, value = "bar", children = [f3])
        \\    f1 = ctx.actions.tset(FooSet, value = "foo", children = [f3, f2])
        \\    p = f1.project_as_json("project")
        \\    outer = ctx.actions.tset(BarSet, value = {"inner": p, "list": [1, None, True]})
        \\
    , "[json.encode(p), json.encode(f1.project_as_json(\"project\", ordering = \"topological\")), list(p.traverse()), json.encode(outer.project_as_json(\"j\"))]",
        \\["[{\"value\":\"foo\"},{\"value\":\"baz\"},{\"value\":\"bar\"}]", "[{\"value\":\"foo\"},{\"value\":\"bar\"},{\"value\":\"baz\"}]", [struct(value="foo"), struct(value="baz"), struct(value="bar")], "[{\"inner\":[{\"value\":\"foo\"},{\"value\":\"baz\"},{\"value\":\"bar\"}],\"list\":[1,null,true]}]"]
    );
}

test "projection: a node without a value projects nothing; its children project theirs" {
    try kit.expectOut("FooSet = transitive_set(json_projections = {\"j\": lambda v: v}, args_projections = {\"a\": lambda v: v})\n",
        \\    leaf = ctx.actions.tset(FooSet, value = "x")
        \\    root = ctx.actions.tset(FooSet, children = [leaf, ctx.actions.tset(FooSet)])
        \\
    , "[json.encode(root.project_as_json(\"j\")), get_args(root.project_as_args(\"a\")), list(root.traverse())]",
        \\["[\"x\"]", ["x"], ["x"]]
    );
}

test "projection: written with its name and set; its attributes; a traversal is written with its set" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"foo\": str}, json_projections = {\"bar\": str})\n",
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    p = f1.project_as_args("foo")
        \\    j = f1.project_as_json("bar")
        \\
    , "[repr(p), repr(j), type(p), type(j), dir(p), p.projection_name, p.transitive_set == f1, repr(f1.traverse()), repr(p.traverse()), repr(j.traverse()), type(f1.traverse()), type(p.traverse()), isinstance(p, TransitiveSetArgsProjection), isinstance(j, TransitiveSetJsonProjection), isinstance(f1.traverse(), TransitiveSetIterator), isinstance(p.traverse(), TransitiveSetArgsProjectionIterator)]",
        \\["TransitiveSetProjection(foo, TransitiveSet=FooSet(value=1, 0 children))", "TransitiveSetProjection(bar, TransitiveSet=FooSet(value=1, 0 children))", "TransitiveSetArgsProjection", "TransitiveSetJsonProjection", ["projection_name", "transitive_set", "traverse"], "foo", True, "Traversal(FooSet(value=1, 0 children))", "Traversal(FooSet(value=1, 0 children)[\"0\"])", "Traversal(FooSet(value=1, 0 children)[\"1\"])", "TransitiveSetIterator", "TransitiveSetArgsProjectionIterator", True, True, True, True]
    );
}

test "projection: a provider holding a projection is storable when its set is" {
    const fs = kit.pkgFiles("FooSet = transitive_set(args_projections = {\"a\": lambda v: \"x\"})\n",
        \\    s = ctx.actions.tset(FooSet, value = ctx.actions)
        \\
    , "[s.project_as_args(\"a\")]");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ kit.default_info ++ ", OutInfo(out=[TransitiveSetProjection(a, TransitiveSet=FooSet(value=<ctx.actions>, 0 children))])])");
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"a\": lambda v: \"x\"}, json_projections = {\"j\": lambda v: 1})\n",
        \\    s = ctx.actions.tset(FooSet, value = 1)
        \\
    , "[s.project_as_args(\"a\"), s.project_as_json(\"j\")]",
        \\[TransitiveSetProjection(a, TransitiveSet=FooSet(value=1, 0 children)), TransitiveSetProjection(j, TransitiveSet=FooSet(value=1, 0 children))]
    );
}

test "projection: an arguments projection that gives no command-line argument is refused" {
    const expected = "Expected `Artifact | CellPath | CellRoot | Label | OutputArtifact | ProjectRoot | ResolvedStringWithMacros | TaggedCommandLine | TargetLabel | TransitiveSetArgsProjection | WriteJsonCliArgs | cmd_args | str | RunInfo`, but got ";
    try kit.expectFails("FooSet = transitive_set(args_projections = {\"p\": lambda v: None})\n", "    ctx.actions.tset(FooSet, value = 1)\n", expected ++ "`NoneType (repr: None)`");
    try kit.expectFails("FooSet = transitive_set(args_projections = {\"p\": lambda v: [\"a\", 1]})\n", "    ctx.actions.tset(FooSet, value = 1)\n", expected ++ "`int (repr: 1)`");
}

test "projection: a json projection that gives a value write_json cannot write, at any depth, is refused" {
    const expected = "Expected a value `write_json` writes, but got ";
    try kit.expectFails("FooSet = transitive_set(json_projections = {\"p\": lambda v: [{\"a\": (1, len)}]})\n", "    ctx.actions.tset(FooSet, value = 1)\n", expected ++ "`function (repr: <built-in function len>)`");
    try kit.expectFails("FooSet = transitive_set(json_projections = {\"p\": lambda v: {len: 1}})\n", "    ctx.actions.tset(FooSet, value = 1)\n", expected ++ "`function (repr: <built-in function len>)`");
    try kit.expectFails("FooSet = transitive_set(json_projections = {\"p\": lambda v: v})\n", "    ctx.actions.tset(FooSet, value = ctx.actions)\n", expected ++ "`AnalysisActions (repr: <ctx.actions>)`");
    try kit.expectFails("FooSet = transitive_set(json_projections = {\"p\": lambda v: v})\n",
        \\    l = []
        \\    l.append(l)
        \\    ctx.actions.tset(FooSet, value = l)
        \\
    , "a json projection's value nested more than 1000 deep");
}

test "projection: a json projection of records, enums, tuples and other sets' projections is taken" {
    try kit.expectOut(
        \\R = record(a = int)
        \\E = enum("x", "y")
        \\FooSet = transitive_set(json_projections = {"p": lambda v: v})
        \\
    ,
        \\    inner = ctx.actions.tset(FooSet, value = 1)
        \\    s = ctx.actions.tset(FooSet, value = [R(a = 1), E("x"), (1.5, "t"), inner.project_as_json("p")])
        \\
    , "json.encode(s.project_as_json(\"p\"))",
        \\"[[{\"a\":1},\"x\",[1.5,\"t\"],[1]]]"
    );
}

test "projection: a projection that fails is refused with its name and its failure" {
    try kit.expectFails("FooSet = transitive_set(args_projections = {\"p\": lambda v: 1 // 0})\n", "    ctx.actions.tset(FooSet, value = 1)\n",
        "Error evaluating transitive set projection p\n\nCaused by:\n    floored division by zero");
}

test "projection: an unknown projection is refused with the valid ones of its kind; one of the other kind names the method to use" {
    const defs = "FooSet = transitive_set(args_projections = {\"a\": str, \"b\": str}, json_projections = {\"j\": str})\n";
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(\"c\")\n", "The requested projection `c` does not exist. Valid projections: a, b");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_json(\"c\")\n", "The requested projection `c` does not exist. Valid projections: j");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(\"j\")\n", "Requested a args projection, but `j` is a `json` projection (and should use `project_as_json` instead)");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_json(\"a\")\n", "Requested a json projection, but `a` is a `args` projection (and should use `project_as_args` instead)");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(\"c\", ordering = \"nope\")\n", "The requested projection `c` does not exist. Valid projections: a, b");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(1)\n", "Type of parameter `projection` doesn't match, expected `str`, actual `int (repr: 1)`");
}

test "projection: an unknown ordering is refused, by name and by type" {
    const defs = "FooSet = transitive_set(args_projections = {\"a\": str})\n";
    const unknown = "Expected ordering to be one of `preorder`, `postorder`, `topological`, `bfs`, or `dfs`,  but got `nope`";
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(\"a\", ordering = \"nope\")\n", unknown);
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).traverse(ordering = \"nope\")\n", unknown);
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).traverse(ordering = 1)\n", "Type of parameter `ordering` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).traverse(\"preorder\")\n", "traverse: got 1 arguments, want at most 0");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args(\"a\").traverse(1)\n", "traverse: got 1 arguments, want at most 0");
}

test "projection: a set, its projections and its traversals are written whole or refused by a writer too short for them" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"a\": str}, json_projections = {\"j\": str})\n",
        \\    s = ctx.actions.tset(FooSet, value = 1, children = [ctx.actions.tset(FooSet)])
        \\
    , "[check_written(x) for x in [s, s.project_as_args(\"a\"), s.project_as_json(\"j\"), s.traverse(), s.project_as_json(\"j\").traverse(), FooSet, transitive_set()]]",
        \\["FooSet(value=1, 1 children)", "TransitiveSetProjection(a, TransitiveSet=FooSet(value=1, 1 children))", "TransitiveSetProjection(j, TransitiveSet=FooSet(value=1, 1 children))", "Traversal(FooSet(value=1, 1 children))", "Traversal(FooSet(value=1, 1 children)[\"1\"])", "FooSet", "unnamed transitive set"]
    );
}

test "projection: project_as_args and project_as_json without a projection are refused" {
    const defs = "FooSet = transitive_set(args_projections = {\"a\": str})\n";
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_args()\n", "project_as_args: missing argument for projection");
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet).project_as_json()\n", "project_as_json: missing argument for projection");
}

test "projection: a json projection's value is checked inside records and structs, and command-line arguments are taken" {
    const defs = "R = record(a = typing.Any)\nFooSet = transitive_set(json_projections = {\"p\": lambda v: v})\n";
    const expected = "Expected a value `write_json` writes, but got `function (repr: <built-in function len>)`";
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet, value = R(a = len))\n", expected);
    try kit.expectFails(defs, "    ctx.actions.tset(FooSet, value = struct(a = [len]))\n", expected);
    try kit.expectOut(defs, "", "ctx.actions.tset(FooSet, value = [test_artifact(\"a.c\"), cmd_args(\"x\")]).value",
        \\[<source artifact a.c>, cmd_args("x")]
    );
}

test "projection: the JSON content walk of write_json reads the artifacts of a json projection's values, each once, and those of an arguments projection" {
    try kit.expectOut("FooSet = transitive_set(args_projections = {\"a\": lambda v: v}, json_projections = {\"j\": lambda v: {\"src\": v}})\n",
        \\    a = ctx.actions.tset(FooSet, value = test_artifact("a.c"))
        \\    b = ctx.actions.tset(FooSet, value = test_artifact("b.c"), children = [a])
        \\    top = ctx.actions.tset(FooSet, children = [b, a])
        \\
    , "[walk_json({\"files\": top.project_as_json(\"j\")}), walk_json([top.project_as_args(\"a\")]), walk_json(ctx.actions.tset(FooSet).project_as_json(\"j\"))]",
        \\[[<source artifact b.c>, <source artifact a.c>], [<source artifact b.c>, <source artifact a.c>], []]
    );
}
