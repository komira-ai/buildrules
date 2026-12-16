//! A set (set.zig): `ctx.actions.tset`, what a set is written as and holds, its reductions, its identity, and each refusal, as Buck2's
//! tests of transitive sets have them (app/buck2_build_api_tests/src/interpreter/transitive_set.rs at the commit tset.zig names).

const std = @import("std");
const kit = @import("kit_test.zig");

const foo =
    \\FooSet = transitive_set()
    \\BarSet = transitive_set()
    \\
;

test "set: written with its value and its number of children, or its children alone" {
    try kit.expectOut(foo,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    f2 = ctx.actions.tset(FooSet, value = 2, children = [f1])
        \\    f3 = ctx.actions.tset(FooSet, children = [f1])
        \\
    , "[repr(f1), repr(f2), str(f3), type(f1), dir(f1), ctx.actions.tset(FooSet, value = [f1])]",
        \\["FooSet(value=1, 0 children)", "FooSet(value=2, 1 children)", "FooSet(1 children)", "TransitiveSet", ["children", "definition", "project_as_args", "project_as_json", "reduce", "traverse", "value"], FooSet(value=[FooSet(value=1, 0 children)], 0 children)]
    );
}

test "set: its definition, its value or None, and a new list of its children in the order given" {
    try kit.expectOut(foo,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    f2 = ctx.actions.tset(FooSet, value = 2)
        \\    f3 = ctx.actions.tset(FooSet, children = [f2, f1])
        \\    kids = f3.children
        \\    kids.append(f3)
        \\
    , "[f3.definition == FooSet, f3.value, f1.value, [c.value for c in f3.children], len(kids), f1 == f1, f1 == f2]",
        \\[True, None, 1, [2, 1], 3, True, False]
    );
}

test "set: children may be any iterable or absent; a value given as None is a value" {
    try kit.expectOut(foo,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    f2 = ctx.actions.tset(FooSet, value = 2)
        \\
    , "[list(ctx.actions.tset(FooSet, value = 0, children = c).traverse()) for c in [(f1, f2), {\"a\": f1}.values(), []]] + [ctx.actions.tset(FooSet, children = (f2,)).children, list(ctx.actions.tset(FooSet, value = None, children = [f1]).traverse()), repr(ctx.actions.tset(FooSet, value = None))]",
        \\[[0, 1, 2], [0, 1], [0], [FooSet(value=2, 0 children)], [None, 1], "FooSet(value=None, 0 children)"]
    );
}

test "set: the empty set has no value and no children, traverses and projects to nothing, and reduces its definition's way" {
    try kit.expectOut(
        \\def depth(children, value):
        \\    return max(children + [0]) + 1
        \\def text(v):
        \\    return str(v)
        \\FooSet = transitive_set(args_projections = {"a": text}, json_projections = {"j": text}, reductions = {"depth": depth, "value": lambda c, v: v})
        \\
    ,
        \\    e = ctx.actions.tset(FooSet)
        \\
    , "[repr(e), e.value, e.children, list(e.traverse()), get_args(e.project_as_args(\"a\")), json.encode(e.project_as_json(\"j\")), list(e.project_as_args(\"a\").traverse()), e.reduce(\"depth\"), e.reduce(\"value\"), len(cmd_args(e.project_as_args(\"a\")).inputs)]",
        \\["FooSet(0 children)", None, [], [], [], "[]", [], 1, None, 0]
    );
}

test "set: two calls with one value and the same children are two nodes; two equal values over different children are too" {
    try kit.expectOut(foo,
        \\    shared = ctx.actions.tset(FooSet, value = "s")
        \\    other = ctx.actions.tset(FooSet, value = "o")
        \\    x = ctx.actions.tset(FooSet, value = "v", children = [shared])
        \\    y = ctx.actions.tset(FooSet, value = "v", children = [shared])
        \\    z = ctx.actions.tset(FooSet, value = "v", children = [other])
        \\    both = ctx.actions.tset(FooSet, children = [x, y, z])
        \\    d = store_digests([x, y, z])
        \\
    , "[list(both.traverse()), x == y, len(d), d[1] != d[2], d[1] != d[4], d[0] != d[3]]",
        \\[["v", "s", "v", "v", "o"], False, 5, True, True, True]
    );
}

