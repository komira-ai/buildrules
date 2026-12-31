//! `ctx.actions.run` (run.zig): every argument kept in the record, the command and what it reads and writes, and each refusal in
//! Buck2's words and order.

const std = @import("std");
const kit = @import("kit_test.zig");
const analysis = @import("analysis");
const record = @import("record.zig");
const t = std.testing;

/// The files of `//:t`, whose rule's implementation has the body `body` (`ctx` in scope), in a module that also defines the function
/// `on_failure` at its top level.
fn withHandler(comptime body: []const u8) [2][2][]const u8 {
    return kit.pkg(
        "def on_failure(ctx):\n    return []\n\ndef _impl(ctx):\n" ++ body ++ "\n    return [DefaultInfo()]\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
}

fn expectHandlerBody(comptime body: []const u8, want: []const u8) !void {
    const fs = comptime withHandler(body);
    return kit.expectOutcome(&fs, "//:t", want);
}

test "run: every argument Buck2 takes, given a value other than its default, is in the record (defect: an argument accepted and dropped)" {
    try expectHandlerBody(
        \\    a = test_artifact("a.c")
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    e = ctx.actions.declare_output("e", has_content_based_path = False)
        \\    ctx.actions.run(
        \\        cmd_args("cc", a, o.as_output(), e.as_output(), hidden = [test_artifact("h.h")]),
        \\        category = "cxx_compile",
        \\        identifier = "a.c",
        \\        env = {"Z": "1", "A": cmd_args(a, format = "-I{}")},
        \\        local_only = False,
        \\        prefer_local = False,
        \\        prefer_remote = True,
        \\        low_pass_filter = False,
        \\        always_print_stderr = True,
        \\        weight_percentage = 50,
        \\        dep_files = {},
        \\        dep_file_fingerprints = [],
        \\        metadata_env_var = "META",
        \\        metadata_path = "meta.json",
        \\        incremental_metadata_ignore_tags = (),
        \\        no_outputs_cleanup = True,
        \\        incremental_remote_outputs = True,
        \\        allow_cache_upload = False,
        \\        allow_dep_file_cache_upload = True,
        \\        allow_offline_output_cache = True,
        \\        force_full_hybrid_if_capable = True,
        \\        exe = RunInfo(args = ["tool", test_artifact("tool.sh")]),
        \\        unique_input_inodes = True,
        \\        error_handler = on_failure,
        \\        remote_execution_dependencies = [{"smc_tier": "t", "id": "i"}],
        \\        re_gang_workers = [{"os": "linux"}, {}],
        \\        remote_execution_dynamic_image = {"identifier": "img:1", "drop_host_mount_globs": []},
        \\        timeout_seconds = 60,
        \\        meta_internal_extra_params = {"policy": {"priority": 1}},
        \\        outputs_for_error_handler = [e.as_output(), o.as_output(), e.as_output()],
        \\        expect_eligible_for_dedupe = False,
        \\        exec_group = None,
        \\    )
    , "ok\ncxx_compile a.c [src root//a.c, src root//h.h, src root//tool.sh] -> [{t}/o file_or_directory fixed, {t}/e file_or_directory fixed]: " ++
        "exe [\"tool\", \"./tool.sh\"] [\"cc\", \"./a.c\", \"{t}/o\", \"{t}/e\"] env {A=-I./a.c, Z=1} prefer_remote low_pass_filter false always_print_stderr" ++
        " weight_percentage 50 metadata META=meta.json no_outputs_cleanup incremental_remote_outputs allow_cache_upload false allow_dep_file_cache_upload" ++
        " allow_offline_output_cache force_full_hybrid_if_capable unique_input_inodes error_handler root//defs.bzl:on_failure" ++
        " remote_execution_dependencies {smc_tier=t, id=i} re_gang_worker {os=linux} re_gang_worker {}" ++
        " remote_execution_dynamic_image {\"identifier\":\"img:1\",\"drop_host_mount_globs\":[]} timeout_seconds 60" ++
        " meta_internal_extra_params {\"policy\":{\"priority\":1}} outputs_for_error_handler #1 #0 expect_eligible_for_dedupe false");
}

test "run: the defaults, and each argument not given, are Buck2's (defect: a default that differs from Buck2's)" {
    try kit.expectBody(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.run(["touch", o.as_output()], category = "touch")
        \\    ctx.actions.run(cmd_args("x", ctx.actions.declare_output("p").as_output()), category = "x", identifier = None, allow_cache_upload = None, timeout_seconds = None, error_handler = None, remote_execution_dynamic_image = None, meta_internal_extra_params = None, expect_eligible_for_dedupe = None, low_pass_filter = True, weight = 1)
    , "ok\ntouch - [] -> [{t}/o file_or_directory]: [\"touch\", \"{t}/o\"]\nx - [] -> [{t}/p file_or_directory]: [\"x\", \"{t}/p\"]");
}

test "run: an exe that is a RunInfo begins the command with its args, a WorkerRunInfo with its exe; their artifacts are inputs (defect: the tool is not an input, so it is missing in the sandbox)" {
    try kit.expectBody(
        \\    tool = RunInfo(args = cmd_args(test_artifact("bin/tool"), "--flag"))
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", exe = tool)
        \\    w = WorkerRunInfo(worker = WorkerInfo(["w"]), exe = ["java", test_artifact("t.jar")])
        \\    ctx.actions.run([ctx.actions.declare_output("p").as_output()], category = "b", exe = w)
    , "ok\na - [src root//bin/tool] -> [{t}/o file_or_directory]: exe [\"bin/tool\", \"--flag\"] [\"{t}/o\"]" ++
        "\nb - [src root//t.jar] -> [{t}/p file_or_directory]: exe [\"java\", \"./t.jar\"] [\"{t}/p\"]");
}

test "run: the inputs are every artifact of the command, exe and env, hidden ones too, each once, sorted by their paths (defect: a hidden input missing in the sandbox)" {
    try kit.expectBody(
        \\    w = ctx.actions.write("w", "x")
        \\    a = test_artifact("a.c")
        \\    ctx.actions.run(
        \\        [cmd_args("cc", a, hidden = [w, test_artifact("z.h"), a]), ctx.actions.declare_output("o").as_output()],
        \\        category = "c",
        \\        env = {"P": test_artifact("p.txt")},
        \\        exe = RunInfo(args = [test_artifact("cc.sh")]),
        \\    )
    , "ok\nwrite w [] -> [{t}/w file]: \"x\"" ++
        "\nc - [src root//a.c, src root//cc.sh, out {t}/w #0, src root//p.txt, src root//z.h] -> [{t}/o file_or_directory]: exe [\"./cc.sh\"] [\"cc\", \"./a.c\", \"{t}/o\"] env {P=./p.txt}");
}

test "run: a cmd_args added to after the call: the argument is in the command and its artifact an input; an output added is refused (defect: an input missing from the sandbox, or an output no action binds)" {
    try kit.expectBody(
        \\    c = cmd_args("cc")
        \\    ctx.actions.run([c, ctx.actions.declare_output("o").as_output()], category = "c")
        \\    c.add(test_artifact("late.c"))
    , "ok\nc - [src root//late.c] -> [{t}/o file_or_directory]: [\"cc\", \"./late.c\", \"{t}/o\"]");
    try kit.expectBodyRefused(
        \\    c = cmd_args("cc")
        \\    ctx.actions.run([c, ctx.actions.declare_output("o").as_output()], category = "c")
        \\    p = ctx.actions.declare_output("p")
        \\    ctx.actions.write(p, "1")
        \\    c.add(p.as_output())
    , "ctx.actions.run: the output `(root//:t ({L}))/p` was added to the command of the action `c` after the action was registered");
}

test "run: env values must be command-line arguments, each artifact bound, and its keys strings (defect: a value that is not one argument set as a variable)" {
    const want = "dict[str, " ++ analysis.typing.arg_text ++ "]";
    const o = "    o = ctx.actions.declare_output(\"o\").as_output()\n";
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", env = {\"A\": 1})\n", "Type of parameter `env` doesn't match, expected `" ++ want ++ "`, actual `dict (repr: {\"A\": 1})`");
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", env = {\"A\": [\"x\"]})\n", "Type of parameter `env` doesn't match, expected `" ++ want ++ "`, actual `dict (repr: {\"A\": [\"x\"]})`");
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", env = {1: \"x\"})\n", "Type of parameter `env` doesn't match, expected `" ++ want ++ "`, actual `dict (repr: {1: \"x\"})`");
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", env = {\"A\": ctx.actions.declare_output(\"u\")})\n", "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/u");
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", env = None)\n", "Type of parameter `env` doesn't match, expected `" ++ want ++ "`, actual `NoneType (repr: None)`");
    try kit.expectBody(o ++ "    ctx.actions.run([o], category = \"a\", env = {\"B\": \"2\", \"A\": cmd_args(\"x\", \"y\")})\n", "ok\na - [] -> [{t}/o file_or_directory]: [\"{t}/o\"] env {A=x y, B=2}");
}

