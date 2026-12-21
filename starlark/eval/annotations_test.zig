//! Type annotations checked at run time in the bzl dialect (types.zig): parameters when the function is called (a default when the `def`
//! runs), the return value when it returns, an annotated assignment's value. The failure names the value, its type, the annotation and the
//! parameter, in starlark-rust's words exactly. No static check is made.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;

test "a parameter's annotation: the failure names the value, its type, the annotation and the parameter, exactly" {
    try kit.expectError("def f(x: str):\n    pass\nf(1)", "Value `1` of type `int` does not match the type annotation `str` for argument `x`");
    try kit.expectError("def f(a, *, b: int):\n    pass\nf(1, b = 'no')", "Value `no` of type `string` does not match the type annotation `int` for argument `b`");
}

test "a return annotation, and an annotated assignment, which starlark-rust also calls the return type" {
    try kit.expectError("def f() -> int:\n    return 'a'\nf()", "Value `a` of type `string` does not match the type annotation `int` for return type");
    try kit.expectError("def f() -> str:\n    pass\nf()", "Value `None` of type `NoneType` does not match the type annotation `str` for return type");
    try kit.expectError("x: int = 'a'", "Value `a` of type `string` does not match the type annotation `int` for return type");
}

test "a default is checked when the def runs, not when the function is called" {
    try kit.expectError("def f(x: int = 'a'):\n    pass", "Value `a` of type `string` does not match the type annotation `int` for argument `x`");
}

test "every kind of type accepts its values and refuses the others" {
    try kit.expectRuns(
        \\def check(f, x):
        \\    f(x)
        \\    return True
        \\def ints(x: int): pass
        \\def strs(x: str): pass
        \\def bools(x: bool): pass
        \\def floats(x: float): pass
        \\def nones(x: None): pass
        \\def lists(x: list): pass
        \\def int_lists(x: list[int]): pass
        \\def dicts(x: dict): pass
        \\def str_int_dicts(x: dict[str, int]): pass
        \\def tuples(x: tuple): pass
        \\def pairs(x: tuple[int, str]): pass
        \\def int_tuples(x: tuple[int, ...]): pass
        \\def optional(x: int | None): pass
        \\def unions(x: int | str | bool): pass
        \\def callables(x: typing.Callable): pass
        \\def anything(x: typing.Any): pass
        \\check(ints, 1)
        \\check(strs, "s")
        \\check(bools, False)
        \\check(floats, 1.5)
        \\check(nones, None)
        \\check(lists, [1, "a"])
        \\check(int_lists, [])
        \\check(int_lists, [1, 2])
        \\check(dicts, {1: "a"})
        \\check(str_int_dicts, {"a": 1})
        \\check(tuples, ())
        \\check(pairs, (1, "a"))
        \\check(int_tuples, ())
        \\check(int_tuples, (1, 2, 3))
        \\check(optional, 1)
        \\check(optional, None)
        \\check(unions, "s")
        \\check(unions, True)
        \\check(callables, len)
        \\check(callables, check)
        \\check(callables, "".upper)
        \\check(anything, [None])
        \\assert_fails(lambda: ints(1.0), "Value `1.0` of type `float` does not match the type annotation `int` for argument `x`")
        \\assert_fails(lambda: ints(True), "Value `True` of type `bool` does not match the type annotation `int` for argument `x`")
        \\assert_fails(lambda: bools(0), "Value `0` of type `int` does not match the type annotation `bool` for argument `x`")
        \\assert_fails(lambda: floats(1), "Value `1` of type `int` does not match the type annotation `float` for argument `x`")
        \\assert_fails(lambda: nones(0), "Value `0` of type `int` does not match the type annotation `None` for argument `x`")
        \\assert_fails(lambda: lists(()), "Value `()` of type `tuple` does not match the type annotation `list` for argument `x`")
        \\assert_fails(lambda: int_lists([1, "a"]), "Value `[1, \"a\"]` of type `list` does not match the type annotation `list[int]` for argument `x`")
        \\assert_fails(lambda: dicts([]), "Value `[]` of type `list` does not match the type annotation `dict` for argument `x`")
        \\assert_fails(lambda: str_int_dicts({1: 1}), "Value `{1: 1}` of type `dict` does not match the type annotation `dict[str, int]` for argument `x`")
        \\assert_fails(lambda: str_int_dicts({"a": "b"}), "Value `{\"a\": \"b\"}` of type `dict` does not match the type annotation `dict[str, int]` for argument `x`")
        \\assert_fails(lambda: tuples([]), "Value `[]` of type `list` does not match the type annotation `tuple` for argument `x`")
        \\assert_fails(lambda: pairs((1,)), "Value `(1,)` of type `tuple` does not match the type annotation `tuple[int, str]` for argument `x`")
        \\assert_fails(lambda: pairs((1, 2)), "Value `(1, 2)` of type `tuple` does not match the type annotation `tuple[int, str]` for argument `x`")
        \\assert_fails(lambda: pairs([1, "a"]), "Value `[1, \"a\"]` of type `list` does not match the type annotation `tuple[int, str]` for argument `x`")
        \\assert_fails(lambda: int_tuples((1, "a")), "Value `(1, \"a\")` of type `tuple` does not match the type annotation `tuple[int, ...]` for argument `x`")
        \\assert_fails(lambda: int_tuples([1]), "Value `[1]` of type `list` does not match the type annotation `tuple[int, ...]` for argument `x`")
        \\assert_fails(lambda: optional("s"), "Value `s` of type `string` does not match the type annotation `int | None` for argument `x`")
        \\assert_fails(lambda: unions(None), "Value `None` of type `NoneType` does not match the type annotation `int | str | bool` for argument `x`")
        \\assert_fails(lambda: callables(1), "Value `1` of type `int` does not match the type annotation `typing.Callable` for argument `x`")
    );
}

