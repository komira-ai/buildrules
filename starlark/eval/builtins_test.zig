//! The universe of this layer (builtins.zig): `abs`, `all`, `any`, `bool`, `chr`, `dict`, `dir`, `enumerate`, `fail`, `float`, `getattr`,
//! `hasattr`, `hash`, `int`, `len`, `list`, `max`, `min`, `ord`, `print`, `range`, `repr`, `reversed`, `set`, `sorted`, `str`, `struct`,
//! `tuple`, `type`, `typing` and `zip`, each with what it accepts and what it refuses.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const eval = kit.eval;

test "bool, int and float convert, and give their zero with no argument" {
    try kit.expectRuns(
        \\assert_eq(bool(), False)
        \\assert_eq(bool([0]), True)
        \\assert_eq(bool(""), False)
        \\assert_eq(int(), 0)
        \\assert_eq(int(True), 1)
        \\assert_eq(int(False), 0)
        \\assert_eq(int(-2.9), -2)
        \\assert_eq(int(7), 7)
        \\assert_eq(float(), 0.0)
        \\assert_eq(float(True), 1.0)
        \\assert_eq(float(False), 0.0)
        \\assert_eq(float(3), 3.0)
        \\assert_eq(float(2.5), 2.5)
    );
    try kit.expectError("int(None)", "int: for parameter a: got NoneType, want int, float, bool or string");
    try kit.expectError("bool(1, 2)", "bool: got 2 arguments, want at most 1");
    try kit.expectError("bool(x = 1)", "bool: unexpected keyword argument \"x\"");
}

test "chr encodes a code point as UTF-8, of one to four bytes, and refuses one out of range" {
    try kit.expectRuns(
        \\assert_eq(chr(65), "A")
        \\assert_eq(chr(0), "\x00")
        \\assert_eq(chr(0x7f), "\x7f")
        \\assert_eq(chr(0x80), "\u0080")
        \\assert_eq(chr(0x3b1), "α")
        \\assert_eq(chr(0x7ff), "\u07ff")
        \\assert_eq(chr(0x800), "\u0800")
        \\assert_eq(chr(0x4e2d), "中")
        \\assert_eq(chr(0xffff), "\uffff")
        \\assert_eq(chr(0x10000), "\U00010000")
        \\assert_eq(chr(0x1f600), "😀")
        \\assert_eq(chr(0x10ffff), "\U0010ffff")
    );
    try kit.expectError("chr(-1)", "chr: Unicode code point -1 out of range");
    try kit.expectError("chr(0x110000)", "chr: Unicode code point 1114112 out of range");
    try kit.expectError("chr(0xd800)", "chr: Unicode code point 55296 out of range");
    try kit.expectError("chr(0xdfff)", "chr: Unicode code point 57343 out of range");
    try kit.expectError("chr(1 << 64)", "chr: Unicode code point 18446744073709551616 out of range");
    try kit.expectError("chr('a')", "chr: got string, want int");
}

test "dict from pairs, from a dict, and from named arguments, in that order" {
    try kit.expectRuns(
        \\assert_eq(dict(), {})
        \\assert_eq(dict([("a", 1), ["b", 2]]), {"a": 1, "b": 2})
        \\assert_eq(dict({"a": 1}, b = 2), {"a": 1, "b": 2})
        \\assert_eq(dict([("a", 1)], a = 2), {"a": 2})
        \\assert_eq(dict(x = 1), {"x": 1})
        \\assert_eq(dict(pairs = 1), {"pairs": 1})
    );
    try kit.expectError("dict(1, 2)", "dict: got 2 arguments, want at most 1");
    try kit.expectError("dict(1)", "dict: got int, want iterable");
    try kit.expectError("dict([1])", "dict: got 1, want a pair");
    try kit.expectError("dict([(1, 2, 3)])", "dict: got (1, 2, 3), want a pair");
    try kit.expectError("dict([([], 1)])", "unhashable type: list");
}

test "fail stops the program with fail: and the str of each argument" {
    try kit.expectError("fail()", "fail: ");
    try kit.expectError("fail('a', 1, [2])", "fail: a 1 [2]");
    try kit.expectError("fail(msg = 'a')", "fail: unexpected keyword argument \"msg\"");
}

test "fail joins the arguments with sep, which is a string" {
    try kit.expectError("fail(1, 2, 3, sep = '/')", "fail: 1/2/3");
    try kit.expectError("fail('a', sep = '/')", "fail: a");
    try kit.expectError("fail(sep = '/')", "fail: ");
    try kit.expectError("fail('a', 'b', sep = '')", "fail: ab");
    try kit.expectError("fail(1, 2, sep = 3)", "fail: for parameter sep: got int, want string");
}