test "run: a missing argument and an unknown one are refused in Buck2's words and order (defect: a misspelt argument silently ignored)" {
    const o = "    o = ctx.actions.declare_output(\"o\").as_output()\n";
    try kit.expectBodyRefused("    ctx.actions.run(category = \"a\")\n", "Missing positional-only parameter `arguments` for call to `run`");
    try kit.expectBodyRefused("    ctx.actions.run(arguments = [\"x\"], category = \"a\")\n", "Missing positional-only parameter `arguments` for call to `run`");
    try kit.expectBodyRefused("    ctx.actions.run([\"x\"], nope = 1)\n", "Missing named-only parameter `category` for call to `run`");
    try kit.expectBodyRefused("    ctx.actions.run([\"x\"], [\"y\"], [\"z\"], category = \"a\", nope = 1)\n", "Found 2 extra positional argument(s) for call to run");
    try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"a\", required_local_resources = [], nope = 1)\n", "Found `required_local_resources` `nope` extra named parameter(s) for call to run");
}

test "run: each argument's type is checked in the order of the parameters, with Buck2's words" {
    const o = "    o = ctx.actions.declare_output(\"o\").as_output()\n";
    const Case = struct { []const u8, []const u8 };
    const cases = [_]Case{
        .{ "1, category = \"a\"", "Type of parameter `arguments` doesn't match, expected `" ++ analysis.typing.arg_or_list_text ++ "`, actual `int (repr: 1)`" },
        .{ "[o], category = 1", "Type of parameter `category` doesn't match, expected `str`, actual `int (repr: 1)`" },
        .{ "[o], category = \"a\", identifier = 1", "Type of parameter `identifier` doesn't match, expected `None | str`, actual `int (repr: 1)`" },
        .{ "[o], category = \"a\", local_only = None", "Type of parameter `local_only` doesn't match, expected `bool`, actual `NoneType (repr: None)`" },
        .{ "[o], category = \"a\", weight = None", "Type of parameter `weight` doesn't match, expected `int`, actual `NoneType (repr: None)`" },
        .{ "[o], category = \"a\", dep_files = {\"d\": 1}", "Type of parameter `dep_files` doesn't match, expected `dict[str, ArtifactTag]`, actual `dict (repr: {\"d\": 1})`" },
        .{ "[o], category = \"a\", dep_file_fingerprints = [1]", "Type of parameter `dep_file_fingerprints` doesn't match, expected `list[DepFileFingerprint] | tuple[DepFileFingerprint, ...]`, actual `list (repr: [1])`" },
        .{ "[o], category = \"a\", metadata_path = None", "Type of parameter `metadata_path` doesn't match, expected `str`, actual `NoneType (repr: None)`" },
        .{ "[o], category = \"a\", incremental_metadata_ignore_tags = [\"t\"]", "Type of parameter `incremental_metadata_ignore_tags` doesn't match, expected `list[ArtifactTag] | tuple[ArtifactTag, ...]`, actual `list (repr: [\"t\"])`" },
        .{ "[o], category = \"a\", allow_cache_upload = 1", "Type of parameter `allow_cache_upload` doesn't match, expected `None | bool`, actual `int (repr: 1)`" },
        .{ "[o], category = \"a\", exe = None", "Type of parameter `exe` doesn't match, expected `RunInfo | WorkerRunInfo`, actual `NoneType (repr: None)`" },
        .{ "[o], category = \"a\", exe = [\"x\"]", "Type of parameter `exe` doesn't match, expected `RunInfo | WorkerRunInfo`, actual `list (repr: [\"x\"])`" },
        .{ "[o], category = \"a\", error_handler = 1", "Type of parameter `error_handler` doesn't match, expected `None | typing.Callable`, actual `int (repr: 1)`" },
        .{ "[o], category = \"a\", remote_execution_dependencies = [{\"a\": 1}]", "Type of parameter `remote_execution_dependencies` doesn't match, expected `list[dict[str, str]]`, actual `list (repr: [{\"a\": 1}])`" },
        .{ "[o], category = \"a\", remote_execution_dynamic_image = []", "Type of parameter `remote_execution_dynamic_image` doesn't match, expected `None | dict`, actual `list (repr: [])`" },
        .{ "[o], category = \"a\", timeout_seconds = \"1\"", "Type of parameter `timeout_seconds` doesn't match, expected `None | int`, actual `string (repr: \"1\")`" },
        .{ "[o], category = \"a\", outputs_for_error_handler = [1]", "Type of parameter `outputs_for_error_handler` doesn't match, expected `list[OutputArtifact] | tuple[OutputArtifact, ...]`, actual `list (repr: [1])`" },
        .{ "[o], category = \"a\", exec_group = \"g\"", "Type of parameter `exec_group` doesn't match, expected `ExecGroup | None`, actual `string (repr: \"g\")`" },
        // The first in the order of the parameters, whichever order the call gives them in.
        .{ "[o], exec_group = 1, category = 2", "Type of parameter `category` doesn't match, expected `str`, actual `int (repr: 2)`" },
        // An int that does not fit 32 bits, when its parameter's turn comes.
        .{ "[o], category = \"a\", weight = -1, exe = None", "Integer value is too big to fit in u32: -1" },
        .{ "[o], category = \"a\", timeout_seconds = 4294967296", "Integer value is too big to fit in u32: 4294967296" },
        .{ "[o], category = \"a\", weight_percentage = 100000000000000000000", "Integer value is too big to fit in u32: 100000000000000000000" },
    };
    inline for (cases) |c| try kit.expectBodyRefused(o ++ "    ctx.actions.run(" ++ c[0] ++ ")\n", c[1]);
}

