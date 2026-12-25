//! Registering a step with `dynamic_output` and what the analysis records of it: the refusals of its arguments, a step's output read
//! by an action of the target, binding the same output twice, the numbers of steps, and the paths of outputs a step declares.

const std = @import("std");
const kit = @import("kit_test.zig");
const dynamic = @import("dynamic.zig");

const out_decl = "    out = ctx.actions.declare_output(\"out.txt\")\n    def f(ctx, artifacts, outputs):\n        ctx.actions.write(outputs[out].as_output(), \"x\")\n";

test "dynamic_output: arguments of other types, and an empty list of outputs, are refused (defect: a step registered that binds nothing)" {
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [], f = f)", "Output list may not be empty");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = 1, outputs = [out.as_output()], f = f)", "dynamic_output: for parameter dynamic: got int, want list[Artifact] | tuple[Artifact, ...]");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [\"a\"], outputs = [out.as_output()], f = f)", "dynamic_output: for parameter dynamic: got list, want list[Artifact] | tuple[Artifact, ...]");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], inputs = 1, outputs = [out.as_output()], f = f)", "dynamic_output: for parameter inputs: got int, want None | list[Artifact] | tuple[Artifact, ...]");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [out], f = f)", "dynamic_output: for parameter outputs: got list, want list[OutputArtifact] | tuple[OutputArtifact, ...]");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = 1)", "dynamic_output: `f` must be a function made by `def` or `lambda`, got 1");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = len)", "dynamic_output: `f` must be a function made by `def` or `lambda`, got <built-in function len>");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output([], [out.as_output()], f)", "dynamic_output: got 3 arguments, want at most 0");
    try kit.expectBodyRefused("", out_decl ++ "    ctx.actions.dynamic_output(outputs = [out.as_output()], f = f)", "dynamic_output: missing argument for dynamic");
}

test "dynamic_output: inputs, None or artifacts, and tuples are taken, and an artifact listed twice is read once" {
    try kit.expectBody("", out_decl ++
        \\    src = ctx.actions.write("in.txt", "i")
        \\    ctx.actions.dynamic_output(dynamic = (src, src), inputs = [src], outputs = (out.as_output(),), f = f)
        \\    o2 = ctx.actions.declare_output("o2.txt")
        \\    def g(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[o2].as_output(), "y")
        \\    ctx.actions.dynamic_output(dynamic = [], inputs = None, outputs = [o2.as_output()], f = g)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\write in.txt [] -> [{t}/in.txt]: "i"
        \\dynamic 0 f of root//defs.bzl reads [{t}/in.txt] waits [] binds [{t}/out.txt] captures [out]
        \\dynamic 1 g of root//defs.bzl reads [] waits [] binds [{t}/o2.txt] captures [o2]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "x"
        \\step 1:
        \\  write o2.txt [] -> [{t}/o2.txt]: "y"
    );
}