test "len counts characters, items, entries and the numbers of a range" {
    try kit.expectRuns(
        \\assert_eq(len("héllo"), 5)
        \\assert_eq(len((1, 2)), 2)
        \\assert_eq(len([1]), 1)
        \\assert_eq(len({1: 2}), 1)
        \\assert_eq(len(set([1, 1])), 1)
        \\assert_eq(len(range(0, 10, 3)), 4)
        \\assert_eq(len(range(10, 0, -3)), 4)
        \\assert_eq(len(range(5, 1)), 0)
        \\assert_eq(len(range(1, 5, -1)), 0)
    );
    try kit.expectError("len(1)", "len: value of type int has no len");
    try kit.expectError("len()", "len: missing argument for a");
    try kit.expectError("len([], [])", "len: got 2 arguments, want at most 1");
    try kit.expectError("len(a = [])", "len: unexpected keyword argument \"a\"");
}

test "list, tuple and set make new values of the items of an iterable" {
    try kit.expectRuns(
        \\assert_eq(list(), [])
        \\assert_eq(list((1, 2)), [1, 2])
        \\assert_eq(list({"a": 1}), ["a"])
        \\assert_eq(list(set([3])), [3])
        \\x = [1]
        \\assert_eq(list(x) == x, True)
        \\assert_eq(tuple(), ())
        \\assert_eq(tuple([1, 2]), (1, 2))
        \\t = (1,)
        \\assert_eq(tuple(t), t)
        \\assert_eq(set(), set([]))
        \\assert_eq(len(set("abc".elems())), 3)
    );
    try kit.expectError("list(1)", "list: got int, want iterable");
    try kit.expectError("tuple(1)", "tuple: got int, want iterable");
    try kit.expectError("set(1)", "set: got int, want iterable");
    try kit.expectError("list(a = [])", "list: unexpected keyword argument \"a\"");
    try kit.expectError("tuple([], [])", "tuple: got 2 arguments, want at most 1");
}

test "print writes the str of each argument, separated by spaces, as a line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try kit.run(arena.allocator(), "print('a', 1, [2])\nprint()\nprint(None)", .{});
    try t.expectEqualStrings("a 1 [2]\n\nNone\n", r.out);
    try kit.expectError("print(sep = '')", "print: unexpected keyword argument \"sep\"");
}

test "print with nowhere to write writes nothing, and a writer that fails is an error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try kit.predeclared(a, .{ .names = &.{}, .values = &.{} });
    var s: eval.module.Session = undefined;
    s.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe) });
    _ = try s.run(.{ .path = "a.star", .text = "print('nowhere')", .predeclared = p });
    s.deinit();
    var buf: [1]u8 = undefined;
    var full: std.Io.Writer = .fixed(&buf);
    s.init(t.allocator, .{ .kinds = kit.bzlKinds(eval.builtins.universe), .out = &full });
    defer s.deinit();
    try t.expectError(error.Starlark, s.run(.{ .path = "b.star", .text = "print('too long')", .predeclared = p }));
    try t.expectEqualStrings("print: cannot write the output", s.failure().message);
}

test "range: stop, start and stop, and a step; its values, and its limits" {
    try kit.expectRuns(
        \\assert_eq(list(range(3)), [0, 1, 2])
        \\assert_eq(list(range(2, 5)), [2, 3, 4])
        \\assert_eq(list(range(5, 0, -2)), [5, 3, 1])
        \\assert_eq(list(range(-9223372036854775808, -9223372036854775807)), [-9223372036854775808])
        \\assert_eq(len(range(-9223372036854775808, 9223372036854775807)), 18446744073709551615)
    );
    try kit.expectError("range(0, 1, 0)", "Third argument of range (step) cannot be zero");
    try kit.expectError("range('a')", "range: for parameter a1: got string, want int");
    try kit.expectError("range(True)", "range: for parameter a1: got bool, want int");
    try kit.expectError("range(1, None)", "range: for parameter a2: got NoneType, want int");
    try kit.expectError("range(1, 2, 'a')", "range: for parameter step: got string, want int");
    try kit.expectError("range(1 << 64)", "range: value 18446744073709551616 out of range (want value in signed 64-bit range)");
    try kit.expectError("range(0, -(1 << 63) - 1)", "range: value -9223372036854775809 out of range (want value in signed 64-bit range)");
    try kit.expectError("range(0, 1, 1 << 64)", "range: value 18446744073709551616 out of range (want value in signed 64-bit range)");
    try kit.expectError("range()", "range: missing argument for a1");
    try kit.expectError("range(1, 2, 3, 4)", "range: got 4 arguments, want at most 3");
    try kit.expectError("range(a1 = 1)", "range: unexpected keyword argument \"a1\"");
}

