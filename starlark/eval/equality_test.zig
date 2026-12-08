//! Equality, hashing and ordering of numbers and booleans, as starlark-rust has them (value.zig): `1 == 1.0`, and equal numbers hash
//! alike, so `1` and `1.0` are one key; `True` is not a number, so `True != 1` and they are two keys. Also the equality of every other kind
//! of value, and orderings.

const kit = @import("testkit.zig");

test "1 and 1.0 are equal and one key; True is neither, and a key of its own" {
    try kit.expectRuns(
        \\assert_eq(1 == 1.0, True)
        \\assert_eq(1.0 == 1, True)
        \\assert_eq(1 != 1.0, False)
        \\assert_eq(True == 1, False)
        \\assert_eq(1 == True, False)
        \\assert_eq(True == 1.0, False)
        \\assert_eq({1: "a"}[1.0], "a")
        \\assert_eq({1.0: "b"}[1], "b")
        \\d = {1: 0}
        \\d[1.0] = 1
        \\assert_eq(len(d), 1)
        \\assert_eq(repr(d), "{1: 1}")
        \\e = {True: "t", 1: "one"}
        \\e[1.0] = "uno"
        \\assert_eq(e, {True: "t", 1: "uno"})
        \\assert_eq(len(set([1, 1.0, True])), 2)
        \\assert_eq(True in [1], False)
        \\assert_eq(1 in [True], False)
        \\assert_eq(1.0 in [1], True)
        \\assert_eq(1 in {1.0: None}, True)
        \\assert_eq(True in {1: None}, False)
        \\assert_eq(0 == -0.0, True)
        \\assert_eq({0: "z"}[-0.0], "z")
        \\assert_eq({2.5: "f"}[2.5], "f")
        \\assert_eq(2.5 in {2: None}, False)
    );
}

test "NaN equals every NaN, no other number, and is greater than every number" {
    try kit.expectRuns(
        \\assert_eq(float("nan") == 1, False)
        \\assert_eq(1 == float("nan"), False)
        \\inf = 1e400
        \\nan = inf - inf
        \\other_nan = inf * 0
        \\assert_eq(nan == nan, True)
        \\assert_eq(nan != nan, False)
        \\assert_eq(nan == other_nan, True)
        \\assert_eq(nan == 1, False)
        \\assert_eq(1 == nan, False)
        \\assert_eq(nan == inf, False)
        \\assert_eq(nan >= nan, True)
        \\assert_eq(nan <= nan, True)
        \\assert_eq(nan < nan, False)
        \\assert_eq(nan > nan, False)
        \\assert_eq(nan > inf, True)
        \\assert_eq(inf < nan, True)
        \\assert_eq(nan > 1, True)
        \\assert_eq(nan < 1, False)
        \\assert_eq(1 < nan, True)
        \\assert_eq(1 > nan, False)
        \\assert_eq(1.0 < nan, True)
        \\assert_eq(nan > 1.0, True)
        \\assert_eq(nan >= (1 << 2000), True)
        \\assert_eq(inf > (1 << 2000), True)
        \\assert_eq(-inf < -(1 << 2000), True)
        \\assert_eq([nan] == [other_nan], True)
        \\assert_eq((1, nan) < (1, 2), False)
    );
}

test "every NaN is one dict key, and 0.0 and -0.0 are one key" {
    try kit.expectRuns(
        \\nan = 1e400 - 1e400
        \\d = {nan: 1}
        \\d[nan] = 2
        \\d[1e400 * 0] = 3
        \\d[-nan] = 4
        \\assert_eq(len(d), 1)
        \\assert_eq(d[nan], 4)
        \\assert_eq(nan in d, True)
        \\assert_eq(nan in set([nan, 1e400 * 0]), True)
        \\assert_eq(len(set([nan, 1e400 * 0, 1.5])), 2)
        \\z = {0.0: "z"}
        \\z[-0.0] = "n"
        \\assert_eq(len(z), 1)
        \\assert_eq(z[0], "n")
        \\assert_eq({1e400: 1, -1e400: 2}[-1e400], 2)
    );
}

