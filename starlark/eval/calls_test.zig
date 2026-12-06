//! Calls (call.zig): arguments bound to parameters by Python's rules for each kind of parameter (positional-only, ordinary, `*args`,
//! keyword-only, `**kwargs`), `*args` and `**kwargs` spread at the call, and each way a call can be wrong, in starlark-go's text.

const kit = @import("testkit.zig");

test "positional, named, default, *args and **kwargs arguments are bound by Python's rules" {
    try kit.expectRuns(
        \\def f(a, b = 2, *args, c, d = 4, **kwargs):
        \\    return (a, b, args, c, d, kwargs)
        \\assert_eq(f(1, c = 3), (1, 2, (), 3, 4, {}))
        \\assert_eq(f(1, 5, 6, 7, c = 3, e = 8), (1, 5, (6, 7), 3, 4, {"e": 8}))
        \\assert_eq(f(c = 3, a = 1, d = 9), (1, 2, (), 3, 9, {}))
        \\def g(*, x, y = 2):
        \\    return (x, y)
        \\assert_eq(g(x = 1), (1, 2))
        \\def h(**kw):
        \\    return kw
        \\assert_eq(h(z = 1, a = 2), {"z": 1, "a": 2})
        \\def k(*args):
        \\    return args
        \\assert_eq(k(), ())
        \\assert_eq(k(1, *[2, 3]), (1, 2, 3))
        \\assert_eq(k(*(4,)), (4,))
        \\assert_eq(f(*[1, 2], **{"c": 3, "x": 0}), (1, 2, (), 3, 4, {"x": 0}))
        \\assert_eq((lambda x, y = 1: x + y)(1), 2)
        \\assert_eq((lambda *a, **k: (a, k))(1, b = 2), ((1,), {"b": 2}))
    );
}

test "positional-only parameters, where the dialect has them, take no names" {
    try kit.expectRunsWith(
        \\def f(a, /, b):
        \\    return (a, b)
        \\assert_eq(f(1, 2), (1, 2))
        \\assert_eq(f(1, b = 2), (1, 2))
        \\assert_fails(lambda: f(a = 1, b = 2), "function f got an unexpected keyword argument \"a\"")
        \\def g(a, /, **kw):
        \\    return (a, kw)
        \\assert_eq(g(1, a = 2), (1, {"a": 2}))
    , .{ .dialect = kit.Dialect.all_options });
}

test "arguments are evaluated in the order they are written" {
    try kit.expectRuns(
        \\order = []
        \\def note(x):
        \\    order.append(x)
        \\    return x
        \\def f(*args, **kwargs):
        \\    pass
        \\f(note(1), x = note(3), *note([2]), **note({"y": 4}))
        \\assert_eq(order, [1, 3, [2], {"y": 4}])
    );
}

test "too many positional arguments, a missing one, a duplicate and an unknown name fail in starlark-go's text" {
    try kit.expectError("def f(a, b):\n    pass\nf(1, 2, 3)", "function f accepts at most 2 positional arguments (3 given)");
    try kit.expectError("def f(a, *, b):\n    pass\nf(1, 2)", "function f accepts at most 1 positional arguments (2 given)");
    try kit.expectError("def f(a, b, c):\n    pass\nf(1)", "function f missing 2 arguments (b, c)");
    try kit.expectError("def f(a, *, b):\n    pass\nf(1)", "function f missing 1 argument (b)");
    try kit.expectError("def f(a):\n    pass\nf(1, a = 2)", "function f got multiple values for parameter \"a\"");
    try kit.expectError("def f(**kw):\n    pass\nf(a = 1, **{\"a\": 2})", "function f got multiple values for parameter \"a\"");
    try kit.expectError("def f(a):\n    pass\nf(b = 1)", "function f got an unexpected keyword argument \"b\"");
    try kit.expectError("def f(*args):\n    pass\nf(args = 1)", "function f got an unexpected keyword argument \"args\"");
    try kit.expectError("def f(**kwargs):\n    pass\nf(kwargs = 1, **{\"kwargs\": 2})", "function f got multiple values for parameter \"kwargs\"");
    try kit.expectError("(lambda: 1)(2)", "function lambda accepts at most 0 positional arguments (1 given)");
}

