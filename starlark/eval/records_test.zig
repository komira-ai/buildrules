//! `record` and `field` (record.zig): record types and their calls, defaults, the run-time check of each field's type, naming by the
//! first global, identity by the call that made the type, annotations and `isinstance`, equality, hashing, `repr`, `dir`, attributes
//! and freezing.

const kit = @import("testkit.zig");

test "a record type makes records of its fields, by name; each field is an attribute, and dir lists them sorted" {
    try kit.expectRuns(
        \\rec_type = record(host=str, port=int)
        \\rec1 = rec_type(host = "test", port=80)
        \\rec2 = rec_type(host = "test", port=90)
        \\assert_eq(rec1, rec1)
        \\assert_eq(rec1 == rec2, False)
        \\assert_eq(rec1.host, "test")
        \\assert_eq(rec1.port, 80)
        \\assert_eq(dir(rec1), ["host", "port"])
        \\assert_eq(dir(record), [])
        \\assert_eq(type(rec_type), "function")
        \\assert_eq(type(rec1), "record")
        \\assert_eq(type(field(int)), "field")
        \\assert_eq(getattr(rec1, "port"), 80)
        \\assert_eq(getattr(rec1, "mask", 255), 255)
        \\assert_eq(hasattr(rec1, "host"), True)
        \\assert_eq(hasattr(rec1, "mask"), False)
        \\assert_eq(rec_type.type, "rec_type")
        \\assert_eq(dir(rec_type), ["type"])
        \\assert_eq(hasattr(rec_type, "host"), False)
        \\Empty = record()
        \\assert_eq(dir(Empty()), [])
        \\assert_eq(Empty(), Empty())
        \\assert_eq(str(Empty()), "record[Empty]()")
    );
}

test "a field's type is checked on each call, with the message that names the record's field" {
    try kit.expectError(
        \\rec_type = record(host=str, port=int)
        \\rec_type(host=1, port=80)
    , "Value `1` of type `int` does not match the type annotation `str` for argument `host`");
    try kit.expectError(
        \\R = record(xs = field(list[int], []))
        \\R(xs = ['s'])
    , "Value `[\"s\"]` of type `list` does not match the type annotation `list[int]` for argument `xs`");
    try kit.expectError(
        \\MyRec = record(x = int)
        \\MyRec(x = "")
    , "Value `` of type `string` does not match the type annotation `int` for argument `x`");
}

test "a call that misses a field, names one twice or names one the type has not, or gives a positional argument, fails" {
    try kit.expectError(
        \\rec_type = record(host=str, port=int)
        \\rec_type(port=80)
    , "Missing named-only parameter `host` for call to `rec_type`");
    try kit.expectError(
        \\rec_type = record(host=str, port=int)
        \\rec_type(host="localhost", port=80, mask=255)
    , "Found `mask` extra named parameter(s) for call to rec_type");
    try kit.expectError(
        \\R = record(a=int)
        \\R(a=1, b=2, c=3)
    , "Found `b` `c` extra named parameter(s) for call to R");
    // A missing field is reported before an extra one.
    try kit.expectError(
        \\R = record(a=int, b=int)
        \\R(b=1, c=3)
    , "Missing named-only parameter `a` for call to `R`");
    try kit.expectError(
        \\R = record(a=int)
        \\R(a=1, **{"a": 2})
    , "Argument `a` occurs more than once");
    try kit.expectError(
        \\R = record(a=int)
        \\R(1)
    , "Found 1 extra positional argument(s) for call to R");
    try kit.expectError("record(int)", "Found 1 extra positional argument(s) for call to record");
}

test "a record type no global names makes no records" {
    try kit.expectError("record(a = field(int))(a = 1)", "Record instance cannot be created if record type is not assigned to a global variable");
    try kit.expectError(
        \\def f():
        \\    R = record(a = int)
        \\    return R(a = 1)
        \\f()
    , "Record instance cannot be created if record type is not assigned to a global variable");
    try kit.expectRuns(
        \\v = [record(host=str, port=int)]
        \\assert_eq(v[0].type, "record")
        \\assert_eq(repr(v[0]), "record(host=field(str), port=field(int))")
        \\v_0 = v[0]
        \\assert_eq(v[0].type, "v_0")
        \\def foo(y: v_0) -> v_0:
        \\    return y
        \\foo(v[0](host="localhost", port=80))
        \\# A second global does not rename it.
        \\Alias = v_0
        \\assert_eq(Alias.type, "v_0")
        \\assert_eq(str(Alias(host="h", port=1)), 'record[v_0](host="h", port=1)')
    );
}

