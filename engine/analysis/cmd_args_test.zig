//! `cmd_args` and `RunInfo` (cmd_args.zig): what a `cmd_args` takes and refuses, how it is written, its methods, what freezing it stops,
//! the inputs and outputs it gives, and `RunInfo`. Each test runs in the analysis of `//pkg:t` of artifact_test.zig's repository, where
//! `src` is the source `pkg/a.c` and `dep` the `FileInfo` of `//pkg:b`: `dep.f` its bound output `o/out.txt`, `dep.p` that projected to
//! `x`, `dep.o` its output artifact. The kit's resolver puts an output of `//pkg:b` at `out/b/<declared path>`.

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const at = @import("artifact_test.zig");
const t = std.testing;

const head =
    \\    src = ctx.attrs.src
    \\    dep = ctx.attrs.d[FileInfo]
    \\
;

/// Expects the analysis of `//pkg:t`, running `head` then `body`, to return `OutInfo(out = <out>)` written as `want`.
fn expect(comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    return at.expectOut(head ++ body, out, "//pkg:t", want, &.{});
}

/// Expects the analysis of `//pkg:t`, running `head` then `body`, to fail with `message`.
fn fails(comptime body: []const u8, comptime message: []const u8) !void {
    return at.expectFails(head ++ body, "//pkg:t", message, &.{});
}

const dep_f = "<build artifact o/out.txt bound to root//pkg:b ({L})>";

test "cmd_args: is written as Buck2 writes it, its arguments, hidden values and each option that is set, in Buck2's order" {
    try expect(
        \\    xs = [
        \\        cmd_args("foo", hidden = ["bar"], format = "x{}y", quote = "shell"),
        \\        cmd_args(format = "{}"),
        \\        cmd_args(format = "{}x"),
        \\        cmd_args("a", ["b", ["c"]], delimiter = ",", prepend = "-p", absolute_prefix = "P", absolute_suffix = "S", parent = 2, ignore_artifacts = True, experimental_salt_hidden = True, replace_regex = [("a", "b"), ("c+", "d")]),
        \\        cmd_args(src, relative_to = (dep.f, 1)),
        \\        cmd_args(src).relative_to(dep.f),
        \\        cmd_args(replace_regex = ("x", "y")),
        \\    ]
        \\
    , "[str(x) for x in xs] + [type(xs[0]), repr(cmd_args())]",
        \\["cmd_args(\"foo\", hidden=[\"bar\"], format=\"x{}y\", quote=\"shell\")", "cmd_args()", "cmd_args(format=\"{}x\")", "cmd_args(\"a\", \"b\", \"c\", absolute_prefix=\"P\", absolute_suffix=\"S\", parent=2, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", prepend=\"-p\", replacements=[(\"a\", \"b\"), (\"c+\", \"d\")])", "cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>, relative_to_parent=1)", "cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>)", "cmd_args(replacements=[(\"x\", \"y\")])", "cmd_args", "cmd_args()"]
    );
}

test "cmd_args: a cmd_args and its inputs are written whole or refused by a writer too short for them" {
    try expect(
        \\    c = cmd_args("a", ["b"], hidden = ["h", src], delimiter = ",", format = "-{}", prepend = "p", quote = "shell", absolute_prefix = "P", absolute_suffix = "S", parent = 1, relative_to = (dep.f, 2), ignore_artifacts = True, experimental_salt_hidden = True, replace_regex = [("a", "b"), ("c", "d")])
        \\
    , "[check_written(x) for x in [c, cmd_args(), cmd_args(src, dep.f).inputs, cmd_args().inputs]]",
        \\["cmd_args(\"a\", \"b\", hidden=[\"h\", <source artifact pkg/a.c>], relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>, relative_to_parent=2, absolute_prefix=\"P\", absolute_suffix=\"S\", parent=1, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", format=\"-{}\", prepend=\"p\", quote=\"shell\", replacements=[(\"a\", \"b\"), (\"c\", \"d\")])", "cmd_args()", "command_line_inputs(<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>)", "command_line_inputs()"]
    );
}

test "cmd_args: json.encode writes its arguments and hidden values as their text, and every field of its options or None, keys sorted" {
    try expect(
        \\    plain = json.decode(json.encode(cmd_args("a", hidden = "h")))
        \\    o = json.decode(json.encode(cmd_args("a", format = "-{}", quote = "shell", relative_to = (src, 1), replace_regex = ("a", "b"))))["options"]
        \\    none = json.decode(json.encode(cmd_args("a", delimiter = ",")))["options"]
        \\
    , "[plain, [o[k] for k in o], none[\"relative_to\"], none[\"delimiter\"], none[\"quote\"]]",
        \\[{"hidden": ["\"h\""], "items": ["\"a\""], "options": None}, [None, None, None, "-{}", False, 0, None, "Shell", ["<source artifact pkg/a.c>", 1], [["a", "b"]], False], None, ",", None]
    );
}