test "repr, str and type of each kind of value" {
    try kit.expectRuns(
        \\def f(): pass
        \\assert_eq(repr(None), "None")
        \\assert_eq(repr(True), "True")
        \\assert_eq(repr(False), "False")
        \\assert_eq(repr(-12), "-12")
        \\assert_eq(repr(1.0), "1.0")
        \\assert_eq(repr(-0.0), "-0.0")
        \\assert_eq(repr(1.5e300), "1.5e+300")
        \\assert_eq(repr(1e400), "+inf")
        \\assert_eq(repr(-1e400), "-inf")
        \\assert_eq(repr(1e400 - 1e400), "nan")
        \\assert_eq(repr("a\"b\\c\n\r\t\x01\x7fé"), "\"a\\\"b\\\\c\\n\\r\\t\\x01\\x7fé\"")
        \\assert_eq(repr(()), "()")
        \\assert_eq(repr((1,)), "(1,)")
        \\assert_eq(repr((1, "a")), "(1, \"a\")")
        \\assert_eq(repr([]), "[]")
        \\assert_eq(repr({}), "{}")
        \\assert_eq(repr({1: "a", "b": [2]}), "{1: \"a\", \"b\": [2]}")
        \\assert_eq(repr(set([1, 2])), "set([1, 2])")
        \\assert_eq(repr(set()), "set([])")
        \\assert_eq(repr(f), "<function f>")
        \\assert_eq(repr(lambda: 1), "<function lambda>")
        \\assert_eq(repr(len), "<built-in function len>")
        \\assert_eq(repr("".upper), "<built-in method upper of string value>")
        \\assert_eq(repr(struct()), "struct()")
        \\assert_eq(repr(struct(a = 1, b = "x")), "struct(a=1, b=\"x\")")
        \\assert_eq(repr(range(3)), "range(3)")
        \\assert_eq(repr(range(1, 9, 2)), "range(1, 9, 2)")
        \\assert_eq(str("a"), "a")
        \\assert_eq(str(["a"]), "[\"a\"]")
        \\assert_eq(type(None), "NoneType")
        \\assert_eq(type(1.5), "float")
        \\assert_eq(type(""), "string")
        \\assert_eq(type(()), "tuple")
        \\assert_eq(type({}), "dict")
        \\assert_eq(type(set()), "set")
        \\assert_eq(type(f), "function")
        \\assert_eq(type(len), "function")
        \\assert_eq(type(struct()), "struct")
        \\assert_eq(type(range(1)), "range")
        \\assert_eq(type(True), "bool")
        \\assert_eq(type([]), "list")
        \\assert_eq(type(1), "int")
        \\d = {}
        \\d["self"] = d
        \\assert_eq(repr(d), "{\"self\": {...}}")
    );
    try kit.expectError("struct(1)", "Wrong number of positional arguments, expected 0, got 1");
    try kit.expectError("str()", "str: missing argument for a");
    try kit.expectError("repr(1, 2)", "repr: got 2 arguments, want at most 1");
    try kit.expectError("type()", "type: missing argument for a");
}

test "the truth of each kind of value" {
    try kit.expectRuns(
        \\def f(): pass
        \\for falsy in [None, False, 0, 0.0, "", (), [], {}, set(), range(0)]:
        \\    assert_eq(bool(falsy), False)
        \\for truthy in [True, 1, -0.5, "a", (0,), [0], {0: 0}, set([0]), range(1), f, len, "".upper, struct(), typing.Any, 1 << 64]:
        \\    assert_eq(bool(truthy), True)
    );
}

test "merge: two sorted tables of names in one sorted table, and each allocation of it failing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base: eval.resolve.Predeclared = .{ .names = &.{ "b", "d" }, .values = &.{ .none, .none } };
    const extra: eval.resolve.Predeclared = .{ .names = &.{ "a", "c", "e" }, .values = &.{ .none, .none, .none } };
    const m = try eval.builtins.merge(a, base, extra);
    try t.expectEqual(@as(usize, 5), m.names.len);
    for (m.names, [_][]const u8{ "a", "b", "c", "d", "e" }) |got, want| try t.expectEqualStrings(want, got);
    for (0..2) |k| {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = k });
        const one_b: eval.resolve.Predeclared = .{ .names = &.{"b"}, .values = &.{.none} };
        const one_a: eval.resolve.Predeclared = .{ .names = &.{"a"}, .values = &.{.none} };
        try t.expectError(error.OutOfMemory, eval.builtins.merge(failing.allocator(), one_b, one_a));
    }
}