test "*args and **kwargs: the annotation is the type of each extra argument" {
    try kit.expectRuns(
        \\def f(*args: int, **kwargs: str):
        \\    return (args, kwargs)
        \\assert_eq(f(1, 2, a = "x"), ((1, 2), {"a": "x"}))
        \\assert_eq(f(), ((), {}))
        \\assert_fails(lambda: f(1, "two"), "Value `two` of type `string` does not match the type annotation `int` for argument `args`")
        \\assert_fails(lambda: f(a = 1), "Value `1` of type `int` does not match the type annotation `str` for argument `kwargs`")
    );
}

test "an annotation that is not a type is refused when the def or the assignment runs, named as starlark-rust names it" {
    try kit.expectError("one = 1\ndef f(x: one):\n    pass", "Type `1` is not a valid type annotation");
    try kit.expectError("def f(x: len):\n    pass", "Type `<built-in function len>` is not a valid type annotation");
    try kit.expectError("def f(x: dir):\n    pass", "Type `<built-in function dir>` is not a valid type annotation");
    try kit.expectError("def f(x: ...):\n    pass", "Type `...` is not a valid type annotation");
    try kit.expectError("name = 'int'\nx: name = 1", "String literals are not allowed in type expressions: `int`");
    try kit.expectError("short = [int]\ndef f(x: short):\n    pass", "`[X]` cannot be used as type, perhaps you meant `list[X]`");
    try kit.expectError("table = {}\ndef f(x: table):\n    pass", "`{A: B}` cannot be used as type, perhaps you meant `dict[A, B]`");
    try kit.expectError("def f(x: list[int, str]):\n    pass", "Type `list[int, str]` is not a valid type annotation");
    try kit.expectError("def f(x: dict[str]):\n    pass", "Type `dict[str]` is not a valid type annotation");
    try kit.expectError("def f(x: int[str]):\n    pass", "Type `int[str]` is not a valid type annotation");
    try kit.expectError("def f(x: tuple[...]):\n    pass", "Type `...` is not a valid type annotation");
    try kit.expectError("def f(x: typing.Nothing):\n    pass", "Object of type `namespace` has no attribute `Nothing`");
}

test "a tuple of types is a tuple type and a list of types a union, written in the annotation or held by a global" {
    try kit.expectRuns(
        \\pair = (int, str)
        \\either = [int, None]
        \\def f(a: (int, str), b: [int, str], c: pair, d: either, e: tuple[(int, str, bool)], g: (list[int], [str, None])):
        \\    pass
        \\f((1, "a"), "b", (2, "c"), None, (1, "a", True), ([1], None))
        \\assert_fails(lambda: f((1, 2), 1, (1, "a"), 1, (1, "a", True), ([], "s")), "Value `(1, 2)` of type `tuple` does not match the type annotation `tuple[int, str]` for argument `a`")
        \\assert_fails(lambda: f((1, "a"), None, (1, "a"), 1, (1, "a", True), ([], "s")), "Value `None` of type `NoneType` does not match the type annotation `int | str` for argument `b`")
        \\assert_fails(lambda: f((1, "a"), 1, (1, "a"), "s", (1, "a", True), ([], "s")), "Value `s` of type `string` does not match the type annotation `int | None` for argument `d`")
        \\assert_fails(lambda: f((1, "a"), 1, (1, "a"), 1, (1, "a"), ([], "s")), "Value `(1, \"a\")` of type `tuple` does not match the type annotation `tuple[int, str, bool]` for argument `e`")
    );
}

