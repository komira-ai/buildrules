//! Assignment to tuples and lists of targets: each kind of value unpacks, nested targets unpack in turn, and a value of the wrong count or
//! kind fails with starlark-go's text exactly (assign.star checks them).

const kit = @import("testkit.zig");

test "a tuple, a list, a dict, a set and a range unpack into tuple and list targets, nested ones too" {
    try kit.expectRuns(
        \\a, b = 1, 2
        \\assert_eq((a, b), (1, 2))
        \\[c, d] = [3, 4]
        \\assert_eq((c, d), (3, 4))
        \\(e, [f, (g, h)]) = (5, [6, (7, 8)])
        \\assert_eq((e, f, g, h), (5, 6, 7, 8))
        \\k1, k2 = {"x": 1, "y": 2}
        \\assert_eq((k1, k2), ("x", "y"))
        \\s1, s2 = set([9, 10])
        \\assert_eq((s1, s2), (9, 10))
        \\r1, r2, r3 = range(3)
        \\assert_eq((r1, r2, r3), (0, 1, 2))
        \\(x,) = [11]
        \\assert_eq(x, 11)
        \\(y) = 12
        \\assert_eq(y, 12)
        \\for i, (j, k) in [(1, (2, 3))]:
        \\    assert_eq((i, j, k), (1, 2, 3))
    );
}

test "too few values: the text names what was given and what was wanted" {
    try kit.expectError("a, b, c = 1, 2", "too few values to unpack (got 2, want 3)");
    try kit.expectError("[a, b] = []", "too few values to unpack (got 0, want 2)");
}

test "too many values: the text names what was given and what was wanted" {
    try kit.expectError("a, b = 1, 2, 3", "too many values to unpack (got 3, want 2)");
    try kit.expectError("(a, (b, c)) = (1, (2, 3, 4))", "too many values to unpack (got 3, want 2)");
}

test "a value that is not a sequence: got <type> in sequence assignment" {
    try kit.expectError("a, b = 1", "got int in sequence assignment");
    try kit.expectError("a, b = 'ab'", "got string in sequence assignment");
    try kit.expectError("a, b = None", "got NoneType in sequence assignment");
    try kit.expectError("for a, b in [1]:\n    pass", "got int in sequence assignment");
}

test "the right side is evaluated before any target is assigned, and the targets left to right" {
    try kit.expectRuns(
        \\x = [0, 0]
        \\i = 0
        \\i, x[i] = 1, 2
        \\assert_eq(x, [0, 2])
        \\a, b = 1, 2
        \\a, b = b, a
        \\assert_eq((a, b), (2, 1))
    );
}