test "dynamic_output: an action of the target reads a step's output as an output of that step, the action it is made by named once the step ran (defect: the read recorded as of an action that does not exist)" {
    try kit.expectBody("", out_decl ++
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
        \\    c = ctx.actions.declare_output("c")
        \\    ctx.actions.run(cmd_args("cat", out, c.as_output()), category = "cat")
        \\    c2 = ctx.actions.declare_output("c2")
        \\    ctx.actions.run(cmd_args("cat", out, c2.as_output()), category = "cat2")
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\cat - [out {t}/out.txt dynamic 0] -> [{t}/c]: "cat" "{t}/out.txt" "{t}/c"
        \\cat2 - [out {t}/out.txt dynamic 0] -> [{t}/c2]: "cat" "{t}/out.txt" "{t}/c2"
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "x"
    );
    // In a step, an action reading an output an earlier action of the same step made names that action.
    try kit.expectBody("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        m = ctx.actions.write("m.txt", "m")
        \\        ctx.actions.run(cmd_args("cp", m, outputs[out].as_output()), category = "cp")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write __dynamic_0__/m.txt [] -> [{t}/__dynamic_0__/m.txt]: "m"
        \\  cp - [out {t}/__dynamic_0__/m.txt dynamic 0 #0] -> [{t}/out.txt]: "cp" "{t}/__dynamic_0__/m.txt" "{t}/out.txt"
    );
}

test "dynamic_output: an output bound to a step is refused to an action and to another step, and an output bound to an action is refused to a step (defect: one output made twice)" {
    try kit.expectBodyRefused("", out_decl ++
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
        \\    ctx.actions.write(out.as_output(), "y")
    , "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/out.txt`, action: (target: `root//:t ({L})`, id: `dynamic 0`)");
    try kit.expectBodyRefused("", out_decl ++
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/out.txt`, action: (target: `root//:t ({L})`, id: `dynamic 0`)");
    try kit.expectBodyRefused("", out_decl ++
        \\    ctx.actions.write(out.as_output(), "y")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/out.txt`, action: (target: `root//:t ({L})`, id: `0`)");
    // The same output listed twice in one call is bound once.
    try kit.expectBody("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output(), out.as_output()], f = f)", &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "x"
    );
}

test "dynamic_output: an output read before anything binds it, and a step's input that is an unbound output, are refused" {
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    other = ctx.actions.declare_output("other.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        pass
        \\    ctx.actions.dynamic_output(dynamic = [other], outputs = [out.as_output()], f = f)
    , "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/other.txt");
}

test "dynamic_output: the callback must return None, and is called with ctx, the artifact values and the outputs" {
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[out].as_output(), "x")
        \\        return 1
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "dynamic_output lambda must return `None`, got: `1`");
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx):
        \\        pass
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "function f accepts at most 1 positional arguments (3 given)");
    try kit.expectBody("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    src = ctx.actions.write("in.txt", "i")
        \\    def f(c, artifacts, outputs):
        \\        c.actions.write(outputs[out].as_output(), repr([c.label, type(c), sorted(dir(c.actions))[:2], artifacts, outputs]))
        \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [out.as_output()], f = f)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\write in.txt [] -> [{t}/in.txt]: "i"
        \\dynamic 0 f of root//defs.bzl reads [{t}/in.txt] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "[root//:t ({L}), \"AnalysisContext\", [\"artifact_tag\", \"cas_artifact\"], {<build artifact in.txt bound to root//:t ({L})>: <build artifact in.txt bound to root//:t ({L})>}, {<build artifact out.txt bound to root//:t ({L})>: <build artifact out.txt declared at root//defs.bzl:6:11-48>}]"
    );
}

test "dynamic_output: an output a step declares lives below __dynamic_<n>__, and a step's own step is numbered after every step of the target" {
    try kit.expectBody("",
        \\    a = ctx.actions.declare_output("a")
        \\    b = ctx.actions.declare_output("b")
        \\    def f(ctx, artifacts, outputs):
        \\        x = ctx.actions.declare_output("d", "x.txt")
        \\        ctx.actions.write(x, "x")
        \\        def g(ctx, artifacts, outputs):
        \\            ctx.actions.write(outputs[a].as_output(), "a")
        \\        ctx.actions.dynamic_output(dynamic = [x], outputs = [outputs[a].as_output()], f = g)
        \\    def h(ctx, artifacts, outputs):
        \\        ctx.actions.write(outputs[b].as_output(), "b")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [a.as_output()], f = f)
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [b.as_output()], f = h)
    , &.{},
        \\ok
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/a] captures [a]
        \\dynamic 1 h of root//defs.bzl reads [] waits [] binds [{t}/b] captures [b]
        \\step 0:
        \\  write __dynamic_0__/d/x.txt [] -> [{t}/__dynamic_0__/d/x.txt]: "x"
        \\  dynamic 2 g of root//defs.bzl reads [{t}/__dynamic_0__/d/x.txt] waits [] binds [{t}/a] captures [a]
        \\step 1:
        \\  write b [] -> [{t}/b]: "b"
        \\step 2:
        \\  write a [] -> [{t}/a]: "a"
    );
}

test "dynamic_output: without its steps run, an analysis records each step and its reads, and stops at none of them" {
    const fs = comptime kit.one("", out_decl ++ "    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)\n");
    try kit.expectOutcomeOf(&fs, "//:t", &.{}, false,
        \\<build artifact out.txt bound to root//:t ({L})>
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
    );
}

