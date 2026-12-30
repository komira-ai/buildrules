//! Artifact tags and the values they tag (tag.zig), as `test_tag(n)` makes them, and what a walk and a rendering of a command line
//! give each input and output of them (cmd_args.zig, render.zig).

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const typing = @import("typing.zig");

const default_info = pt.default_info;

/// `//pkg:t`, whose implementation runs `body` (with `a` and `b` source artifacts, `t0` and `t1` tags, and `o` an output that `body`
/// binds) and returns `OutInfo(out = got)`; each `ctx.actions` an `Acting` (kit).
fn files(comptime body: []const u8) [2][2][]const u8 {
    return pt.files(
        \\OutInfo = provider(fields = ["out"])
        \\def _t(ctx):
        \\    a = test_artifact("a.c")
        \\    b = test_artifact("b.c")
        \\    t0 = test_tag(0)
        \\    t1 = test_tag(1)
        \\    o = ctx.actions.declare_output("o")
        \\
    ++ body ++
        \\    return [DefaultInfo(), OutInfo(out = got)]
        \\r = rule(impl = _t, attrs = {})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
}

fn expectGot(comptime body: []const u8, comptime want: []const u8) !void {
    const fs = comptime files(body);
    try kit.expectOutcomeOf(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])", true);
}

fn expectGotUnstorable(comptime body: []const u8, comptime want: []const u8) !void {
    const fs = comptime files(body);
    try kit.expectOutcomeOf(&fs, "//pkg:t", "storable false: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])", true);
}

test "tag: a tag and a tagged value are frozen with what the analysis returns, and a store keeps both (defect: a store keeps neither)" {
    try expectGot(bind ++ "    l = [a]\n    got = [t0, t0.tag_artifacts(l), t1.tag_inputs(cmd_args(l))]\n",
        \\[ArtifactTag(...), TaggedValue([<source artifact a.c>], tagged ArtifactTag(...)), StarlarkTaggedCommandLine(TaggedValue(cmd_args(<source artifact a.c>), tagged ArtifactTag(...)))]
    );
    try expectFails(bind ++ "    l = [a]\n    got = test_freeze(t0.tag_artifacts(l))\n    l.append(b)\n", "cannot append to frozen list");
}

test "tag: a value a tag tagged is kept by a store when what it tags is, so a tagged lambda is not" {
    try expectGotUnstorable(bind ++ "    got = [t0, t0.tag_inputs([lambda: 1])]\n",
        \\[ArtifactTag(...), TaggedValue([<function lambda>], tagged ArtifactTag(...))]
    );
}

fn expectFails(comptime body: []const u8, message: []const u8) !void {
    const fs = comptime files(body);
    try kit.expectRefusedOf(&fs, "//pkg:t", message, true);
}

const bind = "    ctx.actions.run(inputs = [], outputs = [o])\n";

test "tag: an ArtifactTag is written ArtifactTag(...), equal to itself alone, a key of a dict, with two methods" {
    try expectGot(bind ++ "    d = {t0: 1, t1: 2}\n    d[test_tag(0)] = 3\n    got = [repr(t0), type(t0), t0 == t0, t0 == t1, t0 == test_tag(0), len(d), d[t0], dir(t0)]\n",
        \\["ArtifactTag(...)", "ArtifactTag", True, False, True, 2, 3, ["tag_artifacts", "tag_inputs"]]
    );
    // Two equal tags are one key: a dict written with both is refused, as any dict written with a key twice.
    try expectFails(bind ++ "    got = {t0: 1, test_tag(0): 2}\n", "duplicate key: ArtifactTag(...)");
    try expectFails(bind ++ "    got = t0.tag_inputs()\n", "tag_inputs: missing argument");
    try expectFails(bind ++ "    got = t0.tag_artifacts(a, b)\n", "tag_artifacts: got 2 arguments, want at most 1");
}

