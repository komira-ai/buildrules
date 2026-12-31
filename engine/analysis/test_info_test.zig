//! `ExternalRunnerTestInfo` and `RequiredTestLocalResource` (test_info.zig) as an implementation makes them (provider_test
//! `expectShows`, each also run with allocations refused).

const std = @import("std");
const pt = @import("provider_test.zig");
const typing = @import("typing.zig");
const expectShows = pt.expectShows;
const expectShowsRefused = pt.expectShowsRefused;

const nones = "command=None, env=None, labels=None, contacts=None, use_project_relative_paths=None, run_from_project_root=None, default_executor=None, exec_group=None, executor_overrides=None, local_resources=None, required_local_resources=None, worker=None, supports_test_execution_caching=None";

test "test info: type is the one required argument, any string; every other field None when not given" {
    try expectShows("", "ExternalRunnerTestInfo(type = \"custom\")", "ExternalRunnerTestInfo(test_type=\"custom\", " ++ nones ++ ")");
    try expectShows("", "ExternalRunnerTestInfo(type = \"\").test_type", "\"\"");
    try expectShows("", "[type(ExternalRunnerTestInfo), type(ExternalRunnerTestInfo(type = \"custom\")), repr(ExternalRunnerTestInfo)]", "[\"external_runner_test_info_callable\", \"ExternalRunnerTestInfo\", \"ExternalRunnerTestInfo\"]");
}