test "cmd_args: nested cmd_args, RunInfo and lists at any depth flatten in order, with every kind of argument" {
    try expect(
        \\    inner = cmd_args("b", ["c", ["d"]])
        \\    c = cmd_args("a", inner, [src, [dep.f]], ctx.label, ctx.label.raw_target(), ctx.label.path, RunInfo(args = ["r1", cmd_args("r2")]), dep.o, [], "z")
        \\
    , "get_args(c)",
        \\["a", "b", "c", "d", "pkg/a.c", "out/b/o/out.txt", "root//pkg:t ({L})", "root//pkg:t", "./pkg", "r1", "r2", "out/b/o/out.txt", "z"]
    );
}

test "cmd_args: a value that is no argument is refused, naming the kinds a cmd_args takes" {
    const want = "Expected `Artifact | CellPath | Label | OutputArtifact | RunInfo | TargetLabel | cmd_args | str | list`, but got ";
    try fails("    cmd_args(1)\n", want ++ "`int (repr: 1)`");
    try fails("    cmd_args([\"a\", [None]])\n", want ++ "`NoneType (repr: None)`");
    try fails("    cmd_args((\"a\",))\n", want ++ "`tuple (repr: (\"a\",))`");
    try fails("    cmd_args(ctx.label.configured_target())\n", want ++ "`ConfiguredTargetLabel (repr: root//pkg:t ({L}))`");
    try fails("    cmd_args(hidden = [True])\n", want ++ "`bool (repr: True)`");
    try fails("    cmd_args(OutInfo(out = 1))\n", want ++ "`Provider (repr: OutInfo(out=1))`");
    try fails("    cmd_args().add(\"a\", 1)\n", want ++ "`int (repr: 1)`");
    try fails("    RunInfo(args = {})\n", want ++ "`dict (repr: {})`");
    const one = "Expected `Artifact | CellPath | Label | OutputArtifact | RunInfo | TargetLabel | cmd_args | str`, but got ";
    try fails("    render_args(\"a\", env = {\"X\": 1})\n", one ++ "`int (repr: 1)`");
    try fails("    render_args(\"a\", env = {\"X\": [\"l\"]})\n", one ++ "`list (repr: [\"l\"])`");
    try fails("    make_inputs([1])\n", one ++ "`int (repr: 1)`");
}

test "cmd_args: each option of the wrong type, an unknown quote style, a count of directories that is no u32 and a bad pattern are refused" {
    try fails("    cmd_args(quote = \"bash\")\n", "Unknown quoting style `bash`");
    try fails("    cmd_args(parent = -12)\n", "Integer value is too big to fit in u32: -12");
    try fails("    cmd_args(parent = 1 << 40)\n", "Integer value is too big to fit in u32: 1099511627776");
    try fails("    cmd_args(parent = 1 << 70)\n", "Integer value is too big to fit in u32: 1180591620717411303424");
    try fails("    cmd_args(parent = \"1\")\n", "cmd_args: for parameter parent: got string, want int");
    try fails("    cmd_args(format = 1)\n", "cmd_args: for parameter format: got int, want str");
    // Buck2's options without a default are `Option` parameters: left out, never `None`.
    try fails("    cmd_args(delimiter = None)\n", "cmd_args: for parameter delimiter: got NoneType, want str");
    try fails("    cmd_args(quote = None)\n", "cmd_args: for parameter quote: got NoneType, want str");
    try fails("    cmd_args(\"a\", hidden = None)\n", "Expected `Artifact | CellPath | Label | OutputArtifact | RunInfo | TargetLabel | cmd_args | str | list`, but got `NoneType (repr: None)`");
    try fails("    cmd_args(relative_to = None)\n", "cmd_args: for parameter relative_to: got NoneType, want Artifact | OutputArtifact | (Artifact | OutputArtifact, int)");
    try fails("    cmd_args(ignore_artifacts = 1)\n", "cmd_args: for parameter ignore_artifacts: got int, want bool");
    try fails("    cmd_args(relative_to = \"x\")\n", "cmd_args: for parameter relative_to: got string, want Artifact | OutputArtifact | (Artifact | OutputArtifact, int)");
    try fails("    cmd_args(relative_to = (\"x\", 1))\n", "cmd_args: for parameter relative_to: got tuple, want Artifact | OutputArtifact | (Artifact | OutputArtifact, int)");
    try fails("    cmd_args(relative_to = (src, 1, 2))\n", "cmd_args: for parameter relative_to: got tuple, want Artifact | OutputArtifact | (Artifact | OutputArtifact, int)");
    try fails("    cmd_args(relative_to = (src, -1))\n", "Integer value is too big to fit in u32: -1");
    try fails("    cmd_args(replace_regex = \"x\")\n", "cmd_args: for parameter replace_regex: got string, want (str, str) | list[(str, str)]");
    try fails("    cmd_args(replace_regex = [(\"a\",)])\n", "cmd_args: for parameter replace_regex: got list, want (str, str) | list[(str, str)]");
    try fails("    cmd_args(replace_regex = [(\"a\", 1)])\n", "cmd_args: for parameter replace_regex: got list, want (str, str) | list[(str, str)]");
    try fails("    cmd_args(replace_regex = [(1, \"a\")])\n", "cmd_args: for parameter replace_regex: got list, want (str, str) | list[(str, str)]");
    try fails("    cmd_args(replace_regex = [\"a\"])\n", "cmd_args: for parameter replace_regex: got list, want (str, str) | list[(str, str)]");
    try fails("    cmd_args(replace_regex = (\"(\", \"x\"))\n", "regex parse error in `(`: " ++ open_group);
    try fails("    cmd_args(nope = 1)\n", "cmd_args: unexpected keyword argument \"nope\"");
}