test "tag: a command-line argument tagged is a TaggedCommandLine, rendered as the argument; any other value a TaggedValue" {
    try expectGot(bind ++ "    got = [repr(t0.tag_artifacts(a)), type(t0.tag_inputs(a)), repr(t0.tag_artifacts([a])), type(t1.tag_inputs({\"k\": a}))]\n",
        \\["StarlarkTaggedCommandLine(TaggedValue(<source artifact a.c>, tagged ArtifactTag(...)))", "TaggedCommandLine", "TaggedValue([<source artifact a.c>], tagged ArtifactTag(...))", "TaggedValue"]
    );
    try expectGot(bind ++ "    got = [get_args(cmd_args(\"x\", t0.tag_inputs(cmd_args(a, b)), t1.tag_artifacts(\"s\"))), check_written(t0.tag_artifacts([a]))]\n",
        \\[["x", "./a.c", "./b.c", "s"], "TaggedValue([<source artifact a.c>], tagged ArtifactTag(...))"]
    );
    // A TaggedValue is no argument of a command line.
    try expectFails(bind ++ "    got = cmd_args(t0.tag_artifacts([a]))\n", "Type of parameter `args` doesn't match, expected `tuple[" ++ typing.arg_or_list_text ++ ", ...]`, actual `tuple (repr: (TaggedValue([<source artifact a.c<<...>>tifactTag(...)),))`");
}

test "tag: each input has the tags of every tagged value it was met in, each output those of tag_artifacts only (defect: tag_inputs tags outputs)" {
    try expectGot("    got = test_tags(cmd_args(t0.tag_inputs(cmd_args(a, o.as_output())), t1.tag_artifacts(cmd_args(a, b, o.as_output())), t0.tag_artifacts(t0.tag_inputs(b))))\n" ++ bind,
        \\["in a.c: 0 1", "in b.c: 1 0", "out out/t/o: 1"]
    );
    try expectGot("    got = test_tags(cmd_args(a, hidden = [t1.tag_inputs(b)]))\n" ++ bind,
        \\["in a.c:", "in b.c: 1"]
    );
}

test "tag: the walk of JSON content goes through a tagged value to what it holds" {
    try expectGot("    got = test_walk_json({\"k\": t0.tag_artifacts([a]), \"l\": t1.tag_inputs(b)})\n" ++ bind,
        \\[<source artifact a.c>, <source artifact b.c>]
    );
}

test "tag: a method an ArtifactTag has not is no attribute of it" {
    try expectGot(bind ++ "    got = [hasattr(t0, \"tag_inputs\"), hasattr(t0, \"tag_artifact\")]\n", "[True, False]");
}

test "tag: an input met with two tags a run watches is a clash of the first two of them, innermost first, a tag met twice counted twice" {
    const nested = "t0.tag_inputs(t1.tag_inputs(a))";
    try expectGot(bind ++ "    got = test_clash(cmd_args(" ++ nested ++ "), [t0, t1])\n", "[<source artifact a.c>, \"1\", \"0\"]");
    try expectGot(bind ++ "    got = test_clash(cmd_args(t0.tag_artifacts(t0.tag_inputs(a))), [t0])\n", "[<source artifact a.c>, \"0\", \"0\"]");
    // The first of two clashing inputs is the one noted, whatever follows it.
    try expectGot(bind ++ "    got = test_clash(cmd_args(" ++ nested ++ ", t1.tag_inputs(t0.tag_inputs(b))), [t0, t1])\n", "[<source artifact a.c>, \"1\", \"0\"]");
    // Of three tags the first two are noted; a tag the run does not watch is not counted.
    try expectGot(bind ++ "    got = test_clash(cmd_args(t0.tag_inputs(test_tag(2).tag_inputs(t1.tag_inputs(a)))), [t0, t1])\n", "[<source artifact a.c>, \"1\", \"0\"]");
}

test "tag: an input met with fewer than two tags a run watches is no clash" {
    const nested = "t0.tag_inputs(t1.tag_inputs(a))";
    try expectGot(bind ++ "    got = [test_clash(cmd_args(" ++ nested ++ "), [t0]), test_clash(cmd_args(t0.tag_inputs(a), t1.tag_inputs(b)), [t0, t1]), test_clash(cmd_args(a), [t0]), test_clash(cmd_args(t1.tag_inputs(a)), [])]\n", "[None, None, None, None]");
}

test "tag: what a run watches must be tags" {
    try expectFails(bind ++ "    got = test_clash(cmd_args(a), [1])\n", "test_clash: 1 is no tag");
    try expectFails(bind ++ "    got = test_clash(cmd_args(a), [a])\n", "test_clash: <source artifact a.c> is no tag");
}