test "an annotation reads only the module's globals and the builtins, not the function's locals" {
    try kit.expectError("def outer():\n    alias = int\n    def g(x: alias):\n        pass", "Variable `alias` not found");
    try kit.expectRuns("alias = int\ndef f(x: alias):\n    return x\nassert_eq(f(1), 1)\nassert_fails(lambda: f('a'), \"Value `a` of type `string` does not match the type annotation `int` for argument `x`\")");
}

test "in a dialect that parses annotations and does not check them, none is checked" {
    var d = kit.Dialect.bzl;
    d.enable_types = .parse_only;
    try kit.expectRunsWith("def f(x: str = 1) -> str:\n    return x\nf(2)\ny: int = 'a'", .{ .dialect = d });
}

/// A host type: the values it accepts are the ints from 0 to 9.
fn digit(_: u64, v: eval.value.Value) bool {
    return v == .int and v.int == .small and v.int.small >= 0 and v.int.small <= 9;
}

const digit_type: eval.types.Type = .{ .custom = &.{ .name = "Digit", .id = 0, .matches = digit } };
const digit_builtin: eval.value.Builtin = .{ .name = "Digit", .call = undefined, .as_type = &digit_type };

test "a host type (a record or an enum of the builtins) is checked by its own test and named by its own name" {
    try kit.expectRunsWith(
        \\def f(x: Digit) -> Digit:
        \\    return x
        \\assert_eq(f(3), 3)
        \\assert_fails(lambda: f(10), "Value `10` of type `int` does not match the type annotation `Digit` for argument `x`")
        \\assert_fails(lambda: f("3"), "Value `3` of type `string` does not match the type annotation `Digit` for argument `x`")
    , .{ .extra = .{ .names = &.{"Digit"}, .values = &.{.{ .builtin = &digit_builtin }} } });
}

test "| of two types is their union when the program runs, a type value a field takes; | of anything else is refused as before" {
    try kit.expectRunsWith(
        \\R = record(x = field(int | None, default = None))
        \\assert_eq(R().x, None)
        \\assert_eq(R(x = 1).x, 1)
        \\assert_eq(repr(int | None), "int | None")
        \\assert_eq(repr(None | str | bool), "None | str | bool")
        \\assert_eq(type(int | None), "type")
        \\E = enum("a", "b")
        \\S = record(e = field(E | None, default = None), r = field(R | typing.Any, default = None), d = field(Digit | str, default = 1))
        \\assert_eq(S(e = E("a")).e, E("a"))
        \\assert_eq(S(r = R()).r, R())
        \\assert_eq(repr(E | R | Digit), "E | R | Digit")
        \\assert_fails(lambda: int | 1, "unknown binary op: function | int")
        \\assert_fails(lambda: 1 | None, "unknown binary op: int | NoneType")
        \\assert_fails(lambda: len | None, "unknown binary op: function | NoneType")
        \\assert_fails(lambda: record(x = int) | None, "unknown binary op: function | NoneType")
        \\assert_fails(lambda: enum("a") | None, "unknown binary op: function | NoneType")
        \\assert_fails(lambda: [int, str] | None, "unknown binary op: list | NoneType")
    , .{ .extra = .{ .names = &.{"Digit"}, .values = &.{.{ .builtin = &digit_builtin }} } });
}

test "type values print as their annotation" {
    try kit.expectRuns(
        \\assert_eq(repr(typing.Any), "typing.Any")
        \\assert_eq(str(typing.Callable), "typing.Callable")
        \\assert_eq(type(typing.Any), "type")
        \\assert_eq(typing.Any == typing.Any, True)
        \\assert_eq(typing.Any == typing.Callable, False)
        \\assert_eq({typing.Any: 1}[typing.Any], 1)
        \\assert_eq(bool(typing.Any), True)
    );
}

test "struct is a type, as upstream declares it: a struct matches it, a namespace and another value do not" {
    try kit.expectRuns(
        \\def f(x: struct) -> struct:
        \\    return x
        \\s = struct(a = 1)
        \\assert_eq(f(s), s)
        \\assert_fails(lambda: f(1), "Value `1` of type `int` does not match the type annotation `struct` for argument `x`")
        \\assert_eq(isinstance(typing, struct), False)
        \\def g(x: struct | None = None):
        \\    return x
        \\assert_eq(g(), None)
        \\assert_eq(isinstance(s, struct), True)
        \\assert_eq(isinstance(1, struct), False)
    );
}