/// What the regex module says of the pattern `(`.
const open_group = "unclosed group";

test "cmd_args: add() appends and gives the same cmd_args, copy() a new one, relative_to() sets the option; each refuses bad arguments" {
    try expect(
        \\    c = cmd_args("a", format = "-{}")
        \\    d = c.add("b", ["c"])
        \\    e = c.copy()
        \\    e.add("x")
        \\    f = cmd_args(hidden = ["z"]).copy()
        \\    f.add("y")
        \\    g = cmd_args(src)
        \\    g.relative_to(src)
        \\    h = g.relative_to(dep.f, parent = 1)
        \\
    , "[repr(c), repr(d), repr(e), repr(f), repr(h), get_args(c), get_args(h), dir(c), hasattr(c, \"nope\")]",
        \\["cmd_args(\"a\", \"b\", \"c\", format=\"-{}\")", "cmd_args(\"a\", \"b\", \"c\", format=\"-{}\")", "cmd_args(\"a\", \"b\", \"c\", \"x\", format=\"-{}\")", "cmd_args(\"y\", hidden=[\"z\"])", "cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>, relative_to_parent=1)", ["-a", "-b", "-c"], ["../../../pkg/a.c"], ["add", "copy", "inputs", "outputs", "relative_to"], False]
    );
    try fails("    cmd_args().add(x = 1)\n", "add: unexpected keyword argument \"x\"");
    try fails("    cmd_args().copy(1)\n", "copy: got 1 arguments, want at most 0");
    try fails("    cmd_args().relative_to(\"x\")\n", "relative_to: for parameter directory: got string, want Artifact | OutputArtifact");
    try fails("    cmd_args().relative_to(src, parent = -1)\n", "Integer value is too big to fit in u32: -1");
    try fails("    cmd_args().relative_to(src, parent = \"1\")\n", "relative_to: for parameter parent: got string, want int");
    try fails("    cmd_args().relative_to()\n", "relative_to: missing argument for directory");
}

test "cmd_args: once frozen, add() and relative_to() are refused and copy() gives one that can change" {
    // The values a dependency returned are frozen: `//pkg:b`'s `FileInfo` here holds no cmd_args, so a RunInfo made at the module's
    // top level stands for one; its `args` freeze with the module.
    try expectFrozen("    FROZEN.args.add(\"x\")\n", "error: Immutable");
    try expectFrozen("    FROZEN.args.relative_to(ctx.attrs.src)\n", "error: Immutable");
    try expectFrozen("    c = FROZEN.args.copy()\n    c.add(\"x\")\n    return [DefaultInfo(), OutInfo(out = repr(c))]\n", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=\"cmd_args(cmd_args(\\\"f\\\", hidden=[\\\"h\\\"]), cmd_args(\\\"f\\\", hidden=[\\\"h\\\"]), \\\"x\\\")\")])");
}

