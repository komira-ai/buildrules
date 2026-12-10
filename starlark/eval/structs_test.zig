//! `struct` as starlark-rust has it (value.zig, builtins.zig): equality and hashing whatever the order of the fields, ordering by the
//! number of fields then by the fields sorted by name, `repr` of a struct inside itself, the error of a missing field with its
//! suggestion, and the refusal of positional arguments.

const kit = @import("testkit.zig");

test "structs are equal, and hash alike, whatever the order of their fields" {
    try kit.expectRuns(
        \\assert_eq(struct(a = 1, b = 2), struct(b = 2, a = 1))
        \\assert_eq(struct(a = 1, b = 2) == struct(a = 2, b = 1), False)
        \\assert_eq(struct(a = 1) == struct(a = 1, b = 1), False)
        \\assert_eq({struct(a = 1, b = 2): 1}[struct(b = 2, a = 1)], 1)
        \\assert_eq(len({struct(a = 1, b = 2): 1, struct(a = 2, b = 1): 2}), 2)
        \\assert_eq(struct(a = 1, b = 2) in [struct(b = 2, a = 1)], True)
    );
}

test "structs are ordered by their number of fields, then by their fields sorted by name" {
    try kit.expectRuns(
        \\assert_eq(struct(b = 1) < struct(a = 1, x = 1), True)
        \\assert_eq(struct(a = 1, x = 1) > struct(b = 1), True)
        \\assert_eq(struct(a = 1) < struct(b = 1), True)
        \\assert_eq(struct(b = 1, a = 2) < struct(a = 2, b = 3), True)
        \\assert_eq(struct(a = 1, b = 2) <= struct(b = 2, a = 1), True)
        \\assert_eq(struct(a = 1, b = 2) < struct(b = 2, a = 1), False)
        \\assert_eq(sorted([struct(a = 3), struct(a = 1), struct()]), [struct(), struct(a = 1), struct(a = 3)])
    );
    try kit.expectError("struct(a = {}) < struct(a = {1: 2})", "dict < dict not implemented");
    try kit.expectError("struct() < 1", "struct < int not implemented");
    try kit.expectError("json < json", "namespace < namespace not implemented");
}

test "a struct is written struct(a=1, b=[]); one met again inside itself is written struct(...)" {
    try kit.expectRuns(
        \\assert_eq(repr(struct(a=1, b=[])), "struct(a=1, b=[])")
        \\assert_eq(str(struct(a=1, b=[])), "struct(a=1, b=[])")
        \\assert_eq(str(struct(s="x")), 'struct(s="x")')
        \\l = []
        \\s = struct(f=l)
        \\l.append(s)
        \\assert_eq(repr(s), "struct(f=[struct(...)])")
        \\assert_eq(str(s), "struct(f=[struct(...)])")
        \\assert_eq(repr(l), "[struct(f=[...])]")
        \\d = {}
        \\t = struct(d = d, u = struct(d = d))
        \\d["t"] = t
        \\assert_eq(repr(t), 'struct(d={"t": struct(...)}, u=struct(d={"t": struct(...)}))')
        \\assert_eq(repr(struct(x = s, y = s)), "struct(x=struct(f=[struct(...)]), y=struct(f=[struct(...)]))")
    );
}

test "a missing field fails naming the closest one; struct refuses positional arguments" {
    try kit.expectError("struct(grey = 1).gray", "Object of type `struct` has no attribute `gray`, did you mean `grey`?");
    try kit.expectError("struct(grey = 1).blue", "Object of type `struct` has no attribute `blue`");
    try kit.expectError("struct(1)", "Wrong number of positional arguments, expected 0, got 1");
    try kit.expectError("struct(*[1, 2])", "Wrong number of positional arguments, expected 0, got 2");
    try kit.expectRuns(
        \\assert_eq(struct(*[]), struct())
        \\assert_eq(struct(**{"a b": 1}), struct(**{"a b": 1}))
        \\def make_obj():
        \\    return struct(nested = struct(x = 1), name = "test")
        \\obj = make_obj()
        \\assert_eq(f"{obj.nested.x}", "1")
        \\assert_eq(f"{obj.name}", "test")
    );
}
