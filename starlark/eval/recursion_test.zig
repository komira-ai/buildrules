//! Recursion: a function may call itself, directly or through another, as starlark-rust allows (go.rs turns starlark-go's recursion
//! option on); the call depth limit stops a runaway one (limits_test.zig).

const kit = @import("testkit.zig");

test "a recursive function evaluates" {
    try kit.expectRuns(
        \\def fib(n):
        \\    if n < 2:
        \\        return n
        \\    return fib(n - 1) + fib(n - 2)
        \\assert_eq(fib(15), 610)
        \\assert_eq([fib(i) for i in range(12)], [0, 1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89])
    );
}

test "mutually recursive functions, and a recursive lambda, evaluate" {
    try kit.expectRuns(
        \\def even(n):
        \\    return True if n == 0 else odd(n - 1)
        \\def odd(n):
        \\    return False if n == 0 else even(n - 1)
        \\assert_eq(even(10), True)
        \\assert_eq(odd(7), True)
        \\fact = lambda n: 1 if n <= 1 else n * fact(n - 1)
        \\assert_eq(fact(25), 15511210043330985984000000)
    );
}

test "a recursive function that builds nested values and reads its own free variables" {
    try kit.expectRuns(
        \\def tree(depth):
        \\    def node(d):
        \\        return [] if d == depth else [node(d + 1), node(d + 1)]
        \\    return node(0)
        \\assert_eq(tree(2), [[[], []], [[], []]])
    );
}
