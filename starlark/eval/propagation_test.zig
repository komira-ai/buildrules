//! An error raised in any part of a statement or an expression stops it there: the condition of an `if`, each part of an assignment's
//! target, the operands of an augmented assignment, the bounds of a slice, the default of a lambda, the clauses of a comprehension, a
//! return annotation. Also each place resolution looks for a name, and each place an annotation is read as a type, refuses a name that
//! is nowhere or a value that is not a type.

const std = @import("std");
const kit = @import("testkit.zig");

const zero = "floored division by zero";

test "an error in a statement's condition, target or operand stops the statement" {
    try kit.expectError("if 1 // 0:\n    pass", zero);
    try kit.expectError("if 1 // 0:\n    pass\nelse:\n    pass", zero);
    try kit.expectError("x = 1 if 1 // 0 else 2", zero);
    try kit.expectError("x = [1]\nx[1 // 0] = 2", zero);
    try kit.expectError("x = (1,)\nx[0] = 2", "Operation `[]=` not supported on type `tuple`");
    try kit.expectError("d = {}\nd[\"k\"] += 1", "Key `\"k\"` was not found");
    try kit.expectError("x = [\"a\"]\nx[0] += 1", "Operation `+` not supported for types `string` and `int`");
    try kit.expectError("x = [1]\nx[0] += 1 // 0", zero);
    try kit.expectError("x = (1,)\nx[0] += 1", "Operation `[]=` not supported on type `tuple`");
    try kit.expectError("s = struct(a = 1)\ns.b += 1", "Object of type `struct` has no attribute `b`");
    try kit.expectError("[1 for (a, b) in [1]]", "got int in sequence assignment");
}

test "an error in a part of an expression stops the expression" {
    try kit.expectError("[1][1 // 0:]", zero);
    try kit.expectError("[1][:1 // 0]", zero);
    try kit.expectError("[1][::1 // 0]", zero);
    try kit.expectError("[1][:\"a\"]", "Slice indices must be integers or None, not string");
    try kit.expectError("f = lambda x = 1 // 0: x", zero);
    try kit.expectError("-(1 // 0)", zero);
    try kit.expectError("+(1 // 0)", zero);
    try kit.expectError("~(1 // 0)", zero);
    try kit.expectError("not (1 // 0)", zero);
    try kit.expectError("def f():\n    s = f\"{y}\"\n    y = 1\nf()", "local variable y referenced before assignment");
    try kit.expectError("{1: 1 // 0 for x in [1]}", zero);
    try kit.expectError("{1 // 0: 1 for x in [1]}", zero);
    try kit.expectError("range(3)[5]", "Index `5` is out of bound");
    try kit.expectError("\"a\"[5]", "Index `5` is out of bound");
    try kit.expectError("[x for x in [1] if 1 // 0]", zero);
    try kit.expectError("[] in set()", "unhashable type: list");
    try kit.expectError("\"%d\" % 1e400", "cannot convert float +inf to integer");
}

test "a function's frame, and a module's globals, are frozen with the slots no code assigned" {
    try kit.expectRuns(
        \\def outer():
        \\    y = [1]
        \\    def inner():
        \\        return (x, y) if False else y
        \\    if False:
        \\        x = 1
        \\    return inner
        \\g = outer()
        \\for never in []:
        \\    pass
        \\assert_eq(g(), [1])
    );
    try kit.expectError(
        \\def outer():
        \\    x = 1
        \\    def inner():
        \\        return x
        \\    fail("stopped")
        \\outer()
    , "fail: stopped");
}

test "a builtin or a method called with the wrong arguments says so" {
    try kit.expectError("chr()", "chr: missing argument");
    try kit.expectError("str()", "str: missing argument");
    try kit.expectError("type()", "type: missing argument");
    try kit.expectError("\"a\".elems(1)", "elems: got 1 arguments, want at most 0");
    try kit.expectError("\"a\".upper(1)", "upper: got 1 arguments, want at most 0");
    try kit.expectError("[].extend()", "extend: missing argument");
    try kit.expectError("int(1e400)", "int: cannot convert +inf to integer");
    for ([_][]const u8{ "bool", "float", "int", "list", "set", "tuple" }) |name| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "{s}(1, 2)", .{name});
        defer std.testing.allocator.free(src);
        const want = try std.fmt.allocPrint(std.testing.allocator, "{s}: got 2 arguments, want at most 1", .{name});
        defer std.testing.allocator.free(want);
        try kit.expectError(src, want);
    }
    try kit.expectRuns(
        \\t = (1, 2)
        \\assert_eq(tuple(t), t)
        \\assert_eq("aé"[1], "é")
        \\assert_eq(typing.Any == 1, False)
        \\assert_eq({1e400: 1}[1e400], 1)
    );
}

const nowhere = "Variable `undefined_name` not found";

