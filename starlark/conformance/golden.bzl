"""`golden_run`: the golden driver (golden.zig) run on the vendored lexer goldens, as a build action."""

def _golden_run_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".txt")

    # The driver writes the report (`<name> PASS` or `FAIL` per file, then `goldens N/M`) to `report`, and fails the action when the ratchet of
    # `expected` does not hold: a listed golden that fails, a passing golden that is not listed, or a listed name that is not given.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._driver[RunInfo],
            "--expected",
            ctx.attrs.expected,
            "--out",
            report.as_output(),
            ctx.attrs.goldens,
        ),
        category = "starlark_goldens",
    )
    return [DefaultInfo(default_output = report)]

golden_run = rule(
    impl = _golden_run_impl,
    doc = "Checks the lexer against `goldens` and holds the result to `expected`; the report is the output.",
    attrs = {
        "expected": attrs.source(),
        "goldens": attrs.list(attrs.source()),
        "_driver": attrs.exec_dep(default = "buildrules//starlark/conformance:golden_driver", providers = [RunInfo]),
    },
)