/// Expects the analysis of `//pkg:t`, its `defs.bzl` starting with a frozen `FROZEN = RunInfo([C, C])` (one cmd_args twice, frozen
/// once) and its implementation running
/// `body`, to give `want`.
fn expectFrozen(comptime body: []const u8, comptime want: []const u8) !void {
    var files = comptime at.repo(body, "None");
    files[0][1] = "C = cmd_args(\"f\", hidden = [\"h\"])\nFROZEN = RunInfo([C, C])\n" ++ comptime at.defs(body, "None");
    try kit.expectOutcomeOf(&files, "//pkg:t", want, true);
}

test "cmd_args: inputs holds each input once, the hidden ones too, has a length and equals another of the same inputs in any order" {
    try expect(
        \\    c = cmd_args(src, dep.f, dep.p, src, "s", ctx.label, hidden = [dep.f, cmd_args(src)])
        \\    i = c.inputs
        \\
    , "[len(i), type(i), repr(cmd_args(src, dep.f).inputs), i == make_inputs([dep.p, src, dep.f]), i == make_inputs([src, dep.f]), i == make_inputs([src, dep.f, dep.o]), i == make_inputs([src, dep.f, ctx.label]), make_inputs([src]) == make_inputs([dep.f]), i == [src], len(cmd_args(\"a\").inputs), cmd_args(\"a\").inputs == make_inputs([])]",
        \\[3, "CommandLineInputs", "command_line_inputs(<source artifact pkg/a.c>, <build artifact o/out.txt bound to root//pkg:b ({L})>)", True, False, False, False, False, False, 0, True]
    );
}

