//! The orders of a traversal (order.zig) on the graphs of Buck2's tests and documentation, each list worked out by hand from the order's
//! definition.

const std = @import("std");
const kit = @import("kit_test.zig");

const defs =
    \\FooSet = transitive_set()
    \\
;

/// The graph of Buck2's documentation of transitive sets: A over B and C, B over D and E, C over E, D over E and F. E is below three
/// nodes and F below one; every order meets E more than once and gives it once.
const six =
    \\    f = ctx.actions.tset(FooSet, value = "F")
    \\    e = ctx.actions.tset(FooSet, value = "E")
    \\    d = ctx.actions.tset(FooSet, value = "D", children = [e, f])
    \\    c = ctx.actions.tset(FooSet, value = "C", children = [e])
    \\    b = ctx.actions.tset(FooSet, value = "B", children = [d, e])
    \\    a = ctx.actions.tset(FooSet, value = "A", children = [b, c])
    \\
;

test "order: each order of the six-node graph, each node once" {
    try kit.expectOut(defs, six, "[list(a.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]] + [list(a.traverse())]",
        \\[["A", "B", "D", "F", "E", "C"], ["E", "F", "D", "B", "C", "A"], ["A", "B", "D", "F", "C", "E"], ["A", "B", "C", "D", "E", "F"], ["A", "B", "D", "E", "F", "C"], ["A", "B", "D", "F", "E", "C"]]
    );
}

test "order: Buck2's four-node graph, its root without a value" {
    try kit.expectOut(defs,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    f2 = ctx.actions.tset(FooSet, value = 2, children = [f1])
        \\    f3 = ctx.actions.tset(FooSet, value = 3, children = [f1, f2])
        \\    f4 = ctx.actions.tset(FooSet, children = [f3])
        \\
    , "[list(f4.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[[3, 1, 2], [1, 2, 3], [3, 2, 1], [3, 1, 2], [3, 1, 2]]
    );
}

test "order: Buck2's nine-node graph, with nodes over lower levels and over siblings" {
    try kit.expectOut(defs,
        \\    f1 = ctx.actions.tset(FooSet, value = 1)
        \\    f2 = ctx.actions.tset(FooSet, value = 2)
        \\    f3 = ctx.actions.tset(FooSet, value = 3)
        \\    f4 = ctx.actions.tset(FooSet, value = 4)
        \\    f5 = ctx.actions.tset(FooSet, value = 5, children = [f1, f2])
        \\    f6 = ctx.actions.tset(FooSet, value = 6, children = [f1, f3])
        \\    f7 = ctx.actions.tset(FooSet, value = 7)
        \\    f8 = ctx.actions.tset(FooSet, value = 8, children = [f4, f7])
        \\    f9 = ctx.actions.tset(FooSet, value = 9, children = [f5, f6, f7, f8])
        \\
    , "[list(f9.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[[9, 5, 1, 2, 6, 3, 7, 8, 4], [1, 2, 5, 3, 6, 7, 4, 8, 9], [9, 5, 2, 6, 1, 3, 8, 4, 7], [9, 5, 6, 7, 8, 1, 2, 3, 4], [9, 5, 1, 2, 6, 3, 7, 8, 4]]
    );
}

test "order: a node one child reaches through another comes where each order puts it, once" {
    try kit.expectOut(defs,
        \\    f3 = ctx.actions.tset(FooSet, value = "baz")
        \\    f2 = ctx.actions.tset(FooSet, value = "bar", children = [f3])
        \\    f1 = ctx.actions.tset(FooSet, value = "foo", children = [f3, f2])
        \\
    , "[list(f1.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[["foo", "baz", "bar"], ["baz", "bar", "foo"], ["foo", "bar", "baz"], ["foo", "baz", "bar"], ["foo", "baz", "bar"]]
    );
}

test "order: the graph of Buck2's tests/core/transitive_sets test_transitive_sets gives its expected order" {
    try kit.expectOut(defs,
        \\    foo1 = ctx.actions.tset(FooSet, value = "foo1")
        \\    foo2 = ctx.actions.tset(FooSet, value = "foo2")
        \\    foo = ctx.actions.tset(FooSet, value = "foo", children = [foo1, foo2])
        \\    bar = ctx.actions.tset(FooSet, value = "bar", children = [foo, foo1])
        \\
    , "list(bar.traverse())",
        \\["bar", "foo", "foo2", "foo1"]
    );
}

test "order: a long chain is traversed and frozen without recursion, each order giving every node once" {
    try kit.expectOut(defs,
        \\    s = ctx.actions.tset(FooSet, value = 0)
        \\    for i in range(1, 2000):
        \\        s = ctx.actions.tset(FooSet, value = i, children = [s])
        \\
    , "[len(list(s.traverse(ordering = o))) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]] + [list(s.traverse(ordering = \"postorder\"))[0], s]",
        \\[2000, 2000, 2000, 2000, 2000, 0, FooSet(value=1999, 1 children)]
    );
}

test "order: a node with many children, some shared, in every order" {
    try kit.expectOut(defs,
        \\    shared = ctx.actions.tset(FooSet, value = "s")
        \\    kids = [ctx.actions.tset(FooSet, value = i, children = [shared]) for i in range(20)]
        \\    root = ctx.actions.tset(FooSet, value = "r", children = kids + [shared])
        \\
    , "[list(root.traverse(ordering = o)) for o in [\"preorder\", \"postorder\", \"topological\", \"bfs\", \"dfs\"]]",
        \\[["r", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, "s"], ["s", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, "r"], ["r", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, "s"], ["r", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, "s"], ["r", 0, "s", 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19]]
    );
}
