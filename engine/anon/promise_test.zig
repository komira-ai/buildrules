//! `Promise`: `map` and `join` on a promise resolved and not yet resolved, what an implementation may return, its type and its refusals.

const std = @import("std");
const kit = @import("kit_test.zig");

/// An anon rule `a` with a string attribute `v`, which gives `P(x = v)`.
const rule_a =
    \\def _a_impl(ctx):
    \\    return [DefaultInfo(), P(x = ctx.attrs.v)]
    \\
    \\a = anon_rule(impl = _a_impl, attrs = {"v": attrs.string()}, artifact_promise_mappings = {})
    \\
;

test "promise: map on a resolved promise calls its function at once (defect: the mapped promise left unresolved)" {
    // The function `map` gets runs once `x.promise` is resolved; the promise it maps then is resolved already.
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "hi"})
        \\    return x.promise.map(lambda p: x.promise.map(lambda q: [DefaultInfo(), OutInfo(out = q[P].x + p[P].x)]))
    , "\"hihi\"");
}

test "promise: join of promises all resolved is resolved at once, in their order (defect: it waits for nothing forever)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    y = ctx.actions.anon_target(a, {"v": "two"})
        \\    def done(ps):
        \\        return y.promise.join(x.promise, y.promise).map(lambda qs: [DefaultInfo(), OutInfo(out = [q[P].x for q in qs])])
        \\    return x.promise.join(y.promise).map(done)
    , "[\"two\", \"one\", \"two\"]");
}

test "promise: a join resolves once its last promise does, whichever that is (defect: resolved by the first)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    m = x.promise.map(lambda p: p[P].x)
        \\    y = ctx.actions.anon_target(a, {"v": "two"})
        \\    return y.promise.join(m).map(lambda vs: [DefaultInfo(), OutInfo(out = [vs[0][P].x, vs[1]])])
    , "[\"two\", \"one\"]");
}

test "promise: a map whose function asks for another anon target has it analysed too (defect: the second never analysed)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    def more(p):
        \\        return ctx.actions.anon_target(a, {"v": p[P].x + "+"}).promise.map(lambda q: [DefaultInfo(), OutInfo(out = q[P].x)])
        \\    return x.promise.map(more)
    , "\"one+\"");
}

test "promise: a promise's type, repr and attributes are Buck2's (defect: another name, or a method missing)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    def typed(p: Promise) -> Promise:
        \\        return p
        \\    p = typed(x.promise)
        \\    return [DefaultInfo(), OutInfo(out = [type(p), repr(p), dir(p), hasattr(p, "map"), isinstance(p, Promise)])]
    , "[\"Promise\", \"promise()\", [\"join\", \"map\"], True, True]");
}

test "promise: map refuses a function it cannot call, and join a value that is no promise (defect: taken, failing later)" {
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    x.promise.map(1)
        \\    return [DefaultInfo()]
    , "map: for parameter func: got int, want typing.Callable");
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    x.promise.join(x.promise, 2)
        \\    return [DefaultInfo()]
    , "join: for parameter args: got int, want Promise");
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    x.promise.join(other = x.promise)
        \\    return [DefaultInfo()]
    , "join: unexpected keyword argument \"other\"");
}

test "promise: an implementation that returns a promise of no providers is refused as any other value (defect: taken)" {
    try kit.expectBodyRefused(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    return x.promise.map(lambda p: 1)
    , "expected a list of Provider objects, got 1");
}

test "promise: a promise a provider holds is frozen with its value (defect: its value left mutable)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    m = x.promise.map(lambda p: [p[P].x])
        \\    return m.map(lambda l: [DefaultInfo(), OutInfo(out = m), P(x = l)])
    , "promise()");
}

test "promise: one not resolved freezes as nothing, and is seen as itself (defect: its missing value read)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const anon = @import("anon.zig");
    const p = try anon.promise.make(arena.allocator());
    @import("starlark_eval").value.freeze(p.toValue());
    try std.testing.expect(anon.promise.seen(p.toValue()).host.ptr == p.toValue().host.ptr);
    try kit.expectWritten(p.toValue(), "promise()");
}

test "promise: a join of a resolved promise and one not yet resolved waits for the second only (defect: resolved at once, or never)" {
    try kit.expectBody(rule_a,
        \\    x = ctx.actions.anon_target(a, {"v": "one"})
        \\    def more(p):
        \\        z = ctx.actions.anon_target(a, {"v": "two"})
        \\        return x.promise.join(z.promise).map(lambda qs: [DefaultInfo(), OutInfo(out = [q[P].x for q in qs])])
        \\    return x.promise.map(more)
    , "[\"one\", \"two\"]");
}

test "promise: join and map are read as attributes, and no other name is one (defect: join missing, or any name taken)" {
    try kit.expectBody(rule_a,
        \\    p = ctx.actions.anon_target(a, {"v": "one"}).promise
        \\    return [DefaultInfo(), OutInfo(out = [type(getattr(p, "join")), type(getattr(p, "map")), hasattr(p, "nope")])]
    , "[\"function\", \"function\", False]");
}

test "promise: map refuses a call without its function, naming it (defect: taken)" {
    try kit.expectBodyRefused(rule_a,
        \\    ctx.actions.anon_target(a, {"v": "one"}).promise.map()
        \\    return [DefaultInfo()]
    , "map: missing argument for func");
}