test "set: a diamond's bottom is one node, met once by every traversal" {
    try kit.expectOut(foo,
        \\    bottom = ctx.actions.tset(FooSet, value = "bottom")
        \\    left = ctx.actions.tset(FooSet, value = "left", children = [bottom])
        \\    right = ctx.actions.tset(FooSet, value = "right", children = [bottom])
        \\    top = ctx.actions.tset(FooSet, value = "top", children = [left, right])
        \\
    , "[list(top.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[["top", "left", "bottom", "right"], ["bottom", "left", "right", "top"], ["top", "left", "right", "bottom"], ["top", "left", "right", "bottom"], ["top", "left", "bottom", "right"]]
    );
}

test "set: a reduction runs once per node, when the node is made, however often it is read" {
    try kit.expectOut(
        \\def count(children, value):
        \\    value.append(1)
        \\    n = 1
        \\    for c in children:
        \\        n += c
        \\    return n
        \\FooSet = transitive_set(reductions = {"count": count})
        \\
    ,
        \\    log = []
        \\    bottom = ctx.actions.tset(FooSet, value = log)
        \\    left = ctx.actions.tset(FooSet, value = log, children = [bottom])
        \\    right = ctx.actions.tset(FooSet, value = log, children = [bottom])
        \\    top = ctx.actions.tset(FooSet, value = log, children = [left, right])
        \\    reads = [top.reduce("count"), top.reduce("count"), left.reduce("count"), bottom.reduce("count")]
        \\
    , "[len(log), reads]",
        \\[4, [5, 5, 2, 1]]
    );
}

test "set: reductions over children's reductions and the value, as Buck2's test has them" {
    try kit.expectOut(
        \\def depth(children, _value):
        \\    return max(children + [0]) + 1
        \\def truthyness(children, value):
        \\    c = all(children)
        \\    if value == None:
        \\        return c
        \\    return c and value
        \\FooSet = transitive_set(reductions = {"depth": depth, "truthyness": truthyness})
        \\
    ,
        \\    f3 = ctx.actions.tset(FooSet, value = False)
        \\    f2 = ctx.actions.tset(FooSet, value = True)
        \\    f1 = ctx.actions.tset(FooSet, value = True, children = [f2])
        \\    f0 = ctx.actions.tset(FooSet, children = [f1, f3])
        \\
    , "[[f.reduce(\"depth\") for f in [f3, f2, f1, f0]], [f.reduce(\"truthyness\") for f in [f3, f2, f1, f0]]]",
        \\[[1, 1, 2, 3], [False, True, True, False]]
    );
}

test "set: sets of a dependency, frozen, are children of a set of this analysis" {
    const fs = [_][2][]const u8{
        .{ "pkg/defs.bzl",
        \\FooSet = transitive_set()
        \\SetInfo = provider(fields = ["set"])
        \\def _lib(ctx):
        \\    s = ctx.actions.tset(FooSet, value = ctx.label.name, children = [d[SetInfo].set for d in ctx.attrs.deps])
        \\    return [DefaultInfo(), SetInfo(set = s)]
        \\lib = rule(impl = _lib, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
        \\def _top(ctx):
        \\    s = ctx.attrs.dep[SetInfo].set
        \\    mine = ctx.actions.tset(FooSet, value = "top", children = [s])
        \\    return [DefaultInfo(), SetInfo(set = [list(mine.traverse()), list(s.traverse(ordering = "postorder")), s.children[0].value])]
        \\top = rule(impl = _top, attrs = {"dep": attrs.dep()})
        \\
        },
        .{ "pkg/RULES",
        \\load("//pkg:defs.bzl", "lib", "top")
        \\lib(name = "a")
        \\lib(name = "b", deps = [":a"])
        \\lib(name = "c", deps = [":a", ":b"])
        \\top(name = "t", dep = ":c")
        \\
        },
    };
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ kit.default_info ++ ", SetInfo(set=[[\"top\", \"c\", \"a\", \"b\"], [\"a\", \"b\", \"c\"], \"a\"])])");
}

test "set: a provider holding a set is storable when what the set holds is" {
    try kit.expectOut(foo,
        \\    s = ctx.actions.tset(FooSet, value = struct(a = [1, "x"]), children = [ctx.actions.tset(FooSet, value = test_artifact("a.c"))])
        \\
    , "s", "FooSet(value=struct(a=[1, \"x\"]), 1 children)");
    const fs = kit.pkgFiles(foo,
        \\    s = ctx.actions.tset(FooSet, value = ctx.actions, children = [ctx.actions.tset(FooSet, value = 1)])
        \\    t = ctx.actions.tset(FooSet, children = [s])
        \\
    , "t");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ kit.default_info ++ ", OutInfo(out=FooSet(1 children))])");
}