test "a default is used where its field is not given, and checked against the field's type again each time" {
    try kit.expectRuns(
        \\rec_type = record(host=str, port=field(int, 80), mask=int)
        \\assert_eq(rec_type(host="localhost", mask=255), rec_type(host="localhost", port=80, mask=255))
        \\assert_eq(rec_type(host="h", port=1, mask=2).port, 1)
        \\heap_string = "test{}".format(42)
        \\rec_gc = record(test_gc=field(str, heap_string))
        \\assert_eq(rec_gc().test_gc, "test42")
        \\R = record(xs = field(list[int], []))
        \\assert_eq(R().xs, [])
        \\N = record(n = field(int, default = 3))
        \\assert_eq(N().n, 3)
    );
    try kit.expectError(
        \\d = []
        \\R = record(xs = field(list[int], d))
        \\d.append('s')
        \\R()
    , "Value `[\"s\"]` of type `list` does not match the type annotation `list[int]` for argument `xs`");
}

test "field reads its type at once, and checks its default against it" {
    try kit.expectError("field(str, None)", "Value `None` of type `NoneType` does not match the type annotation `str` for argument `default`");
    try kit.expectError("field(True)", "Type `True` is not a valid type annotation");
    try kit.expectError("record(a = True)", "Type `True` is not a valid type annotation");
    try kit.expectError("field()", "field: missing argument for typ");
    try kit.expectError("field(typ = int)", "field: unexpected keyword argument \"typ\"");
    try kit.expectRuns(
        \\assert_eq(repr(field(int)), "field(int)")
        \\assert_eq(repr(field(int, 80)), "field(int, 80)")
        \\assert_eq(repr(field(list[str], default = ["a"])), 'field(list[str], ["a"])')
        \\assert_eq(str(record(a = int, b = field(str, "x"))), 'record(a=field(int), b=field(str, "x"))')
        \\assert_eq(str(record()), "record()")
        \\f = field(int)
        \\assert_eq(f == f, True)
        \\assert_eq(field(int) == field(int), False)
        \\assert_eq({f: 1}[f], 1)
        \\assert_eq(repr(dict[str, list[int]]), "dict[str, list[int]]")
        \\assert_eq(repr(tuple[int, str]), "tuple[int, str]")
        \\assert_eq(repr(tuple[int]), "tuple[int]")
        \\assert_eq(type(list[int]), "type")
        \\R = record(d = field(dict[str, int], {}), t = tuple[int, str])
        \\assert_eq(R(d = {"a": 1}, t = (1, "x")).d, {"a": 1})
        \\assert_fails(lambda: R(t = (1, 2)), "Value `(1, 2)` of type `tuple` does not match the type annotation `tuple[int, str]` for argument `t`")
    );
    try kit.expectError("dict[int]", "unhandled index operation function[function]");
    try kit.expectError("int[1]", "unhandled index operation function[int]");
    try kit.expectError("len[1]", "unhandled index operation function[int]");
    try kit.expectError("list[1]", "Type `1` is not a valid type annotation");
    try kit.expectError("dict[int, 1]", "Type `1` is not a valid type annotation");
    try kit.expectError("dict[1 // 0, int]", "floored division by zero");
    try kit.expectError("dict[int, 1 // 0]", "floored division by zero");
    try kit.expectError("isinstance(1)", "isinstance: missing argument for ty");
}

test "a record type is an annotation of its records; another record type's records fail it, naming both" {
    try kit.expectRuns(
        \\RecPass = record(a = field(int), b = field(int))
        \\def f_pass(x: RecPass) -> RecPass:
        \\    return x
        \\assert_eq(f_pass(RecPass(a = 1, b = 2)).a, 1)
        \\def g(x: RecPass | None = None):
        \\    return x
        \\assert_eq(g(), None)
        \\assert_eq(isinstance(RecPass(a = 1, b = 2), RecPass), True)
        \\assert_eq(isinstance(1, RecPass), False)
        \\def h(f: typing.Callable):
        \\    return f
        \\h(RecPass)
    );
    try kit.expectError(
        \\RecFailRt1 = record(a = field(int), b = field(int))
        \\RecFailRt2 = record(a = field(int), b = field(int))
        \\def f_fail_rt(x: RecFailRt1):
        \\    return x.a
        \\f_fail_rt(RecFailRt2(a = 1, b = 2))
    , "Value `record[RecFailRt2](a=1, b=2)` of type `record` does not match the type annotation `RecFailRt1` for argument `x`");
    try kit.expectError(
        \\isinstance(1, record(a = int))
    , "Type `record(a=field(int))` is not a valid type annotation");
}

