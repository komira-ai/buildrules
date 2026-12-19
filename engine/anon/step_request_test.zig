//! Anon targets a dynamic step of engine/dynamic asks for (registry.zig, `stepActions`), and an anon target's attribute that is another
//! anon target's request (attr.zig, cache.zig): the step's analysis runs them, their outputs are theirs, the step's own outputs are held
//! to the step's rules, a request resolves before the request that names it within one run of the step, and equal requests are one
//! analysis in the job.

const std = @import("std");
const kit = @import("kit_test.zig");

/// An anon rule `u`: `v` a string, `deps` a dict of dependencies, `src` an optional dependency. It writes `<v>.txt` holding `v`, `<-`
/// and the `x` of each dependency, and gives `P(x = "<v>(<name>=<x>,...)")`; `v = "bad"` fails its analysis. Its mapping `out` is that
/// output.
const rule_u =
    \\def _u_impl(ctx):
    \\    if ctx.attrs.v == "bad":
    \\        fail("u: bad")
    \\    deps = ",".join([k + "=" + d[P].x for k, d in ctx.attrs.deps.items()])
    \\    src = "" if ctx.attrs.src == None else " src=" + ctx.attrs.src[P].x
    \\    out = ctx.actions.write(ctx.attrs.v + ".txt", ctx.attrs.v + "<-" + deps + src, has_content_based_path = False)
    \\    return [DefaultInfo(default_output = out), P(x = ctx.attrs.v + "(" + deps + ")")]
    \\
    \\u = anon_rule(impl = _u_impl, attrs = {
    \\    "v": attrs.string(),
    \\    "deps": attrs.dict(attrs.string(), attrs.dep(), default = {}),
    \\    "src": attrs.option(attrs.dep(), default = None),
    \\}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
;

/// `rule_u`, and the callable `N` (engine/dynamic's `dynamic_actions`), whose step asks for `u` with `v = "two"` and writes its output
/// from the providers of that.
const top = rule_u ++
    \\def _n(actions, out):
    \\    def done(p):
    \\        actions.write(out, p[P].x)
    \\        return [OutInfo(out = "step " + p[P].x)]
    \\    return actions.anon_target(u, {"v": "two"}).promise.map(done)
    \\
    \\N = dynamic_actions(impl = _n, attrs = {"out": dynattrs.output()})
    \\
;

test "step: a request from a dynamic step is analysed, in either form and in a step's own step, and the step reads what it gives (defect: the step has no anon_target, or the request never analysed)" {
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    m = ctx.actions.declare_output("m.txt")
        \\    n = ctx.actions.declare_output("n.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        x = ctx.actions.anon_target(u, {"v": "one"})
        \\        ctx.actions.copy_file(outputs[o].as_output(), x.artifact("out"))
        \\        mm = outputs[m]
        \\        def g(ctx, artifacts, outputs):
        \\            ctx.actions.anon_target(u, {"v": "three"}).promise.map(lambda p: ctx.actions.write(outputs[mm].as_output(), p[P].x))
        \\        ctx.actions.dynamic_output(dynamic = [], outputs = [mm.as_output()], f = g)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output(), m.as_output()], f = f)
        \\    ctx.actions.dynamic_output_new(N(out = n.as_output()))
        \\    return [DefaultInfo()]
    ,
        \\ok
        \\step 0:
        \\  copy o.txt [out out/anon/u__{#0}/one.txt (anon//:u (anon: {#0}) (<unspecified>)) #0] -> [{t}/o.txt]: copy
        \\  write one.txt [] -> [out/anon/u__{#0}/one.txt]: "one<-"
        \\step 1:
        \\  write n.txt [] -> [{t}/n.txt]: "two()"
        \\  write two.txt [] -> [out/anon/u__{#1}/two.txt]: "two<-"
        \\  providers Providers([OutInfo(out="step two()")])
        \\step 2:
        \\  write m.txt [] -> [{t}/m.txt]: "three()"
        \\  write three.txt [] -> [out/anon/u__{#2}/three.txt]: "three<-"
    , &.{});
}

test "step: the request's outputs are the request's, and a stray output of the step itself is still refused (defect: the step's outputs checked against the request's, or a stray output taken)" {
    // The request binds its own output, owned by it; the step binds its own.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        x = ctx.actions.anon_target(u, {"v": "one"})
        \\        x.promise.map(lambda p: ctx.actions.write(outputs[o].as_output(), repr(p[DefaultInfo].default_outputs[0])))
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    ,
        \\ok
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "<build artifact one.txt bound to anon//:u (anon: {#0}) (<unspecified>)>"
        \\  write one.txt [] -> [out/anon/u__{#0}/one.txt]: "one<-"
    , &.{});
    // The step cannot bind the request's output.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[o].as_output(), "o")
        \\        x = ctx.actions.anon_target(u, {"v": "one"})
        \\        x.promise.map(lambda p: ctx.actions.write(p[DefaultInfo].default_outputs[0].as_output(), "x"))
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: attempted to use artifact <build artifact one.txt bound to anon//:u (anon: {#0}) (<unspecified>)> as the output of an action, but it was already used by another action in anon//:u (anon: {#0}) (<unspecified>)", &.{});
    // Nor the promise of one.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(ctx.actions.anon_target(u, {"v": "one"}).artifact("out").as_output(), "x")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: attempted to use promise artifact <promise artifact declared at @> as the output of an action, but only declared artifacts can be used as an output", &.{"ctx.actions.anon_target(u, {\"v\": \"one\"}).artifact(\"out\")"});
    // An output of the target the step was not given is refused, a request beside it.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    other = ctx.actions.write("other.txt", "x")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.anon_target(u, {"v": "one"})
        \\        ctx.actions.write(outputs[o].as_output(), "a")
        \\        ctx.actions.write(other.as_output(), "b")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: attempted to use artifact <build artifact other.txt bound to root//:t ({L})> as the output of an action, but it was already used by another action in root//:t ({L})", &.{});
    // An output the step was given and left unbound fails it, though the request bound its own.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.anon_target(u, {"v": "one"})
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o.txt", &.{});
    // So does one the step declared and did not bind.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.anon_target(u, {"v": "one"})
        \\        ctx.actions.write(outputs[o].as_output(), "a")
        \\        ctx.actions.declare_output("stray.txt")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/__dynamic_0__/stray.txt", &.{});
}

test "step: an attribute that is another request resolves in dependency order in one round (defect: the requester analysed first, given no providers, or the step waiting a round per level)" {
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        a = ctx.actions.anon_target(u, {"v": "a"})
        \\        b = ctx.actions.anon_target(u, {"v": "b", "deps": {"a": a}})
        \\        c = ctx.actions.anon_target(u, {"v": "c", "deps": {"b": b}, "src": a})
        \\        c.promise.map(lambda p: ctx.actions.write(outputs[o].as_output(), p[P].x))
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    ,
        \\ok
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "c(b=b(a=a()))"
        \\  write a.txt [] -> [out/anon/u__{#0}/a.txt]: "a<-"
        \\  write b.txt [] -> [out/anon/u__{#1}/b.txt]: "b<-a=a()"
        \\  write c.txt [] -> [out/anon/u__{#2}/c.txt]: "c<-b=b(a=a()) src=a()"
    , &.{});
    // The same from the target's own analysis, with no step.
    try kit.expectBody(rule_u,
        \\    a = ctx.actions.anon_target(u, {"v": "a"})
        \\    b = ctx.actions.anon_target(u, {"v": "b", "deps": {"a": a}})
        \\    return b.promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    ,
        \\"b(a=a())"
        \\write a.txt [] -> [out/anon/u__{#0}/a.txt]: "a<-"
        \\write b.txt [] -> [out/anon/u__{#1}/b.txt]: "b<-a=a()"
    );
    // A request whose dependency fails fails the step with the dependency's error.
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.anon_target(u, {"v": "c", "deps": {"b": ctx.actions.anon_target(u, {"v": "bad"})}})
        \\        ctx.actions.write(outputs[o].as_output(), "o")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    , "error: fail: u: bad", &.{});
}

test "step: equal requests share one analysis, in the step, with the target's, and as dependencies, and a dependency's attributes are in its requester's key (defect: a request analysed twice, or two requesters with different dependencies made one)" {
    try kit.expectSteps(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.anon_target(u, {"v": "t"})
        \\    def f(ctx, artifacts, outputs):
        \\        a1 = ctx.actions.anon_target(u, {"v": "a"})
        \\        a2 = ctx.actions.anon_target(u, {"v": "a"})
        \\        b1 = ctx.actions.anon_target(u, {"v": "b", "deps": {"a": a1}})
        \\        b2 = ctx.actions.anon_target(u, {"v": "b", "deps": {"a": a2}})
        \\        b3 = ctx.actions.anon_target(u, {"v": "b", "deps": {"a": ctx.actions.anon_target(u, {"v": "z"})}})
        \\        t = ctx.actions.anon_target(u, {"v": "t"})
        \\        b1.promise.join(b2.promise, b3.promise, t.promise).map(lambda ps: ctx.actions.write(outputs[o].as_output(), " ".join([p[P].x for p in ps])))
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
        \\    return [DefaultInfo()]
    ,
        \\ok
        \\write t.txt [] -> [out/anon/u__{#0}/t.txt]: "t<-"
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "b(a=a()) b(a=a()) b(a=z()) t()"
        \\  write a.txt [] -> [out/anon/u__{#1}/a.txt]: "a<-"
        \\  write b.txt [] -> [out/anon/u__{#2}/b.txt]: "b<-a=a()"
        \\  write z.txt [] -> [out/anon/u__{#3}/z.txt]: "z<-"
        \\  write b.txt [] -> [out/anon/u__{#4}/b.txt]: "b<-a=z()"
    , &.{});
}
