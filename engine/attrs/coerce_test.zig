//! Properties of the coercion beyond one case of cases.tsv: a default is coerced once, when the attribute is made, and no later change to
//! the value it came from, or to a target's value, reaches a node value; the same value prints the same text in two separate evaluations.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

test "a default is coerced once: a later change to the list it came from does not reach the attribute or any target" {
    try kit.expectRuns(
        \\d = ["a"]
        \\a = attrs.list(attrs.string(), default = d)
        \\d.append("b")
        \\assert_eq(repr(a), 'attrs.list(attrs.string(), default=["a"])')
        \\first = target(a, None)
        \\d.clear()
        \\assert_eq(first, '["a"]')
        \\assert_eq(target(a, None), '["a"]')
    );
}

test "a target's value is copied: changing the list after it is coerced changes no node value, nor the next target's default" {
    try kit.expectRuns(
        \\a = attrs.list(attrs.list(attrs.string()), default = [["d"]])
        \\v = [["x"]]
        \\got = target(a, v)
        \\v[0].append("y")
        \\v.append(["z"])
        \\assert_eq(got, '[["x"]]')
        \\assert_eq(target(a, v), '[["x", "y"], ["z"]]')
        \\assert_eq(target(a, None), '[["d"]]')
        \\m = {"k": [1]}
        \\b = attrs.dict(attrs.string(), attrs.list(attrs.int()), default = m)
        \\m["k"].append(2)
        \\assert_eq(target(b, None), '{"k": [1]}')
    );
}

test "the same coerced value prints the same canonical and display text in two separate evaluations" {
    const program =
        \\a = attrs.dict(attrs.string(), attrs.one_of(attrs.list(attrs.tuple(attrs.int(), attrs.enum(["x", "y"]))), attrs.any()))
        \\v = {"z": [(1, "X"), (2, "y")], "a": {"n": None, "b": [True, "s"]}, "m": 3}
        \\print(canonical(a, v))
        \\print(coerced(a, v))
    ;
    const want =
        \\{"z": one_of(0, [(1, enum("x")), (2, enum("y"))]), "a": one_of(1, {"n": None, "b": [True, "s"]}), "m": one_of(1, 3)}
        \\{"z": [(1, "x"), (2, "y")], "a": {"n": None, "b": [True, "s"]}, "m": 3}
        \\
    ;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const first = try kit.runOnce(arena.allocator(), program, null);
    const second = try kit.runOnce(arena.allocator(), program, null);
    try t.expectEqual(@as(?kit.Error, null), first.err);
    try t.expectEqualStrings(want, first.out);
    try t.expectEqualStrings(first.out, second.out);
}

test "a sorted dict is sorted before its keys are coerced: the first refused key in sorted order is the one named" {
    try kit.expectError(
        \\coerced(attrs.dict(attrs.int(), attrs.int(), sorted = True), {"b": 1, "a": 2})
    , "Error coercing {\"b\": 1, \"a\": 2}: Error coercing \"a\": Expected `int`, but got `string (repr: \"a\")`");
}

test "each allocation of a coercion refused stops it with out of memory, in every kind, in a refusal's chain and in one_of's message" {
    try kit.expectRuns(
        \\assert_eq(each_refused(attrs.string(), "s"), '"s"')
        \\assert_eq(each_refused(attrs.list(attrs.tuple(attrs.int(), attrs.option(attrs.bool()))), [(1,), [2, True]]), "[(1, None), (2, True)]")
        \\assert_eq(each_refused(attrs.dict(attrs.string(), attrs.any(), sorted = True), {"b": [1, (2,)], "a": {3: None}}), '{"a": {3: None}, "b": [1, (2)]}')
        \\assert_eq(each_refused(attrs.one_of(attrs.int(), attrs.enum(["x", "y"])), "Y"), '"y"')
        \\assert_eq(each_refused(attrs.list(attrs.string(), default = ["d"]), None), '["d"]')
        \\assert_eq(each_refused(attrs.enum(["red", "green"]), "blue"), 'Error coercing attribute `x` of type `attrs.enum(["red","green"])`: Error coercing "blue": enum called with `blue`, only allowed: `red`, `green`')
        \\assert_eq(each_refused(attrs.one_of(attrs.list(attrs.int()), attrs.bool()), ["a"]), 'Error coercing attribute `x` of type `attrs.one_of(attrs.list(attrs.int()), attrs.bool())`: Error coercing ["a"]: one_of fails, the errors against each alternative in turn were:\nError coercing "a": Expected `int`, but got `string (repr: "a")`\nExpected `bool`, but got `list (repr: ["a"])`')
        \\assert_eq(each_refused(attrs.int(), "é" * 70), 'Error coercing attribute `x` of type `attrs.int()`: Error coercing "' + "é" * 70 + '": Expected `int`, but got `string (repr: "' + "é" * 17 + '<<...>>' + "é" * 8 + '")`')
        \\assert_eq(each_refused(attrs.string(), None), "Parameter `x` had no value provided, but it is mandatory")
        \\assert_eq(each_refused(attrs.default_only(attrs.int(default = 1)), 2), "default_only is not allowed to be specified, but got `2`")
        \\assert_eq(each_refused(attrs.int(), 1 << 63), "Error coercing attribute `x` of type `attrs.int()`: Error coercing 9223372036854775808: Integer value is too big to fit in i64: 9223372036854775808")
        \\assert_eq(each_refused(attrs.any(), [1.5]), '["1.5"]')
    );
}

