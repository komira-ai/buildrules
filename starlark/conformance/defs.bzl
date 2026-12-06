"""`conformance_run` and `syntax_run`: the conformance runner (README.md) run on an interpreter, as a build action."""

def _conformance_run_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".txt")
    work = ctx.actions.declare_output(ctx.label.name + "_work", dir = True)

    # The runner writes the report to `report` only when the ratchet holds (expected_pass.txt): a listed script that fails, a passing script
    # that is not listed, or an error of the data fails the action. The chunks it gave the interpreter are left in `work`.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._runner[RunInfo],
            "--interp",
            ctx.attrs.interp[RunInfo],
            "--data",
            ctx.attrs.data,
            "--asserts",
            ctx.attrs.asserts,
            "--expected-pass",
            ctx.attrs.expected_pass,
            "--work",
            work.as_output(),
            "--out",
            report.as_output(),
        ),
        category = "starlark_conformance",
    )
    return [DefaultInfo(default_output = report, other_outputs = [work])]

conformance_run = rule(
    impl = _conformance_run_impl,
    doc = "Runs the vendored scripts against `interp` and holds the result to `expected_pass`; the report is the output.",
    attrs = {
        "asserts": attrs.source(),
        "data": attrs.source(allow_directory = True),
        "expected_pass": attrs.source(),
        # The interpreter: a program run as `INTERP run --dialect D --module-dir DIR FILE` (README.md, "The interpreter contract").
        "interp": attrs.exec_dep(providers = [RunInfo]),
        "_runner": attrs.exec_dep(default = "buildrules//starlark/conformance:runner", providers = [RunInfo]),
    },
)

def _syntax_run_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".txt")

    # The runner writes the report (a line per corpus file, `parse N/M`) to `report` only when every corpus file parses; a file that does not,
    # or an error of the data, fails the action.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._runner[RunInfo],
            "--mode",
            "syntax",
            "--interp",
            ctx.attrs.interp[RunInfo],
            "--data",
            ctx.attrs.data,
            "--out",
            report.as_output(),
        ),
        category = "starlark_syntax",
    )
    return [DefaultInfo(default_output = report)]

syntax_run = rule(
    impl = _syntax_run_impl,
    doc = "Parses every vendored corpus file (`data/parse`) with `interp` in the bzl dialect; the report is the output.",
    attrs = {
        "data": attrs.source(allow_directory = True),
        # The interpreter: a program run as `INTERP parse --dialect D FILE` (README.md, "The interpreter contract").
        "interp": attrs.exec_dep(providers = [RunInfo]),
        "_runner": attrs.exec_dep(default = "buildrules//starlark/conformance:runner", providers = [RunInfo]),
    },
)
