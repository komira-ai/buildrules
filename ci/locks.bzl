"""The check that no test takes the owner's read or search away from a path itself, as a build action: every package's files in, a report out (tools/testkit/locks_check.zig)."""

load(":no_shell.bzl", "CELL_DIR")

def _impl(ctx):
    out = ctx.actions.declare_output("locks_report.txt")
    args = cmd_args(ctx.attrs._tool[RunInfo], out.as_output())
    for r in ctx.attrs.require:
        args.add("--require", r)
    for dep in ctx.attrs.packages:
        where = CELL_DIR[dep.label.cell] + (dep.label.package + "/" if dep.label.package else "")
        for f in dep[DefaultInfo].default_outputs:
            args.add(where + f.short_path, f)
    ctx.actions.run(args, category = "locks")
    return [DefaultInfo(default_output = out)]

locks = rule(
    impl = _impl,
    doc = "Fails when a test source gives a path a mode with no read, or read alone, for its owner, other than through outside_scratch.lock (tools/testkit/locks_check.zig). The report is the output.",
    attrs = {
        # The files of the tree, by the `scrub_files` of each package; the check reads the test sources among them.
        "packages": attrs.list(attrs.dep()),
        "require": attrs.list(attrs.string(), default = []),
        "_tool": attrs.exec_dep(default = "buildrules//tools/testkit:locks", providers = [RunInfo]),
    },
)
