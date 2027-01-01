//! `ctx.actions.write` (write.zig) and the actions' outputs and names (registry.zig): what a write writes and gives, the outputs an
//! action may have, two actions refused for one output or one name, and what the content may read.

const std = @import("std");
const kit = @import("kit_test.zig");
const analysis = @import("analysis");
const t = std.testing;

test "write: a string, a cmd_args and a list, their arguments one to a line, no newline after the last" {
    try kit.expectBody(
        \\    a = ctx.actions.write("a.txt", "hello")
        \\    ctx.actions.write("b.txt", cmd_args("x", cmd_args("y", "z", delimiter = "+"), ""))
        \\    ctx.actions.write("c.txt", ["p", ["q"], cmd_args()])
        \\    ctx.actions.write("d.txt", [])
        \\    out = a
    , "<build artifact a.txt bound to root//:t ({L})>" ++
        "\nwrite a.txt [] -> [{t}/a.txt file]: \"hello\"" ++
        "\nwrite b.txt [] -> [{t}/b.txt file]: \"x\\ny+z\\n\"" ++
        "\nwrite c.txt [] -> [{t}/c.txt file]: \"p\\nq\"" ++
        "\nwrite d.txt [] -> [{t}/d.txt file]: \"\"");
}

test "write: a cmd_args is written as it is once the analysis is done; a list as it was when given (defect: arguments added later lost, or a list's later items written)" {
    try kit.expectBody(
        \\    c = cmd_args("a")
        \\    l = ["x"]
        \\    ctx.actions.write("c", c)
        \\    ctx.actions.write("l", l)
        \\    c.add("b")
        \\    l.append("y")
    , "ok\nwrite c [] -> [{t}/c file]: \"a\\nb\"\nwrite l [] -> [{t}/l file]: \"x\"");
}

test "write: paths relative to the project's root, or below it with absolute = True; relative_to still wins; is_executable is kept" {
    try kit.expectBody(
        \\    w = ctx.actions.write("w", "x")
        \\    src = test_artifact("s/a.c")
        \\    ctx.actions.write("r", [w, src, test_artifact("b.c")])
        \\    ctx.actions.write("abs", [w, src, cmd_args(src, relative_to = w)], absolute = True, is_executable = True)
    , "ok\nwrite w [] -> [{t}/w file]: \"x\"" ++
        "\nwrite r [] -> [{t}/r file]: \"{t}/w\\ns/a.c\\n./b.c\"" ++
        "\nwrite abs [] -> [{t}/abs file]: \"/project/{t}/w\\n/project/s/a.c\\n../../../../s/a.c\" executable absolute");
}

test "write: an output declared before, by its artifact or its output artifact, prefix and has_content_based_path kept" {
    try kit.expectBody(
        \\    o = ctx.actions.declare_output("p", "o")
        \\    f = ctx.actions.declare_output("f", has_content_based_path = False)
        \\    ctx.actions.write(o, "1")
        \\    ctx.actions.write(f.as_output(), "2", has_content_based_path = False, dep_files_fingerprint_using_canonical_paths = False, exec_group = None)
        \\    out = [o, f]
    , "[<build artifact p/o bound to root//:t ({L})>, <build artifact f bound to root//:t ({L})>]" ++
        "\nwrite p/o [] -> [{t}/p/o file_or_directory]: \"1\"" ++
        "\nwrite f [] -> [{t}/f file_or_directory fixed]: \"2\"");
}

test "write: an output that is a directory, or declared with another has_content_based_path, is refused with Buck2's words" {
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o", dir = True)
        \\    ctx.actions.write(o, "1")
    , "Expected File, but `o` is already declared as Directory");
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.write(o, "1", has_content_based_path = True)
    , "Artifact `o` was declared with `has_content_based_path = false`, but is now being used with `has_content_based_path = true`");
    try kit.expectBodyRefused("    ctx.actions.write(test_artifact(\"a.c\"), \"1\")\n", "attempted to use source artifact <source artifact a.c> as the output of an action. Source artifacts may not be outputs.");
}

test "write: two actions that produce one output are refused (defect: the second action silently replaces the first)" {
    const twice = "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/o`, action: (target: `root//:t ({L})`, id: `0`)";
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write(o, "1")
        \\    ctx.actions.write(o.as_output(), "2")
    , twice);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write(o, "1")
        \\    ctx.actions.copy_file(o, test_artifact("a.c"))
    , twice);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write_json(o, [])
        \\    ctx.actions.symlinked_dir(o.as_output(), {})
    , twice);
}

