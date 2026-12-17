//! `ctx.actions.copy_file`, `symlink_file`, `copy_dir`, `copied_dir` and `symlinked_dir` (copy.zig): their records, what their results
//! carry, and their refusals.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

test "copy: copy_file, symlink_file and copy_dir of a source and of an output, each one input and one output" {
    try kit.expectBody(
        \\    w = ctx.actions.write("w", "x")
        \\    a = ctx.actions.copy_file("a", test_artifact("s/a.c"), has_content_based_path = None, executable_bit_override = None)
        \\    b = ctx.actions.copy_file(ctx.actions.declare_output("b").as_output(), w, executable_bit_override = True)
        \\    c = ctx.actions.symlink_file("c", w, has_content_based_path = False)
        \\    d = ctx.actions.copy_dir("d", test_artifact("tree"), executable_bit_override = False)
        \\    out = [a, b, c, d]
    , "[<build artifact a bound to root//:t ({L})>, <build artifact b bound to root//:t ({L})>, <build artifact c bound to root//:t ({L})>, <build artifact d bound to root//:t ({L})>]" ++
        "\nwrite w [] -> [{t}/w file]: \"x\"" ++
        "\ncopy a [src root//s/a.c] -> [{t}/a file_or_directory]: copy" ++
        "\ncopy b [out {t}/w #0] -> [{t}/b file_or_directory]: copy executable true" ++
        "\ncopy c [out {t}/w #0] -> [{t}/c file_or_directory fixed]: symlink" ++
        "\ncopy d [src root//tree] -> [{t}/d directory]: copy executable false");
}

test "copy: copied_dir of a directory output carries the tree edge to it, for the directory itself and a path below it (defect: an input below a directory read without its tree)" {
    try kit.expectBody(
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    ctx.actions.copy_dir(d, test_artifact("tree"))
        \\    out = ctx.actions.copied_dir("c", {"whole": d, "part/x": d.project("sub/x.h"), "f": test_artifact("f.c")})
    , "<build artifact c bound to root//:t ({L})>" ++
        "\ncopy d [src root//tree] -> [{t}/d directory]: copy" ++
        "\nsymlinked_dir c [out {t}/d #0 tree {t}/d, out {t}/d/sub/x.h #0 tree {t}/d, src root//f.c] -> [{t}/c directory]: copy whole=#0 part/x=#1 f=#2");
}

test "copy: copied_dir keeps the order of srcs and lets one path lie below another; symlinked_dir sorts them part by part" {
    try kit.expectBody(
        \\    a = test_artifact("a")
        \\    ctx.actions.copied_dir("c", {"z": a, "y/b": a, "y": a, "": a}, executable_bit_override = True)
        \\    ctx.actions.symlinked_dir("s", {"y-b": a, "y/b": a, "x": test_artifact("x")})
        \\    ctx.actions.symlinked_dir("e", {})
        \\    ctx.actions.symlinked_dir("one", {"x": a})
    , "ok" ++
        "\nsymlinked_dir c [src root//a] -> [{t}/c directory]: copy executable true z=#0 y/b=#0 y=#0 =#0" ++
        "\nsymlinked_dir s [src root//a, src root//x] -> [{t}/s directory]: symlink x=#1 y/b=#0 y-b=#0" ++
        "\nsymlinked_dir e [] -> [{t}/e directory]: symlink" ++
        "\nsymlinked_dir one [src root//a] -> [{t}/one directory]: symlink x=#0");
}

test "copy: symlinked_dir refuses a path at or below another, and an only path that is empty (defect: one link laid over another)" {
    const overlap = "Paths to copied_dir/symlinked_dir/assembled_dir must be non-overlapping, but got ";
    try kit.expectBodyRefused("    ctx.actions.symlinked_dir(\"s\", {\"y/b\": test_artifact(\"a\"), \"y\": test_artifact(\"a\")})\n", overlap ++ "`y` and `y/b`");
    try kit.expectBodyRefused("    ctx.actions.symlinked_dir(\"s\", {\"b\": test_artifact(\"a\"), \"\": test_artifact(\"a\")})\n", overlap ++ "`` and `b`");
    try kit.expectBodyRefused("    ctx.actions.symlinked_dir(\"s\", {\"\": test_artifact(\"a\")})\n", "Paths to copied_dir/symlinked_dir/assembled_dir must not be empty");
}

