//! Type annotations (starlark_syntax/src/syntax/type_expr.rs `TypeExprUnpackP`): the forms a type may take, each refused form with
//! upstream's message at the expression refused, and annotations refused by the dialect.

const std = @import("std");
const kit = @import("testkit.zig");
const Dialect = @import("starlark_syntax").dialect.Dialect;

test "the forms a type may take: a path, a path indexed by types, a union, a tuple, a list of types, ..." {
    try kit.expectParsed("def f(a: int, b: a.b.c, c: list[str], d: dict[str, int], e: int | None, g: (), h: (int, str), i: [int, str], j: ...): pass", "def f(a: int, b: a.b.c, c: list[str], d: dict[str, int], e: (int | None), g: (), h: (int, str), i: [int, str], j: ...):\n  pass\n");
    try kit.expectParsed("def f(a: dict[[int, str], str], b: list[[int, str]]): pass", "def f(a: dict[[int, str], str], b: list[[int, str]]):\n  pass\n");
    try kit.expectParsed("x: typing.Any = None", "x : typing.Any = None\n");
}

test "a list of types needs two: empty and one element are refused" {
    try kit.expectFailure("def f(x: []): pass", "Empty list is not allowed in type expression", "[]");
    try kit.expectFailure("def f(x: [int]): pass", "list of 1 element expression is not allowed in type expression", "[int]");
    try kit.expectFailure("def f(x: [int, 1]): pass", "int expression is not allowed in type expression", "1");
}

test "each expression that is not a type is refused by its kind, at the expression" {
    const cases = [_][3][]const u8{
        .{ "\"s\"", "string literal", "\"s\"" },
        .{ "1", "int", "1" },
        .{ "1.5", "float", "1.5" },
        .{ "b\"x\"", "bytes literal", "b\"x\"" },
        .{ "f(x)", "call", "f(x)" },
        .{ "a[1:2]", "slice", "a[1:2]" },
        .{ "lambda: 1", "lambda", "lambda: 1" },
        .{ "not a", "not", "not a" },
        .{ "-a", "minus", "-a" },
        .{ "+a", "plus", "+a" },
        .{ "~a", "bit not", "~a" },
        .{ "a if b else c", "if", "a if b else c" },
        .{ "{}", "dict", "{}" },
        .{ "[a for a in b]", "list comprehension", "[a for a in b]" },
        .{ "{a: b for a in c}", "dict comprehension", "{a: b for a in c}" },
        .{ "f\"x\"", "f-string", "f\"x\"" },
        .{ "a + b", "bin op except `|`", "a + b" },
    };
    var buf: [128]u8 = undefined;
    var msg: [128]u8 = undefined;
    for (cases) |c| {
        const src = try std.fmt.bufPrint(&buf, "def f(x: {s}): pass", .{c[0]});
        const want = try std.fmt.bufPrint(&msg, "{s} expression is not allowed in type expression", .{c[1]});
        try kit.expectFailure(src, want, c[2]);
    }
}

test "a refused element of a tuple, a union, an index or an index pair is found where it is" {
    try kit.expectFailure("def f(x: (int, 1)): pass", "int expression is not allowed in type expression", "1");
    try kit.expectFailure("def f(x: int | 1): pass", "int expression is not allowed in type expression", "1");
    try kit.expectFailure("def f(x: list[1]): pass", "int expression is not allowed in type expression", "1");
    try kit.expectFailure("def f(x: dict[str, 1]): pass", "int expression is not allowed in type expression", "1");
    try kit.expectFailure("def f(x: dict[[1, str], str]): pass", "int expression is not allowed in type expression", "1");
    try kit.expectFailure("def f(x: f()[int]): pass", "Expecting path like `a.b.c`", "f()");
    try kit.expectFailure("def f(x: f()[int, str]): pass", "Expecting path like `a.b.c`", "f()");
    try kit.expectFailure("def f(x: 1 | int): pass", "int expression is not allowed in type expression", "1");
}

test "a path: names joined by dots, not starting at an expression, not ending in .type" {
    try kit.expectFailure("def f(x: f().a): pass", "Only dot expression of form `ident.ident` is allowed in type expression", "f()");
    try kit.expectFailure("def f(x: a.b.type): pass", "`a.b.type` is not allowed in type expression, use `a.b` instead", "a");
    try kit.expectFailure("x: str.type = 1", "`str.type` is not allowed in type expression, use `str` instead", "str");
}

test "annotations in each place they go: a parameter, a return type, an assignment; refused where types are disabled" {
    try kit.expectParsedIn("def f(x: int) -> str: pass", Dialect.bzl, "def f(x: int) -> str:\n  pass\n");
    try kit.expectParsedIn("def f() -> str: pass", Dialect.standard,
        \\error: type annotations are not allowed in this dialect
        \\ --> x:1:12
        \\  |
        \\1 | def f() -> str: pass
        \\  |            ^^^
        \\
    );
    try kit.expectParsedIn("def f(x: int): pass", Dialect.standard,
        \\error: type annotations are not allowed in this dialect
        \\ --> x:1:10
        \\  |
        \\1 | def f(x: int): pass
        \\  |          ^^^
        \\
    );
}