test "write: one category and identifier twice in one analysis is refused once it is done (defect: two actions under one name)" {
    // Two writes whose outputs have one short path under two prefixes: their `write_macros_to_file` actions are both named by it.
    try kit.expectBodyRefused(
        \\    test_write_macros(ctx.actions, ctx.actions.declare_output("x", "m"), "1", 1)
        \\    test_write_macros(ctx.actions, ctx.actions.declare_output("y", "m"), "2", 1)
    , "Action category `write_macros_to_file` contains duplicate identifier `m`; category-identifier pairs must be unique within a rule");
}

test "write: an output of this analysis in the content that is not bound yet is refused when its path depends on it, or it is read (defect: a path written before it is known)" {
    const unbound = "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o";
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write("w", cmd_args(o))
    , unbound);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.write("w", [o], with_inputs = True)
    , unbound);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write_json("w", {"a": o})
    , unbound);
    // Not read and its path known: written once the analysis is done, by then bound.
    try kit.expectBody(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.write("w", [o, o.as_output()])
        \\    ctx.actions.write(o, "x")
    , "ok\nwrite w [] -> [{t}/w file]: \"{t}/o\\n{t}/o\"\nwrite o [] -> [{t}/o file_or_directory fixed]: \"x\"");
}

test "write: with_inputs = True gives an artifact that carries what the content reads; without, it carries nothing" {
    try kit.expectBody(
        \\    a = test_artifact("a.c")
        \\    w = ctx.actions.write("w", "x")
        \\    yes = ctx.actions.write("with", cmd_args(a, hidden = [w, a]), with_inputs = True)
        \\    no = ctx.actions.write("without", [a])
        \\    out = [test_associated(yes), test_associated(no), test_associated(yes.project("p"))]
    , "[[<source artifact a.c>, <build artifact w bound to root//:t ({L})>], [], [<source artifact a.c>, <build artifact w bound to root//:t ({L})>]]" ++
        "\nwrite w [] -> [{t}/w file]: \"x\"\nwrite with [] -> [{t}/with file]: \"./a.c\"\nwrite without [] -> [{t}/without file]: \"./a.c\"");
}

test "write: allow_args = True gives the artifact and the files its macros write, each written first by write_macros_to_file" {
    try kit.expectBody("    out = ctx.actions.write(\"w\", \"x\", allow_args = True)\n", "(<build artifact w bound to root//:t ({L})>, [])\nwrite w [] -> [{t}/w file]: \"x\" macro_files []");
    try kit.expectBody(
        \\    r = test_write_macros(ctx.actions, "w.txt", "x", 2, allow_args = True)
        \\    out = [r, test_associated(r[0])]
    , "[(<build artifact w.txt bound to root//:t ({L})>, [<build artifact __macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/0.macro bound to root//:t ({L})>, <build artifact __macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/1.macro bound to root//:t ({L})>]), " ++
        "[<build artifact __macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/0.macro bound to root//:t ({L})>, <build artifact __macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/1.macro bound to root//:t ({L})>]]" ++
        "\nwrite_macros_to_file w.txt [] -> [{t}/__macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/0.macro file, {t}/__macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/1.macro file]: 2 macros" ++
        "\nwrite w.txt [] -> [{t}/w.txt file]: \"x\" macro_files [{t}/__macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/0.macro, {t}/__macros/cddf2730c0b8b278d50b6fe282c82d1bad7648fc/1.macro]");
    // Without allow_args, the macro files are written but neither given nor named by the write.
    try kit.expectBody(
        \\    out = test_write_macros(ctx.actions, ctx.actions.declare_output("p", "w"), "x", 1)
    , "<build artifact p/w bound to root//:t ({L})>" ++
        "\nwrite_macros_to_file w [] -> [{t}/__macros/f1f8c603cd033ed50f2fd117da93555a872a8e5a/0.macro file]: 1 macros" ++
        "\nwrite p/w [] -> [{t}/p/w file_or_directory]: \"x\"");
}

