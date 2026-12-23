//! The library extensions Buck2 turns on that extra.zig adds (`filter`, `map`, `namespace`), and the types of types.zig that Buck2's
//! prelude names (`set[T]`, `range`, `typing.Never`, `typing.Iterable[T]`, `typing.Callable[[A], R]`, `list[(A, B)]`), in annotations and
//! as values indexed when the program runs.

const std = @import("std");
const kit = @import("testkit.zig");

test "filter keeps the items its function finds true, or the items that are not None, as a list" {
    try kit.expectRuns(
        \\assert_eq(filter(lambda x: x > 1, [1, 2, 3]), [2, 3])
        \\assert_eq(filter(None, (0, None, "", 2)), [0, "", 2])
        \\assert_eq(filter(len, {"": 1, "ab": 2}), ["ab"])
        \\assert_eq(type(filter(None, [])), "list")
        \\assert_fails(lambda: filter(1, []), "filter: for parameter func: got int, want None | typing.Callable")
        \\assert_fails(lambda: filter(None, 1), "filter: got int, want iterable")
        \\assert_fails(lambda: filter(None), "filter: missing argument for seq")
        \\assert_fails(lambda: filter(lambda x: fail("in"), [1]), "fail: in")
    );
}

test "map gives its function's result for each item, as a list" {
    try kit.expectRuns(
        \\assert_eq(map(lambda x: x * 2, [1, 2]), [2, 4])
        \\assert_eq(map(str, range(3)), ["0", "1", "2"])
        \\assert_eq(map(len, []), [])
        \\assert_fails(lambda: map(None, []), "map: for parameter func: got NoneType, want typing.Callable")
        \\assert_fails(lambda: map(len, 1), "map: got int, want iterable")
        \\assert_fails(lambda: map(lambda x: fail("in"), [1]), "fail: in")
    );
}

test "namespace makes a namespace of its named arguments, and refuses a positional one" {
    try kit.expectRuns(
        \\n = namespace(a = 1, b = "x")
        \\assert_eq(n.a, 1)
        \\assert_eq(n.b, "x")
        \\assert_eq(type(n), "namespace")
        \\assert_eq(dir(namespace()), [])
        \\assert_fails(lambda: namespace(1), "Wrong number of positional arguments, expected 0, got 1")
    );
}

test "set[T], range, typing.Never and typing.Iterable[T] accept their values and refuse the others" {
    try kit.expectRuns(
        \\def sets(x: set[int]): pass
        \\def any_sets(x: set): pass
        \\def pair_sets(x: set[(str, str)]): pass
        \\def ranges(x: range): pass
        \\def never(x: typing.Never): pass
        \\def iterables(x: typing.Iterable[int]): pass
        \\def any_iterables(x: typing.Iterable): pass
        \\def pair_lists(x: list[(list[str], int)]): pass
        \\sets(set([1, 2]))
        \\any_sets(set(["a"]))
        \\pair_sets(set([("a", "b")]))
        \\ranges(range(2))
        \\iterables([1])
        \\iterables((1, 2))
        \\iterables({1: "a"})
        \\iterables(set([3]))
        \\iterables(range(3))
        \\any_iterables(["a"])
        \\pair_lists([(["a"], 1)])
        \\assert_fails(lambda: sets(set(["a"])), "Value `set([\"a\"])` of type `set` does not match the type annotation `set[int]` for argument `x`")
        \\assert_fails(lambda: sets([1]), "Value `[1]` of type `list` does not match the type annotation `set[int]` for argument `x`")
        \\assert_fails(lambda: pair_sets(set(["a"])), "Value `set([\"a\"])` of type `set` does not match the type annotation `set[tuple[str, str]]` for argument `x`")
        \\assert_fails(lambda: ranges([1]), "Value `[1]` of type `list` does not match the type annotation `range` for argument `x`")
        \\assert_fails(lambda: never(None), "Value `None` of type `NoneType` does not match the type annotation `typing.Never` for argument `x`")
        \\assert_fails(lambda: iterables(["a"]), "Value `[\"a\"]` of type `list` does not match the type annotation `typing.Iterable[int]` for argument `x`")
        \\assert_fails(lambda: iterables(("a",)), "Value `(\"a\",)` of type `tuple` does not match the type annotation `typing.Iterable[int]` for argument `x`")
        \\assert_fails(lambda: iterables({"a": 1}), "Value `{\"a\": 1}` of type `dict` does not match the type annotation `typing.Iterable[int]` for argument `x`")
        \\assert_fails(lambda: iterables(set(["a"])), "Value `set([\"a\"])` of type `set` does not match the type annotation `typing.Iterable[int]` for argument `x`")
        \\assert_fails(lambda: iterables("s"), "Value `s` of type `string` does not match the type annotation `typing.Iterable[int]` for argument `x`")
        \\assert_fails(lambda: pair_lists([1]), "Value `[1]` of type `list` does not match the type annotation `list[tuple[list[str], int]]` for argument `x`")
    );
    try kit.expectError("def f(x: typing.Iterable[str] ) -> typing.Iterable[str]:\n    return 1\nf([])", "Value `1` of type `int` does not match the type annotation `typing.Iterable[str]` for return type");
    try kit.expectError("def f(x: range[int]):\n    pass", "Type `range[int]` is not a valid type annotation");
    try kit.expectError("def f(x: set[int, str]):\n    pass", "Type `set[int, str]` is not a valid type annotation");
}

