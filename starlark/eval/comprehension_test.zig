//! Comprehensions: a block of their own. The variables their `for` clauses assign do not leak into the code around them, and do not touch a
//! variable of the same name outside; the first iterable is read outside the block, everything else inside.

const kit = @import("testkit.zig");

test "the loop variable of a comprehension does not leak, at the top level or in a function" {
    try kit.expectError("squares = [item for item in [1, 2]]\nprint(item)", "Variable `item` not found");
    try kit.expectError("def compute():\n    squares = [item for item in [1, 2]]\n    return item\n", "Variable `item` not found");
    try kit.expectError("pairs = {entry: 1 for entry in [1]}\nprint(entry)", "Variable `entry` not found");
}

test "a comprehension's variable shadows a variable of the same name, which keeps its value" {
    try kit.expectRuns(
        \\x = "outer"
        \\assert_eq([x for x in [1, 2]], [1, 2])
        \\assert_eq(x, "outer")
        \\def f():
        \\    x = "local"
        \\    y = [x * 2 for x in [1, 2]]
        \\    return (x, y)
        \\assert_eq(f(), ("local", [2, 4]))
    );
}

test "the first iterable is read outside the block: a variable of the same name there is the outer one" {
    try kit.expectRuns(
        \\x = [[1], [2, 3]]
        \\assert_eq([x for x in x], [[1], [2, 3]])
        \\assert_eq([y for x in x for y in x], [1, 2, 3])
    );
}

test "clauses nest left to right, with if clauses filtering, and a dict comprehension keeps the last value of a key" {
    try kit.expectRuns(
        \\assert_eq([(a, b) for a in [1, 2] if a > 1 for b in "xy".elems()], [(2, "x"), (2, "y")])
        \\assert_fails(lambda: [c for c in "xy"], "string value is not iterable")
        \\assert_eq([a for a in range(10) if a % 2 if a > 4], [5, 7, 9])
        \\assert_eq({k % 2: k for k in range(5)}, {0: 4, 1: 3})
        \\assert_eq([[a for a in range(b)] for b in range(3)], [[], [0], [0, 1]])
    );
}

test "a comprehension's variables start unassigned each time it runs" {
    try kit.expectRuns(
        \\def f(n):
        \\    return [i for i in range(n)]
        \\assert_eq(f(2), [0, 1])
        \\assert_eq(f(0), [])
        \\assert_eq([lambda: i for i in [1]][0](), 1)
    );
}

test "a nested function reads a comprehension variable of the function around it" {
    try kit.expectRuns(
        \\def f():
        \\    return [(lambda: x)() for x in [1, 2]]
        \\assert_eq(f(), [1, 2])
    );
}

test "a comprehension over a value that is not iterable fails with its type" {
    try kit.expectError("[x for x in 1]", "int value is not iterable");
    try kit.expectError("{x: 1 for x in [[1]]}", "unhashable type: list");
}