test "numbers order by value across ints and floats, booleans False before True, strings by code point" {
    try kit.expectRuns(
        \\assert_eq(1 < 1.5, True)
        \\assert_eq(1.5 < 1, False)
        \\assert_eq(2.5 > 2, True)
        \\assert_eq(2 > 2.5, False)
        \\assert_eq(2 >= 2.0, True)
        \\assert_eq(2.0 <= 2, True)
        \\assert_eq(-1 < -0.5, True)
        \\assert_eq(False < True, True)
        \\assert_eq(True <= True, True)
        \\assert_eq("a" < "b", True)
        \\assert_eq("ab" < "a", False)
        \\assert_eq("Z" < "a", True)
        \\assert_eq("é" > "z", True)
        \\assert_eq((1, 2) < (1, 3), True)
        \\assert_eq((1, 2) < (1, 2, 0), True)
        \\assert_eq([2] > [1, 5], True)
        \\assert_eq([1, "a"] < [1, "b"], True)
        \\assert_eq((1,) <= (1,), True)
    );
}

test "values that do not order are refused with both types and the operator" {
    try kit.expectError("1 < 'a'", "int < string not implemented");
    try kit.expectError("None > None", "NoneType > NoneType not implemented");
    try kit.expectError("{} <= {}", "dict <= dict not implemented");
    try kit.expectError("1.5 >= 'a'", "float >= string not implemented");
    try kit.expectError("'a' < 1", "string < int not implemented");
    try kit.expectError("True < 1", "bool < int not implemented");
    try kit.expectError("(1,) < [1]", "tuple < list not implemented");
    try kit.expectError("[1] < (1,)", "list < tuple not implemented");
    try kit.expectError("(1, 'a') < (1, 2)", "string < int not implemented");
    try kit.expectError("range(0) < range(0)", "range < range not implemented");
    try kit.expectError("1 < None", "int < NoneType not implemented");
}

test "containers are equal item by item; functions and builtins only to themselves; ranges by what they hold" {
    try kit.expectRuns(
        \\assert_eq((1, [2]) == (1, [2]), True)
        \\assert_eq((1, [2]) == (1, [3]), False)
        \\assert_eq((1,) == (1, 2), False)
        \\assert_eq([1] == (1,), False)
        \\assert_eq((1,) == [1], False)
        \\x = [1]
        \\assert_eq(x == x, True)
        \\assert_eq({1: [2]} == {1: [2]}, True)
        \\assert_eq({1: 2} == {1: 3}, False)
        \\assert_eq({1: 2} == {2: 2}, False)
        \\assert_eq({1: 2} == {1: 2, 3: 4}, False)
        \\assert_eq({1: 2} == [1], False)
        \\d = {}
        \\assert_eq(d == d, True)
        \\assert_eq({"a": 1, "b": 2} == {"b": 2, "a": 1}, True)
        \\assert_eq(set([1, 2]) == set([2, 1]), True)
        \\assert_eq(set([1, 2]) == set([1]), False)
        \\assert_eq(set([1, 2]) == set([1, 3]), False)
        \\assert_eq(set() == [], False)
        \\assert_eq(struct(a = 1, b = [2]) == struct(a = 1, b = [2]), True)
        \\assert_eq(struct(a = 1) == struct(a = 2), False)
        \\assert_eq(struct(a = 1) == struct(b = 1), False)
        \\assert_eq(struct(a = 1) == struct(a = 1, b = 2), False)
        \\assert_eq(struct(a = 1) == (1,), False)
        \\assert_eq(range(0) == range(2, 2), True)
        \\assert_eq(range(1, 5, 10) == range(1, 2), True)
        \\assert_eq(range(0, 4, 2) == range(0, 3, 2), True)
        \\assert_eq(range(0, 4, 2) == range(0, 4), False)
        \\assert_eq(range(3) == range(1, 4), False)
        \\assert_eq(range(3) == [0, 1, 2], False)
        \\def f(): pass
        \\def g(): pass
        \\assert_eq(f == f, True)
        \\assert_eq(f == g, False)
        \\assert_eq(len == len, True)
        \\assert_eq(len == repr, False)
        \\assert_eq(None == None, True)
        \\assert_eq(None == False, False)
        \\assert_eq("a" == "a", True)
        \\assert_eq("a" == 1, False)
        \\assert_eq(1 == "a", False)
        \\assert_eq(1.5 == "a", False)
        \\assert_eq(False == False, True)
        \\s = "abc".upper
        \\assert_eq(s == s, True)
        \\assert_eq(s == "abc".upper, False)
        \\assert_eq(f == len, False)
        \\assert_eq(len == f, False)
        \\assert_eq(s == len, False)
        \\assert_eq(range(1) == None, False)
    );
}