test "write: each parameter's type is checked with Buck2's words, and a parameter the engine does not implement is refused by name" {
    try kit.expectBodyRefused("    ctx.actions.write(\"w\")\n", "write: missing argument for content");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\")\n", "write_json: missing argument for content");
    try kit.expectBodyRefused("    ctx.actions.write(1, \"x\")\n", "Type of parameter `output` doesn't match, expected `Artifact | OutputArtifact | str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", 1)\n", "Type of parameter `content` doesn't match, expected `" ++ analysis.typing.arg_or_list_text ++ "`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", (\"a\",))\n", "Type of parameter `content` doesn't match, expected `" ++ analysis.typing.arg_or_list_text ++ "`, actual `tuple (repr: (\"a\",))`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", is_executable = 1)\n", "Type of parameter `is_executable` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", absolute = None)\n", "Type of parameter `absolute` doesn't match, expected `bool`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", has_content_based_path = 1)\n", "Type of parameter `has_content_based_path` doesn't match, expected `None | bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", use_dep_files_placeholder_for_content_based_paths = 1)\n", "Type of parameter `use_dep_files_placeholder_for_content_based_paths` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", dep_files_fingerprint_using_canonical_paths = True)\n", "ctx.actions.write: `dep_files_fingerprint_using_canonical_paths` is not supported by the engine yet");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", exec_group = \"g\")\n", "ctx.actions.write: `exec_group` is not supported by the engine yet");
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", exec_group = False)\n", "ctx.actions.write: `exec_group` is not supported by the engine yet");
    try kit.expectBodyRefused("    ctx.actions.write_json(1, [])\n", "Type of parameter `output` doesn't match, expected `Artifact | OutputArtifact | str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [], pretty = 1)\n", "Type of parameter `pretty` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [], has_content_based_path = \"x\")\n", "Type of parameter `has_content_based_path` doesn't match, expected `None | bool`, actual `string (repr: \"x\")`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [], use_dep_files_placeholder_for_content_based_paths = 1)\n", "Type of parameter `use_dep_files_placeholder_for_content_based_paths` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [], dep_files_fingerprint_using_canonical_paths = True)\n", "ctx.actions.write_json: `dep_files_fingerprint_using_canonical_paths` is not supported by the engine yet");
    try kit.expectBodyRefused("    ctx.actions.write_json(\"j\", [], exec_group = \"g\")\n", "ctx.actions.write_json: `exec_group` is not supported by the engine yet");
}

test "write: use_dep_files_placeholder_for_content_based_paths = True writes what a write without it writes, for write and write_json (defect: the prelude's redacted argsfiles refused)" {
    try kit.expectBody(
        \\    a = test_artifact("a.c")
        \\    w = ctx.actions.write("w", "x")
        \\    ctx.actions.write("p", ["-I", w, a], use_dep_files_placeholder_for_content_based_paths = True)
        \\    ctx.actions.write("q", ["-I", w, a], use_dep_files_placeholder_for_content_based_paths = False)
        \\    ctx.actions.write_json("j", [w, a], use_dep_files_placeholder_for_content_based_paths = True)
    , "ok\nwrite w [] -> [{t}/w file]: \"x\"" ++
        "\nwrite p [] -> [{t}/p file]: \"-I\\n{t}/w\\n./a.c\"" ++
        "\nwrite q [] -> [{t}/q file]: \"-I\\n{t}/w\\n./a.c\"" ++
        "\nwrite_json j [] -> [{t}/j file]: \"[\\\"{t}/w\\\",\\\"./a.c\\\"]\"");
}

test "write_json: with_inputs = True gives a WriteJsonCliArgs that writes the file's path and reads it and what the content reads" {
    try kit.expectBody(
        \\    a = test_artifact("a.c")
        \\    j = ctx.actions.write_json("j.json", {"src": a}, with_inputs = True, pretty = False)
        \\    ctx.actions.write("w", cmd_args(j, format = "@{}"), with_inputs = True)
        \\    out = [repr(j), type(j), test_associated(ctx.actions.write("v", j, with_inputs = True))]
    , "[\"<WriteJsonCliArgs>\", \"WriteJsonCliArgs\", [<build artifact j.json bound to root//:t ({L})>, <source artifact a.c>]]" ++
        "\nwrite_json j.json [] -> [{t}/j.json file]: \"{\\\"src\\\":\\\"./a.c\\\"}\"" ++
        "\nwrite w [] -> [{t}/w file]: \"@{t}/j.json\"" ++
        "\nwrite v [] -> [{t}/v file]: \"{t}/j.json\"");
}

test "actions: ctx.actions is written <ctx.actions> and lists its methods" {
    try kit.expectBody("    out = [repr(ctx.actions), dir(ctx.actions), hasattr(ctx.actions, \"run_later\")]\n",
        \\["<ctx.actions>", ["artifact_tag", "cas_artifact", "copied_dir", "copy_dir", "copy_file", "declare_output", "digest_config", "download_file", "npm_scripts", "npm_tree", "npm_unpack", "run", "symlink_file", "symlinked_dir", "write", "write_json"], False]
    );
}

