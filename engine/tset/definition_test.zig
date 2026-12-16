//! `transitive_set()` (definition.zig): how a definition is named, written, compared and used as a type, and each refusal, as Buck2's
//! tests of transitive sets have them (app/buck2_build_api_tests/src/interpreter/transitive_set.rs at the commit tset.zig names).

const std = @import("std");
const kit = @import("kit_test.zig");

test "definition: named by the first global it is assigned to, written as its name, unnamed without one" {
    try kit.expectOut(
        \\FooSet = transitive_set()
        \\FooSet2 = FooSet
        \\
    ,
        \\    QuxSet = transitive_set()
        \\
    , "[str(FooSet), str(FooSet2), repr(transitive_set()), FooSet.type, FooSet2.type, QuxSet.type, type(FooSet), dir(FooSet)]",
        \\["FooSet", "FooSet", "unnamed transitive set", "FooSet", "FooSet", "TransitiveSetDefinition", "TransitiveSetDefinition", ["type"]]
    );
}

test "definition: one name and file is one definition, equal and one key, through a load too; others are not equal" {
    try kit.expectOut(
        \\load("//pkg:sets.bzl", "FooSet", "by_set")
        \\LocalSet = FooSet
        \\BarSet = transitive_set()
        \\
    , "", "[by_set[FooSet], by_set[LocalSet], FooSet == LocalSet, FooSet == BarSet, BarSet == transitive_set(), FooSet == 1, {BarSet: 2}[BarSet], len({FooSet: 1, BarSet: 2, transitive_set(): 3, transitive_set(): 4})]",
        \\[1, 1, True, False, False, False, 2, 4]
    );
}

test "definition: a named definition is a type that a set of it matches; another set or value does not match" {
    try kit.expectOut(
        \\FooSet = transitive_set()
        \\BarSet = transitive_set()
        \\def wants_foo(s: FooSet):
        \\    return "foo"
        \\def wants_set(s: TransitiveSet):
        \\    return "set"
        \\def wants_str(s: str):
        \\    return "str"
        \\
    ,
        \\    s = ctx.actions.tset(FooSet)
        \\
    , "[wants_foo(s), wants_set(s), isinstance(s, FooSet), isinstance(ctx.actions.tset(BarSet), FooSet), isinstance(1, FooSet), isinstance(FooSet, TransitiveSetDefinition)]",
        \\["foo", "set", True, False, False, True]
    );
    try kit.expectFails(
        \\FooSet = transitive_set()
        \\def wants_str(s: str):
        \\    return "str"
        \\
    ,
        \\    wants_str(ctx.actions.tset(FooSet))
        \\
    , "Value `FooSet(0 children)` of type `TransitiveSet` does not match the type annotation `str` for argument `s`");
}

test "definition: projections of both kinds share one list, in the order given; a json projection of an arguments projection's name takes its place" {
    try kit.expectOut(
        \\def text(v):
        \\    return str(v)
        \\FooSet = transitive_set(args_projections = {"a": text, "b": text}, json_projections = {"j": text, "a": text})
        \\
    ,
        \\    s = ctx.actions.tset(FooSet, value = 1)
        \\
    , "[s.project_as_json(\"a\").projection_name, s.project_as_args(\"b\").projection_name, s.project_as_json(\"j\").projection_name]",
        \\["a", "b", "j"]
    );
}

test "definition: a parameter that is no dict of names to functions is refused with its type" {
    try kit.expectFails("", "    transitive_set(args_projections = 1)\n",
        "Type of parameter `args_projections` doesn't match, expected `None | dict[str, typing.Callable[[typing.Any], typing.Any]]`, actual `int (repr: 1)`");
    try kit.expectFails("", "    transitive_set(json_projections = {\"a\": 1})\n",
        "Type of parameter `json_projections` doesn't match, expected `None | dict[str, typing.Callable[[typing.Any], typing.Any]]`, actual `dict (repr: {\"a\": 1})`");
    try kit.expectFails("", "    transitive_set(reductions = {1: len})\n",
        "Type of parameter `reductions` doesn't match, expected `None | dict[str, typing.Callable[[list[typing.Any], typing.Any], typing.Any]]`, actual `dict (repr: {1: <built-in function len>})`");
    try kit.expectFails("", "    transitive_set(1)\n", "transitive_set: got 1 arguments, want at most 0");
}