test "the context's selector is asked first about every value coerce meets, and a target's value alone is given the default" {
    try kit.expectRuns(
        \\s = attrs.string(default = "d")
        \\assert_eq(target(s, fake), '"d"')
        \\assert_eq(target(attrs.string(), fake), '"no default"')
        \\assert_eq(coerced(s, fake), '"no default"')
        \\assert_eq(target(attrs.list(attrs.string(), default = ["d"]), ["a", fake]), '["a", "no default"]')
        \\assert_eq(coerced(attrs.dict(attrs.string(), attrs.int()), {"k": fake}), '{"k": "no default"}')
        \\assert_eq(coerced(attrs.tuple(attrs.int(), attrs.bool()), (1, fake)), '(1, "no default")')
        \\assert_eq(coerced(attrs.option(attrs.int()), fake), '"no default"')
        \\assert_eq(repr(attrs.int(default = fake)), 'attrs.int(default="no default")')
        \\assert_eq(each_refused(attrs.list(attrs.string()), ["a", fake]), '["a", "no default"]')
    );
}

test "a value inside an attrs.any is not the selector's: it is taken as any other value any has no literal for, as its str text" {
    try kit.expectRuns(
        \\assert_eq(coerced(attrs.any(), [fake]), '["fake"]')
    );
}

test "a value attrs.any has no literal for is its str text, at any depth, and an int past 64 bits is still refused" {
    try kit.expectRuns(
        \\assert_eq(coerced(attrs.any(), 1.5), '"1.5"')
        \\assert_eq(coerced(attrs.any(), {"k": [len, (2.5,)]}), '{"k": ["<built-in function len>", ("2.5")]}')
    );
    try kit.expectError("coerced(attrs.any(), [1 << 63])", "Error coercing [9223372036854775808]: Integer value is too big to fit in i64: 9223372036854775808");
}

test "one_of stops at a refused buck1 flavor label: it is that alternative's refusal, not a string the next alternative takes" {
    try kit.expectRuns(
        \\flavored = "//lib:lib#shared"
        \\alone = each_refused(attrs.dep(), flavored)
        \\both = each_refused(attrs.one_of(attrs.dep(), attrs.string()), flavored)
        \\marker = "`: Error coercing "
        \\assert_eq(both.split(marker, 1)[1], alone.split(marker, 1)[1])
        \\assert_eq("one_of fails" in both, False)
        \\assert_eq(each_refused(attrs.one_of(attrs.dep(), attrs.string()), "echo a:b # comment: x y"), '"echo a:b # comment: x y"')
        \\assert_eq(each_refused(attrs.one_of(attrs.int(), attrs.one_of(attrs.dep(), attrs.string())), flavored).split(marker, 1)[1], alone.split(marker, 1)[1])
        \\assert_eq(each_refused(attrs.one_of(attrs.dep(), attrs.string()), "plain text"), '"plain text"')
    );
}

test "attrs.option takes a default that may be None: None, or what the selector made of a value, when it may be None" {
    try kit.expectRuns(
        \\assert_eq(repr(attrs.option(attrs.int(), default = None)), "attrs.option(attrs.int(), default=None)")
    );
    try kit.expectError("attrs.option(attrs.int(), default = fake)", "`attrs.option` `default` parameter must be `None` or absent, got `\"no default\"`.\n`None` as an attribute value always picks the default. For `attrs.option`, if the default isn't `None`, there is no way to express `None`.");
}

test "an error of the interpreter from the selector ends the coercion as it is, at the top, inside a list and under a one_of" {
    try kit.expectError("coerced(attrs.int(), boom)", "boom");
    try kit.expectError("target(attrs.int(), boom)", "boom");
    try kit.expectError("coerced(attrs.list(attrs.int()), [1, boom])", "boom");
    try kit.expectError("coerced(attrs.one_of(attrs.int(), attrs.string()), boom)", "boom");
}

test "each allocation refused in a package that keeps its missing sources stops a one_of with out of memory, and a refusal is still its alternatives' text" {
    try kit.expectRuns(
        \\assert_eq(each_refused(attrs.one_of(attrs.int(), attrs.string()), "x", True), '"x"')
        \\assert_eq(each_refused(attrs.one_of(attrs.int(), attrs.bool(), attrs.string()), "y", True), '"y"')
        \\assert_eq(each_refused(attrs.one_of(attrs.int(), attrs.bool()), "a", True), 'Error coercing attribute `x` of type `attrs.one_of(attrs.int(), attrs.bool())`: Error coercing "a": one_of fails, the errors against each alternative in turn were:\nExpected `int`, but got `string (repr: "a")`\nExpected `bool`, but got `string (repr: "a")`')
    );
}

test "a refusal nested ten lists deep is the chain of ten contexts, and each allocation refused while the chain grows stops it with out of memory" {
    try kit.expectRuns(
        \\def nested(depth):
        \\    ty = attrs.int()
        \\    value = "s"
        \\    shown = '"s"'
        \\    chain = 'Error coercing "s": Expected `int`, but got `string (repr: "s")`'
        \\    for _ in range(depth):
        \\        ty = attrs.list(ty)
        \\        value = [value]
        \\        shown = "[" + shown + "]"
        \\        chain = "Error coercing " + shown + ": " + chain
        \\    return (ty, value, "Error coercing attribute `x` of type `" + repr(ty) + "`: " + chain)
        \\ty, value, want = nested(10)
        \\assert_eq(each_refused(ty, value), want)
    );
}
