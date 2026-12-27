//! What the module of actions takes from this one: the artifacts an artifact carries (artifact.zig, `withAssociated`),
//! `WriteJsonCliArgs` (cmd_args.zig, `jsonArgs`) and the walk of JSON content (`walkJson`), a command line rendered with its paths below
//! an absolute root (render.zig, `argv`), the types of an action's parameters (typing.zig), and the hook an analysis calls once it is
//! done (context.zig, `Inputs.finish`).

const std = @import("std");
const kit = @import("kit_test.zig");
const at = @import("artifact_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const eval = @import("starlark_eval");
const t = std.testing;

const bind_o =
    \\    a = test_artifact("a.c")
    \\    o = ctx.actions.declare_output("o")
    \\    ctx.actions.run(outputs = [o.as_output()])
    \\
;

test "for actions: an artifact carrying others is read with them by a command line, its projections too, and is not equal to the artifact it was made from" {
    try at.expectOut(bind_o ++
        \\    x = test_associate(o, [a])
        \\
    , "[x == o, render_args(cmd_args(x)).inputs, render_args(cmd_args(x.project(\"p\"))).inputs, render_args(cmd_args(o)).inputs]", "//pkg:plain",
        \\[False, ["a.c", "out/plain/o"], ["a.c", "out/plain/o/p"], ["out/plain/o"]]
    , &.{});
}

test "for actions: a WriteJsonCliArgs is written as its file's path and reads that file and every artifact of its content, as the content is when read" {
    try at.expectOut(bind_o ++
        \\    content = {"k": [a]}
        \\    j = test_json_args(o, content)
        \\    b = test_artifact("b.c")
        \\    content["l"] = struct(x = cmd_args(b))
        \\
    , "[j, type(j), get_args(cmd_args(j, format = \"-f={}\")), render_args(j).inputs, test_argv(j, root = \"/r\")]", "//pkg:plain",
        \\[<WriteJsonCliArgs>, "WriteJsonCliArgs", ["-f=out/plain/o"], ["a.c", "b.c", "out/plain/o"], ["/r/out/plain/o"]]
    , &.{});
}

test "for actions: a WriteJsonCliArgs is storable when its content is" {
    const fs = comptime at.repo(bind_o, "test_json_args(o, [lambda: 1])");
    try kit.expectOutcomeOf(&fs, "//pkg:plain", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=<WriteJsonCliArgs>)])", true);
}

test "for actions: freezing a WriteJsonCliArgs freezes its content, which then refuses a change (defect: content left mutable after the analysis froze it)" {
    // Only the wrapper is frozen; the dict and the list in it are frozen through it.
    const content =
        \\    l = [1]
        \\    d = {"k": l}
        \\    test_freeze(test_json_args(test_artifact("a.c"), d))
        \\
    ;
    try at.expectFails(content ++ "    l.append(2)\n", "//pkg:plain", "cannot append to frozen list", &.{});
    try at.expectFails(content ++ "    d.clear()\n", "//pkg:plain", "cannot clear frozen hash table", &.{});
    // Not frozen before: the same changes go through.
    try at.expectOut("    l = [1]\n    d = {\"k\": l}\n    test_json_args(test_artifact(\"a.c\"), d)\n    l.append(2)\n    d[\"m\"] = 3\n", "d", "//pkg:plain",
        \\{"k": [1, 2], "m": 3}
    , &.{});
}

