//! The globals (functions.zig) and the values they make (value.zig): their types and texts, `+` on either side, each refusal of a wrong
//! argument, `select_map` and `select_test` on every shape, freezing, Buck2's own test of `select_map` and `select_test`, and the
//! prelude's `selects.bzl` over them.

const std = @import("std");
const kit = @import("kit_test.zig");
const eval = @import("starlark_eval");
const select = @import("select.zig");
const value = @import("value.zig");
const functions = @import("functions.zig");
const t = std.testing;

test "select makes a Select: true, equal only to itself, its repr Buck2's display of the dict it holds" {
    try kit.expectRuns(
        \\s = select({"//c:a": [1], "DEFAULT": "x"})
        \\assert_eq(type(s), "Select")
        \\assert_eq(type(select({})), "Select")
        \\assert_eq(repr(s), 'select({"//c:a": [1], "DEFAULT": "x"})')
        \\assert_eq(str(s), repr(s))
        \\assert_eq(repr(select({})), "select({})")
        \\assert_eq(bool(select({})), True)
        \\assert_eq(s == s, True)
        \\assert_eq(s == select({"//c:a": [1], "DEFAULT": "x"}), False)
        \\assert_eq(s != s, False)
    );
}

test "select holds the dict itself: a change to the dict before the module is frozen is seen through the select" {
    try kit.expectRuns(
        \\d = {"a": 1}
        \\s = select(d)
        \\d["b"] = 2
        \\assert_eq(repr(s), 'select({"a": 1, "b": 2})')
    );
}

test "a select that holds itself is written with the dict's cycle mark" {
    try kit.expectRuns(
        \\d = {}
        \\d["c"] = select(d)
        \\assert_eq(repr(d["c"]), 'select({"c": select({...})})')
    );
}

test "select_fail and select_incompatible hold their message: their type is Buck2's and their repr the message's" {
    try kit.expectRuns(
        \\f = select_fail('no "way"')
        \\assert_eq(type(f), "SelectFail")
        \\assert_eq(repr(f), '"no \\"way\\""')
        \\i = select_incompatible("never")
        \\assert_eq(type(i), "SelectIncompatible")
        \\assert_eq(str(i), '"never"')
        \\assert_eq(repr(select({"DEFAULT": f})), 'select({"DEFAULT": "no \\"way\\""})')
    );
}

test "concat of two selects with different keys, and of a select with a plain value on either side, writes each side as Buck2 does" {
    try kit.expectRuns(
        \\a = select({"//c:linux": ["-l"]})
        \\b = select({"//c:debug": ["-g"], "DEFAULT": []})
        \\assert_eq(type(a + b), "Select")
        \\assert_eq(repr(a + b), 'select({"//c:linux": ["-l"]}) + select({"//c:debug": ["-g"], "DEFAULT": []})')
        \\assert_eq(repr(["-W"] + a), '["-W"] + select({"//c:linux": ["-l"]})')
        \\assert_eq(repr(a + ["-W"]), 'select({"//c:linux": ["-l"]}) + ["-W"]')
        \\assert_eq(repr(["-W"] + a + b), '["-W"] + select({"//c:linux": ["-l"]}) + select({"//c:debug": ["-g"], "DEFAULT": []})')
        \\assert_eq(repr(["-W"] + (a + b)), '["-W"] + select({"//c:linux": ["-l"]}) + select({"//c:debug": ["-g"], "DEFAULT": []})')
        \\assert_eq(repr("x" + select({"c": "y"})), '"x" + select({"c": "y"})')
        \\assert_eq(repr({"k": 1} + select({"c": {}})), '{"k": 1} + select({"c": {}})')
        \\assert_eq(repr(1 + select({"c": 2})), '1 + select({"c": 2})')
        \\assert_eq(repr(select_fail("m") + select({})), '"m" + select({})')
    );
}

test "a list's += with a select on the right is the sum, and the list is left as it is" {
    try kit.expectRuns(
        \\x = ["a"]
        \\y = x
        \\x += select({"c": ["b"]})
        \\assert_eq(repr(x), '["a"] + select({"c": ["b"]})')
        \\assert_eq(y, ["a"])
        \\z = select({"c": ["b"]})
        \\z += ["d"]
        \\assert_eq(repr(z), 'select({"c": ["b"]}) + ["d"]')
    );
}