test "run: the checks of the arguments' values, each in Buck2's words, in its order (defect: a value Buck2 refuses accepted)" {
    const o = "    o = ctx.actions.declare_output(\"o\").as_output()\n";
    const Case = struct { []const u8, []const u8 };
    const cases = [_]Case{
        .{ "[o], category = \"a\", incremental_remote_outputs = True, local_only = True, prefer_local = True", "Action is marked with `incremental_remote_outputs` but not `no_outputs_cleanup`, which is not allowed." },
        .{ "[o], category = \"a\", local_only = True, prefer_local = True", "cannot have `local_only = True` and `prefer_local = True` at the same time" },
        .{ "[o], category = \"a\", local_only = True, prefer_remote = True", "cannot have `local_only = True` and `prefer_remote = True` at the same time" },
        .{ "[o], category = \"a\", prefer_local = True, prefer_remote = True", "cannot have `prefer_local = True` and `prefer_remote = True` at the same time" },
        .{ "[o], category = \"a\", local_only = True, prefer_local = True, prefer_remote = True", "cannot have `local_only = True`, `prefer_local = True` and `prefer_remote = True` at the same time" },
        .{ "[o], category = \"a\", weight = 0", "`weight` must be a positive integer, got `0`" },
        .{ "[o], category = \"a\", weight = 0, weight_percentage = 5", "`weight` and `weight_percentage` cannot both be passed" },
        .{ "[o], category = \"a\", weight_percentage = 101", "Invalid `weight_percentage`\n\nCaused by:\n    WeightPercentage value cannot exceed 100: 101" },
        .{ "[o], category = \"a\", weight_percentage = 256", "Invalid `weight_percentage`\n\nCaused by:\n    0: WeightPercentage value must convert to u8\n    1: out of range integral type conversion attempted" },
        .{ "[o], category = \"a\", metadata_env_var = \"M\"", "missing `metadata_path` parameter which is required when `metadata_env_var` parameter is present" },
        .{ "[o], category = \"a\", metadata_path = \"m\"", "missing `metadata_env_var` parameter which is required when `metadata_path` parameter is present" },
        .{ "[o], category = \"a\", metadata_env_var = \"M\", metadata_path = \"/m\"", "expected a relative path but got an absolute path instead: `/m`" },
        .{ "[\"echo\"], category = \"a\", metadata_env_var = \"M\"", "missing `metadata_path` parameter which is required when `metadata_env_var` parameter is present" },
        .{ "[\"echo\"], category = \"A\"", "expected at least one output artifact, did not get any" },
        .{ "[o], category = \"a\", outputs_for_error_handler = (ctx.actions.declare_output(\"q\").as_output(),)", "`<output artifact for q>` was marked to be materialized on failure but is not declared as an output of the action." },
        .{ "[o], category = \"A\", timeout_seconds = 0", "Invalid category `A`. Must be a snake_cased identifier consisting of lowercase alphanumeric characters, e.g. `cxx_compile`. Each section of the snake_cased identifier must begin with a lowercase letter (not a number)." },
        .{ "[o], category = \"a\", timeout_seconds = 0", "`timeout_seconds` must be a positive integer, got `0`" },
        .{ "[o], category = \"a\", incremental_remote_outputs = True, no_outputs_cleanup = True", "Action is marked with `incremental_remote_outputs` but output `(root//:t ({L}))/o` is content-based, which is not allowed." },
        .{ "[o], category = \"a\", expect_eligible_for_dedupe = True, error_handler = len", "ctx.actions.run: `error_handler` must be a function defined with `def` at the top level of a module: the job finds it by its module and name; got `<built-in function len>`" },
        .{ "[o], category = \"a\", error_handler = lambda ctx: []", "ctx.actions.run: `error_handler` must be a function defined with `def` at the top level of a module: the job finds it by its module and name; got `<function lambda>`" },
    };
    inline for (cases) |c| try kit.expectBodyRefused(o ++ "    ctx.actions.run(" ++ c[0] ++ ")\n", c[1]);
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.run([o.as_output()], category = "a", expect_eligible_for_dedupe = True)
    , "Action is marked with `expect_eligible_for_dedupe` but output `(root//:t ({L}))/o` is not content-based");
}