test "fail and print write arguments of every length up to a few hundred bytes, the separator landing on each length" {
    const xs = "x" ** 300;
    for (0..xs.len) |n| {
        const failing = try std.fmt.allocPrint(t.allocator, "fail('{s}', 'y')", .{xs[0..n]});
        defer t.allocator.free(failing);
        const want = try std.fmt.allocPrint(t.allocator, "fail: {s} y", .{xs[0..n]});
        defer t.allocator.free(want);
        try kit.expectError(failing, want);
        const printing = try std.fmt.allocPrint(t.allocator, "print('{s}', 'y')", .{xs[0..n]});
        defer t.allocator.free(printing);
        try kit.expectRuns(printing);
    }
}

test "the universe is sorted by name, and each function is named as it is bound" {
    const u = eval.builtins.universe;
    try t.expectEqual(u.names.len, u.values.len);
    for (u.names[1..], u.names[0 .. u.names.len - 1]) |b, a| try t.expect(std.mem.order(u8, a, b) == .lt);
    for (u.names, u.values) |n, v| {
        if (v == .builtin) try t.expectEqualStrings(n, v.builtin.name);
    }
}

test "abs of an int, a big int and a float" {
    try kit.expectRuns(
        \\assert_eq(abs(3), 3)
        \\assert_eq(abs(-3), 3)
        \\assert_eq(abs(0), 0)
        \\assert_eq(abs(-9223372036854775808), 1 << 63)
        \\assert_eq(abs(-(1 << 64)), 1 << 64)
        \\assert_eq(abs(1 << 64), 1 << 64)
        \\assert_eq(abs(-1.5), 1.5)
        \\assert_eq(abs(2.5), 2.5)
        \\assert_eq(repr(abs(-0.0)), "0.0")
    );
    try kit.expectError("abs('a')", "abs: for parameter x: got string, want int or float");
    try kit.expectError("abs(True)", "abs: for parameter x: got bool, want int or float");
    try kit.expectError("abs()", "abs: missing argument for x");
}

test "all and any over every kind of iterable, and the list they read can change again afterwards" {
    try kit.expectRuns(
        \\assert_eq(all([]), True)
        \\assert_eq(all([1, True, "foo"]), True)
        \\assert_eq(all([1, True, ""]), False)
        \\assert_eq(all((1, 0)), False)
        \\assert_eq(all({1: 0}), True)
        \\assert_eq(all(range(1, 3)), True)
        \\assert_eq(all(range(3)), False)
        \\assert_eq(any([]), False)
        \\assert_eq(any([0, False, "foo"]), True)
        \\assert_eq(any([0, False, ""]), False)
        \\assert_eq(any(set([0, 2])), True)
        \\assert_eq(any(range(1)), False)
        \\xs = [1]
        \\all(xs)
        \\any(xs)
        \\xs.append(2)
        \\assert_eq(xs, [1, 2])
    );
    try kit.expectError("all(1)", "all: for parameter iterable: got int, want iterable");
    try kit.expectError("any('abc')", "any: for parameter iterable: got string, want iterable");
    try kit.expectError("any()", "any: missing argument for iterable");
    try kit.expectError("all(iterable = [])", "all: unexpected keyword argument \"iterable\"");
}

test "dir is a new sorted list of the methods of the type and the fields of a struct" {
    try kit.expectRuns(
        \\assert_eq(dir(None), [])
        \\assert_eq(dir(1), [])
        \\assert_eq(dir(struct()), [])
        \\assert_eq(dir(struct(b = 1, a = 2)), ["a", "b"])
        \\assert_eq("upper" in dir(""), True)
        \\assert_eq("append" in dir([]), True)
        \\assert_eq("items" in dir({}), True)
        \\assert_eq(sorted(dir("")), dir(""))
        \\dir("").append("!")
        \\assert_eq("!" in dir(""), False)
    );
    try kit.expectError("dir()", "dir: missing argument for a");
}

