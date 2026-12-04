//! The universe of this layer (builtins.zig): `bool`, `chr`, `dict`, `fail`, `float`, `int`, `len`, `list`, `print`, `range`, `repr`,
//! `set`, `str`, `struct`, `tuple`, `type` and `typing`, each with what it accepts and what it refuses.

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
    try kit.expectError("int('1')", "int: got string, want int or float");
    try kit.expectError("int(1e400)", "int: cannot convert +inf to integer");
    try kit.expectError("float('1')", "float: got string, want int or float");
    try kit.expectError("bool(1, 2)", "bool: got 2 arguments, want at most 1");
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
    );
    try kit.expectError("dict(1, 2)", "dict: got 2 arguments, want at most 1");
    try kit.expectError("dict(1)", "dict: got int, want iterable");
    try kit.expectError("dict([1])", "dict: got 1, want a pair");
    try kit.expectError("dict([(1, 2, 3)])", "dict: got (1, 2, 3), want a pair");
    try kit.expectError("dict([([], 1)])", "unhashable type: list");
}

test "fail stops the program with fail: and the str of each argument" {
    try kit.expectError("fail()", "fail:");
    try kit.expectError("fail('a', 1, [2])", "fail: a 1 [2]");
    try kit.expectError("fail(msg = 'a')", "fail: unexpected keyword argument \"msg\"");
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
    s.init(t.allocator, .{ .dialect = kit.Dialect.bzl });
    _ = try s.run(.{ .path = "a.star", .text = "print('nowhere')", .predeclared = p });
    s.deinit();
    var buf: [1]u8 = undefined;
    var full: std.Io.Writer = .fixed(&buf);
    s.init(t.allocator, .{ .dialect = kit.Dialect.bzl, .out = &full });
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
    try kit.expectError("range(0, 1, 0)", "range: step argument must not be zero");
    try kit.expectError("range('a')", "range: got string, want int");
    try kit.expectError("range(1 << 64)", "range: 18446744073709551616 is out of the range of a 64-bit integer");
    try kit.expectError("range()", "range: missing argument");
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
        \\assert_eq(repr(1.5e300), "1.5e300")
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
        \\assert_eq(repr(range(3)), "range(0, 3)")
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
    try kit.expectError("struct(1)", "struct: got 1 positional arguments, want none");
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
    const m = try eval.builtins.merge(a, .{ .names = &.{ "b", "d" }, .values = &.{ .none, .none } }, .{ .names = &.{ "a", "c", "e" }, .values = &.{ .none, .none, .none } });
    try t.expectEqual(@as(usize, 5), m.names.len);
    for (m.names, [_][]const u8{ "a", "b", "c", "d", "e" }) |got, want| try t.expectEqualStrings(want, got);
    for (0..2) |k| {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = k });
        try t.expectError(error.OutOfMemory, eval.builtins.merge(failing.allocator(), .{ .names = &.{"b"}, .values = &.{.none} }, .{ .names = &.{"a"}, .values = &.{.none} }));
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