test "run: an error handler is a function its module holds at its top level under its name, which the job can find again (defect: a handler recorded that the job cannot load)" {
    const refused = "error: ctx.actions.run: `error_handler` must be a function defined with `def` at the top level of a module: the job finds it by its module and name; got ";
    // Nested, and nested under the name of a top-level function: the module holds another function under the name.
    try expectHandlerBody(
        \\    def nested(ctx):
        \\        return []
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", error_handler = nested)
    , refused ++ "`<function nested>`");
    try expectHandlerBody(
        \\    def on_failure(ctx):
        \\        return []
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", error_handler = on_failure)
    , refused ++ "`<function on_failure>`");
    // Nested under the name of a top-level value that is no function.
    try kit.expectRefused(&kit.pkg(
        \\shadowed = 1
        \\def _impl(ctx):
        \\    def shadowed(ctx):
        \\        return []
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", error_handler = shadowed)
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {})
        \\
    , "r(name = \"t\")\n"), "//:t", refused["error: ".len..] ++ "`<function shadowed>`");
    // A top-level one, whichever name it is passed under.
    try expectHandlerBody(
        \\    h = on_failure
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", error_handler = h)
    , "ok\na - [] -> [{t}/o file_or_directory]: [\"{t}/o\"] error_handler root//defs.bzl:on_failure");
}

