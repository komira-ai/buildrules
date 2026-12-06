//! Default values of parameters: evaluated once, when the `def` (or the `lambda`) runs, in the scope it is in; every call that leaves the
//! parameter out shares that one value.

const kit = @import("testkit.zig");

test "a default is evaluated once, when the def runs, not at each call" {
    try kit.expectRuns(
        \\calls = []
        \\def count():
        \\    calls.append(1)
        \\    return len(calls)
        \\def f(x = count()):
        \\    return x
        \\assert_eq(len(calls), 1)
        \\assert_eq(f(), 1)
        \\assert_eq(f(), 1)
        \\assert_eq(f(7), 7)
        \\assert_eq(len(calls), 1)
    );
}

test "a mutable default is one value shared by the calls that use it" {
    try kit.expectRuns(
        \\def f(x = []):
        \\    x.append(len(x))
        \\    return x
        \\f()
        \\f()
        \\assert_eq(f(), [0, 1, 2])
        \\assert_eq(f([]), [0])
    );
}

test "a default is evaluated in the scope of the def, with the value its names have then" {
    try kit.expectRuns(
        \\def outer():
        \\    n = 1
        \\    def inner(x = n):
        \\        return x
        \\    n = 2
        \\    return inner
        \\assert_eq(outer()(), 1)
        \\k = 10
        \\g = lambda y = k: y
        \\k = 20
        \\assert_eq(g(), 10)
    );
}

test "a def whose default fails fails where the default is" {
    try kit.expectError("def f(x = 1 // 0):\n    pass", "floored division by zero");
}

test "the default of a module's function is frozen with the module" {
    try kit.expectErrorWith(
        \\load("lib.star", "f")
        \\f()
    , "cannot append to frozen list", .{ .modules = &.{.{ "lib.star", "def f(x = []):\n    x.append(1)\n" }} });
}