test "for actions: the walk of JSON content visits every shape it writes, and refuses one it does not write (defect: an artifact in a field read without being bound)" {
    const globals = "E = enum(\"x\")\nR = record(f = list)\nP = provider(fields = [\"p\"])\n";
    const walk = bind_o ++
        \\    got = test_walk_json([None, True, 1, "s", E("x"), (a,), {o: 1}, struct(p = test_artifact("s.c")), R(f = [test_artifact("r.c")]), P(p = [test_artifact("p.c")]), cmd_args(test_artifact("c.c")), RunInfo(args = [test_artifact("i.c")])])
        \\
    ;
    var fs = at.repo(walk, "got");
    fs[0][1] = globals ++ comptime at.defs(walk, "got");
    try kit.expectOutcomeOf(&fs, "//pkg:plain", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++
        "[<source artifact a.c>, <build artifact o bound to root//pkg:plain ({L})>, <source artifact s.c>, <source artifact r.c>, <source artifact p.c>, <source artifact c.c>, <source artifact i.c>]" ++ ")])", true);
    const json = analysis.typing.json_text;
    try at.expectFails("    test_walk_json({\"a\": [1.5]})\n", "//pkg:plain", "Expected `" ++ json ++ "`, but got `float (repr: 1.5)`", &.{});
    try at.expectFails("    test_walk_json([set()])\n", "//pkg:plain", "Expected `" ++ json ++ "`, but got `set (repr: set([]))`", &.{});
    try at.expectFails("    test_walk_json(test_json_args(test_artifact(\"a.c\"), [1.5]))\n", "//pkg:plain", "Expected `" ++ json ++ "`, but got `float (repr: 1.5)`", &.{});
}

test "for actions: the walk of JSON content goes through a transitive set's json projection to each projected value's artifacts (defect: a json projection read as a provider instance)" {
    try at.expectOut(
        \\    got = test_walk_json({"p": test_json_projection([test_artifact("j.c"), {"k": [test_artifact("k.c")]}, None])})
        \\
    , "got", "//pkg:plain", "[<source artifact j.c>, <source artifact k.c>]", &.{});
    const json = analysis.typing.json_text;
    try at.expectFails("    test_walk_json([test_json_projection([1.5])])\n", "//pkg:plain", "Expected `" ++ json ++ "`, but got `float (repr: 1.5)`", &.{});
}

test "for actions: a value JSON has no form for is refused in a field of a struct and in one of a record, by its own type" {
    const refused = "Expected `" ++ analysis.typing.json_text ++ "`, but got `float (repr: 1.5)`";
    try at.expectFails("    test_walk_json(struct(a = 1, f = 1.5))\n", "//pkg:plain", refused, &.{});
    const walk = "    test_walk_json(R(f = [], g = 1.5))\n";
    var fs = at.repo(walk, "None");
    fs[0][1] = "R = record(f = list, g = float)\n" ++ comptime at.defs(walk, "None");
    try kit.expectRefusedOf(&fs, "//pkg:plain", refused, true);
}

test "for actions: JSON content nested past the evaluator's limit is refused, not followed, and content at the limit is walked" {
    const nested = "    l = [test_artifact(\"a.c\")]\n    for _ in range(";
    const body = "):\n        l = [l]\n    got = test_walk_json(l)\n";
    try at.expectFails(nested ++ "999" ++ body, "//pkg:plain", "cmd_args: arguments nested more than 1000 deep", &.{});
    try at.expectOut(nested ++ "997" ++ body, "got", "//pkg:plain", "[<source artifact a.c>]", &.{});
}