test "step: a step run before the step whose value it reads waits for that step, and one whose input no action made waits for that input, its record named (defect: the step run without what it reads)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime kit.one(
        \\def _a_impl(actions, out):
        \\    actions.write(out, "a")
        \\    return []
        \\
        \\A = dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})
        \\
        \\def _b_impl(actions, v, src, out):
        \\    actions.write(out, src.read_string())
        \\    return []
        \\
        \\B = dynamic_actions(impl = _b_impl, attrs = {"v": dynattrs.dynamic_value(), "src": dynattrs.artifact_value(), "out": dynattrs.output()})
        \\
    ,
        \\    a = ctx.actions.declare_output("a.txt")
        \\    b = ctx.actions.declare_output("b.txt")
        \\    gen = ctx.actions.declare_output("gen.txt")
        \\    ctx.actions.run(cmd_args("gen", gen.as_output()), category = "gen")
        \\    va = ctx.actions.dynamic_output_new(A(out = a.as_output()))
        \\    ctx.actions.dynamic_output_new(B(v = va, src = gen, out = b.as_output()))
        \\
    );
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    const d = try f.analyse("//:t");
    var exec: kit.Executor = .{ .fixture = &f };
    const second = d.registry.pending[1];
    try std.testing.expectEqual(1, second.index);
    try std.testing.expectEqualStrings("_b_impl", second.name());
    try std.testing.expectEqualStrings("root//defs.bzl", second.module());
    // Run first: the step it reads has not run.
    const early = try dynamic.step(a, second, exec.contents(), &f.failure);
    try std.testing.expectEqual(d.registry.pending[0], early.waiting.step);
    // The step it reads ran; the input no action made is what it waits for now.
    _ = try dynamic.step(a, d.registry.pending[0], exec.contents(), &f.failure);
    const later = try dynamic.step(a, second, exec.contents(), &f.failure);
    try std.testing.expectEqualStrings("gen.txt", std.fs.path.basename(later.waiting.artifact.base.output.path));
    try std.testing.expectEqual(0, later.waiting.artifact.base.output.action);
    // Once an action made it, the step runs and binds its output.
    try exec.files.put(a, later.waiting.artifact.base.output.path, "made");
    const done = (try dynamic.step(a, second, exec.contents(), &f.failure)).done;
    try std.testing.expectEqual(1, done.records.len);
    try std.testing.expectEqualStrings("made", done.records[0].payload.write.content);
}

test "dynamic_output: a step that fails fails with its error" {
    try kit.expectBodyRefused("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        fail("in the step")
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , "fail: in the step");
}

test "dynamic_output: a projection of an output is refused as a step's output, for dynamic_output and for an attribute (defect: a step binding a whole directory for one path below it)" {
    const whole = "a dynamic step's output must be a whole output, not the projection `<build artifact d/a declared at root//defs.bzl:";
    try kit.expectBodyRefused("",
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    def f(ctx, artifacts, outputs):
        \\        pass
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [d.project("a").as_output()], f = f)
    , whole ++ "6:9-52>` of one");
    try kit.expectBodyRefused(
        \\def _i(actions, out):
        \\    return []
        \\
        \\I = dynamic_actions(impl = _i, attrs = {"out": dynattrs.output()})
    ,
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    ctx.actions.dynamic_output_new(I(out = d.project("a").as_output()))
    , "Error coercing attribute `out`\n\nCaused by:\n    " ++ whole ++ "9:9-52>` of one");
}

test "step: the value a step's run calls its function through is written as a dynamic step" {
    var job: u8 = 0;
    try kit.expectWritten(.{ .host = .{ .kind = &dynamic.steps.job_kind, .ptr = &job } }, "<dynamic step>");
}

test "dynamic_output: a step makes artifact tags of its own through its ctx.actions, as the analysis does" {
    try kit.expectBody("",
        \\    out = ctx.actions.declare_output("out.txt")
        \\    def f(ctx, artifacts, outputs):
        \\        t = ctx.actions.artifact_tag()
        \\        u = ctx.actions.artifact_tag()
        \\        ctx.actions.write(outputs[out].as_output(), "%s %s" % (repr(t), t == u))
        \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    , &.{},
        \\<build artifact out.txt bound to root//:t ({L})>
        \\dynamic 0 f of root//defs.bzl reads [] waits [] binds [{t}/out.txt] captures [out]
        \\step 0:
        \\  write out.txt [] -> [{t}/out.txt]: "ArtifactTag(...) False"
    );
}
