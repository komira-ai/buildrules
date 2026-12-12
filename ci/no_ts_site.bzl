"""The check that the TypeScript site is gone, as a build action: the path of every package's file in, a report out (ci/no_ts_site_check.zig)."""

load(":no_shell.bzl", "CELL_DIR")

def _impl(ctx):
    out = ctx.actions.declare_output("no_ts_site_report.txt")
    args = cmd_args(ctx.attrs._tool[RunInfo], out.as_output())
    for r in ctx.attrs.require:
        args.add("--require", r)
    hidden = []
    for dep in ctx.attrs.packages:
        where = CELL_DIR[dep.label.cell] + (dep.label.package + "/" if dep.label.package else "")
        for f in dep[DefaultInfo].default_outputs:
            args.add(where + f.short_path)
    for path, f in ctx.attrs.files.items():
        args.add(path)
        hidden.append(f)
    args.add(cmd_args(hidden = hidden))
    ctx.actions.run(args, category = "no_ts_site")
    return [DefaultInfo(default_output = out)]

no_ts_site = rule(
    impl = _impl,
    doc = "Fails when a file of the TypeScript site is in the tree, or a TypeScript file outside the directories ci/no_ts_site_check.zig allows. The report is the output.",
    attrs = {
        # The files of the tree that the check reads, by the `scrub_files` of each package: only their paths are judged.
        "packages": attrs.list(attrs.dep(), default = []),
        # More files, each at the repository path it is judged at: a fixture's file stands for a file of the tree (ci/faulty/BUCK).
        "files": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "require": attrs.list(attrs.string(), default = []),
        "_tool": attrs.exec_dep(default = "buildrules//ci:no_ts_site_exe", providers = [RunInfo]),
    },
)