test "run: a category is snake case, each part a lower-case letter then lower-case letters and digits" {
    const o = "    o = ctx.actions.declare_output(\"o\").as_output()\n";
    const bad = [_][]const u8{ "", "a_", "_a", "a__b", "a_1b", "1a", "aB", "a-b" };
    inline for (bad) |c| try kit.expectBodyRefused(o ++ "    ctx.actions.run([o], category = \"" ++ c ++ "\")\n", "Invalid category `" ++ c ++ "`. Must be a snake_cased identifier consisting of lowercase alphanumeric characters, e.g. `cxx_compile`. Each section of the snake_cased identifier must begin with a lowercase letter (not a number).");
    try kit.expectBody(o ++ "    ctx.actions.run([o], category = \"a1_b2_c\")\n", "ok\na1_b2_c - [] -> [{t}/o file_or_directory]: [\"{t}/o\"]");
}

test "run: weights, executors and the checks they pass, as recorded" {
    try kit.expectBody(
        \\    ctx.actions.run([ctx.actions.declare_output("a").as_output()], category = "a", weight = 4, local_only = True)
        \\    ctx.actions.run([ctx.actions.declare_output("b").as_output()], category = "b", weight_percentage = 0, prefer_local = True)
        \\    ctx.actions.run([ctx.actions.declare_output("c").as_output()], category = "c", weight_percentage = 100, expect_eligible_for_dedupe = True)
        \\    ctx.actions.run([ctx.actions.declare_output("d").as_output()], category = "d", outputs_for_error_handler = [], re_gang_workers = [])
    , "ok\na - [] -> [{t}/a file_or_directory]: [\"{t}/a\"] local_only weight 4" ++
        "\nb - [] -> [{t}/b file_or_directory]: [\"{t}/b\"] prefer_local weight_percentage 0" ++
        "\nc - [] -> [{t}/c file_or_directory]: [\"{t}/c\"] weight_percentage 100 expect_eligible_for_dedupe true" ++
        "\nd - [] -> [{t}/d file_or_directory]: [\"{t}/d\"]");
}