test "two record types made by one call are one type to annotations and isinstance, and still unequal objects" {
    try kit.expectRuns(
        \\def make(t):
        \\    return record(a = t)
        \\A = make(int)
        \\B = make(str)
        \\def takes_a(x: A):
        \\    return x.a
        \\assert_eq(isinstance(B(a = "x"), A), True)
        \\assert_eq(takes_a(B(a = "x")), "x")
        \\assert_eq(A == B, False)
        \\A2 = make(int)
        \\assert_eq(A(a = 1) == A2(a = 1), False)
        \\assert_eq(A(a = 1) == A(a = 1), True)
        \\C = record(a = int)
        \\assert_eq(isinstance(C(a = 1), A), False)
    );
    try kit.expectRunsWith(
        \\load("make", "make")
        \\load("other", Other = "T")
        \\T = make(str)
        \\assert_eq(isinstance(T(a = "x"), Other), True)
    , .{ .modules = &.{
        .{ "make", "def make(t):\n    return record(a = t)\n" },
        .{ "other", "load('make', 'make')\nT = make(int)\n" },
    } });
}

test "records are equal when of one record type object with equal fields; a loaded type keeps its records equal" {
    try kit.expectRuns(
        \\rec_type = record(host=str, port=field(int, 80))
        \\assert_eq(rec_type(host="s"), rec_type(host="s"))
        \\assert_eq(rec_type(host="s") != rec_type(host="t"), True)
        \\assert_eq(rec_type(host="s") == "s", False)
    );
    try kit.expectRunsWith(
        \\load('m', 'rec_type', 'rec_val', r1 = 'rt')
        \\assert_eq(rec_val, rec_type(host="s"))
        \\assert_eq(rec_val != rec_type(host="t"), True)
        \\rt = record(host=str)
        \\diff = record(host=str)
        \\assert_eq(r1(host="test") != rt(host="test"), True)
        \\assert_eq(r1(host="test") != diff(host="test"), True)
        \\# A loaded record type is frozen: assigning it to a global here does not rename it.
        \\Renamed = r1
        \\assert_eq(Renamed.type, "rt")
    , .{ .modules = &.{.{ "m", "rec_type = record(host=str, port=field(int, 80))\nrec_val = rec_type(host='s')\nrt = record(host=str)\n" }} });
}

test "records and record types hash: a type by its identity, a record by its type and fields" {
    try kit.expectRuns(
        \\R = record(a = int, b = field(typing.Any, []))
        \\assert_eq(len({R(a = 1, b = 2): 1}), 1)
        \\assert_eq(len({R: 1}), 1)
        \\d = {}
        \\d[R(a = 1, b = 2)] = 1
        \\d[R(a = 1, b = 2)] = 2
        \\assert_eq(len(d), 1)
        \\assert_eq(d[R(a = 1, b = 2)], 2)
        \\assert_eq(len({R(a = 1, b = 2): 1, R(a = 1, b = 3): 2}), 2)
        \\S = record(a = int)
        \\assert_eq(len({R(a = 1, b = 2): 1, S(a = 1): 2}), 2)
    );
    try kit.expectError(
        \\R = record(a = typing.Any)
        \\{R(a = []): 1}
    , "unhashable type: list");
}

test "records are not ordered, and their fields cannot be assigned" {
    try kit.expectError(
        \\R = record(a = int)
        \\R(a = 1) < R(a = 2)
    , "record < record not implemented");
    try kit.expectError(
        \\R = record(a = int)
        \\r = R(a = 1)
        \\r.a = 2
    , "cannot set field a of a value of type record");
    try kit.expectError(
        \\R = record(grey = int)
        \\R(grey = 1).gray
    , "Object of type `record` has no attribute `gray`, did you mean `grey`?");
    try kit.expectError(
        \\R = record(grey = int)
        \\R.grey
    , "Object of type `function` has no attribute `grey`");
}

test "a record type, its defaults and its records freeze with their module, a default that holds a record of the type included" {
    const m =
        \\_shared = []
        \\Node = record(children = field(list, _shared), label = field(str, "root"))
        \\_shared.append(Node(children = [], label = "leaf"))
        \\root = Node()
        \\other = Node(children = [root], label = "other")
    ;
    const checks =
        \\assert_eq(root.label, "root")
        \\assert_eq(len(root.children), 1)
        \\assert_eq(root.children[0].label, "leaf")
        \\assert_eq(root.children[0].children, [])
        \\assert_eq(other.children[0], root)
        \\assert_eq(other.children[0].children[0], root.children[0])
    ;
    try kit.expectRuns(m ++ "\n" ++ checks);
    try kit.expectRunsWith("load('m', 'Node', 'root', 'other')\n" ++ checks ++
        \\
        \\assert_fails(lambda: root.children.append(1), "cannot append to frozen list")
        \\assert_eq(Node(label = "x").children, root.children)
    , .{ .modules = &.{.{ "m", m }} });
}