test "set: the definition and children of the wrong type are refused with the parameter's type" {
    try kit.expectFails(foo, "    ctx.actions.tset(1)\n", "Type of parameter `definition` doesn't match, expected `TransitiveSetDefinition`, actual `int (repr: 1)`");
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet, children = 1)\n", "Type of parameter `children` doesn't match, expected `typing.Iterable`, actual `int (repr: 1)`");
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet, children = None)\n", "Type of parameter `children` doesn't match, expected `typing.Iterable`, actual `NoneType (repr: None)`");
    try kit.expectFails(foo, "    ctx.actions.tset()\n", "tset: missing argument for definition");
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet, 1)\n", "tset: got 2 arguments, want at most 1");
}

test "set: a definition not yet frozen, or frozen with no name, is refused" {
    try kit.expectFails(foo,
        \\    QuxSet = transitive_set()
        \\    ctx.actions.tset(QuxSet)
        \\
    , "Transitive set definition used before the module defining it finished loading");
    try kit.expectFails("SETS = [transitive_set()]\n", "    ctx.actions.tset(SETS[0])\n", "Transitive set was used before being assigned to a top-level variable, e.g. `MySet = transitive_set()`");
}

test "set: a child that is no set, or a set of another definition, is refused" {
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet, children = [1])\n", "Transitive set transitive values must be transitive sets, got `1`");
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet, children = [\"x\"])\n", "Transitive set transitive values must be transitive sets, got `x`");
    try kit.expectFails(foo,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    ctx.actions.tset(BarSet, children = [f1])
        \\
    , "Transitive set transitive values must be of the same transitive set type (expected: `TransitiveSetDefinition(BarSet declared in root//pkg/defs.bzl)`, got: `TransitiveSetDefinition(FooSet declared in root//pkg/defs.bzl)`)");
}

test "set: a reduction that fails is refused with its name and its failure" {
    try kit.expectFails("FooSet = transitive_set(reductions = {\"r\": lambda c, v: 1 // 0})\n", "    ctx.actions.tset(FooSet)\n",
        "Error evaluating transitive set reduction r\n\nCaused by:\n    floored division by zero");
}

test "set: an unknown reduction is refused with the valid ones" {
    try kit.expectFails("FooSet = transitive_set(reductions = {\"a\": lambda c, v: 1, \"b\": lambda c, v: 2})\n", "    ctx.actions.tset(FooSet).reduce(\"c\")\n",
        "The requested reduction `c` does not exist. Valid reduction: a, b");
    try kit.expectFails(foo, "    ctx.actions.tset(FooSet).reduce(1)\n", "Type of parameter `reduction` doesn't match, expected `str`, actual `int (repr: 1)`");
}

test "set: ctx.actions keeps every attribute of the analysis's and adds tset" {
    try kit.expectOut(foo, "", "[dir(ctx.actions), repr(ctx.actions), hasattr(ctx.actions, \"declare_output\"), hasattr(ctx.actions, \"nope\")]",
        \\[["declare_output", "tset"], "<ctx.actions>", True, False]
    );
}

test "set: a provider holding sets with reductions keeps them frozen; any child or value that cannot be stored makes the set unstorable" {
    try kit.expectOut("FooSet = transitive_set(reductions = {\"n\": lambda c, v: len(c), \"v\": lambda c, v: v})\n",
        \\    a = ctx.actions.tset(FooSet, value = 1)
        \\    b = ctx.actions.tset(FooSet, value = 2, children = [a])
        \\
    , "[b, b.reduce(\"n\")]", "[FooSet(value=2, 1 children), 1]");
    const reduced = kit.pkgFiles("FooSet = transitive_set(reductions = {\"n\": lambda c, v: len(c), \"r\": lambda c, v: [v, c]})\n",
        \\    x = ctx.actions.tset(FooSet, value = ctx.actions)
        \\    y = ctx.actions.tset(FooSet, value = ctx.actions)
        \\    z = ctx.actions.tset(FooSet, value = ctx.actions, children = [x, y])
        \\
    , "z");
    try kit.expectOutcome(&reduced, "//pkg:t", "storable false: Providers([" ++ kit.default_info ++ ", OutInfo(out=FooSet(value=<ctx.actions>, 2 children))])");
}

test "set: reduce without a reduction is refused" {
    try kit.expectFails("FooSet = transitive_set(reductions = {\"a\": lambda c, v: 1})\n", "    ctx.actions.tset(FooSet).reduce()\n", "reduce: missing argument for reduction");
}