/// The files of one target `//:t` whose implementation's body is `body`, in a module that names the execution group `Link`.
fn withGroup(comptime body: []const u8) [2][2][]const u8 {
    return kit.pkg(
        "Link = exec_group()\n\ndef _impl(ctx):\n" ++ body ++ "\n    return [DefaultInfo()]\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
}

test "write: exec_group = DefaultExecGroup writes what no group writes, and one no global names is refused, for write and write_json" {
    const wrote = "ok\nwrite w [] -> [{t}/w file]: \"x\"";
    const plain = comptime withGroup("    ctx.actions.write(\"w\", \"x\", exec_group = DefaultExecGroup)\n");
    try kit.expectOutcome(&plain, "//:t", wrote);
    const json = comptime withGroup("    ctx.actions.write_json(\"w\", [], exec_group = DefaultExecGroup)\n");
    const json_none = comptime withGroup("    ctx.actions.write_json(\"w\", [], exec_group = None)\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(try kit.outcome(arena.allocator(), &json_none, "//:t"), try kit.outcome(arena.allocator(), &json, "//:t"));
    try kit.expectBodyRefused("    ctx.actions.write(\"w\", \"x\", exec_group = exec_group())\n", "Execution group has not yet been assigned to a global");
}

/// The files of a package whose rules run `body`: `r` declares the default group and `Link`, with a constraint attribute for `Link`;
/// `named` declares `Link` alone. `//:t` is an `r`, `//:nowhere` an `r` whose `Link` no platform runs, `//:n` a `named`.
fn grouped(comptime body: []const u8) [2][2][]const u8 {
    return .{
        .{ "defs.bzl", "Link = exec_group()\n\ndef _impl(ctx):\n" ++ body ++ "\n    return [DefaultInfo()]\n\n" ++
            "r = rule(impl = _impl, attrs = {\"link_with\": attrs.exec_compatible_with(exec_group = Link, default = [])}, exec_groups = [DefaultExecGroup, Link])\n" ++
            "named = rule(impl = _impl, attrs = {}, exec_groups = [Link])\n" },
        .{ "RULES", "load(\":defs.bzl\", \"named\", \"r\")\nr(name = \"t\")\nr(name = \"nowhere\", link_with = [\"//cfg:linux_os\"])\nnamed(name = \"n\")\n" },
    };
}

test "write: write and write_json in a group are recorded in it, a write's macro files with it; the others of the rule in DefaultExecGroup" {
    const files = comptime grouped(
        \\    ctx.actions.write("w", "x", exec_group = Link)
        \\    ctx.actions.write_json("j", [], exec_group = Link)
        \\    ctx.actions.write("d", "y")
        \\    test_write_macros(ctx.actions, "m", "z", 1, exec_group = Link)
    );
    try kit.expectOutcome(&files, "//:t", "ok\n" ++
        "write w [] -> [{t}/w file]: \"x\" in Link\n" ++
        "write_json j [] -> [{t}/j file]: \"[]\" in Link\n" ++
        "write d [] -> [{t}/d file]: \"y\" in DefaultExecGroup\n" ++
        "write_macros_to_file m [] -> [{t}/__macros/6b0d31c0d563223024da45691584643ac78c96e8/0.macro file]: 1 macros in Link\n" ++
        "write m [] -> [{t}/m file]: \"z\" in Link");
}

test "write: the default group of a rule that does not declare it is refused before the output is read, a group with no platform once it is" {
    const default = "The action runs in the default execution group, which the rule does not declare. Pass `exec_group`, or add `DefaultExecGroup` to `exec_groups`";
    // The output, a source file, would be refused too: the group is refused first, as Buck2 checks it first.
    const write = comptime grouped("    ctx.actions.write(test_artifact(\"a\"), \"x\")\n");
    try kit.expectRefused(&write, "//:n", default);
    const json = comptime grouped("    ctx.actions.write_json(test_artifact(\"a\"), [])\n");
    try kit.expectRefused(&json, "//:n", default);
    const none = "runs in execution group `Link`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped";
    const linked = comptime grouped("    ctx.actions.write(\"w\", \"x\", exec_group = Link)\n");
    try kit.expectRefused(&linked, "//:nowhere", "Action with category `write` and identifier `w` " ++ none);
    const linked_json = comptime grouped("    ctx.actions.write_json(\"j\", [], exec_group = Link)\n");
    try kit.expectRefused(&linked_json, "//:nowhere", "Action with category `write_json` and identifier `j` " ++ none);
}