test "cmd_args: outputs lists each output artifact once, in the order met, and a bound output read is no output" {
    try expect(
        \\    out = ctx.actions.declare_output("o.txt")
        \\    c = cmd_args(out.as_output(), [out.as_output(), dep.o], dep.f, hidden = [dep.o])
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[repr(c.outputs), len(c.inputs), cmd_args(\"a\").outputs]",
        \\["[<output artifact for o.txt>, <output artifact for out.txt>]", 1, []]
    );
}

test "cmd_args: an output in a read position is refused until an action binds it, by inputs and by rendering" {
    const unbound = "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//pkg:t ({L}))/o.txt";
    const decl = "    out = ctx.actions.declare_output(\"o.txt\")\n";
    try fails(decl ++ "    cmd_args(out).inputs\n", unbound);
    try fails(decl ++ "    cmd_args(\"a\", hidden = [out]).inputs\n", unbound);
    try fails(decl ++ "    cmd_args(out, experimental_salt_hidden = True).outputs\n", unbound);
    try fails(decl ++ "    get_args(cmd_args(out))\n", unbound);
    try fails(decl ++ "    get_args(cmd_args(src, relative_to = out))\n", unbound);
    try fails(decl ++ "    cmd_args(out, ignore_artifacts = True).inputs\n", unbound);
    try expect(decl ++
        \\    c = cmd_args(out, "a")
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[len(c.inputs), get_args(c)]",
        \\[1, ["out/t/o.txt", "a"]]
    );
}

test "cmd_args: under ignore_artifacts only an output whose path is made from its content is an input, for its path, and none from a hidden list" {
    try expect(
        \\    n = ctx.actions.declare_output("n", has_content_based_path = False)
        \\    out = ctx.actions.declare_output("o")
        \\    c = cmd_args(src, dep.f, n, out.as_output(), ignore_artifacts = True)
        \\    ctx.actions.run(outputs = [n.as_output(), out.as_output()])
        \\    r = render_args(c)
        \\
    , "[len(c.inputs), c.outputs, r.argv, r.inputs, r.requires, r.hidden, len(cmd_args(\"a\", hidden = [src, n], ignore_artifacts = True).inputs), len(cmd_args(\"a\", hidden = [cmd_args(dep.f, ignore_artifacts = True)]).inputs)]",
        \\[1, [], ["pkg/a.c", "out/b/o/out.txt", "out/t/n", "out/t/o"], ["out/b/o/out.txt"], ["path"], [], 0, 0]
    );
}

test "cmd_args: a hidden output whose path is made from its content is refused under ignore_artifacts, each named once" {
    try fails("    cmd_args(\"a\", hidden = [dep.f, dep.f, dep.p], ignore_artifacts = True).inputs\n",
        \\Artifact(s) {"<build artifact o/out.txt bound to root//pkg:b ({L})>", "<build artifact o/out.txt/x bound to root//pkg:b ({L})>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    );
    try fails("    get_args(cmd_args(cmd_args(\"a\", hidden = [dep.f]), ignore_artifacts = True))\n",
        \\Artifact(s) {"<build artifact o/out.txt bound to root//pkg:b ({L})>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    );
}

test "cmd_args: the refusal of a hidden output under ignore_artifacts writes a quote in its name escaped" {
    try at.expectFails(
        \\    q = ctx.actions.declare_output("a\"b")
        \\    cmd_args(hidden = [q], ignore_artifacts = True).inputs
        \\
    , "//pkg:plain",
        \\Artifact(s) {"<build artifact a\"b declared at @>"} are content-based and `hidden` under `ignore_artifacts`: nothing renders them, so nothing would carry their content to the action
    , &.{"ctx.actions.declare_output(\"a\\\"b\")"});
}

test "cmd_args: experimental_salt_hidden makes the hidden values inputs for their digest, under ignore_artifacts too" {
    try expect(
        \\    salted = render_args(cmd_args("a", hidden = [dep.f, src], ignore_artifacts = True, experimental_salt_hidden = True))
        \\    plain = render_args(cmd_args(src, hidden = [src, dep.f], experimental_salt_hidden = True))
        \\    upgraded = render_args(cmd_args(cmd_args(hidden = [src], experimental_salt_hidden = True), src))
        \\
    , "[(x.inputs, x.requires, x.hidden) for x in [salted, plain, upgraded]]",
        \\[(["out/b/o/out.txt", "pkg/a.c"], ["digest", "digest"], ["out/b/o/out.txt", "pkg/a.c"]), (["out/b/o/out.txt", "pkg/a.c"], ["digest", "contents"], ["out/b/o/out.txt"]), (["pkg/a.c"], ["contents"], [])]
    );
}

test "cmd_args: RunInfo takes its args by position or by name, always as a new cmd_args, an empty one by default" {
    try expect(
        \\    c = cmd_args("a", format = "-{}")
        \\    xs = [RunInfo(args = c), RunInfo(c), RunInfo(), RunInfo(args = "s"), RunInfo(args = RunInfo(["x"]))]
        \\
    , "[repr(x) for x in xs] + [type(xs[0].args), xs[0].args == c, get_args(xs[0]), get_args(xs[4]), len(xs[2].args.inputs), RunInfo(cmd_args(src)).args.inputs == make_inputs([src])]",
        \\["RunInfo(args=cmd_args(cmd_args(\"a\", format=\"-{}\")))", "RunInfo(args=cmd_args(cmd_args(\"a\", format=\"-{}\")))", "RunInfo(args=cmd_args())", "RunInfo(args=cmd_args(\"s\"))", "RunInfo(args=cmd_args(RunInfo(args=cmd_args(\"x\"))))", "cmd_args", False, ["-a"], ["x"], 0, True]
    );
    try fails("    RunInfo(\"a\", \"b\")\n", "RunInfo: got 2 arguments, want at most 1");
}

test "cmd_args: a cmd_args and its inputs are kept in a store, with every kind of option" {
    try expect(
        \\    xs = [cmd_args("a"), cmd_args(src, format = "{}x"), cmd_args(src, relative_to = dep.f), cmd_args(dep.o, hidden = [dep.f]), RunInfo(["r"])]
        \\
    , "xs + [xs[1].inputs]",
        \\[cmd_args("a"), cmd_args(<source artifact pkg/a.c>, format="{}x"), cmd_args(<source artifact pkg/a.c>, relative_to=<build artifact o/out.txt bound to root//pkg:b ({L})>), cmd_args(<output artifact for out.txt>, hidden=[<build artifact o/out.txt bound to root//pkg:b ({L})>]), RunInfo(args=cmd_args("r")), command_line_inputs(<source artifact pkg/a.c>)]
    );
}

test "cmd_args: lists and cmd_args nested past the evaluator's limit are refused, not followed" {
    try fails(
        \\    l = []
        \\    for _ in range(1001):
        \\        l = [l]
        \\    cmd_args(l)
        \\
    , "cmd_args: a list nested more than 1000 deep");
    const deep =
        \\    c = cmd_args()
        \\    for _ in range(1001):
        \\        c = cmd_args(c)
        \\
    ;
    try fails(deep ++ "    c.inputs\n", "cmd_args: arguments nested more than 1000 deep");
    try fails(deep ++ "    get_args(c)\n", "cmd_args: arguments nested more than 1000 deep");
}
