//! What a module after this one adds to a step's `ctx.actions` (registry.zig, `Options.step_actions`), seen through the fake of the
//! kit (`Hooked`): the methods it adds, what the step reads of what its function returned, and when it finishes.

const std = @import("std");
const kit = @import("kit_test.zig");

/// A callable whose implementation writes its output from what the module added, and returns a function giving its providers.
const top =
    \\def _i(actions, out):
    \\    actions.write(out, actions.hooked)
    \\    return lambda: [P(x = actions.hooked)]
    \\
    \\I = dynamic_actions(impl = _i, attrs = {"out": dynattrs.output()})
    \\
;

test "step: each step, of either form and a step's own, has what the module added on its ctx.actions, which keeps the step's methods (defect: the step's own ctx.actions given)" {
    try kit.expectHooked(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    q = ctx.actions.declare_output("q.txt")
        \\    ctx.actions.dynamic_output_new(I(out = o.as_output()))
        \\    def f(ctx, artifacts, outputs):
        \\        p = outputs[q]
        \\        def g(ctx, artifacts, outputs):
        \\            ctx.actions.write(outputs[p].as_output(), ctx.actions.hooked + " " + repr(ctx.actions))
        \\        ctx.actions.dynamic_output(dynamic = [], outputs = [p.as_output()], f = g)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [q.as_output()], f = f)
    ,
        \\ok
        \\dynamic 0 _i of root//defs.bzl reads [] waits [] binds [{t}/o.txt] captures []
        \\dynamic 1 f of root//defs.bzl reads [] waits [] binds [{t}/q.txt] captures [q]
        \\step 0:
        \\  write o.txt [] -> [{t}/o.txt]: "yes"
        \\  providers Providers([P(x="yes")])
        \\  hook: returned <function lambda>
        \\  hook: finish after 1 records
        \\step 1:
        \\  dynamic 2 g of root//defs.bzl reads [] waits [] binds [{t}/q.txt] captures [p]
        \\  hook: returned None
        \\  hook: finish after 0 records
        \\step 2:
        \\  write q.txt [] -> [{t}/q.txt]: "yes <hooked actions>"
        \\  hook: returned None
        \\  hook: finish after 1 records
    );
}

test "step: what the function returned is read as the module gives it, and without the module as it is (defect: the module's value dropped)" {
    // Without the module, the function the implementation returned is no list of providers, and `hooked` no attribute.
    try kit.expectBodyRefused(
        \\def _r(actions):
        \\    return lambda: [P(x = 1)]
        \\
        \\R = dynamic_actions(impl = _r, attrs = {})
        \\
    , "    ctx.actions.dynamic_output_new(R())", "expected a list of Provider objects, got <function lambda>");
    try kit.expectBodyRefused(top,
        \\    o = ctx.actions.declare_output("o.txt")
        \\    ctx.actions.dynamic_output_new(I(out = o.as_output()))
    , "Object of type `AnalysisActions` has no attribute `hooked`");
}

test "step: a dynamic_output function that returns other than None is refused before the module is given it (defect: the module's value checked in its place)" {
    try kit.expectHooked("",
        \\    o = ctx.actions.declare_output("o.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[o].as_output(), "x")
        \\        return lambda: None
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [o.as_output()], f = f)
    , "error: dynamic_output lambda must return `None`, got: `<function lambda>`");
}