test "test info with a bad type refused: a type that is no string, a missing type, and an argument given by position" {
    try expectShowsRefused("", "ExternalRunnerTestInfo(type = 1)", "Type of parameter `type` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "ExternalRunnerTestInfo(type = None)", "Type of parameter `type` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try expectShowsRefused("", "ExternalRunnerTestInfo()", "ExternalRunnerTestInfo: missing argument for type");
    try expectShowsRefused("", "ExternalRunnerTestInfo(\"custom\")", "ExternalRunnerTestInfo: got 1 arguments, want at most 0");
}

/// A test info with every field given.
const full =
    \\ExternalRunnerTestInfo(
    \\    type = "custom",
    \\    command = ["a", test_artifact("x"), cmd_args("b")],
    \\    env = {"E": "v"},
    \\    labels = ("l",),
    \\    contacts = ["c"],
    \\    use_project_relative_paths = True,
    \\    run_from_project_root = False,
    \\    default_executor = CommandExecutorConfig(local_enabled = True, remote_enabled = False),
    \\    exec_group = None,
    \\    executor_overrides = {"o": CommandExecutorConfig(local_enabled = False, remote_enabled = True)},
    \\    local_resources = {"r": None, "s": ctx.label},
    \\    required_local_resources = [RequiredTestLocalResource("r"), RequiredTestLocalResource("s", listing = False)],
    \\    worker = WorkerInfo(exe = ["w"]),
    \\    supports_test_execution_caching = True,
    \\)
;

test "test info: each field holds what was given, written in Buck2's order" {
    try expectShows("", full, "ExternalRunnerTestInfo(test_type=\"custom\", command=[\"a\", <source artifact x>, cmd_args(\"b\")], env={\"E\": \"v\"}, labels=(\"l\",), contacts=[\"c\"], use_project_relative_paths=True, run_from_project_root=False, default_executor=CommandExecutorConfig(local_enabled=True, remote_enabled=False), exec_group=None, executor_overrides={\"o\": CommandExecutorConfig(local_enabled=False, remote_enabled=True)}, local_resources={\"r\": None, \"s\": root//pkg:t ({L})}, required_local_resources=[RequiredTestLocalResource(name: r, listing: true, execution: true), RequiredTestLocalResource(name: s, listing: false, execution: true)], worker=WorkerInfo(exe=cmd_args(\"w\"), env=None, concurrency=None, streaming=None, supports_bazel_remote_persistent_worker_protocol=False), supports_test_execution_caching=True)");
    try expectShows("", "ExternalRunnerTestInfo(type = \"custom\", required_local_resources = (RequiredTestLocalResource(\"r\"),), local_resources = {\"r\": None}).required_local_resources", "(RequiredTestLocalResource(name: r, listing: true, execution: true),)");
}

test "test info: each field's type is Buck2's" {
    const cases = .{
        .{ "command = \"a\"", "command", "None | list[" ++ typing.arg_text ++ "] | tuple[" ++ typing.arg_text ++ ", ...]", "string (repr: \"a\")" },
        .{ "env = {\"E\": 1}", "env", "None | dict[str, " ++ typing.arg_text ++ "]", "dict (repr: {\"E\": 1})" },
        .{ "labels = [1]", "labels", "None | list[str] | tuple[str, ...]", "list (repr: [1])" },
        .{ "contacts = \"c\"", "contacts", "None | list[str] | tuple[str, ...]", "string (repr: \"c\")" },
        .{ "use_project_relative_paths = 1", "use_project_relative_paths", "None | bool", "int (repr: 1)" },
        .{ "run_from_project_root = \"x\"", "run_from_project_root", "None | bool", "string (repr: \"x\")" },
        .{ "default_executor = \"foo\"", "default_executor", "CommandExecutorConfig | None", "string (repr: \"foo\")" },
        .{ "exec_group = 1", "exec_group", "ExecGroup | None", "int (repr: 1)" },
        .{ "executor_overrides = {\"o\": 1}", "executor_overrides", "None | dict[str, CommandExecutorConfig]", "dict (repr: {\"o\": 1})" },
        .{ "local_resources = {\"r\": \"x\"}", "local_resources", "None | dict[str, Label | None]", "dict (repr: {\"r\": \"x\"})" },
        .{ "required_local_resources = [\"r\"]", "required_local_resources", "None | list[RequiredTestLocalResource] | tuple[RequiredTestLocalResource, ...]", "list (repr: [\"r\"])" },
        .{ "worker = 1", "worker", "None | WorkerInfo", "int (repr: 1)" },
        .{ "supports_test_execution_caching = 1", "supports_test_execution_caching", "None | bool", "int (repr: 1)" },
    };
    inline for (cases) |c| {
        try expectShowsRefused("", "ExternalRunnerTestInfo(type = \"custom\", " ++ c[0] ++ ")", "Type of parameter `" ++ c[1] ++ "` doesn't match, expected `" ++ c[2] ++ "`, actual `" ++ c[3] ++ "`");
    }
}

/// A test info whose local resources lose the one it requires after it was made.
const changed =
    \\def emptied():
    \\    resources = {"r": None}
    \\    i = ExternalRunnerTestInfo(type = "custom", local_resources = resources, required_local_resources = [RequiredTestLocalResource("r")])
    \\    resources.clear()
    \\    resources[1] = None
    \\    return i
    \\
;

test "test info: a required local resource must be a key of local_resources, when made and when frozen" {
    const missing = "`required_local_resources` contains `bar` which is not present in `local_resources`";
    try expectShowsRefused("", "ExternalRunnerTestInfo(type = \"custom\", required_local_resources = [RequiredTestLocalResource(\"bar\")])", missing);
    try expectShowsRefused("", "ExternalRunnerTestInfo(type = \"custom\", local_resources = {\"foo\": None}, required_local_resources = [RequiredTestLocalResource(\"bar\")])", missing);
    try expectShowsRefused(changed, "emptied()", "`required_local_resources` contains `r` which is not present in `local_resources`");
}

test "RequiredTestLocalResource: a name by position, listing and execution named, not both disabled" {
    try expectShows("", "[(r.name, r.listing, r.execution, type(r), dir(r), getattr(r, \"nope\", 0), repr(r)) for r in [RequiredTestLocalResource(\"bar\", listing = False, execution = True)]]", "[(\"bar\", False, True, \"RequiredTestLocalResource\", [\"execution\", \"listing\", \"name\"], 0, \"RequiredTestLocalResource(name: bar, listing: false, execution: true)\")]");
    try expectShowsRefused("", "RequiredTestLocalResource(\"bar\", listing = False, execution = False)", "`RequiredTestLocalResource` should not be disabled for both listing and execution stages");
    try expectShowsRefused("", "RequiredTestLocalResource(1)", "Type of parameter `name` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "RequiredTestLocalResource(\"a\", listing = 1)", "Type of parameter `listing` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try expectShowsRefused("", "RequiredTestLocalResource(\"a\", execution = 1)", "Type of parameter `execution` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try expectShowsRefused("", "RequiredTestLocalResource(name = \"a\")", "RequiredTestLocalResource: unexpected keyword argument \"name\"");
}

test "test info: exec_group holds the default execution group, written as Buck2 writes it" {
    try expectShows("", "repr(ExternalRunnerTestInfo(type = \"custom\", exec_group = DefaultExecGroup).exec_group)", "\"<execution_group DefaultExecGroup>\"");
}