test "enumerate pairs each item with its index, counting from start" {
    try kit.expectRuns(
        \\assert_eq(enumerate([]), [])
        \\assert_eq(enumerate(["a", "b"]), [(0, "a"), (1, "b")])
        \\assert_eq(enumerate((7, 8), 5), [(5, 7), (6, 8)])
        \\assert_eq(enumerate(range(2), start = -1), [(-1, 0), (0, 1)])
        \\assert_eq(enumerate({"k": 1}), [(0, "k")])
        \\assert_eq(enumerate(["a", "b"], 2147483647), [(2147483647, "a"), (2147483648, "b")])
        \\assert_eq(enumerate(["a"], 1 << 64), [(18446744073709551616, "a")])
    );
    try kit.expectError("enumerate(1)", "enumerate: for parameter iterable: got int, want iterable");
    try kit.expectError("enumerate([], 'a')", "enumerate: for parameter start: got string, want int");
    try kit.expectError("enumerate([], None)", "enumerate: for parameter start: got NoneType, want int");
    try kit.expectError("enumerate()", "enumerate: missing argument for iterable");
}

test "getattr and hasattr find the fields of a struct and the methods of a value" {
    try kit.expectRuns(
        \\s = struct(a = 1, n = None)
        \\assert_eq(getattr(s, "a"), 1)
        \\assert_eq(getattr(s, "a", 5), 1)
        \\assert_eq(getattr(s, "b", 5), 5)
        \\assert_eq(getattr(s, "b", None), None)
        \\assert_eq(getattr(s, "n", 5), None)
        \\assert_eq(getattr(1, "x", "d"), "d")
        \\assert_eq(hasattr(s, "a"), True)
        \\assert_eq(hasattr(s, "n"), True)
        \\assert_eq(hasattr(s, "b"), False)
        \\assert_eq(hasattr("", "upper"), True)
        \\assert_eq(hasattr("", "onion"), False)
        \\assert_eq(hasattr(1, "x"), False)
        \\assert_eq(getattr("abc", "upper")(), "ABC")
        \\assert_eq(repr(getattr("", "upper")), "<built-in method upper of string value>")
    );
    try kit.expectError("getattr(1, 2)", "getattr: for parameter attr: got int, want string");
    try kit.expectError("hasattr(1, None)", "hasattr: for parameter attr: got NoneType, want string");
    try kit.expectError("getattr(1)", "getattr: missing argument for attr");
    try kit.expectError("hasattr(1)", "hasattr: missing argument for attr");
    try kit.expectError("getattr(1, 'a', 2, 3)", "getattr: got 4 arguments, want at most 3");
    try kit.expectError("hasattr(1, 'a', 2)", "hasattr: got 3 arguments, want at most 2");
}

test "getattr of a missing attribute with no default fails as the attribute expression does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const via_getattr = try kit.run(a, "getattr(struct(), 'x')", .{});
    const via_dot = try kit.run(a, "struct().x", .{});
    try t.expect(via_dot.message.len != 0);
    try t.expectEqualStrings(via_dot.message, via_getattr.message);
}

test "hash of a string is the Java hash of its UTF-16 code units" {
    try kit.expectRuns(
        \\assert_eq(hash(""), 0)
        \\assert_eq(hash("a"), 97)
        \\assert_eq(hash("ab"), 3105)
        \\assert_eq(hash("abc"), 96354)
        \\assert_eq(hash("abcdef"), -1424385949)
        \\assert_eq(hash("é"), 233)
        \\assert_eq(hash("\u4e2d"), 20013)
        \\assert_eq(hash("\U0001f600"), 1772899)
        \\assert_eq(hash("a\U0001f600"), 97 * 31 * 31 + 55357 * 31 + 56832)
    );
    try kit.expectError("hash(1)", "hash: for parameter a: got int, want string");
    try kit.expectError("hash()", "hash: missing argument for a");
}

