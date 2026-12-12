"""`buck2_cases_run`: one group of Buck2's test data run against the engine by the harness (engine/testdata/README.md)."""

def _buck2_cases_run_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".txt")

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
    },
)
