//! What engine/actions gives a later module (engine/dynamic): methods it adds to `ctx.actions` (`Actions.extension`), and the input
//! an action records for an output a dynamic step produces.

const kit = @import("kit_test.zig");

test "actions: methods a later module adds are found and listed with this module's own, and called with ctx.actions" {
    try kit.expectBody(
        \\    before = dir(ctx.actions)
        \\    test_extend(ctx.actions)
        \\    o = ctx.actions.declare_output("o")
        \\    out = [len(before), len(dir(ctx.actions)), [n for n in dir(ctx.actions) if n not in before], hasattr(ctx.actions, "bind_dynamic"), hasattr(ctx.actions, "nothing"), ctx.actions.bind_dynamic(o, 1)]
        \\
    ,
        \\[13, 15, ["bind_dynamic", "step_output"], True, False, <build artifact o bound to root//:t ({L})>]
    );
}

test "actions: an action reading an output bound to a dynamic step records it as the step's, and one a step's action makes as that action of the step (defect: the read recorded as of an action of the target)" {
    try kit.expectBody(
        \\    test_extend(ctx.actions)
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.bind_dynamic(o, 1)
        \\    ctx.actions.copy_file("c", o)
        \\    s = ctx.actions.step_output(2, "s")
        \\    ctx.actions.copy_file("d", s)
        \\
    ,
        \\ok
        \\copy c [out {t}/o dynamic 1] -> [{t}/c file_or_directory]: copy
        \\copy d [out {t}/__dynamic_2__/s dynamic 2 #0] -> [{t}/d file_or_directory]: copy
    );
}
