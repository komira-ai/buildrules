"""`buck2_cases_run`: one group of Buck2's test data run against the engine by the harness (engine/testdata/README.md). `prelude_rules`: the rules
Buck2 itself gives a build file from its prelude (prelude_rules.zig). `prelude_actions`: the actions Buck2 gives the targets of a fixture project
(prelude_actions.zig). `prelude_prints`: what the build files of a fixture project print as Buck2 loads them (prelude_prints.zig)."""

def _buck2_cases_run_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".txt")

    # Where each action of a build case run in the Linux sandbox works: the program removes each run's directory when the run ends.
    scratch = ctx.actions.declare_output(ctx.label.name + ".scratch", dir = True)

    # The program writes the report to `report` only when every case of the group passes; a failing case (the report goes to stderr) or an
    # error of the data fails the action.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._runner[RunInfo],
            "--vendored",
            ctx.attrs.vendored,
            "--tables",
            ctx.attrs.tables,
            "--group",
            ctx.attrs.group,
            "--out",
            report.as_output(),
            "--toolbox",
            ctx.attrs._toolbox[DefaultInfo].default_outputs[0],
            "--scratch",
            scratch.as_output(),
        ),
        category = "buck2_cases",
    )
    return [DefaultInfo(default_output = report)]

buck2_cases_run = rule(
    impl = _buck2_cases_run_impl,
    doc = "Runs the cases of `group` (the data directories under `vendored`/`group`, the tables in `tables`) and requires each to pass; the report is the output.",
    attrs = {
        "group": attrs.string(),
        # The group's cases.tsv and exclusions.tsv.
        "tables": attrs.source(allow_directory = True),
        # The files of Buck2 and their PINS.tsv (engine/testdata/buck2).
        "vendored": attrs.source(allow_directory = True),
        "_runner": attrs.exec_dep(default = "buildrules//tools/buck2_cases:buck2_cases", providers = [RunInfo]),
        # The program the Linux sandbox of a build case runs (engine/testdata/toolbox.zig), on the machine that runs `_runner`.
        "_toolbox": attrs.exec_dep(default = "buildrules//tools/buck2_cases:toolbox"),
    },
)

def _prelude_rules_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".txt")

    # The project Buck2 runs in, its home and the unpacked release: the program makes them under this directory.
    work = ctx.actions.declare_output(ctx.label.name + ".work", dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._runner[RunInfo],
            "--buck2",
            ctx.attrs._release[DefaultInfo].default_outputs[0],
            "--prelude",
            ctx.attrs.source[DefaultInfo].default_outputs[0].project(ctx.attrs.prelude),
            "--probe",
            ctx.attrs.probe,
            "--roots",
            ctx.attrs._roots,
            "--work",
            work.as_output(),
            "--out",
            out.as_output(),
        ),
        category = "prelude_rules",
    )
    return [DefaultInfo(default_output = out)]

prelude_rules = rule(
    impl = _prelude_rules_impl,
    doc = "The `RULE` lines the pinned Buck2 release prints for the build file `probe` over the prelude `prelude` of `source`, as names, one a line; the output is the program's (prelude_rules.zig).",
    attrs = {
        # The directory of the prelude in `source`.
        "prelude": attrs.string(),
        # The build file Buck2 loads, as the project's root BUCK.
        "probe": attrs.source(),
        # The unpacked source of Buck2 that holds the prelude.
        "source": attrs.dep(),
        "_release": attrs.dep(default = "buildrules//tools/buck2_cases:buck2_release.zst"),
        # One public root certificate: Buck2 does not start without a trust store (tools/buck2_contract/README.md).
        "_roots": attrs.source(default = "buildrules//tools/buck2_contract:roots.pem"),
        "_runner": attrs.exec_dep(default = "buildrules//tools/buck2_cases:prelude_rules", providers = [RunInfo]),
    },
)

