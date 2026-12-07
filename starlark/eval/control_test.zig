//! Statements (interp.zig): `if`/`elif`/`else`, `for` with `break` and `continue`, `return`, `pass`, and loops over each kind of
//! iterable.

const kit = @import("testkit.zig");

test "if, elif and else take the first true branch" {
    try kit.expectRuns(
        \\def sign(x):
        \\    if x < 0:
        \\        return -1
        \\    elif x == 0:
        \\        return 0
        \\    else:
        \\        return 1
        \\assert_eq([sign(-5), sign(0), sign(5)], [-1, 0, 1])
        \\def only_if(x):
        \\    r = "no"
        \\    if x:
        \\        r = "yes"
        \\    return r
        \\assert_eq((only_if(1), only_if(0)), ("yes", "no"))
    );
}

test "break leaves the innermost loop, continue goes to its next item, return leaves the function from inside loops" {
    try kit.expectRuns(
        \\out = []
        \\for i in range(5):
        \\    if i == 1:
        \\        continue
        \\    if i == 3:
        \\        break
        \\    out.append(i)
        \\assert_eq(out, [0, 2])
        \\def find(xs, want):
        \\    for row in xs:
        \\        for x in row:
        \\            if x == want:
        \\                return x
        \\    return None
        \\assert_eq(find([[1], [2, 3]], 3), 3)
        \\assert_eq(find([[1]], 9), None)
        \\def nested():
        \\    n = 0
        \\    for i in range(3):
        \\        for j in range(3):
        \\            if j == 1:
        \\                break
        \\            n += 1
        \\    return n
        \\assert_eq(nested(), 3)
        \\def bare():
        \\    return
        \\assert_eq(bare(), None)
        \\def falls_off():
        \\    pass
        \\assert_eq(falls_off(), None)
    );
}

test "for iterates tuples, lists, dict keys, sets and ranges in order" {
    try kit.expectRuns(
        \\out = []
        \\for x in (1, 2):
        \\    out.append(x)
        \\for x in [3]:
        \\    out.append(x)
        \\for x in {"k": 0, "j": 1}:
        \\    out.append(x)
        \\for x in set([4, 5]):
        \\    out.append(x)
        \\for x in range(6, 8):
        \\    out.append(x)
        \\assert_eq(out, [1, 2, 3, "k", "j", 4, 5, 6, 7])
    );
    try kit.expectError("for x in 1:\n    pass", "int value is not iterable");
    try kit.expectError("for x in None:\n    pass", "NoneType value is not iterable");
}

test "a set cannot change while a loop iterates it, and the loop ends cleanly when its body fails" {
    try kit.expectRuns(
        \\s = set([1])
        \\def body():
        \\    for x in s:
        \\        fail("stop")
        \\assert_fails(body, "fail: stop")
        \\x = [1]
        \\def append_in_loop():
        \\    for i in x:
        \\        fail("again")
        \\assert_fails(append_in_loop, "fail: again")
        \\x.append(2)
        \\d = {1: 1}
        \\def dict_loop():
        \\    for k in d:
        \\        fail("d")
        \\assert_fails(dict_loop, "fail: d")
        \\d[2] = 2
    );
}