test "hashable values hash: tuples and structs of hashable values, functions and builtins by identity; others are refused" {
    try kit.expectRuns(
        \\d = {}
        \\d[None] = 1
        \\d[True] = 2
        \\d[(1, "a")] = 3
        \\d[struct(a = 1)] = 4
        \\def f(): pass
        \\d[f] = 5
        \\d[len] = 6
        \\m = "".upper
        \\d[m] = 8
        \\d[False] = 9
        \\assert_eq(d[None], 1)
        \\assert_eq(d[True], 2)
        \\assert_eq(d[(1, "a")], 3)
        \\assert_eq(d[struct(a = 1)], 4)
        \\assert_eq(d[f], 5)
        \\assert_eq(d[len], 6)
        \\assert_eq(d[m], 8)
        \\assert_eq(d[False], 9)
        \\assert_eq(struct(a = 1) in d, True)
        \\assert_eq(struct(b = 1) in d, False)
        \\assert_eq(struct(a = 1, b = 2) in d, False)
        \\assert_eq((1, "b") in d, False)
        \\assert_eq((1,) in d, False)
        \\assert_eq(1 in {(1,): 0}, False)
        \\assert_eq(struct(a = 1) in {(1,): 0}, False)
    );
    try kit.expectError("{[1]: 2}", "unhashable type: list");
    try kit.expectError("{range(10): 10}", "unhashable: range");
    try kit.expectError("{(range(1),): 1}", "unhashable: range");
    try kit.expectError("range(2) in {}", "unhashable: range");
    try kit.expectError("{1: 2}[{}]", "unhashable type: dict");
    try kit.expectError("set([set()])", "unhashable type: set");
    try kit.expectError("{(1, [2]): 3}", "unhashable type: list");
    try kit.expectError("{struct(a = [1]): 3}", "unhashable type: list");
    try kit.expectError("[1] in {}", "unhashable type: list");
}

test "a comparison of containers nested past the limit fails rather than recurring forever" {
    // Not swept: thousands of allocations, each run building the whole nest.
    try kit.expectRunsWith(
        \\a = []
        \\b = []
        \\x = a
        \\y = b
        \\for i in range(2000):
        \\    x.append([])
        \\    y.append([])
        \\    x = x[0]
        \\    y = y[0]
        \\assert_fails(lambda: a == b, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: a < b, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: a != b, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: a in [b], "comparison exceeded maximum recursion depth")
        \\t = ()
        \\u = ()
        \\p = {}
        \\q = {}
        \\r = struct()
        \\s = struct()
        \\for i in range(1100):
        \\    t = (t,)
        \\    u = (u,)
        \\    p = {"k": p}
        \\    q = {"k": q}
        \\    r = struct(k = r)
        \\    s = struct(k = s)
        \\assert_fails(lambda: t == u, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: t < u, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: p == q, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: r == s, "comparison exceeded maximum recursion depth")
    , .{ .sweep = false });
}