def _prelude_actions_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".txt")

    # The project Buck2 runs in, its home and the unpacked release: the program makes them under this directory.
    work = ctx.actions.declare_output(ctx.label.name + ".work", dir = True)
    cmd = cmd_args(
        ctx.attrs._runner[RunInfo],
        "--buck2",
        ctx.attrs._release[DefaultInfo].default_outputs[0],
        "--prelude",
        ctx.attrs.source[DefaultInfo].default_outputs[0].project(ctx.attrs.prelude),
        "--project",
        ctx.attrs.project,
        "--roots",
        ctx.attrs._roots,
        "--work",
        work.as_output(),
        "--out",
        out.as_output(),
    )
    for target in ctx.attrs.targets:
        cmd.add("--target", target)
    for platform in ctx.attrs.platforms:
        cmd.add("--platform", platform)
    for pattern in ctx.attrs.fails:
        cmd.add("--fails", pattern)
    if ctx.attrs.buckconfig:
        cmd.add("--buckconfig", ctx.attrs.buckconfig)
    ctx.actions.run(cmd, category = "prelude_actions")
    return [DefaultInfo(default_output = out)]

prelude_actions = rule(
    impl = _prelude_actions_impl,
    doc = "The actions of each of `targets` that the pinned Buck2 release lists for each of the target platforms `platforms`, over the project directory `project` and the prelude `prelude` of `source`, and the `Missing` line of each package of `fails`; the output is the program's (prelude_actions.zig).",
    attrs = {
        # The cells and settings of the project's `.buckconfig`, when they are not those of the prelude probe (buck2_run.zig).
        "buckconfig": attrs.option(attrs.source(), default = None),
        # The packages (as `root//dir:`) whose loading must fail.
        "fails": attrs.list(attrs.string(), default = []),
        # The platforms the targets are configured for (labels of the project).
        "platforms": attrs.list(attrs.string()),
        # The directory of the prelude in `source`.
        "prelude": attrs.string(),
        # The project: build files, `.bzl` files, sources.
        "project": attrs.source(allow_directory = True),
        # The unpacked source of Buck2 that holds the prelude.
        "source": attrs.dep(),
        # The targets whose actions are listed (labels of the project).
        "targets": attrs.list(attrs.string()),
        "_release": attrs.dep(default = "buildrules//tools/buck2_cases:buck2_release.zst"),
        # One public root certificate: Buck2 does not start without a trust store (tools/buck2_contract/README.md).
        "_roots": attrs.source(default = "buildrules//tools/buck2_contract:roots.pem"),
        "_runner": attrs.exec_dep(default = "buildrules//tools/buck2_cases:prelude_actions", providers = [RunInfo]),
    },
)

def _prelude_prints_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".txt")

    # The project Buck2 runs in, its home and the unpacked release: the program makes them under this directory.
    work = ctx.actions.declare_output(ctx.label.name + ".work", dir = True)
    ctx.actions.run(
        cmd_args(
            ctx.attrs._runner[RunInfo],
            "--buck2",
            ctx.attrs._release[DefaultInfo].default_outputs[0],
            "--prelude",
            ctx.attrs.source[DefaultInfo].default_outputs[0].project(ctx.attrs.prelude),
            "--project",
            ctx.attrs.project,
            "--roots",
            ctx.attrs._roots,
            "--work",
            work.as_output(),
            "--pattern",
            ctx.attrs.pattern,
            "--out",
            out.as_output(),
        ),
        category = "prelude_prints",
    )
    return [DefaultInfo(default_output = out)]

prelude_prints = rule(
    impl = _prelude_prints_impl,
    doc = "The `PRINT` lines the pinned Buck2 release prints as it loads the packages of `pattern` in the fixture project `project`, over the prelude `prelude` of `source`, one a line; the output is the program's (prelude_prints.zig).",
    attrs = {
        # The target pattern Buck2 queries (`uquery`), whose build files it loads.
        "pattern": attrs.string(),
        # The directory of the prelude in `source`.
        "prelude": attrs.string(),
        # The directory of the project's files; a file `X.fixture` is copied as `X`.
        "project": attrs.source(allow_directory = True),
        # The unpacked source of Buck2 that holds the prelude.
        "source": attrs.dep(),
        "_release": attrs.dep(default = "buildrules//tools/buck2_cases:buck2_release.zst"),
        # One public root certificate: Buck2 does not start without a trust store (tools/buck2_contract/README.md).
        "_roots": attrs.source(default = "buildrules//tools/buck2_contract:roots.pem"),
        "_runner": attrs.exec_dep(default = "buildrules//tools/buck2_cases:prelude_prints", providers = [RunInfo]),
    },
)