test "int reads a string in a base, with the prefix of the base optional" {
    try kit.expectRuns(
        \\assert_eq(int("2147483647"), 2147483647)
        \\assert_eq(int("-2147483648"), -2147483648)
        \\assert_eq(int("0"), 0)
        \\assert_eq(int("-0"), 0)
        \\assert_eq(int("+7"), 7)
        \\assert_eq(int("2147483648"), 2147483648)
        \\assert_eq(int("-2147483649"), -2147483649)
        \\assert_eq(int("9223372036854775807"), 9223372036854775807)
        \\assert_eq(int("123456789012345678901234567890"), 123456789012345678901234567890)
        \\assert_eq(int("-123456789012345678901234567890"), -123456789012345678901234567890)
        \\assert_eq(int(1e66), 999999999999999945322333868247445125709646570021247924665841614848)
        \\assert_eq(int("0755"), 755)
        \\assert_eq(int("0755", 8), 493)
        \\assert_eq(int("0x10"), 16)
        \\assert_eq(int("-0x10", 0), -16)
        \\assert_eq(int("0X1F", 16), 31)
        \\assert_eq(int("1f", 16), 31)
        \\assert_eq(int("0xffffffffffffffffffff", 16), 1208925819614629174706175)
        \\assert_eq(int("0b101", 2), 5)
        \\assert_eq(int("0B101", 0), 5)
        \\assert_eq(int("0o755", 0), 493)
        \\assert_eq(int("0O17", 8), 15)
        \\assert_eq(int("0b11", 16), 2833)
        \\assert_eq(int("755", 0), 755)
        \\assert_eq(int("0", 0), 0)
        \\assert_eq(int("000", 0), 0)
        \\assert_eq(int("-00", 0), 0)
        \\assert_eq(int("zz", 36), 1295)
        \\assert_eq(int("1", 0), 1)
        \\assert_eq(int("5", base = 10), 5)
    );
}

test "int refuses a string that is not an integer in the base, a base out of range, and a base with a number" {
    try kit.expectError("int('0755', 0)", "Cannot parse `0755` as an integer with base 0, integer cannot have leading 0");
    try kit.expectError("int('+09', 0)", "Cannot parse `09` as an integer with base 0, integer cannot have leading 0");
    try kit.expectError("int('')", "Cannot parse `` as an integer in base 10");
    try kit.expectError("int('12a')", "Cannot parse `12a` as an integer in base 10");
    try kit.expectError("int('1_0')", "Cannot parse `1_0` as an integer in base 10");
    try kit.expectError("int('0x')", "Cannot parse `` as an integer in base 16");
    try kit.expectError("int('0x1f', 10)", "Cannot parse `0x1f` as an integer in base 10");
    try kit.expectError("int('g', 16)", "Cannot parse `g` as an integer in base 16");
    try kit.expectError("int('--1')", "Cannot parse `-1` as an integer");
    try kit.expectError("int('-+1')", "Cannot parse `+1` as an integer");
    try kit.expectError("int('1', 1)", "1 is not a valid base, int() base must be >= 2 and <= 36");
    try kit.expectError("int('1', 37)", "37 is not a valid base, int() base must be >= 2 and <= 36");
    try kit.expectError("int('1', -1)", "-1 is not a valid base, int() base must be >= 2 and <= 36");
    try kit.expectError("int(5, 10)", "int() cannot convert non-string with explicit base '10'");
    try kit.expectError("int(base = 2)", "int() cannot convert non-string with explicit base '2'");
    try kit.expectError("int('1', 'a')", "int: for parameter base: got string, want int");
    try kit.expectError("int('1', 1 << 40)", "Integer value is too big to fit in i32: 1099511627776");
    try kit.expectError("int('1', 1 << 70)", "Integer value is too big to fit in i32: 1180591620717411303424");
    try kit.expectError("int(a = 1)", "int: unexpected keyword argument \"a\"");
    try kit.expectError("int(1, 2, 3)", "int: got 3 arguments, want at most 2");
}

test "int of an infinite or NaN float fails, and of a finite float truncates" {
    try kit.expectRuns(
        \\assert_eq(int(1e100), int("10000000000000000159028911097599180468360808563945281389781327557747838772170381060813469985856815104"))
        \\assert_eq(int(-99.9), -99)
    );
    try kit.expectError("int(1e400)", "int: cannot convert float infinity to integer");
    try kit.expectError("int(-1e400)", "int: cannot convert float infinity to integer");
    try kit.expectError("int(1e400 - 1e400)", "int: cannot convert float NaN to integer");
}

