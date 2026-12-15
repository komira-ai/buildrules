//! The builtin providers of a build (build_info.zig) as an implementation makes them: `DefaultInfo`, `RunInfo`,
//! `TemplatePlaceholderInfo`, `LocalResourceInfo`, `WorkerInfo`, `WorkerRunInfo`, `ValidationInfo` with `ValidationSpec`, and
//! `InstallInfo` (provider_test `expectShows`, each also run with allocations refused).

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const typing = @import("typing.zig");
const expectShows = pt.expectShows;
const expectShowsRefused = pt.expectShowsRefused;

const di = pt.default_info;

test "DefaultInfo outputs are artifacts only: a string in default_outputs or default_output is refused, an artifact kept" {
    try expectShows("", "DefaultInfo(default_output = test_artifact(\"a\"))", "DefaultInfo(sub_targets={}, default_outputs=[<source artifact a>], other_outputs=[])");
    try expectShows("", "DefaultInfo(default_outputs = [test_artifact(\"a\")], other_outputs = [\"s\", test_artifact(\"b\")])", "DefaultInfo(sub_targets={}, default_outputs=[<source artifact a>], other_outputs=[\"s\", <source artifact b>])");
    try expectShows("", "DefaultInfo(None, None, [], {})", di);
    try expectShowsRefused("", "DefaultInfo(default_outputs = [\"x\"])", "Type of parameter `default_outputs` doesn't match, expected `None | list[Artifact]`, actual `list (repr: [\"x\"])`");
    try expectShowsRefused("", "DefaultInfo(default_output = \"x\")", "Type of parameter `default_output` doesn't match, expected `Artifact | None`, actual `string (repr: \"x\")`");
    try expectShowsRefused("", "DefaultInfo(other_outputs = [1])", "Type of parameter `other_outputs` doesn't match, expected `list[" ++ typing.arg_text ++ "]`, actual `list (repr: [1])`");
    try expectShowsRefused("", "DefaultInfo(default_output = test_artifact(\"a\"), default_outputs = [])", "Cannot specify both `default_output` and `default_outputs`.");
}

test "DefaultInfo sub_targets: each value a list of providers made a collection, an empty DefaultInfo added last when it has none" {
    try expectShows("", "DefaultInfo(sub_targets = {\"a\": [OutInfo(out = 1)], \"b\": [DefaultInfo(default_output = test_artifact(\"x\")), OutInfo(out = 2)]})", "DefaultInfo(sub_targets={\"a\": Providers([OutInfo(out=1), " ++ di ++ "]), \"b\": Providers([DefaultInfo(sub_targets={}, default_outputs=[<source artifact x>], other_outputs=[]), OutInfo(out=2)])}, default_outputs=[], other_outputs=[])");
    try expectShows("", "type(DefaultInfo(sub_targets = {\"a\": []}).sub_targets[\"a\"])", "\"ProviderCollection\"");
    try expectShowsRefused("", "DefaultInfo(sub_targets = {\"a\": 1})", "expected a list of Provider objects, got 1");
    try expectShowsRefused("", "DefaultInfo(sub_targets = {\"a\": [1]})", "expected a Provider object, got 1");
    try expectShowsRefused("", "DefaultInfo(sub_targets = {\"a\": [OutInfo(out = 1), OutInfo(out = 2)]})", "provider of type `OutInfo` specified twice (OutInfo(out=1) and OutInfo(out=2))");
    try expectShowsRefused(changed, "renamed_sub_target()", "`DefaultInfo.sub_targets` maps `1` to `Providers([" ++ di ++ "])`: a sub-target is a name and the providers made from a list");
    try expectShowsRefused(changed, "emptied_sub_target()", "`DefaultInfo.sub_targets` maps `\"a\"` to `[]`: a sub-target is a name and the providers made from a list");
    try expectShowsRefused("", "DefaultInfo(sub_targets = {1: []})", "Type of parameter `sub_targets` doesn't match, expected `dict[str, typing.Any]`, actual `dict (repr: {1: []})`");
}

