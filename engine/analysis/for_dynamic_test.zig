//! What the module of dynamic steps (engine/dynamic) takes from this one: an output bound to a dynamic step (artifact.zig,
//! `bindDynamic`), the outputs of a step's analysis (outputs.zig, `initStep`, `redeclare`), the collection a step returns
//! (collection.zig, `fromDynamic`), and the `ctx` of an analysis (context.zig, `Inputs.context`, `makeContext`).

const std = @import("std");
const kit = @import("kit_test.zig");
const at = @import("artifact_test.zig");
const analysis = @import("analysis.zig");
const eval = @import("starlark_eval");
const t = std.testing;

test "for dynamic: an output bound to a step is bound: an action reads it, it has an owner, and the analysis finishes (defect: a step's output refused as never bound)" {
    try at.expectOut(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    before = [repr(o), o.owner]
        \\    ctx.actions.bind_dynamic(o.as_output(), 0)
        \\    ctx.actions.bind_dynamic(o, 0)
        \\    got = before + [repr(o), o.owner, render_args(cmd_args(o)).inputs, test_walk_json([o], lenient = True)]
        \\
    , "got", "//pkg:plain",
        \\["<build artifact o declared at @>", None, "<build artifact o declared at @ bound to root//pkg:plain ({L})>", root//pkg:plain ({L}), ["out/plain/o"], [<build artifact o bound to root//pkg:plain ({L})>]]
    , &.{ "ctx.actions.declare_output(\"o\", has_content_based_path = False)", "ctx.actions.declare_output(\"o\", has_content_based_path = False)" });
}

test "for dynamic: an output bound to an action, or to another step, is refused to a step, and one bound to a step is refused to an action (defect: one output made twice)" {
    const bound = "Attempted to bind an artifact which was already bound\n  Artifact: `(root//pkg:plain ({L}))/o`, action: (target: `root//pkg:plain ({L})`, id: `";
    try at.expectFails(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.run(outputs = [o.as_output()])
        \\    ctx.actions.bind_dynamic(o, 2)
        \\
    , "//pkg:plain", bound ++ "0`)", &.{});
    try at.expectFails(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.bind_dynamic(o, 2)
        \\    ctx.actions.bind_dynamic(o, 3)
        \\
    , "//pkg:plain", bound ++ "dynamic 2`)", &.{});
    try at.expectFails(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.bind_dynamic(o, 2)
        \\    ctx.actions.run(outputs = [o.as_output()])
        \\
    , "//pkg:plain", bound ++ "dynamic 2`)", &.{});
    try at.expectFails(
        \\    ctx.actions.bind_dynamic(test_artifact("a.c"), 0)
        \\
    , "//pkg:plain", "attempted to use source artifact <source artifact a.c> as the output of an action. Source artifacts may not be outputs.", &.{});
}

test "for dynamic: a step's outputs are its target's paths, given again unbound, and what it declares is below __dynamic_<n>__, hidden from short_path (defect: a step's output at another path than the one the target's actions read)" {
    try at.expectOut(
        \\    o = ctx.actions.declare_output("p", "o.txt")
        \\    ctx.actions.bind_dynamic(o, 3)
        \\    s = ctx.actions.step_outputs(3, [o])
        \\    got = [s[0].short_path, s[0].basename, s[1].short_path, render_args(cmd_args(o, s[1].as_output())).outputs, repr(s[0])]
        \\
    , "got", "//pkg:plain",
        \\["o.txt", "o.txt", "x", ["out/plain/__dynamic_3__/d/x"], "<build artifact o.txt declared at @>"]
    , &.{"ctx.actions.declare_output(\"p\", \"o.txt\")"});
    // A step that declares one path twice is refused as an analysis is.
    try at.expectFails(
        \\    o = ctx.actions.declare_output("d", "x")
        \\    ctx.actions.bind_dynamic(o, 3)
        \\    ctx.actions.step_outputs(3, [o, o])
        \\
    , "//pkg:plain", "Multiple artifacts and/or metadata files are declared at the same output location `d/x` declared at `@`.", &.{"ctx.actions.declare_output(\"d\", \"x\")"});
}

test "for dynamic: what a step returns is a list of providers with no DefaultInfo needed, refused as an implementation's is otherwise" {
    try at.expectOut("", "test_from_dynamic([OutInfo(out = 1)])", "//pkg:plain", "Providers([OutInfo(out=1)])", &.{});
    try at.expectOut("", "test_from_dynamic([])", "//pkg:plain", "Providers([])", &.{});
    try at.expectFails("    test_from_dynamic(None)\n", "//pkg:plain", "expected a list of Provider objects, got None", &.{});
}

test "for dynamic: an analysis writes its ctx where Inputs.context says, and makeContext makes that ctx again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo("", "None");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    var c: analysis.context.Context = undefined;
    f.context = &c;
    _ = try f.analyse("//pkg:plain");
    const v = try analysis.context.makeContext(a, c);
    var out: std.Io.Writer.Allocating = .init(a);
    try eval.value.writeRepr(&out.writer, v, 0);
    const want = try std.fmt.allocPrint(a, "<ctx label=\"root//pkg:plain ({s})\" attrs=... actions=...>", .{try f.cfg.text(a)});
    try t.expectEqualStrings(want, out.written());
}
