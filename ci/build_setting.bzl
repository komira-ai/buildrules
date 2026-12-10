"""Where a Mojo program runs (rules/mojo/setting.bzl), held on examples/mojo/build_setting, whose mopm.toml says `runs-on = "machine"`, `host = "owned"` (a graph of format 7).
Read off configured targets, their attributes and their actions, not off the macro:

  - on a platform that asks for no setting, the program's and the test's compiles are given no `--runs-on` or `--host` (mopm writes the defines from the profile of the
    slice, which says the package's setting in a graph of format 7), and every library compile is given none on any platform;
  - on a platform that asks for a place or a host (`buildrules//platforms:linux_x86_64_runs_on_aws_lambda`, `..._runs_on_cloud_run`, `..._host_owned`,
    `..._host_shared`, `..._runs_on_machine_host_owned`, `..._runs_on_machine_host_shared`), the program's compile and the three compiles of the test (its run, its coverage run, the bitcode of its branch run) are
    given those flags and no other, after every input;
  - two overrides of the one program unit are two outputs: one unit id, two configured targets, two paths, none of them the path of the build without an override.

`setting_problems` is a part of ci/negative.bxl, which the public CI runs as a part of ci/completeness.bxl. `setting_at` builds the program for two places in one build
and runs each, and the program as the target platform builds it (//ci:build_setting_programs, a part of //ci:mojo): the pinned mopm compiles all three, and each prints
the place its compile was given (ci/faulty holds a run that prints another line, which must be red).
"""

load("@buildrules//rules/mojo:providers.bzl", "MojoExeInfo", "MojoToolchainInfo")

PACKAGE = "//examples/mojo/build_setting"
PROGRAM = PACKAGE + ":bin_where"
TEST_BUILDS = [PACKAGE + ":test_build_setting__bin", PACKAGE + ":test_build_setting__cov_bin", PACKAGE + ":test_build_setting__bc"]
LIBRARY = PACKAGE + ":lib_ungated"
NO_SETTING = "buildrules//platforms:linux_x86_64"

# (target platform, the flags its units of programs and tests are given).
OVERRIDES = [
    ("buildrules//platforms:linux_x86_64_runs_on_aws_lambda", ["--runs-on", "aws-lambda"]),
    ("buildrules//platforms:linux_x86_64_runs_on_cloud_run", ["--runs-on", "cloud-run"]),
    ("buildrules//platforms:linux_x86_64_host_owned", ["--host", "owned"]),
    ("buildrules//platforms:linux_x86_64_host_shared", ["--host", "shared"]),
    ("buildrules//platforms:linux_x86_64_runs_on_machine_host_owned", ["--runs-on", "machine", "--host", "owned"]),
    ("buildrules//platforms:linux_x86_64_runs_on_machine_host_shared", ["--runs-on", "machine", "--host", "shared"]),
]

# What mopm.toml of the package says, as the profile of the program's slice carries it.
PACKAGE_SETTING = {"runs_on": "machine", "host": "owned"}

_FLAGS = ["--runs-on", "--host"]

def _unit_command(ctx, node):
    """The words of the `mopm unit build` command of a configured unit target (quotes taken off), or None when it has none."""
    for a in ctx.aquery().all_actions(node):
        if not hasattr(a.attrs, "cmd"):
            continue
        words = [w.strip("\"") for w in str(a.attrs.cmd).lstrip("[").rstrip("]").split(", ")]
        if "unit" in words and "build" in words:
            return words
    return None

def _flags_of(words):
    """The `--runs-on` and `--host` of a command, with their values, in the order they come."""
    out = []
    for i in range(len(words)):
        if words[i] in _FLAGS:
            out += words[i:i + 2]
    return out

def _output(ctx, node):
    return [get_path_without_materialization(o, ctx) for o in ctx.analysis(node).providers()[DefaultInfo].default_outputs]

def _command_problems(ctx, label, platform, want):
    node = ctx.configured_targets(label, target_platform = platform)
    words = _unit_command(ctx, node)
    if words == None:
        return ["{} on {}: no `mopm unit build` action".format(label, platform)]
    got = _flags_of(words)
    if got != want:
        return ["{} on {}: `mopm unit build` is given {}, not {}".format(label, platform, got, want)]
    if want and words[-len(want):] != want:
        return ["{} on {}: the flags {} are not after every input: {}".format(label, platform, want, words)]
    return []