test "min and max of the arguments or of one iterable, by an optional key" {
    try kit.expectRuns(
        \\assert_eq(min(5, -2, 1, 7, 3), -2)
        \\assert_eq(max(5, -2, 1, 7, 3), 7)
        \\assert_eq(min([5, -2, 1, 7, 3]), -2)
        \\assert_eq(max((5, -2, 1, 7, 3)), 7)
        \\assert_eq(min({3: 0, 1: 0}), 1)
        \\assert_eq(max(range(4)), 3)
        \\assert_eq(min("one", "two", "three", "four"), "four")
        \\assert_eq(max("one", "two", "three", "four"), "two")
        \\assert_eq(min(1, 2.5), 1)
        \\assert_eq(max(1, 2.5), 2.5)
        \\assert_eq(min(5, -2, 1, 7, 3, key = lambda x: x * x), 1)
        \\assert_eq(min(5, -2, 1, 7, 3, key = lambda x: -x), 7)
        \\assert_eq(max("two", "three", "four", key = len), "three")
        \\assert_eq(min([(1, "a"), (1, "b")], key = lambda x: x[0]), (1, "a"))
        \\assert_eq(max([(1, "a"), (1, "b")], key = lambda x: x[0]), (1, "a"))
        \\assert_eq(min([("x",)]), ("x",))
        \\calls = []
        \\def k(x):
        \\    calls.append(x)
        \\    return x
        \\assert_eq(min([3, 1, 2], key = k), 1)
        \\assert_eq(calls, [3, 1, 2])
    );
    try kit.expectError("min()", "min requires at least one positional argument");
    try kit.expectError("max()", "max requires at least one positional argument");
    try kit.expectError("min(key = len)", "min requires at least one positional argument");
    try kit.expectError("min(1)", "min: int value is not iterable");
    try kit.expectError("max('abc')", "max: string value is not iterable");
    try kit.expectError("min([])", "min: argument is an empty sequence");
    try kit.expectError("max(())", "max: argument is an empty sequence");
    try kit.expectError("min(1, 2, key = None)", "min: for parameter key: got NoneType, want callable");
    try kit.expectError("max(1, 2, key = 3)", "max: for parameter key: got int, want callable");
    try kit.expectError("min(1, foo = 1)", "min: unexpected keyword argument \"foo\"");
    try kit.expectError("max(1, foo = 1)", "max: unexpected keyword argument \"foo\"");
    try kit.expectError("min(1, None)", "int < NoneType not implemented");
}

test "min and max each stop with the error of a key call, on the first item or a later one, and of a comparison" {
    inline for (.{ "max", "min" }) |name| {
        try kit.expectError(name ++ "([1, 0], key = lambda x: fail(\"key\"))", "fail: key");
        try kit.expectError(name ++ "([1, 0], key = lambda x: fail(\"key\") if x == 0 else x)", "fail: key");
        try kit.expectError(name ++ "(1, None)", "int < NoneType not implemented");
    }
}

test "ord is the code point of a string of one character" {
    try kit.expectRuns(
        \\assert_eq(ord("a"), 97)
        \\assert_eq(ord("\x00"), 0)
        \\assert_eq(ord("é"), 233)
        \\assert_eq(ord("中"), 0x4e2d)
        \\assert_eq(ord("😀"), 0x1f600)
        \\assert_eq(ord(chr(0x10ffff)), 0x10ffff)
    );
    try kit.expectError("ord('')", "ord(): \"\" is not a single character string");
    try kit.expectError("ord('ab')", "ord(): \"ab\" is not a single character string");
    try kit.expectError("ord(1)", "ord(): expected string or bytes, got 'int'");
    try kit.expectError("ord()", "ord: missing argument for a");
}

test "reversed is a new list of the items, last first" {
    try kit.expectRuns(
        \\assert_eq(reversed([1, 144, 81, 16]), [16, 81, 144, 1])
        \\assert_eq(reversed(()), [])
        \\assert_eq(reversed((1, 2)), [2, 1])
        \\assert_eq(reversed(range(3)), [2, 1, 0])
        \\assert_eq(reversed({"a": 1, "b": 2}), ["b", "a"])
        \\xs = [1, 2]
        \\ys = reversed(xs)
        \\ys.append(3)
        \\assert_eq(xs, [1, 2])
    );
    try kit.expectError("reversed(1)", "reversed: for parameter iterable: got int, want iterable");
    try kit.expectError("reversed()", "reversed: missing argument for iterable");
}

