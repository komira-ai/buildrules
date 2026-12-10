//! `partial` (partial.zig): the arguments it was made with go before the call's, a name given twice fails, and how it is written,
//! typed, compared and frozen.

const kit = @import("testkit.zig");

const sum =
    \\def sum(a, b, *args, **kwargs):
    \\    args = (a, b) + args
    \\    return [args, kwargs]
    \\
;

test "a partial's positional arguments go before the call's, its named arguments before the call's" {
    try kit.expectRuns(sum ++
        \\want = [(1, 2, 3), {"other": True, "third": None}]
        \\assert_eq((partial(sum, 1, other=True))(2, 3, third=None), want)
        \\assert_eq((partial(sum, *[1], **{"other": True}))(2, 3, third=None), want)
        \\assert_eq((partial(sum, other=True))(*[1, 2, 3], **{"third": None}), want)
        \\assert_eq((partial(sum))(1, 2, 3, third=None, **{"other": True}), want)
        \\assert_eq(list(partial(sum, other=True)(1, 2, third=None)[1].keys()), ["other", "third"])
        \\assert_eq(partial(len)([1, 2]), 2)
        \\assert_eq(partial(partial(sum, 1), 2)(3), [(1, 2, 3), {}])
    );
}

test "a call that names an argument the partial has fails; a partial needs a function, and calls it only when called" {
    try kit.expectError(sum ++ "partial(sum, 1, k = 2)(2, k = 3)", "partial() got multiple values for argument `k`");
    try kit.expectError("partial()", "partial: missing argument for func");
    try kit.expectError("partial(func = len)", "partial: missing argument for func");
    try kit.expectError("p = partial(1)\np()", "invalid call of non-function (int)");
    try kit.expectError(sum ++ "partial(sum)()", "function sum missing 2 arguments (a, b)");
}

test "a partial is a function: its type, its repr, its equality, and a Callable annotation" {
    try kit.expectRuns(sum ++
        \\p = partial(sum, 1, "a", k = 2, j = [3])
        \\assert_eq(type(p), "function")
        \\assert_eq(repr(p), 'partial(<function sum>, *[1,"a"], **{k:2,j:[3]})')
        \\assert_eq(str(partial(len)), "partial(<built-in function len>, *[], **{})")
        \\assert_eq(p == p, True)
        \\assert_eq(partial(sum) == partial(sum), False)
        \\assert_eq({p: 1}[p], 1)
        \\def accept_callable(f: typing.Callable):
        \\    return f
        \\accept_callable(partial(list, []))
        \\assert_eq(dir(p), [])
    );
}

test "a partial made in a loaded module is frozen with what it holds" {
    try kit.expectRunsWith(
        \\load("m", "p", "held")
        \\assert_eq(p(), [1])
        \\assert_fails(lambda: held.append(2), "cannot append to frozen list")
    , .{ .modules = &.{.{ "m", "held = [1]\ndef f(xs, k = None):\n    return xs\np = partial(f, held, k = held)\n" }} });
}
