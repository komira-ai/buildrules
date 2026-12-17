//! The graph a store keeps of the sets a value holds (dag.zig): each node once, after what it refers to, and the digests that tell
//! nodes apart.

const std = @import("std");
const kit = @import("kit_test.zig");

const defs =
    \\FooSet = transitive_set(args_projections = {"a": lambda v: str(v)}, json_projections = {"j": lambda v: v}, reductions = {"n": lambda c, v: len(c)})
    \\
;

test "dag: a diamond is four entries, its bottom once, each after its children" {
    try kit.expectOut(defs,
        \\    bottom = ctx.actions.tset(FooSet, value = "bottom")
        \\    left = ctx.actions.tset(FooSet, value = "left", children = [bottom])
        \\    right = ctx.actions.tset(FooSet, value = "right", children = [bottom])
        \\    top = ctx.actions.tset(FooSet, value = "top", children = [left, right])
        \\    d = store_digests([top, left])
        \\
    , "[store_dag([top]), store_dag([top, left, bottom]), len(d), len(set(d))]",
        \\[[("bottom", []), ("left", [0]), ("right", [0]), ("top", [1, 2])], [("bottom", []), ("left", [0]), ("right", [0]), ("top", [1, 2])], 4, 4]
    );
}

test "dag: a set held in a node's value, its projections or its reductions is an entry before the node" {
    try kit.expectOut(
        \\FooSet = transitive_set(args_projections = {"a": lambda v: v["p"]}, reductions = {"r": lambda c, v: v["l"]})
        \\BarSet = transitive_set(args_projections = {"a": lambda v: "x"})
        \\
    ,
        \\    inner = ctx.actions.tset(BarSet, value = 1)
        \\    held = ctx.actions.tset(FooSet, value = {"p": inner.project_as_args("a"), "s": inner, "l": [inner]})
        \\    dag = store_dag([held])
        \\
    , "[len(dag), dag[0][0], dag[1][1]]",
        \\[2, 1, []]
    );
}

test "dag: the digest of a node changes with its value, its children, its definition and its maker's count, and is a SHA-256" {
    try kit.expectOut(defs ++ "BarSet = transitive_set()\n",
        \\    a = ctx.actions.tset(FooSet, value = 1)
        \\    b = ctx.actions.tset(FooSet, value = 1)
        \\    c = ctx.actions.tset(FooSet, value = 2)
        \\    d = ctx.actions.tset(FooSet, value = 1, children = [a])
        \\    e = ctx.actions.tset(BarSet, value = 1)
        \\    f = ctx.actions.tset(FooSet)
        \\    digests = store_digests([a, b, c, d, e, f])
        \\
    , "[len(digests), len(set(digests)), len(digests[0])]",
        \\[6, 6, 64]
    );
}

test "dag: values of every shape digest, and the digests of one analysis are the same each time it runs" {
    const fs = kit.pkgFiles(defs ++ "PlainSet = transitive_set()\nR = record(x = int)\nE = enum(\"p\")\n",
        \\    leaf = ctx.actions.tset(PlainSet, value = test_artifact("a.c"))
        \\    v = {"l": [1, 2.5, None, True], "t": (1, "x"), "s": struct(a = 1), "r": R(x = 1), "e": E("p"), "set": set([1]), "c": cmd_args("a", hidden = ["h"]), "p": ctx.actions.tset(FooSet, value = 1).project_as_args("a"), "f": len}
        \\    top = ctx.actions.tset(PlainSet, value = v, children = [leaf])
        \\    loop = []
        \\    loop.append(loop)
        \\    deep = ctx.actions.tset(PlainSet, value = loop)
        \\
    , "store_digests([top, deep])");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try kit.outcome(a, &fs, "//pkg:t");
    try std.testing.expect(std.mem.indexOf(u8, first, "OutInfo(out=[\"") != null);
    try std.testing.expectEqualStrings(first, try kit.outcome(a, &fs, "//pkg:t"));
    try kit.expectOutcome(&fs, "//pkg:t", first);
}

test "dag: many sets held in a node's value, its projections and its reductions are each an entry once" {
    try kit.expectOut(
        \\BarSet = transitive_set(args_projections = {"b": lambda v: "x"})
        \\FooSet = transitive_set(args_projections = {"a": lambda v: [x.project_as_args("b") for x in v]}, reductions = {"r": lambda c, v: v + v})
        \\
    ,
        \\    xs = [ctx.actions.tset(BarSet, value = i) for i in range(20)]
        \\    top = ctx.actions.tset(FooSet, value = xs)
        \\    lone = ctx.actions.tset(FooSet, value = [xs[0]])
        \\
    , "[len(store_dag([top])), store_dag([top])[20][0] == xs, len(store_dag([lone, top]))]",
        \\[21, True, 22]
    );
}

test "dag: identical sets made by two targets, at different counts, are two nodes; what an action reads of their projections is the same" {
    // A node's digest names its maker (the analysis's configured label and its count of sets made), as Buck2's own test
    // test_transitive_set_deduplication needs: two equal calls are two nodes. An action reads the projections, rendered: those hold
    // only what the nodes project, so an action's key, made from what it reads, does not move with the target that made the sets.
    const fs = [_][2][]const u8{
        .{ "pkg/defs.bzl",
        \\FooSet = transitive_set(args_projections = {"a": lambda v: cmd_args(v, format = "--x={}")}, json_projections = {"j": lambda v: v})
        \\Seen = provider(fields = ["args", "json", "digests"])
        \\OutInfo = provider(fields = ["out"])
        \\
        \\def _mk(ctx):
        \\    if ctx.label.name == "two":
        \\        ctx.actions.tset(FooSet, value = "pad")
        \\    s = ctx.actions.tset(FooSet, value = "v", children = [ctx.actions.tset(FooSet, value = "c")])
        \\    return [DefaultInfo(), Seen(args = get_args(cmd_args("tool", s.project_as_args("a"))), json = json.encode(s.project_as_json("j")), digests = store_digests([s]))]
        \\
        \\mk = rule(impl = _mk, attrs = {})
        \\
        \\def _use(ctx):
        \\    x, y = [d[Seen] for d in ctx.attrs.deps]
        \\    return [DefaultInfo(), OutInfo(out = [x.args, x.json, x.args == y.args, x.json == y.json, [a != b for a, b in zip(x.digests, y.digests)]])]
        \\
        \\use = rule(impl = _use, attrs = {"deps": attrs.list(attrs.dep())})
        \\
        },
        .{ "pkg/RULES",
        \\load("//pkg:defs.bzl", "mk", "use")
        \\mk(name = "one")
        \\mk(name = "two")
        \\use(name = "t", deps = [":one", ":two"])
        \\
        },
    };
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ kit.default_info ++
        ", OutInfo(out=[[\"tool\", \"--x=v\", \"--x=c\"], \"[\\\"v\\\",\\\"c\\\"]\", True, True, [True, True]])])");
}