test "*args must be iterable and **kwargs a dict with string keys" {
    try kit.expectError("def f(*a):\n    pass\nf(*1)", "argument after *: got int, want iterable");
    try kit.expectError("def f(**a):\n    pass\nf(**[1])", "argument after ** must be a dict, not list");
    try kit.expectError("def f(**a):\n    pass\nf(**{1: 2})", "keywords must be strings, not int");
}

test "only functions, builtins and methods can be called" {
    try kit.expectError("1()", "invalid call of non-function (int)");
    try kit.expectError("x = None\nx(1)", "invalid call of non-function (NoneType)");
    try kit.expectError("[]()", "invalid call of non-function (list)");
}

test "a builtin refuses named arguments it does not take, and the wrong count of positional ones" {
    try kit.expectError("len(x = 1)", "len: unexpected keyword argument \"x\"");
    try kit.expectError("len()", "len: missing argument for a");
    try kit.expectError("len(1, 2)", "len: got 2 arguments, want at most 1");
    try kit.expectError("repr()", "repr: missing argument for a");
    try kit.expectError("range(1, 2, 3, 4)", "range: got 4 arguments, want at most 3");
}

test "a function's frame lives on when a nested function reads it, and the nested function sees later assignments" {
    try kit.expectRuns(
        \\def counter():
        \\    box = [0]
        \\    def inc():
        \\        box[0] += 1
        \\        return box[0]
        \\    return inc
        \\c = counter()
        \\c()
        \\assert_eq(c(), 2)
        \\def late():
        \\    def get():
        \\        return v
        \\    v = 1
        \\    return get
        \\assert_eq(late()(), 1)
        \\def three():
        \\    a = 1
        \\    def two():
        \\        def one():
        \\            return a
        \\        return one
        \\    return two()()
        \\assert_eq(three(), 1)
        \\def unset():
        \\    def get():
        \\        return w
        \\    r = get
        \\    w = 1
        \\    return r
        \\assert_eq(unset()(), 1)
        \\def early():
        \\    def get():
        \\        return u
        \\    get()
        \\    u = 1
        \\assert_fails(early, "local variable u referenced before assignment")
    );
}

test "a call missing many arguments names each of them" {
    const std = @import("std");
    const a = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(a);
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(a);
    for (0..60) |i| try names.print(a, "{s}p{d:0>2}", .{ if (i == 0) "" else ", ", i });
    try src.print(a, "def f({s}):\n    pass\nf()", .{names.items});
    const want = try std.fmt.allocPrint(a, "function f missing 60 arguments ({s})", .{names.items});
    defer a.free(want);
    try kit.expectError(src.items, want);
}

test "a function whose frame a nested function reads, called with the wrong arguments, fails as any other" {
    try kit.expectError("def f(x):\n    return lambda: x\nf()", "function f missing 1 argument (x)");
    try kit.expectError("def f(x):\n    return lambda: x\nf(1, 2)", "function f accepts at most 1 positional arguments (2 given)");
}

test "a builtin or a bound method given a name by a name and by ** fails naming itself and the argument" {
    try kit.expectError("dict(a = 1, **{'a': 2})", "dict: duplicate keyword arg: \"a\"");
    try kit.expectError("dict({'b': 3}, a = 4, **dict(a = 5))", "dict: duplicate keyword arg: \"a\"");
    try kit.expectError("[].append(1, x = 1, **{'x': 2})", "append: duplicate keyword arg: \"x\"");
    try kit.expectError("def f(a):\n    pass\nf(a = 1, **{'a': 2})", "function f got multiple values for parameter \"a\"");
    try kit.expectRuns("assert_eq(dict(a = 1, **{'b': 2}), {'a': 1, 'b': 2})");
}