test "sorted orders ascending, descending with reverse, by key, and keeps equal items in order" {
    try kit.expectRuns(
        \\assert_eq(sorted([]), [])
        \\assert_eq(sorted([7]), [7])
        \\assert_eq(sorted([42, 123, 3]), [3, 42, 123])
        \\assert_eq(sorted([42, 123, 3], reverse = True), [123, 42, 3])
        \\assert_eq(sorted([42, 123, 3], reverse = False), [3, 42, 123])
        \\assert_eq(sorted(["wiz", "foo", "bar"]), ["bar", "foo", "wiz"])
        \\assert_eq(sorted(["wiz", "foo", "bar"], reverse = True), ["wiz", "foo", "bar"])
        \\assert_eq(sorted(["two", "three", "four"], key = len), ["two", "four", "three"])
        \\assert_eq(sorted(["two", "three", "four"], key = len, reverse = True), ["three", "four", "two"])
        \\assert_eq(sorted((3, 1, 2)), [1, 2, 3])
        \\assert_eq(sorted({3: 0, 1: 0}), [1, 3])
        \\assert_eq(sorted(set([2, 1])), [1, 2])
        \\assert_eq(sorted(range(5, 0, -1)), [1, 2, 3, 4, 5])
        \\assert_eq(sorted([1, 2.5, 0, -1.5]), [-1.5, 0, 1, 2.5])
        \\pairs = [(4, 0), (3, 1), (4, 2), (2, 3), (3, 4), (1, 5), (2, 6), (3, 7)]
        \\assert_eq(sorted(pairs, key = lambda x: x[0]), [(1, 5), (2, 3), (2, 6), (3, 1), (3, 4), (3, 7), (4, 0), (4, 2)])
        \\assert_eq(sorted(pairs, key = lambda x: x[0], reverse = True), [(4, 0), (4, 2), (3, 1), (3, 4), (3, 7), (2, 3), (2, 6), (1, 5)])
        \\mixed = [(1, "a"), (0, "a"), (1, "b"), (0, "b")] * 3
        \\assert_eq(sorted(mixed, key = lambda x: x[0]), [(0, "a"), (0, "b")] * 3 + [(1, "a"), (1, "b")] * 3)
        \\assert_eq(sorted(mixed, key = lambda x: x[0], reverse = True), [(1, "a"), (1, "b")] * 3 + [(0, "a"), (0, "b")] * 3)
        \\xs = [2, 1]
        \\assert_eq(sorted(xs), [1, 2])
        \\assert_eq(xs, [2, 1])
        \\calls = []
        \\def k(x):
        \\    calls.append(x)
        \\    return -x
        \\assert_eq(sorted([3, 1, 2], key = k), [3, 2, 1])
        \\assert_eq(calls, [3, 1, 2])
        \\for n in range(14):
        \\    ys = sorted([(i * 7) % 11 for i in range(n)])
        \\    assert_eq(len(ys), n)
        \\    for i in range(n - 1):
        \\        assert_eq(ys[i] <= ys[i + 1], True)
    );
}

test "sorted refuses what it cannot order, a non-iterable, and arguments of the wrong kind" {
    try kit.expectError("sorted([1, 2, None, 3])", "int < NoneType not implemented");
    try kit.expectError("sorted([1, 'one'])", "string < int not implemented");
    try kit.expectError("sorted([1, 'one'], reverse = True)", "int < string not implemented");
    try kit.expectError("sorted(1)", "sorted: for parameter iterable: got int, want iterable");
    try kit.expectError("sorted([1, 2, 3], key = None)", "sorted: for parameter key: got NoneType, want callable");
    try kit.expectError("sorted([], reverse = 1)", "sorted: for parameter reverse: got int, want bool");
    try kit.expectError("sorted()", "sorted: missing argument for iterable");
    try kit.expectError("sorted([], [])", "sorted: got 2 arguments, want at most 1");
    try kit.expectError("sorted([], foo = 1)", "sorted: unexpected keyword argument \"foo\"");
    try kit.expectError("sorted([1], key = lambda x: fail('in key'))", "fail: in key");
}

test "zip tuples the items at each index, as far as the shortest iterable goes" {
    try kit.expectRuns(
        \\assert_eq(zip(), [])
        \\assert_eq(zip([]), [])
        \\assert_eq(zip([1, 2, 3]), [(1,), (2,), (3,)])
        \\assert_eq(zip([1, 2, 3], (4, 5)), [(1, 4), (2, 5)])
        \\assert_eq(zip([1], [2, 3], range(5)), [(1, 2, 0)])
        \\assert_eq(zip({"a": 1}, set([9])), [("a", 9)])
        \\assert_eq(zip([1, 2], []), [])
        \\z = [1]
        \\assert_eq(zip(z), [(1,)])
        \\z.append(2)
        \\assert_eq(zip(z), [(1,), (2,)])
    );
    try kit.expectError("zip([1], 1)", "zip: argument #2 is not iterable: int");
    try kit.expectError("zip(None)", "zip: argument #1 is not iterable: NoneType");
    try kit.expectError("zip([], a = 1)", "zip: unexpected keyword argument \"a\"");
}