test "copy: a path that is not a forward relative path, or a source not bound yet, is refused under `srcs`" {
    const srcs = "Type of parameter `srcs` doesn't match\n\nCaused by:\n    ";
    const key = srcs ++ "0: dict key must be a forward relative path\n    1: ";
    try kit.expectBodyRefused("    ctx.actions.copied_dir(\"c\", {\"/a\": test_artifact(\"a\")})\n", key ++ "expected a relative path but got an absolute path instead: `/a`");
    try kit.expectBodyRefused("    ctx.actions.copied_dir(\"c\", {\"a/../b\": test_artifact(\"a\")})\n", key ++ "expected a normalized path but got an un-normalized path instead: `a/../b`");
    try kit.expectBodyRefused("    ctx.actions.symlinked_dir(\"c\", {\"a//b\": test_artifact(\"a\")})\n", key ++ "Relative path contains an empty path component: `a//b`");
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.copied_dir("c", {"/a": o})
    , srcs ++ "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o");
    // Each entry in turn: the first entry's path is refused before the second entry's source is looked at.
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.copied_dir("c", {"/x": test_artifact("a"), "ok": o})
    , key ++ "expected a relative path but got an absolute path instead: `/x`");
}

test "copy: a source not bound yet is refused before the output is looked at" {
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.copy_file(test_artifact("a"), o)
    , "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o");
}

test "copy: the result carries what its sources carry" {
    try kit.expectBody(
        \\    a = test_artifact("a.c")
        \\    w = ctx.actions.write("w", [a], with_inputs = True)
        \\    c = ctx.actions.copy_file("c", w)
        \\    d = ctx.actions.symlinked_dir("d", {"x": w, "y": c, "z": a})
        \\    out = [test_associated(c), test_associated(d)]
    , "[[<source artifact a.c>], [<source artifact a.c>]]" ++
        "\nwrite w [] -> [{t}/w file]: \"./a.c\"" ++
        "\ncopy c [out {t}/w #0] -> [{t}/c file_or_directory]: copy" ++
        "\nsymlinked_dir d [out {t}/w #0, out {t}/c #1, src root//a.c] -> [{t}/d directory]: symlink x=#0 y=#1 z=#2");
}

test "copy: the outputs a copy wants: copy_dir and the directories a directory, refused a file; copy_file either" {
    try kit.expectBodyRefused(
        \\    ctx.actions.write("f", "x")
        \\    ctx.actions.copy_dir(ctx.actions.declare_output("o"), test_artifact("a"))
        \\    ctx.actions.copied_dir("f", {})
    , "Multiple artifacts and/or metadata files are declared at the same output location `f` declared at `root//defs.bzl:8:5-32`.");
    try kit.expectBody(
        \\    o = ctx.actions.declare_output("o", dir = True)
        \\    ctx.actions.copy_file(o, test_artifact("a"))
    , "ok\ncopy o [src root//a] -> [{t}/o directory]: copy");
}

test "copy: each parameter's type is checked with Buck2's words; there is no `exclude`" {
    try kit.expectBodyRefused("    ctx.actions.copy_file(\"c\", \"a\")\n", "Type of parameter `src` doesn't match, expected `Artifact`, actual `string (repr: \"a\")`");
    try kit.expectBodyRefused("    ctx.actions.copy_file(None, test_artifact(\"a\"))\n", "Type of parameter `dest` doesn't match, expected `Artifact | OutputArtifact | str`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.symlink_file(\"c\", ctx.actions.declare_output(\"o\").as_output())\n", "Type of parameter `src` doesn't match, expected `Artifact`, actual `OutputArtifact (repr: <output artifact for o>)`");
    try kit.expectBodyRefused("    ctx.actions.copied_dir(\"c\", {\"a\": 1})\n", "Type of parameter `srcs` doesn't match, expected `dict[str, Artifact]`, actual `dict (repr: {\"a\": 1})`");
    try kit.expectBodyRefused("    ctx.actions.symlinked_dir(\"c\", [])\n", "Type of parameter `srcs` doesn't match, expected `dict[str, Artifact]`, actual `list (repr: [])`");
    try kit.expectBodyRefused("    ctx.actions.copy_dir(\"c\", test_artifact(\"a\"), has_content_based_path = 0)\n", "Type of parameter `has_content_based_path` doesn't match, expected `None | bool`, actual `int (repr: 0)`");
    try kit.expectBodyRefused("    ctx.actions.copied_dir(\"c\", {}, executable_bit_override = \"x\")\n", "Type of parameter `executable_bit_override` doesn't match, expected `None | bool`, actual `string (repr: \"x\")`");
    try kit.expectBodyRefused("    ctx.actions.copied_dir(\"c\", {}, exclude = [\"x\"])\n", "copied_dir: unexpected keyword argument \"exclude\"");
    try kit.expectBodyRefused("    ctx.actions.symlink_file(\"c\", test_artifact(\"a\"), executable_bit_override = True)\n", "symlink_file: unexpected keyword argument \"executable_bit_override\"");
}
