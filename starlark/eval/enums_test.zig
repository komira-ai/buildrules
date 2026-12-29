//! `enum` (enums.zig): enum types and their values, calls, indexes, iteration, `values()`, attributes, naming and identity, annotations
//! and `isinstance`, equality, hashing and `repr`.

const kit = @import("testkit.zig");

test "an enum type gives its values by string, by index and in order; a value has its index and its string" {
    try kit.expectRuns(
        \\enum_type = enum("option1", "option2", "option3")
        \\x = enum_type("option1")
        \\assert_eq(x.value, "option1")
        \\assert_eq(x.index, 0)
        \\assert_eq(enum_type("option3").index, 2)
        \\assert_eq(enum_type.type, "enum_type")
        \\assert_eq(enum_type.values(), ["option1", "option2", "option3"])
        \\assert_eq([enum_type[i].value for i in range(len(enum_type))], ["option1", "option2", "option3"])
        \\assert_eq(enum_type[-1], enum_type("option3"))
        \\assert_eq([v.value for v in enum_type], ["option1", "option2", "option3"])
        \\assert_eq(list(enum_type), [enum_type[0], enum_type[1], enum_type[2]])
        \\assert_eq(enum_type.option2, enum_type("option2"))
        \\assert_eq(enum_type("option1") == enum_type("option1"), True)
        \\assert_eq(type(enum_type), "function")
        \\assert_eq(type(x), "enum")
        \\assert_eq(dir(enum_type), ["option1", "option2", "option3", "type", "values"])
        \\assert_eq(dir(x), ["index", "value"])
        \\assert_eq(hasattr(enum_type, "option1"), True)
        \\assert_eq(getattr(x, "value"), "option1")
        \\assert_eq(len(enum()), 0)
        \\assert_eq(sorted(enum("b", "a"), key = lambda v: v.value)[0].value, "a")
    );
}

test "an enum type refuses a string it does not have, a repeated string, and an argument that is not a string" {
    try kit.expectError(
        \\enum_type = enum("option1", "option2", "option3")
        \\enum_type(False)
    , "Unknown enum element `False`, given to `enum(\"option1\", \"option2\", \"option3\")`");
    try kit.expectError(
        \\enum_type = enum("option1", "option2", "option3")
        \\enum_type("option4")
    , "Unknown enum element `option4`, given to `enum(\"option1\", \"option2\", \"option3\")`");
    try kit.expectError(
        \\E = enum("a")
        \\E(E("a"))
    , "Unknown enum element `E(\"a\")`, given to `enum(\"a\")`");
    try kit.expectError("enum(\"a\")([])", "unhashable type: list");
    try kit.expectError("enum(\"option1\", \"option1\")", "enum values must all be distinct, but repeated `option1`");
    try kit.expectError("enum(\"a\", 1)", "enum: for parameter args: got int, want string");
    try kit.expectError("enum(a = \"x\")", "enum: unexpected keyword argument \"a\"");
    try kit.expectError(
        \\E = enum("a")
        \\E()
    , "E: missing argument");
    try kit.expectError("enum(\"a\")(x = 1)", "enum: unexpected keyword argument \"x\"");
    try kit.expectError(
        \\E = enum("a")
        \\E.values(1)
    , "values: got 1 arguments, want at most 0");
    try kit.expectError(
        \\E = enum("a")
        \\E[1]
    , "function index 1 out of range [-1:0]");
    try kit.expectError(
        \\Color = enum("RED", "GREEN", "BLUE")
        \\Color.PURPLE
    , "Object of type `function` has no attribute `PURPLE`");
    try kit.expectError(
        \\Color = enum("RED", "GREEN", "BLUE")
        \\Color.RDE
    , "Object of type `function` has no attribute `RDE`, did you mean `RED`?");
    try kit.expectError(
        \\E = enum("a")
        \\E("a").name
    , "Object of type `enum` has no attribute `name`");
    try kit.expectError(
        \\E = enum("a")
        \\E("a") < E("a")
    , "enum < enum not implemented");
}

test "an enum value is written with its type's name, or as of enum() while its type has none" {
    try kit.expectRuns(
        \\enum_type = enum("option1", "option2")
        \\x = enum_type("option1")
        \\assert_eq(str(enum_type), "enum(\"option1\", \"option2\")")
        \\assert_eq(repr(enum_type), "enum(\"option1\", \"option2\")")
        \\assert_eq(str(x), "enum_type(\"option1\")")
        \\assert_eq(repr(x), "enum_type(\"option1\")")
        \\assert_eq(repr(enum("option1", "option2")("option1")), "enum()(\"option1\")")
        \\assert_eq(enum("a").type, "enum")
        \\assert_eq(str(enum()), "enum()")
    );
}