def setting_problems(ctx):
    """Every way the setting of examples/mojo/build_setting does not reach its compiles as the rules say: a list of strings, empty when all holds."""
    problems = []
    node = ctx.configured_targets(PROGRAM, target_platform = NO_SETTING)
    graph = json.decode(node.attrs_eager().graph.value())
    unit_id = node.attrs_eager().unit_id.value()
    own = [u for u in graph["units"] if u["id"] == unit_id]
    if graph["unit_graph"] != 7 or not own or {k: own[0]["profile"].get(k) for k in PACKAGE_SETTING} != PACKAGE_SETTING:
        problems.append("{}: its slice is format {} and its profile {}: the package's setting is not in what mopm is given".format(PROGRAM, graph["unit_graph"], own[0]["profile"] if own else None))
    for label in [PROGRAM, LIBRARY] + TEST_BUILDS:
        problems += _command_problems(ctx, label, NO_SETTING, [])
    paths = {NO_SETTING: _output(ctx, node)}
    for platform, flags in OVERRIDES:
        for label in [PROGRAM] + TEST_BUILDS:
            problems += _command_problems(ctx, label, platform, flags)
        problems += _command_problems(ctx, LIBRARY, platform, [])
        other = ctx.configured_targets(PROGRAM, target_platform = platform)
        if other.attrs_eager().unit_id.value() != unit_id:
            problems.append("{} on {}: is the unit {}, not {}".format(PROGRAM, platform, other.attrs_eager().unit_id.value(), unit_id))
        out = _output(ctx, other)
        for seen, at in paths.items():
            if at == out:
                problems.append("{}: its output on {} is its output on {} ({}): two builds of one unit with different flags must be two outputs".format(PROGRAM, platform, seen, out))
        paths[platform] = out
    return problems

def _with(platform, refs):
    """The target platform with the constraint value `refs.value` set (its setting's other value replaced), tagged once (a transition must be idempotent)."""
    val = refs.value[ConstraintValueInfo]
    constraints = dict(platform.configuration.constraints)
    constraints[val.setting.label] = val
    tag = "+" + val.label.name
    label = platform.label if tag in platform.label else platform.label + tag
    return PlatformInfo(label = label, configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values))

_AWS_LAMBDA = transition(impl = _with, refs = {"value": "buildrules//platforms:runs_on_aws_lambda"})
_CLOUD_RUN = transition(impl = _with, refs = {"value": "buildrules//platforms:runs_on_cloud_run"})

def _runs(ctx, place, dep, want):
    """`check expect` (rules/check) of a Mojo program: started as a test run starts it (the compiler's lib on its library path), its stdout, without its trailing
    newlines, is `want`; then, and only then, the output holds it. A different line, or a non-zero exit, is a red build."""
    info = dep[MojoExeInfo]
    out = ctx.actions.declare_output("{}.{}.stdout".format(ctx.label.name, place))
    libs = cmd_args(ctx.attrs.toolchain[MojoToolchainInfo].compiler, "/lib", delimiter = "")
    ctx.actions.run(
        cmd_args(ctx.attrs._check_exe[RunInfo], "expect", "--name", "setting_at", "--want", want, "--out", out.as_output(), "--ld-library-path", libs, "--", info.exe, hidden = [info.dir]),
        category = "setting_at",
        identifier = place,
    )
    return out

def _setting_at_impl(ctx):
    outs = []
    for place, dep, want in [
        ("here", ctx.attrs.program, ctx.attrs.prints),
        ("aws_lambda", ctx.attrs.aws_lambda, ctx.attrs.aws_lambda_prints),
        ("cloud_run", ctx.attrs.cloud_run, ctx.attrs.cloud_run_prints),
    ]:
        if (dep == None) != (want == None):
            fail("{}: `{}` and what it prints are given together".format(ctx.label, place))
        if dep != None:
            outs.append(_runs(ctx, place, dep, want))
    return [DefaultInfo(default_outputs = outs)]

# A Mojo program run on the target platform (`program`), built for AWS Lambda (`aws_lambda`) and for Cloud Run (`cloud_run`) in one build, each a configured target of
# its own, and each held to the line it prints (`prints`, `aws_lambda_prints`, `cloud_run_prints`): what the compile was given reaches the program.
setting_at = rule(
    impl = _setting_at_impl,
    attrs = {
        "aws_lambda": attrs.option(attrs.transition_dep(cfg = _AWS_LAMBDA, providers = [MojoExeInfo]), default = None),
        "aws_lambda_prints": attrs.option(attrs.string(), default = None),
        "cloud_run": attrs.option(attrs.transition_dep(cfg = _CLOUD_RUN, providers = [MojoExeInfo]), default = None),
        "cloud_run_prints": attrs.option(attrs.string(), default = None),
        "prints": attrs.option(attrs.string(), default = None),
        "program": attrs.option(attrs.dep(providers = [MojoExeInfo]), default = None),
        "toolchain": attrs.dep(providers = [MojoToolchainInfo]),
        "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
    },
)
