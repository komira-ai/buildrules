"""`buck2_cases_run`: one group of Buck2's test data run against the engine by the harness (engine/testdata/README.md). `prelude_rules`: the rules
Buck2 itself gives a build file from its prelude (prelude_rules.zig)."""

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
