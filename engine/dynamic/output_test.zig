//! `ctx.actions.dynamic_output(dynamic, inputs, outputs, f)`: registration, what the step's callback is given, what it may bind, nested
//! steps, and the refusals.

const std = @import("std");
const kit = @import("kit_test.zig");

test "dynamic_output: the callback sees the content of the artifact it reads (defect: the step given no content, or another artifact's)" {
    try kit.expectBody("",
        \\    src = ctx.actions.write("in.txt", "hello")
        \\    other = ctx.actions.write("other.txt", "not this one")
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[out].as_output(), artifacts[src].read_string() + "!")
        \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [out.as_output()], f = f)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\write in.txt [] -> [{t}/in.txt]: "hello"
        \\write other.txt [] -> [{t}/other.txt]: "not this one"
        \\dynamic 0 f of root//defs.bzl reads [{t}/in.txt] waits [] binds [{t}/out.txt] captures [out, src]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "hello!"
    );
}

test "dynamic_output: a callback that binds an output the step was not given is refused (defect: stray output accepted)" {
    // An output of the target that an action of the target binds.
    try kit.expectBodyRefused("",
        \\    other = ctx.actions.write("other.txt", "x")
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[out].as_output(), "a")
        \\        ctx.actions.write(other.as_output(), "b")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "attempted to use artifact <build artifact other.txt bound to root//:t ({L})> as the output of an action, but it was already used by another action in root//:t ({L})");
    // The output the step was given, bound as the target's artifact and not as the step's (`outputs[out]`).
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(out.as_output(), "a")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "attempted to use artifact <build artifact out.txt bound to root//:t ({L})> as the output of an action, but it was already used by another action in root//:t ({L})");
    // The same output given to a step the step registers.
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        def g(ctx, artifacts, outputs):
        \\            pass
        \\        ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = g)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "attempted to use artifact <build artifact out.txt bound to root//:t ({L})> as the output of an action, but it was already used by another action in root//:t ({L})");
}

test "dynamic_output: an output the step was given and did not bind fails the step (defect: a step that leaves an output unmade passes)" {
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        pass
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/out.txt");
}

test "dynamic_output: nested dynamic, a step registering another, which runs after it with what it made (defect: a step's own steps lost)" {
    try kit.expectBody("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        mid = ctx.actions.write("mid.txt", "inner")
        \\        o = outputs[out]
        \\        def g(ctx, artifacts, outputs):
        \\            ctx.actions.write(outputs[o].as_output(), artifacts[mid].read_string() + " done")
        \\        ctx.actions.dynamic_output(dynamic = [mid], outputs = [o.as_output()], f = g)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write __dynamic_0__/mid.txt [] -> [{t}/__dynamic_0__/mid.txt]: "inner"
        \\  dynamic 1 g of root//defs.bzl reads [{t}/__dynamic_0__/mid.txt] waits [] binds [{t}/out.txt] captures [o, mid]
        \\step 1:
        \\  write out.txt [] -> [{t}/out.txt]: "inner done"
    );
}

test "dynamic_output: a step whose input never exists waits, naming it (defect: the step run with no content)" {
    try kit.expectBody("",
        \\    gen = ctx.actions.declare_output("gen.txt")
        \\    ctx.actions.run(cmd_args("gen", gen.as_output()), category = "gen")
        \\    res = ctx.actions.declare_output("res.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[res].as_output(), artifacts[gen].read_string())
        \\    ctx.actions.dynamic_output(dynamic = [gen], outputs = [res.as_output()], f = f)
    , &.{},
        \\ok
        \\gen - [] -> [{t}/gen.txt]: "gen" "{t}/gen.txt"
        \\dynamic 0 f of root//defs.bzl reads [{t}/gen.txt] waits [] binds [{t}/res.txt] captures [res, gen]
        \\step 0 waits for {t}/gen.txt
    );
    // Once the action made it, the step runs.
    try kit.expectBody("",
        \\    gen = ctx.actions.declare_output("gen.txt")
        \\    ctx.actions.run(cmd_args("gen", gen.as_output()), category = "gen")
        \\    res = ctx.actions.declare_output("res.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[res].as_output(), artifacts[gen].read_string())
        \\    ctx.actions.dynamic_output(dynamic = [gen], outputs = [res.as_output()], f = f)
    , &.{.{ "{t}/gen.txt", "made" }},
        \\ok
        \\gen - [] -> [{t}/gen.txt]: "gen" "{t}/gen.txt"
        \\dynamic 0 f of root//defs.bzl reads [{t}/gen.txt] waits [] binds [{t}/res.txt] captures [res, gen]
        \\step 0:
        \\  write res.txt [] -> [{t}/res.txt]: "made"
    );
}

test "dynamic_output: a function capturing a value a store cannot keep is refused, naming the variable (defect: the step kept as a closure no store holds)" {
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(c, artifacts, outputs):
        \\        c.actions.write(outputs[out].as_output(), ctx.label.name)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "dynamic_output: the function `f` of `root//defs.bzl` captures `ctx`, a value of type `AnalysisContext`, which a store cannot keep");
}