test "a container that holds itself is never equal to anything, itself included: the comparison recurs to the limit and fails" {
    try kit.expectRunsWith(
        \\cyclic = [1, 2, 3]
        \\cyclic[1] = cyclic
        \\assert_eq(str(cyclic), "[1, [...], 3]")
        \\assert_fails(lambda: cyclic < cyclic, "comparison exceeded maximum recursion depth")
        \\assert_fails(lambda: cyclic == cyclic, "comparison exceeded maximum recursion depth")
        \\cyclic2 = [1, 2, 3]
        \\cyclic2[1] = cyclic2
        \\assert_fails(lambda: cyclic2 == cyclic, "comparison exceeded maximum recursion depth")
        \\cyclic3 = [1, [2, 3]]
        \\cyclic3[1][0] = cyclic3
        \\assert_eq(str(cyclic3), "[1, [[...], 3]]")
        \\cyclic4 = {"x": 1}
        \\cyclic4["x"] = cyclic4
        \\assert_eq(str(cyclic4), "{\"x\": {...}}")
        \\assert_fails(lambda: cyclic4 == cyclic4, "comparison exceeded maximum recursion depth")
        \\cyclic5 = [0, {"x": 1}]
        \\cyclic5[1]["x"] = cyclic5
        \\assert_eq(str(cyclic5), "[0, {\"x\": [...]}]")
        \\assert_fails(lambda: cyclic5 == cyclic5, "comparison exceeded maximum recursion depth")
        \\cyclic6 = [0, {"x": 1}]
        \\cyclic6[1]["x"] = cyclic6
        \\assert_fails(lambda: cyclic5 == cyclic6, "comparison exceeded maximum recursion depth")
        \\x = [1]
        \\assert_eq(x == x, True)
        \\d = {"k": [1]}
        \\assert_eq(d == d, True)
    , .{ .sweep = false });
}

test "keyEql, which a dict calls only for keys of equal hashes, tells apart keys of other kinds, items and fields" {
    const value = kit.eval.value;
    const V = value.Value;
    const one = V.of(1);
    const pair = [_]V{ one, .{ .string = "a" } };
    const other_pair = [_]V{ one, .{ .string = "b" } };
    const s: value.Struct = .{ .names = &.{"a"}, .values = &.{one} };
    const renamed: value.Struct = .{ .names = &.{"b"}, .values = &.{one} };
    const longer: value.Struct = .{ .names = &.{ "a", "b" }, .values = &.{ one, one } };
    const t = @import("std").testing;
    try t.expect(value.keyEql(.{ .tuple = &pair }, .{ .tuple = &pair }));
    try t.expect(!value.keyEql(.{ .tuple = &pair }, .{ .tuple = &other_pair }));
    try t.expect(!value.keyEql(.{ .tuple = &pair }, .{ .tuple = pair[0..1] }));
    try t.expect(!value.keyEql(.{ .tuple = &pair }, one));
    try t.expect(value.keyEql(.{ .structure = &s }, .{ .structure = &s }));
    try t.expect(!value.keyEql(.{ .structure = &s }, .{ .structure = &renamed }));
    try t.expect(!value.keyEql(.{ .structure = &s }, .{ .structure = &longer }));
    try t.expect(!value.keyEql(.{ .structure = &s }, one));
    try t.expect(!value.keyEql(one, .{ .tuple = &pair }));
}

test "a dict literal with a repeated key fails naming the later key; a comprehension overwrites" {
    try kit.expectError("{'a': 1, 'b': 2, 'a': 3}", "duplicate key: \"a\"");
    try kit.expectError("{123.0: 'f', 123: 'i'}", "duplicate key: 123");
    try kit.expectError("{(1, 2): 1, (1, 2): 2}", "duplicate key: (1, 2)");
    try kit.expectError("nan = 1e400 - 1e400\n{nan: 1, nan: 2}", "duplicate key: nan");
    try kit.expectError("{1: 1, [2]: 2}", "unhashable type: list");
    try kit.expectRuns(
        \\assert_eq({k % 2: k for k in range(4)}, {0: 2, 1: 3})
        \\assert_eq({"a": 1, "b": 2}, {"b": 2, "a": 1})
    );
}
