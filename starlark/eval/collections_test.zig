//! The methods of lists, dicts and sets (list_methods.zig, dict_methods.zig, set_methods.zig) and the operators of dicts and sets: what
//! each does, the order it keeps, and the errors of a wrong call, of a frozen collection and of a collection being iterated.

const kit = @import("testkit.zig");

const lib_src =
    \\items = [1, 2]
    \\table = {"a": 1, "b": 2}
    \\full = set([1, 2])
    \\empty = set()
;

/// `call` run after loading the frozen values of lib.star (`items`, `table`, `full`, `empty`), failing with `message`.
fn failsFrozen(comptime call: []const u8, comptime message: []const u8) !void {
    try kit.expectErrorWith(
        "load('lib.star', 'items', 'table', 'full', 'empty')\n" ++ call,
        message,
        .{ .modules = &.{.{ "lib.star", lib_src }} },
    );
}

fn runsFrozen(comptime src: []const u8) !void {
    try kit.expectRunsWith(
        "load('lib.star', 'items', 'table', 'full', 'empty')\n" ++ src,
        .{ .modules = &.{.{ "lib.star", lib_src }} },
    );
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Lists.

test "list.append, clear and extend change the list in place and give None" {
    try kit.expectRuns(
        \\x = [1]
        \\assert_eq(x.append(2), None)
        \\assert_eq(x, [1, 2])
        \\assert_eq(x.extend((3, 4)), None)
        \\x.extend({5: 0})
        \\x.extend(range(6, 8))
        \\assert_eq(x, [1, 2, 3, 4, 5, 6, 7])
        \\x.extend(x)
        \\assert_eq(x, [1, 2, 3, 4, 5, 6, 7, 1, 2, 3, 4, 5, 6, 7])
        \\assert_eq(x.clear(), None)
        \\assert_eq(x, [])
    );
}

test "list methods refuse the wrong number of arguments, keywords and non-iterables" {
    try kit.expectError("[].append()", "append: missing argument for el");
    try kit.expectError("[].append(1, 2)", "append: got 2 arguments, want at most 1");
    try kit.expectError("[].append(el = 1)", "append: unexpected keyword argument \"el\"");
    try kit.expectError("[].clear(1)", "clear: got 1 arguments, want at most 0");
    try kit.expectError("[].extend(1)", "extend: got int, want iterable");
    try kit.expectError("[].extend()", "extend: missing argument for other");
    try kit.expectError("[].remove()", "remove: missing argument for needle");
    try kit.expectError("[].pop(1, 2)", "pop: got 2 arguments, want at most 1");
}

test "list.index finds the first equal item in start..end, counting a negative bound from the end and clamping both" {
    try kit.expectRuns(
        \\x = ["b", "a", "n", "a", "n", "a"]
        \\assert_eq(x.index("a"), 1)
        \\assert_eq(x.index("a", 2), 3)
        \\assert_eq(x.index("a", -2), 5)
        \\assert_eq(x.index("a", None, 2), 1)
        \\assert_eq(x.index("a", -100, 100), 1)
        \\assert_eq(x.index("n", 0, -2), 2)
        \\assert_eq([1.0].index(1), 0)
    );
}

test "list.index fails for an item that is not in the range, and for a bound that is not an int" {
    try kit.expectError("[3, 1].index(2)", "Element '2' not found in '[3, 1]'");
    try kit.expectError("[1, \"a\"].index(\"b\")", "Element 'b' not found in '[1, \"a\"]'");
    try kit.expectError("[1, 2].index(1, 1)", "Element '1' not found in '[1, 2]'");
    try kit.expectError("[1, 2].index(1, 2, 1)", "Element '1' not found in '[1, 2]'");
    try kit.expectError("[1].index(1, \"a\")", "index: for parameter start: got string, want int or NoneType");
    try kit.expectError("[1].index(1, 0, 1.5)", "index: for parameter end: got float, want int or NoneType");
    try kit.expectError("[1].index(1, 1099511627776)", "Integer value is too big to fit in i32: 1099511627776");
    try kit.expectError("[1].index(1, 100000000000000000000)", "Integer value is too big to fit in i32: 100000000000000000000");
    try kit.expectError("[].index()", "index: missing argument for needle");
}

test "list.insert puts the item before the index, counting a negative index from the end and clamping it" {
    try kit.expectRuns(
        \\x = ["b", "c", "e"]
        \\assert_eq(x.insert(0, "a"), None)
        \\x.insert(-1, "d")
        \\assert_eq(x, ["a", "b", "c", "d", "e"])
        \\x.insert(100, "z")
        \\x.insert(-100, "0")
        \\assert_eq(x, ["0", "a", "b", "c", "d", "e", "z"])
    );
    try kit.expectError("[].insert(\"a\", 1)", "insert: for parameter index: got string, want int");
    try kit.expectError("[].insert(1)", "insert: missing argument for el");
}

test "list.pop removes the last item or the one at a non-negative index inside the list" {
    try kit.expectRuns(
        \\x = [1, 2, 3, 4]
        \\assert_eq(x.pop(), 4)
        \\assert_eq(x.pop(0), 1)
        \\assert_eq(x, [2, 3])
        \\assert_eq(x.pop(1), 3)
    );
    try kit.expectError("[].pop()", "Index `-1` is out of bound");
    try kit.expectError("[1].pop(1)", "Index `1` is out of bound");
    try kit.expectError("[1].pop(-1)", "Index `-1` is out of bound");
    try kit.expectError("[1].pop(\"a\")", "pop: for parameter index: got string, want int");
    try kit.expectError("[1].pop(None)", "pop: for parameter index: got NoneType, want int");
}

test "list.remove removes the first equal item and fails when there is none" {
    try kit.expectRuns(
        \\x = [1, 2, 3, 2]
        \\assert_eq(x.remove(2), None)
        \\assert_eq(x, [1, 3, 2])
        \\x.remove(2)
        \\assert_eq(x, [1, 3])
    );
    try kit.expectError("[1].remove(2)", "Element '2' not found in list '[1]'");
    try kit.expectError("[\"a\"].remove(\"b\")", "Element 'b' not found in list '[\"a\"]'");
}

test "list.index and list.remove fail when comparing the needle with an item fails" {
    try kit.expectError("x = []\nx.append(x)\n[x].index(x)", "comparison exceeded maximum recursion depth");
    try kit.expectError("x = []\nx.append(x)\n[x].remove(x)", "comparison exceeded maximum recursion depth");
}

test "dict.update into an empty dict, from a dict and from names" {
    try kit.expectRuns(
        \\e = {}
        \\e.update({"a": 1})
        \\assert_eq(e, {"a": 1})
        \\f = {}
        \\f.update(a = 1)
        \\assert_eq(f, {"a": 1})
    );
}

test "a frozen list refuses every method that changes it" {
    try failsFrozen("items.append(3)", "cannot append to frozen list");
    try failsFrozen("items.clear()", "cannot clear frozen list");
    try failsFrozen("items.extend([3])", "cannot extend frozen list");
    try failsFrozen("items.insert(0, 3)", "cannot insert into frozen list");
    try failsFrozen("items.pop()", "cannot pop from frozen list");
    try failsFrozen("items.remove(1)", "cannot remove from frozen list");
    try runsFrozen("assert_eq(items.index(2), 1)");
}

test "a list being iterated refuses every method that changes it" {
    try kit.expectError(
        \\def f():
        \\    x = [1, 2]
        \\    for _ in x:
        \\        x.append(3)
        \\f()
    , "cannot append to list during iteration");
    try kit.expectError(
        \\def f():
        \\    x = [1, 2]
        \\    for _ in x:
        \\        x.pop()
        \\f()
    , "cannot pop from list during iteration");
    try kit.expectError(
        \\def f():
        \\    x = [1, 2]
        \\    for _ in x:
        \\        x.insert(0, 3)
        \\f()
    , "cannot insert into list during iteration");
    try kit.expectError(
        \\def f():
        \\    x = [1, 2]
        \\    for _ in x:
        \\        x.remove(1)
        \\f()
    , "cannot remove from list during iteration");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Dicts.

test "dict.get gives the value of a key, else the default or None" {
    try kit.expectRuns(
        \\x = {"a": 1}
        \\assert_eq(x.get("a"), 1)
        \\assert_eq(x.get("b"), None)
        \\assert_eq(x.get("a", 2), 1)
        \\assert_eq(x.get("b", 2), 2)
        \\assert_eq(x.get(1.0, 3), 3)
    );
    try kit.expectError("{}.get([])", "unhashable type: list");
    try kit.expectError("{}.get()", "get: missing argument for key");
    try kit.expectError("{}.get(key = 1)", "get: unexpected keyword arguments");
    try kit.expectError("{}.get(1, default = 2)", "get: unexpected keyword arguments");
    try kit.expectError("{}.get(1, 2, 3)", "get: got 3 arguments, want at most 2");
}

test "dict.keys, values and items are new lists in insertion order" {
    try kit.expectRuns(
        \\x = {"b": 1, "a": 2}
        \\assert_eq(x.keys(), ["b", "a"])
        \\assert_eq(x.values(), [1, 2])
        \\assert_eq(x.items(), [("b", 1), ("a", 2)])
        \\x.keys().append(3)
        \\assert_eq(x.keys(), ["b", "a"])
        \\assert_eq({}.items(), [])
    );
    try kit.expectError("{}.keys(1)", "keys: got 1 arguments, want at most 0");
    try kit.expectError("{}.values(1)", "values: got 1 arguments, want at most 0");
    try kit.expectError("{}.items(1)", "items: got 1 arguments, want at most 0");
}

test "dict.pop removes a key and gives its value, the default, or fails" {
    try kit.expectRuns(
        \\x = {"a": 1, "b": 2}
        \\assert_eq(x.pop("a"), 1)
        \\assert_eq(str(x), '{"b": 2}')
        \\assert_eq(x.pop("c", 3), 3)
        \\assert_eq(x.pop("c", None), None)
        \\assert_eq(x.pop("c", default = 4), 4)
        \\assert_eq(x.pop("b"), 2)
        \\assert_eq(len(x), 0)
    );
    try kit.expectError("{\"a\": 1}.pop(\"c\")", "pop: missing key");
    try kit.expectError("{}.pop([])", "unhashable type: list");
    try kit.expectError("{}.pop(key = 1)", "pop: unexpected keyword argument \"key\"");
    try kit.expectError("{}.pop()", "pop: missing argument for key");
}

test "dict.pop keeps the order of the keys that stay" {
    try kit.expectRuns(
        \\x = {"one": 1, "two": 2, "three": 3}
        \\x.pop("two")
        \\assert_eq(x.keys(), ["one", "three"])
        \\x["two"] = 2
        \\assert_eq(x.keys(), ["one", "three", "two"])
    );
}

test "dict.popitem removes the first entry as a pair, and fails on an empty dict" {
    try kit.expectRuns(
        \\x = {"a": 1, "b": 2}
        \\assert_eq([x.popitem(), x.popitem()], [("a", 1), ("b", 2)])
        \\assert_eq(len(x), 0)
    );
    try kit.expectError("{}.popitem()", "popitem: empty dict");
    try kit.expectError("{}.popitem(1)", "popitem: got 1 arguments, want at most 0");
}

test "dict.setdefault gives the value of a key, first adding it with the default (None) when the dict lacks it" {
    try kit.expectRuns(
        \\x = {"a": 1}
        \\assert_eq(x.setdefault("a"), 1)
        \\assert_eq(x.setdefault("a", 5), 1)
        \\assert_eq(x.setdefault("b"), None)
        \\assert_eq(x.setdefault("c", 2), 2)
        \\assert_eq(x.setdefault("c", 3), 2)
        \\assert_eq(x, {"a": 1, "b": None, "c": 2})
        \\assert_eq(x.keys(), ["a", "b", "c"])
    );
    try kit.expectError("{}.setdefault([])", "unhashable type: list");
    try kit.expectError("{}.setdefault()", "setdefault: missing argument for key");
}

test "dict.update takes a dict, pairs and named arguments, later ones winning, new keys going last" {
    try kit.expectRuns(
        \\x = {"a": 1}
        \\assert_eq(x.update(a = 2, b = 3), None)
        \\assert_eq(x, {"a": 2, "b": 3})
        \\x.update([("b", 4), ["c", 5]])
        \\assert_eq(x, {"a": 2, "b": 4, "c": 5})
        \\x.update({"c": 6, "d": 7})
        \\assert_eq(x, {"a": 2, "b": 4, "c": 6, "d": 7})
        \\x.update({"a": 0}, d = 8)
        \\assert_eq(x.items(), [("a", 0), ("b", 4), ("c", 6), ("d", 8)])
        \\x.update(x)
        \\x.update()
        \\x.update(())
        \\assert_eq(len(x), 4)
        \\y = {}
        \\y.update(x.items())
        \\assert_eq(y, x)
    );
}

test "dict.update fails for an argument that is not a dict or pairs" {
    try kit.expectError("{}.update(None)", "update: got NoneType, want iterable");
    try kit.expectError("{}.update([1])", "update: got int, want iterable");
    try kit.expectError("{}.update([[1, 2, 3]])", "dict.update expect a list of pairs or a dictionary as first argument, got a list of non-pairs.");
    try kit.expectError("{}.update([(1,)])", "dict.update expect a list of pairs or a dictionary as first argument, got a list of non-pairs.");
    try kit.expectError("{}.update([([], 1)])", "unhashable type: list");
    try kit.expectError("{}.update({}, {})", "update: got 2 arguments, want at most 1");
    try kit.expectError("d = {\"a\": 1, \"b\": 2}\nd.update([d])", "This operation mutates an iterable for an iterator while iterating.");
    try kit.expectError("d = {\"a\": 1}\nd.update([(\"k\", \"v\"), d])", "This operation mutates an iterable for an iterator while iterating.");
    try kit.expectRuns("d = {1: 2}\ne = {3: 4, 5: 6}\nd.update([e])\nassert_eq(d, {1: 2, 3: 5})");
}

test "dict.clear empties the dict" {
    try kit.expectRuns(
        \\x = {"a": 1}
        \\assert_eq(x.clear(), None)
        \\assert_eq(x, {})
        \\x["b"] = 2
        \\assert_eq(x, {"b": 2})
    );
    try kit.expectError("{}.clear(1)", "clear: got 1 arguments, want at most 0");
}

test "a dict | a dict is a new dict whose right operand wins, and |= does the same to its variable" {
    try kit.expectRuns(
        \\a = {"a": 1, "b": 2}
        \\b = {"b": 3, "c": 4}
        \\c = a | b
        \\assert_eq(c.items(), [("a", 1), ("b", 3), ("c", 4)])
        \\assert_eq(a, {"a": 1, "b": 2})
        \\assert_eq(b, {"b": 3, "c": 4})
        \\assert_eq({} | {}, {})
        \\def f():
        \\    x = {"k": 1}
        \\    x |= {"k": 2, "m": 3}
        \\    return x
        \\assert_eq(f().items(), [("k", 2), ("m", 3)])
    );
    try kit.expectError("{} | 1", "unknown binary op: dict | int");
    try kit.expectError("{} | []", "unknown binary op: dict | list");
    try kit.expectError("{} + {}", "unknown binary op: dict + dict");
}

test "a dict being iterated refuses every method that changes it, but not one that changes nothing" {
    try kit.expectError(
        \\def f():
        \\    x = {1: 1, 2: 1}
        \\    for k in x:
        \\        x.pop(k)
        \\f()
    , "cannot delete from hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = {1: 1}
        \\    for k in x:
        \\        x.popitem()
        \\f()
    , "cannot delete from hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = {1: 1}
        \\    for k in x:
        \\        x.clear()
        \\f()
    , "cannot clear hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = {1: 1}
        \\    for k in x:
        \\        x.update(a = 1)
        \\f()
    , "cannot insert into hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = {1: 1}
        \\    for k in x:
        \\        x.setdefault(2, 2)
        \\f()
    , "cannot insert into hash table during iteration");
    try kit.expectRuns(
        \\def f():
        \\    x = {1: 1}
        \\    for k in x:
        \\        x.setdefault(1, 2)
        \\        x.get(1)
        \\f()
    );
}

test "a frozen dict refuses every method that changes it, and setdefault of a key it has" {
    try failsFrozen("table.clear()", "cannot clear frozen hash table");
    try failsFrozen("table.pop('a')", "cannot delete from frozen hash table");
    try failsFrozen("table.popitem()", "cannot delete from frozen hash table");
    try failsFrozen("table.update({'a': 8})", "cannot insert into frozen hash table");
    try failsFrozen("table.update()", "cannot insert into frozen hash table");
    try failsFrozen("table.setdefault('d', 1)", "cannot insert into frozen hash table");
    try runsFrozen(
        \\assert_eq(table.setdefault("a", 5), 1)
        \\assert_eq(table.get("b"), 2)
        \\assert_eq(table.keys(), ["a", "b"])
        \\assert_eq((table | {"c": 3}).keys(), ["a", "b", "c"])
    );
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Sets.

test "set.add appends an element the set lacks, and does nothing for one it has" {
    try kit.expectRuns(
        \\x = set([1, 2])
        \\assert_eq(x.add(3), None)
        \\x.add(1)
        \\x.add(1.0)
        \\assert_eq(list(x), [1, 2, 3])
    );
    try kit.expectError("set().add([])", "unhashable type: list");
    try kit.expectError("set().add()", "add: missing argument for value");
    try kit.expectError("set().add(1, 2)", "add: got 2 arguments, want at most 1");
}

test "set.remove, discard and pop take elements out, in the order the others keep" {
    try kit.expectRuns(
        \\x = set([1, 2, 3, 4])
        \\assert_eq(x.remove(2), None)
        \\assert_eq(list(x), [1, 3, 4])
        \\assert_eq(x.discard(3), None)
        \\assert_eq(x.discard(3), None)
        \\assert_eq(list(x), [1, 4])
        \\x.add(2)
        \\assert_eq(x.pop(), 2)
        \\assert_eq(x.pop(), 4)
        \\assert_eq(x.pop(), 1)
        \\assert_eq(len(x), 0)
    );
    try kit.expectError("set().remove(1)", "remove: missing key");
    try kit.expectError("set().remove([])", "unhashable type: list");
    try kit.expectError("set().discard([])", "unhashable type: list");
    try kit.expectError("set().pop()", "pop from an empty set");
    try kit.expectError("set().pop(1)", "pop: got 1 arguments, want at most 0");
}

test "set.clear empties the set" {
    try kit.expectRuns(
        \\x = set([1, 2])
        \\assert_eq(x.clear(), None)
        \\assert_eq(len(x), 0)
        \\assert_eq(x.clear(), None)
    );
    try kit.expectError("set().clear(1)", "clear: got 1 arguments, want at most 0");
}

test "set.update adds the elements of an iterable, and updating a set with itself changes nothing" {
    try kit.expectRuns(
        \\x = set([1])
        \\assert_eq(x.update([2, 1, 3]), None)
        \\x.update(set([4]))
        \\x.update(x)
        \\x.update("ab".elems())
        \\assert_eq(list(x), [1, 2, 3, 4, "a", "b"])
    );
    try kit.expectError("set().update(1)", "update: got int, want iterable");
    try kit.expectError("set().update([[]])", "unhashable type: list");
    try kit.expectError("set().update()", "update: missing argument for other");
}

test "each set method taking an iterable refuses a call without it, under its own name" {
    inline for (.{ "difference", "intersection", "issubset", "issuperset", "symmetric_difference", "union" }) |name| {
        try kit.expectError("set()." ++ name ++ "()", name ++ ": missing argument for other");
        try kit.expectError("set([1])." ++ name ++ "(1)", name ++ ": got int, want iterable");
    }
}

test "set.union, intersection, difference and symmetric_difference take any iterable and give a new set in the order of upstream" {
    try kit.expectRuns(
        \\x = set([1, 2, 3])
        \\assert_eq(list(x.union([5, 1, 4])), [1, 2, 3, 5, 4])
        \\assert_eq(list(x.union(set([9]))), [1, 2, 3, 9])
        \\assert_eq(list(set().union((2, 1))), [2, 1])
        \\assert_eq(list(x.intersection([3, 2, 7])), [2, 3])
        \\assert_eq(list(x.intersection(set([3, 1]))), [1, 3])
        \\assert_eq(list(x.difference([2])), [1, 3])
        \\assert_eq(list(x.difference(set([1, 2, 3]))), [])
        \\assert_eq(list(x.symmetric_difference([3, 4, 5, 1])), [2, 4, 5])
        \\assert_eq(list(set([1, 2, 3, 4]).symmetric_difference([3, 4, 5, 6])), [1, 2, 5, 6])
        \\assert_eq(list(x), [1, 2, 3])
        \\assert_eq(type(x.union([])), "set")
    );
    try kit.expectError("set().union(1)", "union: got int, want iterable");
    try kit.expectError("set().intersection(1)", "intersection: got int, want iterable");
    try kit.expectError("set().difference(1)", "difference: got int, want iterable");
    try kit.expectError("set().symmetric_difference(1)", "symmetric_difference: got int, want iterable");
    try kit.expectError("set().union([[]])", "unhashable type: list");
    try kit.expectError("set().union()", "union: missing argument for other");
    try kit.expectError("set().union(other = [])", "union: unexpected keyword argument \"other\"");
}

test "set.issubset and issuperset compare against any iterable" {
    try kit.expectRuns(
        \\assert_eq(set([1, 2]).issubset([1, 2, 3]), True)
        \\assert_eq(set([1, 2, 3]).issubset(set([1, 2, 4])), False)
        \\assert_eq(set([1, 2, 3]).issubset([1, 2]), False)
        \\assert_eq(set().issubset([1]), True)
        \\assert_eq(set().issubset(()), True)
        \\assert_eq(set([1, 2, 3]).issuperset([1, 2]), True)
        \\assert_eq(set([1, 2, 3]).issuperset(set([1, 2, 4])), False)
        \\assert_eq(set([1]).issuperset([]), True)
        \\assert_eq(set([1]).issuperset([2, []]), False)
    );
    try kit.expectError("set().issubset(1)", "issubset: got int, want iterable");
    try kit.expectError("set([1]).issubset(1)", "issubset: got int, want iterable");
    try kit.expectError("set([1]).issubset([[]])", "unhashable type: list");
    try kit.expectError("set().issuperset(1)", "issuperset: got int, want iterable");
    try kit.expectError("set([1]).issuperset([[]])", "unhashable type: list");
}

test "| & ^ and - of two sets are new sets, & in the order of its right operand, and the augmented forms rebind" {
    try kit.expectRuns(
        \\x = set([1, 2, 3])
        \\y = set([3, 2, 4])
        \\assert_eq(list(x | y), [1, 2, 3, 4])
        \\assert_eq(list(x & y), [3, 2])
        \\assert_eq(list(x ^ y), [1, 4])
        \\assert_eq(list(x - y), [1])
        \\assert_eq(list(x), [1, 2, 3])
        \\assert_eq(list(y), [3, 2, 4])
        \\def f():
        \\    s = set([1, 2, 3])
        \\    s &= set([2, 3])
        \\    s |= set([1])
        \\    s ^= set([4, 3])
        \\    s -= set([2])
        \\    return list(s)
        \\assert_eq(f(), [1, 4])
    );
    try kit.expectError("set() | []", "unknown binary op: set | list");
    try kit.expectError("set() & 1", "unknown binary op: set & int");
    try kit.expectError("set() + set()", "unknown binary op: set + set");
    try kit.expectError("set() * set()", "unknown binary op: set * set");
}

test "a frozen set refuses every method that changes it, but not one that changes nothing" {
    try failsFrozen("full.add(5)", "add: cannot insert into frozen hash table");
    try failsFrozen("full.remove(1)", "remove: cannot delete from frozen hash table");
    try failsFrozen("full.remove(9)", "remove: cannot delete from frozen hash table");
    try failsFrozen("full.discard(1)", "discard: cannot delete from frozen hash table");
    try failsFrozen("full.clear()", "clear: cannot clear frozen hash table");
    try failsFrozen("full.pop()", "pop: cannot delete from frozen hash table");
    try failsFrozen("full.update([5])", "update: cannot insert into frozen hash table");
    try failsFrozen("full.update([2, 1])", "update: cannot insert into frozen hash table");
    try failsFrozen("full.update(full)", "update: cannot insert into frozen hash table");
    try runsFrozen(
        \\assert_eq(full.add(1), None)
        \\assert_eq(full.discard(9), None)
        \\assert_eq(empty.clear(), None)
        \\assert_eq(list(full | set([3])), [1, 2, 3])
        \\assert_eq(list(full.union([4])), [1, 2, 4])
    );
}

test "a set being iterated refuses every method that changes it, but not one that changes nothing" {
    try kit.expectError(
        \\def f():
        \\    x = set([1, 2])
        \\    for _ in x:
        \\        x.add(3)
        \\f()
    , "add: cannot insert into hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = set([1, 2])
        \\    for _ in x:
        \\        x.remove(1)
        \\f()
    , "remove: cannot delete from hash table during iteration");
    try kit.expectError(
        \\def f():
        \\    x = set([1, 2])
        \\    for _ in x:
        \\        x.clear()
        \\f()
    , "clear: cannot clear hash table during iteration");
    try kit.expectRuns(
        \\def f():
        \\    x = set([1, 2])
        \\    for _ in x:
        \\        x.add(1)
        \\        x.discard(7)
        \\f()
    );
}