test "RunInfo args accept cmd_args, strings, artifacts and lists of them, held in one new cmd_args" {
    try expectShows("", "RunInfo()", "RunInfo(args=cmd_args())");
    try expectShows("", "RunInfo(args = cmd_args(\"a\"))", "RunInfo(args=cmd_args(cmd_args(\"a\")))");
    try expectShows("", "RunInfo([\"a\", [\"b\", test_artifact(\"x\")], cmd_args(\"c\")])", "RunInfo(args=cmd_args(\"a\", \"b\", <source artifact x>, cmd_args(\"c\")))");
    try expectShows("", "RunInfo(args = RunInfo(args = \"a\"))", "RunInfo(args=cmd_args(RunInfo(args=cmd_args(\"a\"))))");
    try expectShows("", "RunInfo(args = ctx.label)", "RunInfo(args=cmd_args(root//pkg:t ({L})))");
    try expectShowsRefused("", "RunInfo(args = 1)", "Type of parameter `args` doesn't match, expected `" ++ typing.arg_or_list_text ++ "`, actual `int (repr: 1)`");
    try expectShowsRefused("", "RunInfo(args = [\"a\", [1]])", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `int (repr: 1)`");
}

test "TemplatePlaceholderInfo keeps its dicts as given; a value that is no command-line argument is refused" {
    try expectShows("", "TemplatePlaceholderInfo()", "TemplatePlaceholderInfo(unkeyed_variables={}, keyed_variables={})");
    try expectShows("", "TemplatePlaceholderInfo({\"a\": \"x\"}, keyed_variables = {\"k\": {\"b\": test_artifact(\"y\")}, \"c\": \"z\"})", "TemplatePlaceholderInfo(unkeyed_variables={\"a\": \"x\"}, keyed_variables={\"k\": {\"b\": <source artifact y>}, \"c\": \"z\"})");
    try expectShowsRefused("", "TemplatePlaceholderInfo(unkeyed_variables = {\"a\": 1})", "Type of parameter `unkeyed_variables` doesn't match, expected `dict[str, " ++ typing.arg_text ++ "]`, actual `dict (repr: {\"a\": 1})`");
    try expectShowsRefused("", "TemplatePlaceholderInfo(keyed_variables = {\"k\": 1})", "Type of parameter `keyed_variables` doesn't match, expected `dict[str, " ++ typing.template_value.custom.name ++ "]`, actual `dict (repr: {\"k\": 1})`");
    try expectShowsRefused("", "TemplatePlaceholderInfo(keyed_variables = {\"k\": {\"b\": 1}})", "Type of parameter `keyed_variables` doesn't match, expected `dict[str, " ++ typing.template_value.custom.name ++ "]`, actual `dict (repr: {\"k\": {\"b\": 1}})`");
}

/// Functions that make a provider and change what it holds before the analysis freezes it.
const changed =
    \\def emptied_env():
    \\    env = {"A": "B"}
    \\    i = LocalResourceInfo(setup = ["s"], resource_env_vars = env)
    \\    env.clear()
    \\    return i
    \\def emptied_validations():
    \\    l = [ValidationSpec(name = "a", validation_result = test_artifact("r"))]
    \\    i = ValidationInfo(validations = l)
    \\    l.pop()
    \\    return i
    \\def renamed_sub_target():
    \\    i = DefaultInfo(sub_targets = {"a": []})
    \\    i.sub_targets[1] = i.sub_targets.pop("a")
    \\    return i
    \\def emptied_sub_target():
    \\    i = DefaultInfo(sub_targets = {"a": []})
    \\    i.sub_targets["a"] = []
    \\    return i
    \\def looped():
    \\    l = []
    \\    l.append(l)
    \\    return l
    \\def doubled_validations():
    \\    l = [ValidationSpec(name = "a", validation_result = test_artifact("r"))]
    \\    i = ValidationInfo(validations = l)
    \\    l.append(l[0])
    \\    return i
    \\
;

test "LocalResourceInfo: setup made a cmd_args; an empty environment or command refused, when made and when frozen" {
    try expectShows("", "LocalResourceInfo(setup = [\"s\"], resource_env_vars = {\"A\": \"B\"}, setup_timeout_seconds = 1.5)", "LocalResourceInfo(setup=cmd_args(\"s\"), resource_env_vars={\"A\": \"B\"}, setup_timeout_seconds=1.5)");
    try expectShowsRefused("", "LocalResourceInfo(setup = [], resource_env_vars = {})", "Value for `resource_env_vars` field is an empty dictionary: `{}`");
    try expectShowsRefused("", "LocalResourceInfo(setup = [], resource_env_vars = {\"A\": \"B\"})", "Value for `setup` field is an empty command line: `cmd_args()`");
    try expectShowsRefused("", "LocalResourceInfo(setup = [\"s\"], resource_env_vars = {\"A\": \"B\"}, setup_timeout_seconds = \"x\")", "Type of parameter `setup_timeout_seconds` doesn't match, expected `None | float | int`, actual `string (repr: \"x\")`");
    try expectShowsRefused("", "LocalResourceInfo(setup = [\"s\"])", "LocalResourceInfo: missing argument for resource_env_vars");
    try expectShowsRefused("", "LocalResourceInfo([\"s\"], {})", "LocalResourceInfo: got 2 arguments, want at most 0");
    try expectShowsRefused(changed, "emptied_env()", "Value for `resource_env_vars` field is an empty dictionary: `{}`");
}

test "WorkerInfo: exe made a cmd_args, checked once frozen; WorkerRunInfo holds workers" {
    const worker = "WorkerInfo(exe=cmd_args(\"x\"), env=None, concurrency=None, streaming=None, supports_bazel_remote_persistent_worker_protocol=False)";
    try expectShows("", "WorkerInfo([\"x\"])", worker);
    try expectShows("", "WorkerInfo(exe = \"x\", env = {\"E\": \"v\"}, concurrency = 2, streaming = True, supports_bazel_remote_persistent_worker_protocol = True)", "WorkerInfo(exe=cmd_args(\"x\"), env={\"E\": \"v\"}, concurrency=2, streaming=True, supports_bazel_remote_persistent_worker_protocol=True)");
    try expectShows("", "repr(WorkerInfo())", "\"WorkerInfo(exe=cmd_args(), env=None, concurrency=None, streaming=None, supports_bazel_remote_persistent_worker_protocol=False)\"");
    try expectShowsRefused("", "WorkerInfo()", "Value for `exe` field is an empty command line: `cmd_args()`");
    try expectShowsRefused("", "WorkerInfo(exe = [\"x\"], concurrency = -1)", "Integer value is too big to fit in usize: -1");
    try expectShowsRefused("", "WorkerInfo(exe = [\"x\"], concurrency = 1 << 70)", "Integer value is too big to fit in usize: 1180591620717411303424");
    try expectShowsRefused("", "WorkerInfo(exe = [\"x\"], streaming = 1)", "Type of parameter `streaming` doesn't match, expected `None | bool`, actual `int (repr: 1)`");
    try expectShows("", "WorkerRunInfo(worker = WorkerInfo([\"x\"]))", "WorkerRunInfo(worker=" ++ worker ++ ", remote_worker=None, exe=cmd_args())");
    try expectShows("", "WorkerRunInfo(remote_worker = WorkerInfo([\"x\"]), exe = [\"y\"])", "WorkerRunInfo(worker=None, remote_worker=" ++ worker ++ ", exe=cmd_args(\"y\"))");
    try expectShowsRefused("", "WorkerRunInfo(worker = 1)", "Type of parameter `worker` doesn't match, expected `None | WorkerInfo`, actual `int (repr: 1)`");
}

test "ValidationInfo: one or more specs of distinct names, when made and when frozen; ValidationSpec checks its name and result" {
    const spec = "ValidationSpec(name = \"a\", validation_result = test_artifact(\"r\"))";
    try expectShows("", "ValidationInfo(validations = [" ++ spec ++ ", ValidationSpec(name = \"b\", validation_result = test_artifact(\"s\"), optional = True)])", "ValidationInfo(validations=[ValidationSpec(name=\"a\", validation_result=<source artifact r>), ValidationSpec(name=\"b\", validation_result=<source artifact s>)])");
    try expectShows("", "[(s.name, s.optional, s.validation_result, type(s), dir(s), getattr(s, \"nope\", 0)) for s in [" ++ spec ++ "]]", "[(\"a\", False, <source artifact r>, \"ValidationSpec\", [\"name\", \"optional\", \"validation_result\"], 0)]");
    try expectShowsRefused("", "ValidationInfo(validations = [" ++ spec ++ ", " ++ spec ++ "])", "Multiple specs with same name `a` which is not allowed.");
    try expectShowsRefused("", "ValidationInfo(validations = [])", "`ValidationInfo` should contain at least one validation.");
    try expectShowsRefused("", "ValidationInfo(validations = [1])", "Type of parameter `validations` doesn't match, expected `list[ValidationSpec]`, actual `list (repr: [1])`");
    try expectShowsRefused("", "ValidationSpec(name = \"\", validation_result = test_artifact(\"r\"))", "Name of validation spec should not be empty");
    try expectShowsRefused("", "ValidationSpec(name = \"a\")", "ValidationSpec: missing argument for validation_result");
    try expectShowsRefused("", "ValidationSpec(name = 1, validation_result = test_artifact(\"r\"))", "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "ValidationSpec(name = \"a\", validation_result = \"r\")", "Type of parameter `validation_result` doesn't match, expected `Artifact`, actual `string (repr: \"r\")`");
    try expectShowsRefused("", "ValidationSpec(name = \"a\", validation_result = test_artifact(\"r\"), optional = 1)", "Type of parameter `optional` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try expectShowsRefused(changed, "emptied_validations()", "`ValidationInfo` should contain at least one validation.");
    try expectShowsRefused(changed, "doubled_validations()", "Multiple specs with same name `a` which is not allowed.");
}

test "InstallInfo: an installer label and a dict of artifacts" {
    try expectShows("", "InstallInfo(ctx.label, {\"f\": test_artifact(\"x\")})", "InstallInfo(installer=root//pkg:t ({L}), files={\"f\": <source artifact x>})");
    try expectShowsRefused("", "InstallInfo(installer = ctx.label, files = {\"f\": \"x\"})", "Type of parameter `files` doesn't match, expected `dict[str, Artifact]`, actual `dict (repr: {\"f\": \"x\"})`");
    try expectShowsRefused("", "InstallInfo(installer = \"x\", files = {})", "Type of parameter `installer` doesn't match, expected `Label`, actual `string (repr: \"x\")`");
}

test "each provider's repr equals Buck2's for one fixture, its type is its name and its provider's type Buck2's callable type" {
    try expectShows("", "[DefaultInfo(), RunInfo(), TemplatePlaceholderInfo(), WorkerRunInfo()]", "[" ++ di ++ ", RunInfo(args=cmd_args()), TemplatePlaceholderInfo(unkeyed_variables={}, keyed_variables={}), WorkerRunInfo(worker=None, remote_worker=None, exe=cmd_args())]");
    try expectShows("", "[type(DefaultInfo()), type(RunInfo()), repr(RunInfo), type(RunInfo), type(TemplatePlaceholderInfo), type(LocalResourceInfo), type(WorkerInfo), type(WorkerRunInfo), type(ValidationInfo), type(InstallInfo)]", "[\"DefaultInfo\", \"RunInfo\", \"RunInfo\", \"run_info_callable\", \"template_placeholder_info_callable\", \"local_resource_info_callable\", \"worker_info_callable\", \"worker_run_info_callable\", \"validation_info_callable\", \"install_info_callable\"]");
    try expectShows("", "[dir(DefaultInfo()), DefaultInfo().default_outputs, DefaultInfo() == DefaultInfo(), DefaultInfo() == RunInfo(), hasattr(RunInfo(), \"nope\")]", "[[\"default_outputs\", \"other_outputs\", \"sub_targets\"], [], True, False, False]");
    try expectShows("", "json.encode(DefaultInfo(sub_targets = {\"a\": []}))", "\"{\\\"sub_targets\\\":{\\\"a\\\":{\\\"DefaultInfo\\\":{\\\"sub_targets\\\":{},\\\"default_outputs\\\":[],\\\"other_outputs\\\":[]}}},\\\"default_outputs\\\":[],\\\"other_outputs\\\":[]}\"");
}

test "the checks once frozen reach a builtin provider at any depth: in a tuple, struct, list or dict, in a provider, in a sub-target" {
    try expectShowsRefused("", "(struct(a = [{\"k\": WorkerInfo()}]),)", "Value for `exe` field is an empty command line: `cmd_args()`");
    try expectShowsRefused("", "DefaultInfo(sub_targets = {\"a\": [WorkerInfo()]})", "Value for `exe` field is an empty command line: `cmd_args()`");
    const fs = pt.shows(changed, "looped()");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ di ++ ", OutInfo(out=[[...]])])");
}
