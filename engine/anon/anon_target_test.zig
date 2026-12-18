//! `ctx.actions.anon_target` and `anon_targets`: one analysis for one key, what the anon target's analysis is given, the promises they
//! give, and the refusals.

const std = @import("std");
const kit = @import("kit_test.zig");

/// An anon rule `a` with a string attribute `v`: it writes `a.txt` holding `v` (with no content-based path), and gives `P(x = v)`; its
/// mapping `out` is that output.
const rule_a =
    \\def _a_impl(ctx):
    \\    out = ctx.actions.write("a.txt", ctx.attrs.v, has_content_based_path = False)
    \\    return [DefaultInfo(default_output = out), P(x = ctx.attrs.v)]
    \\
    \\a = anon_rule(impl = _a_impl, attrs = {"v": attrs.string(default = "d")}, artifact_promise_mappings = {
    \\    "out": lambda p: p[DefaultInfo].default_outputs[0],
    \\})
    \\
;

test "anon_target: two requests with equal attrs run the impl once (defect: it runs twice)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "hi"})
        \\    y = ctx.actions.anon_target(a, {"v": "hi"})
        \\    return x.promise.join(y.promise).map(lambda ps: [DefaultInfo(), OutInfo(out = [ps[0][P].x, ps[1][P].x])])
    ,
        \\["hi", "hi"]
        \\write a.txt [] -> [out/anon/a__{#0}/a.txt]: "hi"
    );
}

test "anon_target: requests with different attrs are analysed apart (defect: the second given the first's providers)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    y = ctx.actions.anon_target(a, {"v": "two"})
        \\    return x.promise.join(y.promise).map(lambda ps: [DefaultInfo(), OutInfo(out = [ps[0][P].x, ps[1][P].x])])
    ,
        \\["one", "two"]
        \\write a.txt [] -> [out/anon/a__{#0}/a.txt]: "one"
        \\write a.txt [] -> [out/anon/a__{#1}/a.txt]: "two"
    );
}

test "promise: a promise's map resolves with the anon target's providers (defect: the mapped promise never resolves)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "hi"})
        \\    return x.promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x + "!")])
    ,
        \\"hi!"
        \\write a.txt [] -> [out/anon/a__{#0}/a.txt]: "hi"
    );
}

test "anon_target: an attr whose value cannot be hashed is refused, the attr named (defect: a function taken as an attribute)" {
    try kit.expectBodyRefused(
        \\def _b_impl(ctx):
        \\    return [DefaultInfo()]
        \\
        \\b = anon_rule(impl = _b_impl, attrs = {"v": attrs.any()}, artifact_promise_mappings = {})
        \\
        \\def f():
        \\    pass
        \\
    ,
        \\    ctx.actions.anon_target(b, {"v": f})
        \\    return [DefaultInfo()]
    , "Error coercing attribute `v`\n\nCaused by:\n    Cannot coerce value of type `function` to any: `<function f>`");
}

test "assert_short_path: a promised artifact whose short path is not the one asserted is refused (defect: the mismatch passes)" {
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {})
        \\    ctx.actions.assert_short_path(x.artifact("out"), short_path = "b.txt")
        \\    return [DefaultInfo()]
    , "assert_short_path() was called with `short_path = b.txt`, but it did not match the artifact's actual short path: `a.txt`");
}

test "assert_short_path: the asserted short path is the promise artifact's before the anon target is analysed (defect: refused)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {})
        \\    y = ctx.actions.assert_short_path(x.artifact("out"), short_path = "a.txt")
        \\    c = ctx.actions.write("c.txt", y)
        \\    return [DefaultInfo(), OutInfo(out = [y.short_path, y.basename, y.extension, y.is_source])]
    ,
        \\["a.txt", "a.txt", ".txt", False]
        \\write c.txt [] -> [{t}/c.txt]: "out/anon/a__{#0}/a.txt"
        \\write a.txt [] -> [out/anon/a__{#0}/a.txt]: "d"
    );
}