test "definition: a function that cannot take the values it is given is refused, named by its parameter and entry" {
    const one = "Callable of type `function` does not match the expected signature `typing.Callable[[typing.Any], typing.Any]`";
    const two = "Callable of type `function` does not match the expected signature `typing.Callable[[list[typing.Any], typing.Any], typing.Any]`";
    try kit.expectFails("def bad(_value, _extra):\n    pass\n", "    transitive_set(args_projections = {\"foo\": bad})\n", "Invalid `args_projections` entry `foo`\n\nCaused by:\n    " ++ one);
    try kit.expectFails("def bad():\n    pass\n", "    transitive_set(json_projections = {\"foo\": bad})\n", "Invalid `json_projections` entry `foo`\n\nCaused by:\n    " ++ one);
    try kit.expectFails("def bad(_children):\n    pass\n", "    transitive_set(reductions = {\"foo\": bad})\n", "Invalid `reductions` entry `foo`\n\nCaused by:\n    " ++ two);
    try kit.expectFails("def bad(*, v):\n    pass\n", "    transitive_set(args_projections = {\"foo\": bad})\n", "Invalid `args_projections` entry `foo`\n\nCaused by:\n    " ++ one);
}

test "definition: a function with room for the values, by defaults, *args or a builtin, is taken" {
    try kit.expectOut(
        \\def extra(v, w = 2):
        \\    return str(v + w)
        \\def star(*xs):
        \\    return str(len(xs))
        \\def both(children, value, *rest, **named):
        \\    return len(children)
        \\FooSet = transitive_set(args_projections = {"e": extra, "s": star, "b": str}, reductions = {"n": both})
        \\
    ,
        \\    s = ctx.actions.tset(FooSet, value = 1)
        \\
    , "[get_args(s.project_as_args(p)) for p in [\"e\", \"s\", \"b\"]] + [s.reduce(\"n\")]",
        \\[["3"], ["1"], ["1"], 0]
    );
}

test "definition: transitive_set() outside a .bzl file is refused" {
    const fs = [_][2][]const u8{
        .{ "pkg/RULES", "X = transitive_set()\n" },
    };
    try kit.expectOutcome(&fs, "//pkg:t", "error: Error evaluating build file: `root//pkg/RULES`\nerror: `transitive_set()` can only be used in `bzl` files\n --> root//pkg/RULES:1:5\n  |\n1 | X = transitive_set()\n  |     ^^^^^^^^^^^^^^^^");
}

test "definition: made inside an implementation, with projections and reductions; None for a parameter is none given" {
    try kit.expectOut("load(\"//pkg:sets.bzl\", \"FooSet\")\n",
        \\    d = transitive_set(args_projections = {"a": str, "b": str}, json_projections = None, reductions = {"r": lambda c, v: 1, "s": lambda c, v: 2})
        \\
    , "[repr(d), d.type, d == d, transitive_set() == d, d == FooSet, hasattr(d, \"nope\")]",
        \\["unnamed transitive set", "TransitiveSetDefinition", True, False, False, False]
    );
}

test "definition: one name in two files is two definitions; an unnamed definition is no type" {
    try kit.expectOut(
        \\load("//pkg:sets.bzl", Other = "FooSet")
        \\FooSet = transitive_set()
        \\
    , "", "[Other == FooSet, FooSet == Other, str(Other) == str(FooSet)]",
        \\[False, False, True]
    );
    try kit.expectFails("", "    isinstance(1, transitive_set())\n", "Type `unnamed transitive set` is not a valid type annotation");
}