test "an enum type is an annotation of its values; a value of another enum type fails it, naming both" {
    try kit.expectRuns(
        \\enum_type = enum("option1", "option2")
        \\def foo(x: enum_type) -> enum_type:
        \\    return x
        \\foo(enum_type("option1"))
        \\v = [enum("option1", "option2")]
        \\v_0 = v[0]
        \\def bar(y: v_0) -> v_0:
        \\    return y
        \\bar(v[0]("option1"))
        \\Mood = enum("HAPPY", "SAD")
        \\def test() -> Mood:
        \\    return Mood[0]
        \\test()
        \\assert_eq(isinstance(Mood.SAD, Mood), True)
        \\assert_eq(isinstance("SAD", Mood), False)
        \\def call(f: typing.Callable):
        \\    return f
        \\call(Mood)
    );
    try kit.expectError(
        \\Color = enum("RED", "GREEN", "BLUE")
        \\Season = enum("SPRING", "SUMMER", "AUTUMN", "WINTER")
        \\def f(x: Color):
        \\    pass
        \\def g(x):
        \\    f(x)
        \\g(Season[0])
    , "Value `Season(\"SPRING\")` of type `enum` does not match the type annotation `Color` for argument `x`");
    try kit.expectError(
        \\isinstance(1, enum("a"))
    , "Type `enum(\"a\")` is not a valid type annotation");
}

test "two enum types made by one call are one type to annotations and isinstance; values are equal only to themselves" {
    try kit.expectRuns(
        \\def make(*values):
        \\    return enum(*values)
        \\A = make("x", "y")
        \\B = make("x", "z")
        \\def takes_a(x: A):
        \\    return x.value
        \\assert_eq(isinstance(B("z"), A), True)
        \\assert_eq(takes_a(B("z")), "z")
        \\assert_eq(A("x") == B("x"), False)
        \\assert_eq(A("x") == "x", False)
        \\assert_eq(A("x") != A("y"), True)
    );
    try kit.expectRunsWith(
        \\load("make", "make")
        \\load("other", Other = "T")
        \\T = make("x", "z")
        \\assert_eq(isinstance(T("z"), Other), True)
    , .{ .modules = &.{
        .{ "make", "def make(*values):\n    return enum(*values)\n" },
        .{ "other", "load('make', 'make')\nT = make('x', 'y')\n" },
    } });
    try kit.expectRunsWith(
        \\load('m', 'enum_type', 'enum_val')
        \\load('m1', r1 = 'rt')
        \\assert_eq(enum_val, enum_type("option1"))
        \\assert_eq(enum_val != enum_type("option3"), True)
        \\rt = enum("one")
        \\assert_eq(r1("one") != rt("one"), True)
        \\Renamed = r1
        \\assert_eq(Renamed.type, "rt")
    , .{ .modules = &.{
        .{ "m", "enum_type = enum('option1', 'option2', 'option3')\nenum_val = enum_type('option1')\n" },
        .{ "m1", "rt = enum('one')\nhidden = [enum('two')]\n" },
    } });
}

test "frozen enum types of one identity are one type: their values of one index are equal, as when a file is loaded in two sessions" {
    // `make` called twice stands for one file's `enum(...)` made in two sessions: two frozen objects of one identity.
    try kit.expectRunsWith(
        \\load('m', 'A', 'B', 'C')
        \\L = enum("a", "b")
        \\assert_eq(A("a") == B("a"), True)
        \\assert_eq(A("b") == B("b"), True)
        \\assert_eq(A("a") != B("b"), True)
        \\assert_eq(A == B, True)
        \\assert_eq(A("a") == C("a"), False)
        \\assert_eq(A == C, False)
        \\assert_eq(A("a") == L("a"), False)
        \\assert_eq(L("a") == A("a"), False)
        \\assert_eq(L == A, False)
        \\assert_eq(A("a") == "a", False)
        \\assert_eq(A("a") == A("a"), True)
    , .{ .modules = &.{
        .{ "m", "def make():\n    return enum('a', 'b')\nA = make()\nB = make()\nC = enum('a', 'b')\n" },
    } });
}

test "an enum type's type and values come before values of those names" {
    try kit.expectRuns(
        \\E = enum("type", "values", "x")
        \\assert_eq(E.type, "E")
        \\assert_eq(E.values(), ["type", "values", "x"])
        \\assert_eq(E.x, E("x"))
        \\assert_eq(E("type").index, 0)
    );
}

test "an enum value hashes as its string, and keys a dict; an enum type keys a dict as itself" {
    try kit.expectRuns(
        \\E = enum("a", "b")
        \\d = {E("a"): 1, E("b"): 2, E: 3}
        \\assert_eq(d[E("a")], 1)
        \\assert_eq(d[E.b], 2)
        \\assert_eq(d[E], 3)
        \\assert_eq("a" in d, False)
        \\assert_eq(len(set([E("a"), E("a"), E("b")])), 2)
    );
}

test "a loaded enum type is frozen: a global of another module does not name it" {
    try kit.expectRunsWith(
        \\load('m', 'hidden')
        \\E = hidden[0]
        \\assert_eq(E.type, "enum")
        \\assert_eq(repr(E("two")), "enum()(\"two\")")
    , .{ .modules = &.{.{ "m", "hidden = [enum('two')]\n" }} });
}
