//! What a step's function captures: each variable of an enclosing function it reads, found in every form of expression and statement,
//! once each, in the order the function's text reads them; and none of its own locals, globals or builtins.

const std = @import("std");
const kit = @import("kit_test.zig");

/// The step a `dynamic_output` with the function `f` defined in `body` registers, its steps not run.
fn expectCaptures(comptime top: []const u8, comptime body: []const u8, comptime captures: []const u8) !void {
    try expectCapturesNamed("f", top, body, captures);
}

/// `expectCaptures`, the step's function written `name` in its record (`lambda` for a lambda).
fn expectCapturesNamed(comptime name: []const u8, comptime top: []const u8, comptime body: []const u8, comptime captures: []const u8) !void {
    const fs = comptime kit.one(top, body ++ "\n    out = ctx.actions.declare_output(\"out.txt\")\n    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)\n");
    try kit.expectOutcomeOf(&fs, "//:t", &.{}, false, "<build artifact out.txt bound to root//:t ({L})>\ndynamic 0 " ++ name ++ " of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [" ++ captures ++ "]");
}

test "capture: every expression form reads the variables it names (defect: a variable the function reads left out of the step's record)" {
    try expectCaptures("G = 1\n",
        \\    e1, e2, e3, e4, e5, e6, e7, e8, e9, e10 = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
        \\    e11, e12, e13, e14, e15, e16, e17, e18, e19, e20 = [1], 2, 3, 4, 5, 6, 7, 8, 9, 10
        \\    e21, e22, e23, e24, e25, e26, e27, e28 = 1, 2, 3, 4, 5, 6, 7, 8
        \\    def f(c, artifacts, outputs):
        \\        own = G
        \\        x = (e1, own)
        \\        x = [e2, len]
        \\        x = e3.real
        \\        x = str(e4, k = e5, *e11, **e6)
        \\        x = e7[e8]
        \\        x = e11[e12:e13:e14]
        \\        x = e11[:]
        \\        x = lambda y = e15: e16 + y
        \\        x = (not e17, -e18, +e19, ~e20)
        \\        x = e21 * e22
        \\        x = e23 if e24 else e25
        \\        x = {e26: e27}
        \\        x = [z for z in e11 if z]
        \\        x = {z: e28 for z in e11 for w in e11}
        \\        x = f"{e1} {e2}"
        \\        x = 1
    ,
        "e1, e2, e3, e4, e5, e11, e6, e7, e8, e12, e13, e14, e15, e16, e17, e18, e19, e20, e21, e22, e24, e23, e25, e26, e27, e28");
}

test "capture: every statement form reads the variables it names, and an assigned name is a local" {
    try expectCaptures("",
        \\    s1, s2, s3, s4, s5, s6, s7, s8, s9 = 1, [2], 3, {}, 5, 6, 7, [8], 9
        \\    s11, s13, s14 = 11, 13, 14
        \\    def f(c, artifacts, outputs):
        \\        s1
        \\        local = s2
        \\        local += s3
        \\        s4[s5] = 1
        \\        a, (b, s4[s6]) = 1, (2, 3)
        \\        typed: int = s7
        \\        if s7:
        \\            pass
        \\        if s9:
        \\            pass
        \\        else:
        \\            pass
        \\        for i in s8:
        \\            if i:
        \\                break
        \\            continue
        \\        def g(p: int = s11) -> int:
        \\            return s13
        \\        return s14
    ,
        "s1, s2, s3, s4, s5, s6, s7, s9, s8, s11, s13, s14");
}

test "capture: a variable of a function further out is found through each frame, and one not yet assigned is no capture" {
    try expectCaptures(
        \\def _outer():
        \\    far = 1
        \\    def _mid():
        \\        near = 2
        \\        def f(ctx, artifacts, outputs):
        \\            [far, near, later]
        \\            def g():
        \\                return far + near
        \\            return None
        \\        if False:
        \\            later = 3
        \\        return f
        \\    return _mid()
        \\
    ,
        \\    f = _outer()
    , "far, near");
}

test "capture: a function's body that is one expression, a lambda, reads what it names" {
    try expectCapturesNamed("lambda", "",
        \\    v = 1
        \\    f = lambda ctx, artifacts, outputs: [v, v]
    , "v");
}

test "capture: a value of x[a, b] reads both indices" {
    // `x[a, b]` is an index by a tuple; its parts are read as any expression's.
    try expectCaptures("",
        \\    d = {(1, 2): 3}
        \\    i, j = 1, 2
        \\    def f(ctx, artifacts, outputs):
        \\        d[i, j]
    , "d, i, j");
}

test "capture: a default a store can keep is kept, and one it cannot is refused, naming the parameter" {
    try expectCaptures("",
        \\    def f(ctx, artifacts, outputs, extra = 1):
        \\        pass
    , "");
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs, extra = lambda: 1):
        \\        pass
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "dynamic_output: the function `f` of `root//defs.bzl` has a default for `extra`, a value of type `function`, which a store cannot keep");
}

test "capture: a nested function reading a local or a parameter of the step's function captures nothing for it" {
    try expectCaptures("",
        \\    def f(c, artifacts, outputs):
        \\        own = 1
        \\        g = lambda: own
        \\        h = lambda: c
        \\        def k():
        \\            return [own, artifacts]
    , "");
}

test "capture: an attribute assigned, and parameters after a `*`, read what they name" {
    try expectCaptures("",
        \\    t1, t2, t3, t4, t5 = struct(a = 1), [1], 3, 4, 5
        \\    def f(c, artifacts, outputs):
        \\        t1.a = 1
        \\        for t1.a in t2:
        \\            pass
        \\        def g(a, b = t3, *, d = t4):
        \\            pass
        \\        x = lambda *, k = t5: k
    , "t1, t2, t3, t4, t5");
}
