"""The check that no rule hard-codes an x86-64 level outside rules/isa.bzl, as a build action: every package's files in, a report out (ci/isa_literal_check.zig)."""

load(":no_shell.bzl", "CELL_DIR")

def _impl(ctx):
    out = ctx.actions.declare_output("isa_literal_report.txt")
    args = cmd_args(ctx.attrs._tool[RunInfo], out.as_output())
    for r in ctx.attrs.require:
        args.add("--require", r)
    for dep in ctx.attrs.packages:
        where = CELL_DIR[dep.label.cell] + (dep.label.package + "/" if dep.label.package else "")
        for f in dep[DefaultInfo].default_outputs:
            args.add(where + f.short_path, f)
    ctx.actions.run(args, category = "isa_literal")
    return [DefaultInfo(default_output = out)]

isa_literal = rule(
    impl = _impl,
    doc = "Fails when a file of the rules writes an x86-64 level or an x86 CPU flag of its own instead of reading rules/isa.bzl (ci/isa_literal_check.zig). The report is the output.",
    attrs = {
        # The files of the tree, by the `scrub_files` of each package; the check reads those of the rules (rules/, toolchains/, platforms/).
        "packages": attrs.list(attrs.dep()),
        "require": attrs.list(attrs.string(), default = []),
        "_tool": attrs.exec_dep(default = "buildrules//ci:isa_literal_exe", providers = [RunInfo]),
    },
)