test "run: an input not bound yet, an output of another action, and two actions under one name are refused (defect: a run reads an output no action makes, or two runs make one)" {
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.run([o, ctx.actions.declare_output("p").as_output()], category = "a")
    , "Artifact must be bound by now. If you are intending to use this artifact as the output of `run`, are you missing an `.as_output()` call?\n  Artifact: (root//:t ({L}))/o");
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write(o, "1")
        \\    ctx.actions.run([o.as_output()], category = "a")
    , "Attempted to bind an artifact which was already bound\n  Artifact: `(root//:t ({L}))/o`, action: (target: `root//:t ({L})`, id: `0`)");
    try kit.expectBodyRefused(
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a", identifier = "x")
        \\    ctx.actions.run([ctx.actions.declare_output("p").as_output()], category = "a", identifier = "x")
    , "Action category `a` contains duplicate identifier `x`; category-identifier pairs must be unique within a rule");
    try kit.expectBodyRefused(
        \\    ctx.actions.run([ctx.actions.declare_output("o").as_output()], category = "a")
        \\    ctx.actions.run([ctx.actions.declare_output("p").as_output()], category = "a")
    , "Analysis produced multiple actions with category `a` and at least one of them had no identifier. Add an identifier to these actions to disambiguate them");
}

test "run: an output of a dependency's analysis is refused as the output of a run" {
    try kit.expectRefused(&.{ .{ "defs.bzl",
        \\DepInfo = provider(fields = ["o"])
        \\def _dep(ctx):
        \\    o = ctx.actions.declare_output("o")
        \\    ctx.actions.write(o, "1")
        \\    return [DefaultInfo(), DepInfo(o = o)]
        \\def _impl(ctx):
        \\    ctx.actions.run([ctx.attrs.d[DepInfo].o.as_output()], category = "a")
        \\    return [DefaultInfo()]
        \\dep = rule(impl = _dep, attrs = {})
        \\r = rule(impl = _impl, attrs = {"d": attrs.dep()})
        \\
    }, .{ "RULES",
        \\load(":defs.bzl", "dep", "r")
        \\dep(name = "d")
        \\r(name = "t", d = ":d")
        \\
    } }, "//:t", "attempted to use artifact <build artifact o bound to root//:d ({L})> as the output of an action, but it was already used by another action in root//:d ({L})");
}