test "typing.Callable[[A, B], R] is typing.Callable: its parameters and result are not checked" {
    try kit.expectRuns(
        \\def calls(f: typing.Callable[[typing.Any], bool], g: typing.Callable[[], None] | None = None): pass
        \\calls(len)
        \\calls(lambda x: x, None)
        \\assert_fails(lambda: calls(1), "Value `1` of type `int` does not match the type annotation `typing.Callable` for argument `f`")
    );
    try kit.expectError("def f(x: typing.Callable[int]):\n    pass", "Type `typing.Callable[int]` is not a valid type annotation");
}

test "a type indexed when the program runs is the same type as in an annotation" {
    try kit.expectRuns(
        \\S = set[str]
        \\I = typing.Iterable[int]
        \\C = typing.Callable[[str], int]
        \\def f(a: S, b: I, c: C): pass
        \\f(set(["a"]), [1], len)
        \\assert_fails(lambda: f(set([1]), [1], len), "Value `set([1])` of type `set` does not match the type annotation `set[str]` for argument `a`")
        \\assert_eq(isinstance(set(["a"]), set), True)
        \\assert_eq(isinstance(range(1), range), True)
    );
}

test "set[T] and typing.Iterable[T] are written with their item type, or bare for typing.Any; an index that is no type is refused" {
    try kit.expectRuns(
        \\assert_eq(str(set[int]), "set[int]")
        \\assert_eq(str(set[typing.Any]), "set")
        \\assert_eq(str(typing.Iterable[str]), "typing.Iterable[str]")
        \\assert_eq(str(typing.Iterable[typing.Any]), "typing.Iterable")
        \\def any_iterables(x: typing.Iterable): pass
        \\def strs(x: typing.Iterable[str]): pass
        \\any_iterables(range(2))
        \\assert_fails(lambda: strs(range(2)), "Value `range(2)` of type `range` does not match the type annotation `typing.Iterable[str]` for argument `x`")
        \\assert_fails(lambda: map(), "map: missing argument for func")
    );
    try kit.expectError("set[1]", "Type `1` is not a valid type annotation");
    try kit.expectError("typing.Iterable[1]", "Type `1` is not a valid type annotation");
    try kit.expectError("typing.Any[int]", "unhandled index operation type[function]");
    try kit.expectError("N = 1\ndef f(x: set[N]):\n    pass", "Type `1` is not a valid type annotation");
    try kit.expectError("N = 1\ndef f(x: typing.Iterable[N]):\n    pass", "Type `1` is not a valid type annotation");
    try kit.expectError("def f(x: typing.Iterable[int, str]):\n    pass", "Type `typing.Iterable[int, str]` is not a valid type annotation");
}