test "a select is not hashable, has no other operator, and the bitwise or of a dict and a select is refused (Buck2's test)" {
    try kit.expectError("{select({}): 1}", "Value of type `Select` is not hashable");
    try kit.expectError("{} | select({\"config/windows:x86_64\": {}})", "unknown binary op: dict | Select");
    try kit.expectError("select({}) - 1", "unknown binary op: Select - int");
    try kit.expectError("select({}) < select({})", "Select < Select not implemented");
}

test "each global refuses an argument of the wrong type with starlark-rust's words, and a missing or extra one with the evaluator's" {
    try kit.expectError("select([])", "Type of parameter `d` doesn't match, expected `dict[str, typing.Any]`, actual `list (repr: [])`");
    try kit.expectError("select({1: 2})", "Type of parameter `d` doesn't match, expected `dict[str, typing.Any]`, actual `dict (repr: {1: 2})`");
    try kit.expectError("select({\"a\": 1, 2: 3})", "Type of parameter `d` doesn't match, expected `dict[str, typing.Any]`, actual `dict (repr: {\"a\": 1, 2: 3})`");
    try kit.expectError("select(select({}))", "Type of parameter `d` doesn't match, expected `dict[str, typing.Any]`, actual `Select (repr: select({}))`");
    try kit.expectError("select()", "select: missing argument for d");
    try kit.expectError("select({}, \"no match\")", "select: got 2 arguments, want at most 1");
    try kit.expectError("select(d = {})", "select: unexpected keyword argument \"d\"");
    try kit.expectError("select_fail(1)", "Type of parameter `msg` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectError("select_incompatible(None)", "Type of parameter `msg` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try kit.expectError("select_fail()", "select_fail: missing argument for msg");
    try kit.expectError("select_incompatible(msg = \"m\")", "select_incompatible: unexpected keyword argument \"msg\"");
    try kit.expectError("select_map(select({}), str, recurse = 1)", "Type of parameter `recurse` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectError("select_map(select({}), str, True)", "select_map: got 3 arguments, want at most 2");
    try kit.expectError("select_map(select({}))", "select_map: missing argument for func");
    try kit.expectError("select_test(select({}), str, 1)", "select_test: got 3 arguments, want at most 2");
    try kit.expectError("select_test(select({}))", "select_test: missing argument for func");
    try kit.expectError("select_map(select({\"c\": 1}), 3)", "invalid call of non-function (int)");
}

test "select_map: a plain value is the function's, a sum maps both sides, a select keeps its keys; fail and incompatible are kept" {
    try kit.expectRuns(
        \\def inc(xs):
        \\    return [x + 1 for x in xs]
        \\assert_eq(select_map([1, 2], inc), [2, 3])
        \\m = select_map([1] + select({"c": [2], "DEFAULT": [3]}), inc)
        \\assert_eq(repr(m), '[2] + select({"c": [3], "DEFAULT": [4]})')
        \\f = select_fail("f")
        \\i = select_incompatible("i")
        \\m = select_map(select({"a": [1], "b": f, "c": i}), inc)
        \\assert_eq(repr(m), 'select({"a": [2], "b": "f", "c": "i"})')
        \\assert_eq(type(m), "Select")
        \\assert_eq(repr(select_map(select({"b": f, "c": i}), inc, recurse = True)), 'select({"b": "f", "c": "i"})')
        \\assert_eq(repr(select_map(select({}), inc)), "select({})")
    );
}

test "select_map and select_test leave a bare select_fail or select_incompatible alone, at the top level and as a sum operand" {
    try kit.expectRuns(
        \\def tag(v):
        \\    return "mapped"
        \\f = select_fail("x")
        \\i = select_incompatible("i")
        \\assert_eq(repr(select_map(f, tag)), '"x"')
        \\assert_eq(type(select_map(f, tag)), type(f))
        \\assert_eq(repr(select_map(i, tag)), '"i"')
        \\assert_eq(type(select_map(i, tag)), type(i))
        \\assert_eq(repr(select_map(select({"a": 1}) + select_fail("x"), tag)), 'select({"a": "mapped"}) + "x"')
        \\assert_eq(repr(select_map(select_fail("x") + select({"a": 1}), tag, recurse = True)), '"x" + select({"a": "mapped"})')
        \\assert_eq(select_test(f, lambda v: True), False)
        \\assert_eq(select_test(i, lambda v: True), False)
        \\assert_eq(select_test(select({"a": 1}) + select_fail("x"), lambda v: v != 1), False)
        \\assert_eq(select_test(select({"a": 1}) + select_fail("x"), lambda v: v == 1), True)
        \\assert_eq(select_test(select_incompatible("i") + select({"a": 1}), lambda v: v == 1), True)
    );
}

test "select_map without recurse gives a nested select to the function; with recurse it maps the values inside it" {
    try kit.expectRuns(
        \\def show(v):
        \\    return type(v)
        \\s = select({"a": select({"b": 1}), "c": 2})
        \\assert_eq(repr(select_map(s, show)), 'select({"a": "Select", "c": "int"})')
        \\assert_eq(repr(select_map(s, show, recurse = False)), 'select({"a": "Select", "c": "int"})')
        \\assert_eq(repr(select_map(s, show, recurse = True)), 'select({"a": select({"b": "int"}), "c": "int"})')
        \\assert_eq(repr(select_map(s + [1], show, recurse = True)), 'select({"a": select({"b": "int"}), "c": "int"}) + "list"')
        \\def deeper(v):
        \\    return select({"d": v})
        \\assert_eq(repr(select_map(2, deeper)), 'select({"d": 2})')
    );
}

test "select_test: true when the function is true of any value, the first true one ending it; fail and incompatible are not tested" {
    try kit.expectRuns(
        \\def long(a):
        \\    return len(a) > 1
        \\assert_eq(select_test([1] + select({"c": [1]}), long), False)
        \\assert_eq(select_test([1, 2] + select({"c": [1]}), long), True)
        \\assert_eq(select_test([1] + select({"c": [1, 2]}), long), True)
        \\assert_eq(select_test(select({"c": select_fail("")}), lambda a: True), False)
        \\assert_eq(select_test(select({"c": select_incompatible("")}), lambda a: True), False)
        \\assert_eq(select_test(select({}), lambda a: True), False)
        \\assert_eq(select_test([1, 2], long), True)
        \\seen = []
        \\def note(v):
        \\    seen.append(v)
        \\    return v == 2
        \\assert_eq(select_test(select({"a": 1, "b": 2, "c": 3}), note), True)
        \\assert_eq(seen, [1, 2])
        \\assert_eq(select_test(2 + select({"a": 4}), note), True)
        \\assert_eq(seen, [1, 2, 2])
        \\assert_eq(select_test(1 + select({"a": 2}), note), True)
        \\assert_eq(seen, [1, 2, 2, 1, 2])
        \\assert_eq(select_test(select({"a": select({"b": 2})}), lambda v: type(v) == "Select"), True)
    );
}

test "select_test refuses a function that does not give a bool" {
    try kit.expectError("select_test(select({\"c\": 1}), lambda a: 1)", "Expected testing function to have a boolean return type");
    try kit.expectError("select_test(\"x\", lambda a: None)", "Expected testing function to have a boolean return type");
}

test "the dict of a select cannot change while select_map or select_test reads it" {
    try kit.expectError(
        \\d = {"c": 1}
        \\select_map(select(d), lambda v: d.update({"e": 2}))
    , "cannot insert into hash table during iteration");
    try kit.expectError(
        \\d = {"c": 1}
        \\def grow(v):
        \\    d["e"] = 2
        \\    return False
        \\select_test(select(d), grow)
    , "cannot insert into hash table during iteration");
    try kit.expectRuns(
        \\d = {"c": 1}
        \\s = select(d)
        \\select_test(s, lambda v: False)
        \\d["e"] = 2
        \\assert_eq(repr(s), 'select({"c": 1, "e": 2})')
    );
}

test "a select nested in itself is mapped with recurse only as deep as calls may nest; select_test does not enter it" {
    try kit.expectError(
        \\d = {}
        \\d["c"] = select(d)
        \\select_map(d["c"], str, recurse = True)
    , "Starlark call stack overflow");
    try kit.expectRuns(
        \\d = {}
        \\d["c"] = select(d)
        \\assert_eq(select_test(d["c"], lambda v: type(v) == "Select"), True)
        \\assert_eq(repr(select_map(d["c"], type)), 'select({"c": "Select"})')
    );
}

/// A Starlark function `chain(n)`: `select({":c": [0]})` with `[0]`, `[1]`, ... `[n - 1]` added after it, a sum nesting `n` sums.
pub const chain =
    \\def chain(n):
    \\    x = select({":c": [0]})
    \\    for i in range(n):
    \\        x += [i]
    \\    return x
    \\
;

test "a sum may nest 1000 sums, written, mapped and tested whole; + and select_map refuse one more" {
    try kit.expectOnce(chain ++
        \\s = chain(1000)
        \\r = repr(s)
        \\assert_eq(r.count(" + "), 1000)
        \\assert_eq(r.endswith(" + [998] + [999]"), True)
        \\assert_eq(repr(select_map(s, lambda v: v)) == r, True)
        \\assert_eq(select_test(s, lambda v: v == [999]), True)
        \\assert_eq(select_test(s, lambda v: False), False)
        \\assert_eq(repr([5] + select({}) + [6]), "[5] + select({}) + [6]")
    , null);
    const refused = "select(): more than 1000 additions nested in one value";
    try kit.expectOnce(chain ++ "chain(1000) + [1]", refused);
    try kit.expectOnce(chain ++ "[1] + chain(1000)", refused);
    try kit.expectOnce(chain ++ "chain(1001)", refused);
    try kit.expectOnce(chain ++ "select_map(select({}) + [1], lambda v: chain(1000) if type(v) == \"list\" else v)", refused);
}

test "freezing a module freezes the dict of each select it holds, and both sides of a sum" {
    try kit.expectErrorWith(
        \\load("//lib:lib.bzl", "s")
        \\select_map(s, lambda v: v.append(2))
    , "s = select({\"c\": [1]})", "cannot append to frozen list");
    try kit.expectErrorWith(
        \\load("//lib:lib.bzl", "t")
        \\select_map(t, lambda v: v.append(3))
    , "t = [1] + select({\"c\": [2]})", "cannot append to frozen list");
    try kit.expectErrorWith(
        \\load("//lib:lib.bzl", "t")
        \\select_map(t, lambda v: v.append(3) if len(v) == 2 else None)
    , "t = select({\"c\": [2]}) + [1, 2]", "cannot append to frozen list");
    try kit.expectRunsWith(
        \\load("//lib:lib.bzl", "t")
        \\assert_eq(repr(select_map(t, lambda v: v + [0], recurse = True)), '[1, 0] + select({"c": [2, 0]})')
    , "t = [1] + select({\"c\": [2]})");
    // Each step adds the sum to itself: 60 sums, each holding the one before on both sides; each is frozen once, not 2^60 times.
    try kit.expectRunsWith(
        \\load("//lib:lib.bzl", "s")
        \\assert_eq(type(s), "Select")
        \\assert_eq(select_test(s, lambda v: True), True)
    ,
        \\def _double(n):
        \\    s = select({"c": [1]})
        \\    for _ in range(n):
        \\        s = s + s
        \\    return s
        \\s = _double(60)
    );
}

// Buck2's own test of `select_map` and `select_test` (app/buck2_interpreter_for_build_tests/src/select.rs, `test_select_funcs`, at the
// commit select.zig names), the program as written there, then the call of `test()` its tester makes.
test "Buck2's test_select_funcs runs as it does in Buck2" {
    try kit.expectRuns(
        \\def _map_func(value):
        \\    if type(value) == type(""):
        \\        if "TEST" in value:
        \\            return value.replace("TEST", "replaced")
        \\    elif type(value) == type([]):
        \\        return [v for v in value if v != "INVALID"]
        \\    elif type(value) == type({}):
        \\        return {k: v for k, v in value.items() if "win" in v}
        \\    return value
        \\
        \\def _test_func(value):
        \\    if type(value) == type(select({})):
        \\        return False
        \\    return "TEST" in value
        \\
        \\def _assert_eq(expected, actual):
        \\    if type(expected) == type(select({"DEFAULT": []})):
        \\        result = __internal__.select_equal(expected, actual)
        \\    else:
        \\        result = expected == actual
        \\
        \\    if not result:
        \\        fail("expected %s but got %s" % (expected, actual))
        \\
        \\def _test_single_config_str():
        \\    str_select = select({"config/windows:x86_64": "flag_TEST"})
        \\
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": "flag_replaced"}),
        \\        select_map(str_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": "flag_replaced"}),
        \\        select_map(str_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(True, select_test(str_select, _test_func))
        \\
        \\def _test_single_config_list():
        \\    list_select = select({"config/windows:x86_64": ["flag", "INVALID"]})
        \\
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": ["flag"]}),
        \\        select_map(list_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": ["flag"]}),
        \\        select_map(list_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(False, select_test(list_select, _test_func))
        \\
        \\def _test_single_config_dict():
        \\    dict_select = select({
        \\        "config/windows:x86_64": {"test.h": "windows/test.h", "test_apple.h": "apple/test.h"},
        \\    })
        \\
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": {"test.h": "windows/test.h"}}),
        \\        select_map(dict_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        select({"config/windows:x86_64": {"test.h": "windows/test.h"}}),
        \\        select_map(dict_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(False, select_test(dict_select, _test_func))
        \\
        \\def _test_multi_config():
        \\    multi_select = select({
        \\        "DEFAULT": ["-DBASE", "TEST"],
        \\        "config//android:base": ["-DANDROID"],
        \\        "config//iphoneos:base": ["INVALID", "-DIPHONE"],
        \\        "config//windows:base": ["TEST"],
        \\    })
        \\
        \\    _assert_eq(
        \\        select({
        \\            "DEFAULT": ["-DBASE", "TEST"],
        \\            "config//android:base": ["-DANDROID"],
        \\            "config//iphoneos:base": ["-DIPHONE"],
        \\            "config//windows:base": ["TEST"],
        \\        }),
        \\        select_map(multi_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        select({
        \\            "DEFAULT": ["-DBASE", "TEST"],
        \\            "config//android:base": ["-DANDROID"],
        \\            "config//iphoneos:base": ["-DIPHONE"],
        \\            "config//windows:base": ["TEST"],
        \\        }),
        \\        select_map(multi_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(True, select_test(multi_select, _test_func))
        \\
        \\def _test_concatenated_native():
        \\    expr_select = ["INVALID"] + ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS"]})
        \\
        \\    _assert_eq(
        \\        [] + ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS"]}),
        \\        select_map(expr_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        [] + ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS"]}),
        \\        select_map(expr_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(True, select_test(expr_select, _test_func))
        \\
        \\def _test_concatenated_nested():
        \\    expr_select = ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS", "INVALID"]})
        \\
        \\    _assert_eq(
        \\        ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS"]}),
        \\        select_map(expr_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        ["TEST"] + select({"config/windows:x86_64": ["-DWINDOWS"]}),
        \\        select_map(expr_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(True, select_test(expr_select, _test_func))
        \\
        \\
        \\def _test_nested_selects():
        \\    nested_select = select({
        \\        "DEFAULT": select({"a": ["-DBASEA", "interior_TEST"],
        \\        "b": ["-DBASEB", "INVALID"],
        \\        "c": "interior_TEST",
        \\        }),
        \\        "config//android:base": ["-DANDROID",],
        \\        "config//iphoneos:base": ["INVALID", "-DIPHONE"],
        \\        "config//windows:base": "exterior_TEST",
        \\    })
        \\
        \\    _assert_eq(
        \\        select({
        \\        "DEFAULT": select({"a": ["-DBASEA", "interior_TEST"],
        \\        "b": ["-DBASEB", "INVALID"],
        \\        "c": "interior_TEST",
        \\        }),
        \\            "config//android:base": ["-DANDROID"],
        \\            "config//iphoneos:base": ["-DIPHONE"],
        \\            "config//windows:base": "exterior_replaced",
        \\        }),
        \\        select_map(nested_select, _map_func, recurse=False),
        \\    )
        \\    _assert_eq(
        \\        select({
        \\        "DEFAULT": select({"a": ["-DBASEA", "interior_TEST"],
        \\        "b": ["-DBASEB"],
        \\        "c": "interior_replaced",
        \\        }),
        \\            "config//android:base": ["-DANDROID"],
        \\            "config//iphoneos:base": ["-DIPHONE"],
        \\            "config//windows:base": "exterior_replaced",
        \\        }),
        \\        select_map(nested_select, _map_func, recurse=True),
        \\    )
        \\    _assert_eq(True, select_test(nested_select, _test_func))
        \\
        \\
        \\def test():
        \\    _test_single_config_str()
        \\    _test_single_config_list()
        \\    _test_single_config_dict()
        \\    _test_multi_config()
        \\    _test_concatenated_native()
        \\    _test_concatenated_nested()
        \\    _test_nested_selects()
        \\
        \\test()
    );
}

// The prelude's selects.bzl (prelude/utils/selects.bzl at the commit select.zig names) needs no global of its own: its functions are
// Starlark over `select_map`, `partial` and `type`. They are written here as there, `is_select` as type_defs.bzl writes it.
const selects_bzl =
    \\_SELECT_TYPE = type(select({}))
    \\
    \\def is_select(thing):
    \\    return type(thing) == _SELECT_TYPE
    \\
    \\def _apply(obj, function):
    \\    return select_map(obj, function, recurse = True)
    \\
    \\def _tie_n_impl_inner(objs, pvals, val):
    \\    return _tie_n_impl(objs[1:], pvals + [val])
    \\
    \\def _tie_n_impl(objs, pvals):
    \\    if not objs:
    \\        return tuple(pvals)
    \\
    \\    return select_map(
    \\        objs[0],
    \\        partial(_tie_n_impl_inner, objs, pvals),
    \\        recurse = True,
    \\    )
    \\
    \\def _tie_n(*objs):
    \\    return _tie_n_impl(objs, [])
    \\
    \\def _apply_n_inner(func, vals):
    \\    return func(*vals)
    \\
    \\def _apply_n(objs, func):
    \\    return select_map(
    \\        _tie_n(*objs),
    \\        partial(_apply_n_inner, func),
    \\        recurse = True,
    \\    )
    \\
    \\selects = struct(
    \\    apply = _apply,
    \\    apply_n = _apply_n,
    \\    is_select = is_select,
    \\    tie_n = _tie_n,
    \\)
    \\
;

test "the prelude's selects.apply, selects.tie_n, selects.apply_n and selects.is_select run over select_map" {
    try kit.expectRunsWith(
        \\load("//lib:lib.bzl", "selects")
        \\a = select({"x": 1, "DEFAULT": select({"y": 2})})
        \\assert_eq(selects.is_select(a), True)
        \\assert_eq(selects.is_select([1]), False)
        \\assert_eq(repr(selects.apply(a, lambda v: v * 10)), 'select({"x": 10, "DEFAULT": select({"y": 20})})')
        \\assert_eq(repr(selects.tie_n(a, "k")), 'select({"x": (1, "k"), "DEFAULT": select({"y": (2, "k")})})')
        \\b = select({"p": "u", "q": "v"})
        \\assert_eq(repr(selects.tie_n(1, b)), 'select({"p": (1, "u"), "q": (1, "v")})')
        \\assert_eq(repr(selects.tie_n(a, b)), 'select({"x": select({"p": (1, "u"), "q": (1, "v")}), "DEFAULT": select({"y": select({"p": (2, "u"), "q": (2, "v")})})})')
        \\assert_eq(repr(selects.apply_n([a, b], lambda n, s: s * n)), 'select({"x": select({"p": "u", "q": "v"}), "DEFAULT": select({"y": select({"p": "uu", "q": "vv"})})})')
        \\assert_eq(selects.tie_n(), ())
        \\assert_eq(selects.apply_n([3, 4], lambda m, n: m + n), 7)
    , selects_bzl);
}

test "the module's globals are predeclared sorted, and a refused allocation stops it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const p = try select.predeclared(arena.allocator());
    const want = [_][]const u8{ "select", "select_fail", "select_incompatible", "select_map", "select_test" };
    try t.expectEqual(want.len, p.names.len);
    for (want, p.names, p.values) |w, n, v| {
        try t.expectEqualStrings(w, n);
        try t.expectEqualStrings(w, v.builtin.name);
    }
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, select.predeclared(failing.allocator()));
}

test "the repr of a select and of a sum stops with the writer's error when it runs out of room" {
    var d: eval.value.Dict = .{};
    const primary: value.Selector = .{ .primary = &d };
    const sum: value.Selector = .{ .sum = .{ .left = primary.toValue(), .right = .none, .depth = 1 } };
    var buf: [64]u8 = undefined;
    const selectors = [_]value.Selector{ primary, sum };
    for (&selectors, [_][]const u8{ "select({})", "select({}) + None" }) |*s, want| {
        var whole: std.Io.Writer = .fixed(&buf);
        try eval.value.writeRepr(&whole, s.toValue(), 0);
        try t.expectEqualStrings(want, whole.buffered());
        for (0..want.len) |room| {
            var w: std.Io.Writer = .fixed(buf[0..room]);
            try t.expectError(error.WriteFailed, eval.value.writeRepr(&w, s.toValue(), 0));
        }
    }
}