test "resolution refuses a name that is nowhere, wherever it is" {
    const programs = [_][]const u8{
        "x: undefined_name = 1",
        "x = 1\nx += undefined_name",
        "if True:\n    undefined_name",
        "if True:\n    undefined_name\nelse:\n    pass",
        "if True:\n    pass\nelse:\n    undefined_name",
        "def f():\n    pass\n    undefined_name",
        "b = [0]\n(a, b[undefined_name]) = (1, 2)",
        "[1][undefined_name]",
        "[1][undefined_name, 1]",
        "[1][0, undefined_name]",
        "[1][undefined_name:]",
        "[1][:undefined_name]",
        "[1][::undefined_name]",
        "undefined_name if True else 1",
        "1 if True else undefined_name",
        "[1 for x in [[0]] for x[undefined_name] in []]",
        "def f() -> undefined_name:\n    pass",
        "def f(x: list[undefined_name]):\n    pass",
        "def f(x: undefined_name[int]):\n    pass",
        "undefined_name[0, 1]",
        "undefined_name[0:]",
        "undefined_name.a",
        "undefined_name()",
        "len(undefined_name)",
        "len(x = undefined_name)",
        "{undefined_name: 1}",
        "{1: undefined_name}",
        "undefined_name + 1",
        "1 + undefined_name",
        "not undefined_name",
        "-undefined_name",
        "(undefined_name, 1)",
        "lambda: undefined_name",
        "[undefined_name for x in []]",
        "{x: undefined_name for x in []}",
    };
    for (programs) |p| try kit.expectError(p, nowhere);
    try kit.expectRuns("assert_eq([x for x in [[1]] for x in x], [1])");
}

const not_a_type = "Type `1` is not a valid type annotation";

test "an annotation whose part is not a type is refused, wherever the part is" {
    const programs = [_][]const u8{
        "def f(x: bad | int):\n    pass",
        "def f(x: int | bad):\n    pass",
        "def f(x: list[bad]):\n    pass",
        "def f(x: dict[bad, int]):\n    pass",
        "def f(x: dict[int, bad]):\n    pass",
        "def f(x: tuple[bad, ...]):\n    pass",
        "def f(x: tuple[int, bad]):\n    pass",
        "def f(x: bad[int]):\n    pass",
        "def f(x: bad[int, int]):\n    pass",
        "def f(x: [bad, int]):\n    pass",
        "def f(x: [int, bad]):\n    pass",
        "def f(x: (int, bad)):\n    pass",
        "def f(x: pair):\n    pass",
        "def f(x: alternatives):\n    pass",
        "def f(x: alternatives_last):\n    pass",
        "def f() -> bad:\n    pass",
    };
    for (programs) |p| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "bad = 1\npair = (int, 1)\nalternatives = [1, int]\nalternatives_last = [int, 1]\n{s}", .{p});
        defer std.testing.allocator.free(src);
        try kit.expectError(src, not_a_type);
    }
}

const failing = "def f():\n    fail(\"stopped\")\n";

test "an error in the object of an element or field target stops the assignment before its value is stored" {
    const programs = [_][]const u8{
        "f()[0] = 1",
        "f().a = 1",
        "f()[0] += 1",
        "f().a += 1",
        "a, f()[0] = 1, 2",
    };
    for (programs) |p| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "{s}{s}", .{ failing, p });
        defer std.testing.allocator.free(src);
        try kit.expectError(src, "fail: stopped");
    }
    try kit.expectError("x = [1]\nx[1 // 0] += 1", zero);
    try kit.expectError("def g():\n    x += 1\n    x = 2\ng()", "local variable x referenced before assignment");
    try kit.expectError("x = 1\nx += 1 // 0", zero);
}

test "a unary operator on a value it does not apply to, and a comprehension's element that fails, stop the expression" {
    try kit.expectError("-\"a\"", "Operation `-` not supported on type `string`");
    try kit.expectError("+\"a\"", "Operation `+` not supported on type `string`");
    try kit.expectError("~\"a\"", "Operation `~` not supported on type `string`");
    try kit.expectError("+[]", "Operation `+` not supported on type `list`");
    try kit.expectError("[1 // 0 for x in [1]]", zero);
    try kit.expectError("[x for x in [1, 0] if 1 // x]", zero);
}

test "resolution refuses a name that is nowhere in an assignment's value, a target's object or a comprehension's first target" {
    const programs = [_][]const u8{
        "y = undefined_name",
        "undefined_name[0] = 1",
        "undefined_name[0]",
        "undefined_name.a = 1",
        "undefined_name[0], a = 1, 2",
        "a, undefined_name[0] = 1, 2",
        "[1 for undefined_name[0] in [[1]]]",
        "{1: 1 for undefined_name.a in []}",
        "y = f\"{undefined_name}\"",
        "def f():\n    y: undefined_name = 1",
    };
    for (programs) |p| try kit.expectError(p, nowhere);
}

test "a unary operator on a bool, a float's ~, and big integers" {
    try kit.expectError("-True", "Operation `-` not supported on type `bool`");
    try kit.expectError("+True", "Operation `+` not supported on type `bool`");
    try kit.expectError("~1.5", "Operation `~` not supported on type `float`");
    try kit.expectRuns(
        \\big = 1 << 70
        \\assert_eq(+big, big)
        \\assert_eq(-(-big), big)
        \\assert_eq(~big, -big - 1)
        \\assert_eq(len([x for x in range(100)]), 100)
    );
}