test "run: Weight.cores asks for the permits, or the percentage of the host's cores rounded up, never more than the host has" {
    const W = record.Weight;
    try t.expectEqual(4, W.cores(.{ .permits = 4 }, 8));
    try t.expectEqual(8, W.cores(.{ .permits = 16 }, 8));
    try t.expectEqual(4, W.cores(.{ .percentage = 50 }, 7));
    try t.expectEqual(1, W.cores(.{ .percentage = 1 }, 8));
    try t.expectEqual(0, W.cores(.{ .percentage = 0 }, 8));
    try t.expectEqual(8, W.cores(.{ .percentage = 100 }, 8));
    try t.expectEqual(std.math.maxInt(u32), W.cores(.{ .percentage = 100 }, std.math.maxInt(u32)));
}

test "run: an output met more than once, as itself, as a projection, in the environment or hidden, is one output of the action, and `outputs_for_error_handler` names it (defect: an output listed twice)" {
    try kit.expectBody(
        \\    d = ctx.actions.declare_output("d", dir = True)
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.run(
        \\        cmd_args(d.project("p").as_output(), o.as_output(), hidden = [d.as_output(), o.as_output()]),
        \\        category = "a",
        \\        env = {"OUT": o.as_output()},
        \\        outputs_for_error_handler = [o.as_output(), d.as_output()],
        \\    )
    , "ok\na - [] -> [{t}/d directory, {t}/o file_or_directory fixed]: [\"{t}/d/p\", \"{t}/o\"] env {OUT={t}/o} outputs_for_error_handler #1 #0");
}

