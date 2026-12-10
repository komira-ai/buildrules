//! The operators (ops.zig): arithmetic on ints and floats, sequences joined and repeated, `in`, indexes and slices, fields and methods,
//! augmented assignment; and the error of each operator on the wrong types.

const kit = @import("testkit.zig");

test "arithmetic on ints and floats, with floor division and modulo rounding toward negative infinity" {
    try kit.expectRuns(
        \\assert_eq(+1, 1)
        \\assert_eq(+1.5, 1.5)
        \\assert_eq(-(-1), 1)
        \\assert_eq(~1, -2)
        \\assert_eq(-1.5, 0 - 1.5)
        \\assert_eq(1.5 < 2.5, True)
        \\assert_eq(2.5 <= 1.5, False)
        \\assert_eq(7 // 2, 3)
        \\assert_eq(-7 // 2, -4)
        \\assert_eq(7 % -3, -2)
        \\assert_eq(-7 % 3, 2)
        \\assert_eq(7 / 2, 3.5)
        \\assert_eq(6 / 3, 2.0)
        \\assert_eq(1 + 2.5, 3.5)
        \\assert_eq(2.5 - 1, 1.5)
        \\assert_eq(2 * 1.5, 3.0)
        \\assert_eq(7.5 // 2, 3.0)
        \\assert_eq(-7.5 // 2, -4.0)
        \\assert_eq(7.5 % 2, 1.5)
        \\assert_eq(-7.5 % 2, 0.5)
        \\assert_eq(5 & 3, 1)
        \\assert_eq(5 | 3, 7)
        \\assert_eq(5 ^ 3, 6)
        \\assert_eq(1 << 3, 8)
        \\assert_eq(-16 >> 2, -4)
        \\assert_eq(~5, -6)
        \\assert_eq(-(3), -3)
        \\assert_eq(+3, 3)
        \\assert_eq(-1.5, 0 - 1.5)
        \\assert_eq(+1.5, 1.5)
        \\assert_eq(True and 2, 2)
        \\assert_eq(0 and 2, 0)
        \\assert_eq(0 or 2, 2)
        \\assert_eq(1 or 2, 1)
        \\assert_eq(not 0, True)
        \\assert_eq(not [1], False)
    );
}

test "division by zero, for ints and floats, each operator its own text" {
    try kit.expectError("1 // 0", "floored division by zero");
    try kit.expectError("1 % 0", "integer modulo by zero");
    try kit.expectError("1 / 0", "floating-point division by zero");
    try kit.expectError("1.0 / 0", "floating-point division by zero");
    try kit.expectError("1.0 // 0.0", "floored division by zero");
    try kit.expectError("1.0 % 0", "floating-point modulo by zero");
}

test "operators on types they do not apply to fail with both types and the operator" {
    try kit.expectError("1 + 'a'", "unknown binary op: int + string");
    try kit.expectError("'a' + 1", "unknown binary op: string + int");
    try kit.expectError("(1,) + [2]", "unknown binary op: tuple + list");
    try kit.expectError("[1] + (2,)", "unknown binary op: list + tuple");
    try kit.expectError("None + None", "unknown binary op: NoneType + NoneType");
    try kit.expectError("1.5 & 1", "unknown binary op: float & int");
    try kit.expectError("1.5 << 1", "unknown binary op: float << int");
    try kit.expectError("'a' * 'b'", "unknown binary op: string * string");
    try kit.expectError("[1] - [1]", "unknown binary op: list - list");
    try kit.expectError("{} | []", "unknown binary op: dict | list");
    try kit.expectError("-'a'", "unknown unary op: - string");
    try kit.expectError("+None", "unknown unary op: + NoneType");
    try kit.expectError("~1.5", "unknown unary op: ~ float");
    try kit.expectError("1 % 'a'", "unknown binary op: int % string");
}

test "sequences join with + and repeat with *, from either side, and empty for a count of zero or less or an empty sequence" {
    try kit.expectRuns(
        \\assert_eq("ab" + "cd", "abcd")
        \\assert_eq((1,) + (2,), (1, 2))
        \\assert_eq([1] + [2], [1, 2])
        \\assert_eq("ab" * 3, "ababab")
        \\assert_eq(2 * "ab", "abab")
        \\assert_eq((1, 2) * 2, (1, 2, 1, 2))
        \\assert_eq(2 * [0], [0, 0])
        \\assert_eq("ab" * 0, "")
        \\assert_eq([1] * -1, [])
        \\assert_eq(() * 5, ())
        \\assert_eq([] * 100000000000, [])
        \\assert_eq("" * 100000000000, "")
        \\assert_eq(() * 100000000000, ())
    );
    try kit.expectError("(1,) * ((1 << 28) + 1)", "excessive repeat (1 * 268435457 elements)");
    try kit.expectError("[1, 2] * ((1 << 27) + 1)", "excessive repeat (2 * 134217729 elements)");
    try kit.expectError("[1][0, 1]", "an index of two expressions is only a type");
    try kit.expectError("int[1, 2]", "an index of two expressions is only a type");
    try kit.expectError("len[1, 2]", "an index of two expressions is only a type");
    try kit.expectError("dict[1, int]", "Type `1` is not a valid type annotation");
}

test "in and not in: items of sequences, keys of dicts and sets, substrings, ints of ranges" {
    try kit.expectRuns(
        \\assert_eq(1 in [1, 2], True)
        \\assert_eq(3 not in (1, 2), True)
        \\assert_eq("a" in {"a": 1}, True)
        \\assert_eq(1 in set([1]), True)
        \\assert_eq(2 in set([1]), False)
        \\assert_eq("bc" in "abcd", True)
        \\assert_eq("" in "", True)
        \\assert_eq("x" in "abc", False)
        \\assert_eq(3 in range(1, 10, 2), True)
        \\assert_eq(4 in range(1, 10, 2), False)
        \\assert_eq(11 in range(1, 10, 2), False)
        \\assert_eq(-1 in range(5), False)
        \\assert_eq(0 in range(0), False)
        \\assert_eq(4 in range(10, 0, -3), True)
        \\assert_eq(5 in range(10, 0, -3), False)
        \\assert_eq("a" in range(3), False)
        \\assert_eq(1.0 in range(3), True)
        \\assert_eq((1 << 64) in range(3), False)
    );
    try kit.expectError("1 in 'abc'", "'in <string>' requires string as left operand, not int");
    try kit.expectError("1 in 1", "unknown binary op: int in int");
    try kit.expectError("1 not in None", "unknown binary op: int not in NoneType");
}

test "indexes count from 0, negative ones from the end; strings by character" {
    try kit.expectRuns(
        \\assert_eq([1, 2, 3][0], 1)
        \\assert_eq([1, 2, 3][-1], 3)
        \\assert_eq((1, 2)[1], 2)
        \\assert_eq("héllo"[1], "é")
        \\assert_eq("héllo"[-4], "é")
        \\assert_eq(range(10, 20, 3)[2], 16)
        \\assert_eq({"a": 1}["a"], 1)
        \\x = [1, 2]
        \\x[-1] = 5
        \\assert_eq(x, [1, 5])
        \\d = {}
        \\d["k"] = "v"
        \\assert_eq(d, {"k": "v"})
    );
    try kit.expectError("[1][1]", "list index 1 out of range [-1:0]");
    try kit.expectError("[1][-2]", "list index -2 out of range [-1:0]");
    try kit.expectError("(1,)[1 << 64]", "tuple index 18446744073709551616 out of range [-1:0]");
    try kit.expectError("'ab'[2]", "string index 2 out of range [-2:1]");
    try kit.expectError("[][0]", "index 0 out of range: empty list");
    try kit.expectError("''[-1]", "index -1 out of range: empty string");
    try kit.expectError("()[0]", "index 0 out of range: empty tuple");
    try kit.expectError("[1]['a']", "list index: got string, want int");
    try kit.expectError("'abc'[1.0]", "string index: got float, want int");
    try kit.expectError("(1,)[None]", "tuple index: got NoneType, want int");
    try kit.expectError("{'a': 1}['b']", "key \"b\" not in dict");
    try kit.expectError("{(1, 2): 1}[(2, 1)]", "key (2, 1) not in dict");
    try kit.expectError("1[0]", "unhandled index operation int[int]");
    try kit.expectError("None['a']", "unhandled index operation NoneType[string]");
    try kit.expectError("set()[0]", "unhandled index operation set[int]");
    try kit.expectError("x = (1,)\nx[0] = 2", "Operation `[]=` not supported on type `tuple`");
    try kit.expectError("x = [1]\nx[1] = 2", "list index 1 out of range [-1:0]");
    try kit.expectError("x = [1]\nx['a'] = 2", "list index: got string, want int");
}

test "slices: Python's bounds, negative steps, clamping, for strings, tuples and lists" {
    try kit.expectRuns(
        \\x = [0, 1, 2, 3, 4]
        \\assert_eq(x[1:3], [1, 2])
        \\assert_eq(x[:2], [0, 1])
        \\assert_eq(x[3:], [3, 4])
        \\assert_eq(x[:], x)
        \\assert_eq(x[::2], [0, 2, 4])
        \\assert_eq(x[::-1], [4, 3, 2, 1, 0])
        \\assert_eq(x[3:0:-1], [3, 2, 1])
        \\assert_eq(x[-2:], [3, 4])
        \\assert_eq(x[:-10], [])
        \\assert_eq(x[10:], [])
        \\assert_eq(x[-10:10], x)
        \\assert_eq(x[10:-10:-1], [4, 3, 2, 1, 0])
        \\assert_eq(x[None:None:None], x)
        \\assert_eq(x[1 << 64:], [])
        \\assert_eq(x[:-(1 << 64)], [])
        \\assert_eq(x[::1 << 64], [0])
        \\assert_eq(x[::-(1 << 64)], [4])
        \\assert_eq((0, 1, 2)[1:], (1, 2))
        \\assert_eq("héllo"[1:3], "él")
        \\assert_eq("abc"[::-1], "cba")
    );
    try kit.expectError("[1][::0]", "slice step cannot be zero");
    try kit.expectError("[1]['a':]", "Slice indices must be integers or None, not string");
    try kit.expectError("[1][::'a']", "Slice indices must be integers or None, not string");
    try kit.expectError("{}[1:]", "Operation `[::]` not supported on type `dict`");
}

test "fields of structs and methods of values; a missing one names the type" {
    try kit.expectRuns(
        \\s = struct(a = 1, b = "x")
        \\assert_eq(s.a, 1)
        \\assert_eq(s.b, "x")
        \\m = "abc".upper
        \\assert_eq(m(), "ABC")
        \\assert_eq(type(m), "function")
    );
    try kit.expectError("struct(a = 1).b", "Object of type `struct` has no attribute `b`, did you mean `a`?");
    try kit.expectError("(1).real", "Object of type `int` has no attribute `real`");
    try kit.expectError("[].nope", "Object of type `list` has no attribute `nope`, did you mean `pop`?");
    try kit.expectError("s = struct(a = 1)\ns.a = 2", "cannot set field a of a value of type struct");
    try kit.expectError("s = struct(a = 1)\ns.a += 2", "cannot set field a of a value of type struct");
    try kit.expectError("x = [1]\nx.nope = 1", "cannot set field nope of a value of type list");
}

test "augmented assignment: each operator, a list extended in place, its target evaluated once" {
    try kit.expectRuns(
        \\x = 10
        \\x -= 1
        \\x *= 2
        \\x //= 4
        \\x %= 3
        \\assert_eq(x, 1)
        \\x |= 6
        \\x &= 5
        \\x ^= 1
        \\x <<= 2
        \\x >>= 1
        \\assert_eq(x, 8)
        \\x /= 4
        \\assert_eq(x, 2.0)
        \\s = "a"
        \\s += "b"
        \\assert_eq(s, "ab")
        \\t = (1,)
        \\t += (2,)
        \\assert_eq(t, (1, 2))
        \\l = [1]
        \\alias = l
        \\l += (2, 3)
        \\assert_eq(alias, [1, 2, 3])
        \\calls = []
        \\def key():
        \\    calls.append(1)
        \\    return 0
        \\y = [5]
        \\y[key()] += 1
        \\assert_eq((y, calls), ([6], [1]))
        \\holder = struct(items = [1])
        \\holder.items += [2]
        \\assert_eq(holder.items, [1, 2])
        \\d = {"n": 1}
        \\d["n"] += 1
        \\assert_eq(d, {"n": 2})
    );
    try kit.expectError("x = [1]\nx += 1", "+=: got int, want iterable");
    try kit.expectError("x = 1\nx += 'a'", "unknown binary op: int + string");
}

test "if expressions, and chained boolean operators, evaluate only the branch taken" {
    try kit.expectRuns(
        \\def boom():
        \\    fail("evaluated")
        \\assert_eq(1 if True else boom(), 1)
        \\assert_eq(boom() if False else 2, 2)
        \\assert_eq(False and boom(), False)
        \\assert_eq(True or boom(), True)
    );
}

test "bytes literals and a bare `...` are refused when they are evaluated" {
    try kit.expectError("x = b'ab'", "bytes literals are not supported");
    try kit.expectError("x = ...", "`...` is only a type");
}

test "float % has the sign of its divisor, is 0.0 for an exact multiple, and is NaN for a NaN or an infinite dividend" {
    try kit.expectRuns(
        \\inf = 1e400
        \\nan = inf - inf
        \\negzero = -0.0
        \\assert_eq(100.0 % 7.0, 2.0)
        \\assert_eq(100.0 % -7.0, -5.0)
        \\assert_eq(-100.0 % 7.0, 5.0)
        \\assert_eq(-100.0 % -7.0, -2.0)
        \\assert_eq(-100.0 % 7, 5.0)
        \\assert_eq(100 % 7.0, 2.0)
        \\assert_eq(98.0 % -8.0, -6.0)
        \\assert_eq(2.5 % 2, 0.5)
        \\assert_eq(repr(6.0 % 3.0), "0.0")
        \\assert_eq(repr(-6.0 % 3.0), "0.0")
        \\assert_eq(repr(6.0 % -3.0), "0.0")
        \\assert_eq(repr(negzero % 3.0), "0.0")
        \\assert_eq(repr(1.5 % inf), "1.5")
        \\assert_eq(repr(-1.5 % inf), "+inf")
        \\assert_eq(repr(1.5 % -inf), "-inf")
        \\assert_eq(repr(1.2e3 % nan), "nan")
        \\assert_eq(repr(inf % 1), "nan")
        \\assert_eq(repr(inf % inf), "nan")
        \\assert_eq(repr(inf % -inf), "nan")
    );
    try kit.expectError("1.0 % 0.0", "floating-point modulo by zero");
}

test "a range is written as range(stop), range(start, stop) or range(start, stop, step), and is not hashable" {
    try kit.expectRuns(
        \\assert_eq(repr(range(10)), "range(10)")
        \\assert_eq(str(range(0, 10, 1)), "range(10)")
        \\assert_eq(repr(range(1, 10)), "range(1, 10)")
        \\assert_eq(repr(range(1, 10, 1)), "range(1, 10)")
        \\assert_eq(repr(range(0, 10, -1)), "range(0, 10, -1)")
        \\assert_eq(repr(range(1, 10, 2)), "range(1, 10, 2)")
        \\assert_eq(repr(range(0, 10, 2)), "range(0, 10, 2)")
    );
    try kit.expectError("{range(10): 10}", "unhashable: range");
}

test "a slice of a range is a range of the numbers it picks" {
    try kit.expectRuns(
        \\assert_eq(type(range(5)[1:]), "range")
        \\assert_eq(list(range(5)[1:]), [1, 2, 3, 4])
        \\assert_eq(len(range(5)[1:]), 4)
        \\assert_eq(list(range(5)[:2]), [0, 1])
        \\assert_eq(list(range(10)[1:9:2]), [1, 3, 5, 7])
        \\assert_eq(list(range(10)[1:11:2]), [1, 3, 5, 7, 9])
        \\assert_eq(list(range(10)[::-2]), [9, 7, 5, 3, 1])
        \\assert_eq(list(range(0, 10, 2)[::2]), [0, 4, 8])
        \\assert_eq(list(range(0, 10, 2)[::-2]), [8, 4, 0])
        \\assert_eq(list(range(10, 0, -3)[1:]), [7, 4, 1])
        \\assert_eq(repr(range(10)[1:]), "range(1, 10)")
        \\assert_eq(repr(range(10)[::3]), "range(0, 10, 3)")
        \\assert_eq(repr(range(10)[::-3]), "range(9, -1, -3)")
        \\assert_eq(repr(range(10)[3:4]), "range(3, 4)")
        \\assert_eq(repr(range(10)[5:5]), "range(0)")
        \\assert_eq(repr(range(5)[0:5:-1]), "range(0)")
        \\assert_eq(repr(range(10)[::1 << 64]), "range(1)")
        \\assert_eq(repr(range(9223372036854775807, 0, -1)[:1]), "range(9223372036854775807, 9223372036854775806, -1)")
    );
    try kit.expectError("range(3)[::0]", "slice step cannot be zero");
    try kit.expectError("range(3)['a':]", "Slice indices must be integers or None, not string");
    try kit.expectError("range(-(1 << 63), (1 << 63) - 1, 1 << 62)[::3]", "Integer overflow");
    try kit.expectError("range(-(1 << 63), 0)[::-1]", "Integer overflow");
    try kit.expectError("range((1 << 63) - 1, 0, -1)[::-1]", "Integer overflow");
}

test "an index of a range counts from the end and fails as any sequence's does" {
    try kit.expectRuns(
        \\assert_eq(range(10, 20, 3)[-1], 19)
        \\assert_eq(range(5)[1:][0], 1)
    );
    try kit.expectError("range(0, 0, 2)[:][0]", "index 0 out of range: empty range");
    try kit.expectError("range(3)[3]", "range index 3 out of range [-3:2]");
    try kit.expectError("range(3)[1.0]", "range index: got float, want int");
}

test "a float that is a whole number is in a range as the int it equals" {
    try kit.expectRuns(
        \\inf = 1e400
        \\assert_eq(2.0 in range(3), True)
        \\assert_eq(2.5 in range(3), False)
        \\assert_eq(3.0 in range(3), False)
        \\assert_eq(-2.0 in range(-3, 0), True)
        \\assert_eq(1e15 not in range(4), True)
        \\assert_eq(1e100 in range(4), False)
        \\assert_eq(-1e100 in range(4), False)
        \\assert_eq(inf in range(4), False)
        \\assert_eq(-inf in range(4), False)
        \\assert_eq((inf - inf) in range(4), False)
        \\assert_eq(-9223372036854775808.0 in range(-(1 << 63), 0), True)
        \\assert_eq(9223372036854775808.0 in range(3), False)
        \\assert_eq(True in range(3), False)
        \\assert_eq(None in range(3), False)
    );
}