test "for actions: an artifact that carries an output no action has bound is refused where a command line reads it" {
    try at.expectFails(
        \\    u = ctx.actions.declare_output("u")
        \\    cmd_args(test_associate(test_artifact("a.c"), [u])).inputs
        \\
    , "//pkg:plain", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/u", &.{});
}

test "for actions: a lenient walk passes over an output not bound yet whose path is fixed, and still refuses one whose path is its content's" {
    try at.expectOut(
        \\    u = ctx.actions.declare_output("u", has_content_based_path = False)
        \\    got = test_walk_json([u, cmd_args(u)], lenient = True)
        \\    ctx.actions.run(outputs = [u.as_output()])
        \\
    , "got", "//pkg:plain", "[]", &.{});
    const unbound = "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:plain ({L}))/";
    try at.expectFails(
        \\    u = ctx.actions.declare_output("u", has_content_based_path = False)
        \\    test_walk_json([u])
        \\
    , "//pkg:plain", unbound ++ "u", &.{});
    try at.expectFails(
        \\    c = ctx.actions.declare_output("c")
        \\    test_walk_json([c], lenient = True)
        \\
    , "//pkg:plain", unbound ++ "c", &.{});
}

test "for actions: a command line rendered below an absolute root writes each path below it, a relative_to's path relative still" {
    try at.expectOut(bind_o,
        \\test_argv([a, o, cmd_args(a, relative_to = o), cmd_args(a, absolute_prefix = "P:"), cmd_args(a, format = "-I{}")], root = "/r") + test_argv([a])
    , "//pkg:plain",
        \\["/r/a.c", "/r/out/plain/o", "../../../a.c", "P:/r/a.c", "-I/r/a.c", "./a.c"]
    , &.{});
}

test "for actions: the text of a path, relative or below a root, and the root alone for the empty path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("/r", try analysis.render.pathText(a, "", "/r"));
    try t.expectEqualStrings("/r/x/y", try analysis.render.pathText(a, "x/y", "/r"));
    try t.expectEqualStrings("./x", try analysis.render.pathText(a, "x", null));
    try t.expectEqualStrings(".", try analysis.render.pathText(a, "", null));
}

test "for actions: the types of write_json's content and of an action's output take what Buck2's take" {
    const typing = analysis.typing;
    var namespace: eval.value.Struct = .{ .names = &.{}, .values = &.{}, .kind = .namespace };
    var plain: eval.value.Struct = .{ .names = &.{}, .values = &.{} };
    for ([_]eval.value.Value{ .none, .{ .bool = true }, .{ .string = "s" }, .{ .tuple = &.{} }, .{ .structure = &plain } }) |v| try t.expect(typing.json.matches(v));
    for ([_]eval.value.Value{ .{ .float = 1.5 }, .{ .structure = &namespace } }) |v| try t.expect(!typing.json.matches(v));
    try t.expect(typing.output.matches(.{ .string = "o" }));
    try t.expect(!typing.output.matches(.none));
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text = try typing.text(arena.allocator(), &typing.output);
    try t.expectEqualStrings("Artifact | OutputArtifact | str", text);
}

/// A hook that counts its calls and, when `fail`, fails the analysis.
const Hook = struct {
    calls: usize = 0,
    fail: bool = false,

    fn finish(h: *Hook) analysis.Finish {
        return .{ .ctx = h, .call = call };
    }

    fn call(ctx: *anyopaque, ev: *eval.interp.Eval) eval.interp.Error!void {
        const h: *Hook = @ptrCast(@alignCast(ctx));
        h.calls += 1;
        if (h.fail) return ev.fail("finish: refused", &.{});
    }
};

test "for actions: the hook is called once an analysis is done, and its refusal fails the analysis; an analysis that fails first does not call it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime at.repo(bind_o, "1");
    for ([_]bool{ false, true }) |fail| {
        var f: kit.Fixture = undefined;
        try f.init(a, &fs);
        defer f.deinit();
        var h: Hook = .{ .fail = fail };
        f.acting = true;
        f.finish = h.finish();
        if (fail) {
            try t.expectError(error.AnalysisFailed, f.analyse("//pkg:plain"));
            try t.expectEqualStrings("finish: refused", f.failure.message);
        } else _ = try f.analyse("//pkg:plain");
        try t.expectEqual(1, h.calls);
    }
    const unbound = comptime at.repo("    ctx.actions.declare_output(\"o\")\n", "1");
    var f: kit.Fixture = undefined;
    try f.init(a, &unbound);
    defer f.deinit();
    var h: Hook = .{};
    f.acting = true;
    f.finish = h.finish();
    try t.expectError(error.AnalysisFailed, f.analyse("//pkg:plain"));
    try t.expectEqual(0, h.calls);
}