test "run: exec_group = DefaultExecGroup is no group, and one no global names is refused" {
    const body = "    o = ctx.actions.declare_output(\"o\")\n    ctx.actions.run([\"touch\", o.as_output()], category = \"touch\", exec_group = ";
    const files = kit.pkg(
        "Link = exec_group()\n\ndef _impl(ctx):\n" ++ body ++ "DefaultExecGroup)\n    return [DefaultInfo()]\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
    const none = comptime kit.one(body ++ "None)\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(try kit.outcome(arena.allocator(), &none, "//:t"), try kit.outcome(arena.allocator(), &files, "//:t"));
    try kit.expectBodyRefused(body ++ "exec_group())\n", "Execution group has not yet been assigned to a global");
}

/// The files of a package whose rules run `body`: `r` declares the default group, `Link` and `Pack`, with a constraint attribute for
/// `Link`; `named` declares `Link` alone; `plain` declares none. `OtherLink` is a group named `Link` of another file. `//:t` is an `r`,
/// `//:nowhere` an `r` whose `Link` no platform runs (the one execution platform is `//cfg:exec`), `//:n` a `named` and `//:p` a `plain`.
fn grouped(comptime body: []const u8) [3][2][]const u8 {
    return .{
        .{ "other.bzl", "Link = exec_group()\n" },
        .{ "defs.bzl", "load(\":other.bzl\", OtherLink = \"Link\")\n\nLink = exec_group()\nPack = exec_group()\n\ndef _impl(ctx):\n" ++ body ++
            "\n    return [DefaultInfo()]\n\n" ++
            "r = rule(impl = _impl, attrs = {\"link_with\": attrs.exec_compatible_with(exec_group = Link, default = [])}, exec_groups = [DefaultExecGroup, Link, Pack])\n" ++
            "named = rule(impl = _impl, attrs = {}, exec_groups = [Link])\nplain = rule(impl = _impl, attrs = {})\n" },
        .{ "RULES", "load(\":defs.bzl\", \"named\", \"plain\", \"r\")\n" ++
            "r(name = \"t\")\nr(name = \"nowhere\", link_with = [\"//cfg:linux_os\"])\nnamed(name = \"n\")\nplain(name = \"p\")\n" },
    };
}

const touch = "    o = ctx.actions.declare_output(\"o\")\n    ctx.actions.run([\"touch\", o.as_output()], category = \"c\"";

test "run: an action in a group the rule declares is recorded in it; every other action of the rule, a copy too, in DefaultExecGroup" {
    const files = comptime grouped(touch ++ ", exec_group = Link)\n    d = ctx.actions.declare_output(\"d\")\n    ctx.actions.run([\"touch\", d.as_output()], category = \"d\")\n" ++
        "    ctx.actions.copy_file(\"e\", o)\n");
    try kit.expectOutcome(&files, "//:t", "ok\n" ++
        "c - [] -> [{t}/o file_or_directory]: [\"touch\", \"{t}/o\"] in Link\n" ++
        "d - [] -> [{t}/d file_or_directory]: [\"touch\", \"{t}/d\"] in DefaultExecGroup\n" ++
        "copy e [out {t}/o #0] -> [{t}/e file_or_directory]: copy in DefaultExecGroup");
    // A rule that declares no group refuses a named group, its list of groups empty, and records no group.
    try kit.expectOutcome(&files, "//:p", "error: Execution group `Link` is not declared by this rule. Declared groups: []");
    const plain = comptime grouped(touch ++ ")\n");
    try kit.expectOutcome(&plain, "//:p", "ok\nc - [] -> [{p}/o file_or_directory]: [\"touch\", \"{p}/o\"]");
    // A copy is in the default group of a rule that does not declare it, as Buck2 registers it.
    const copy = comptime grouped(touch ++ ", exec_group = Link)\n    ctx.actions.copy_file(\"e\", o)\n");
    try kit.expectOutcome(&copy, "//:n", "ok\n" ++
        "c - [] -> [{n}/o file_or_directory]: [\"touch\", \"{n}/o\"] in Link\n" ++
        "copy e [out {n}/o #0] -> [{n}/e file_or_directory]: copy in DefaultExecGroup");
}

test "run: a group the rule does not declare, the default group of a rule that does not declare it, and a group with no platform are refused with Buck2's texts" {
    const other = comptime grouped(touch ++ ", exec_group = OtherLink)\n");
    try kit.expectRefused(&other, "//:t", "Execution group `Link` is not declared by this rule. Declared groups: [`Link`, `Pack`]. The declared `Link` is a different group with the same name: each `exec_group()` call creates its own group");
    const pack = comptime grouped(touch ++ ", exec_group = Pack)\n");
    try kit.expectRefused(&pack, "//:n", "Execution group `Pack` is not declared by this rule. Declared groups: [`Link`]");
    const default = comptime grouped(touch ++ ")\n");
    try kit.expectRefused(&default, "//:n", "The action runs in the default execution group, which the rule does not declare. Pass `exec_group`, or add `DefaultExecGroup` to `exec_groups`");
    const link = comptime grouped(touch ++ ", identifier = \"i\", exec_group = Link)\n");
    try kit.expectRefused(&link, "//:nowhere", "Action with category `c` and identifier `i` runs in execution group `Link`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped");
    const unnamed = comptime grouped(touch ++ ", exec_group = Link)\n");
    try kit.expectRefused(&unnamed, "//:nowhere", "Action with category `c` runs in execution group `Link`, which has no compatible execution platform. Run `buck2 audit execution-platform-resolution` on the target to see why each platform was skipped");
    // `Pack`, which has no constraint, has the platform.
    const pack_t = comptime grouped(touch ++ ", exec_group = Pack)\n");
    try kit.expectOutcome(&pack_t, "//:nowhere", "ok\nc - [] -> [{nowhere}/o file_or_directory]: [\"touch\", \"{nowhere}/o\"] in Pack");
    // The run's own checks come first, as in Buck2: a run with no output in the undeclared default group is refused for its output.
    const no_output = comptime grouped("    ctx.actions.run([\"true\"], category = \"c\")\n");
    try kit.expectRefused(&no_output, "//:n", "expected at least one output artifact, did not get any");
}
