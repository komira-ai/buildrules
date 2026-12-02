"""`docs_check`: the documentation check of a repository, run by the docblocks it pins (tools/docs/README.md; RELEASING.md, "The docs tools").

A repository pins the docblocks of a release by the sha256 and size the release's pins file states, and names that download here:

    load("@buildrules//rules/core:pinned_file.bzl", "pinned_file")
    load("@buildrules//rules/docs:defs.bzl", "docs_check")
    load("@buildrules//rules/kpin:pins.bzl", "pin_kwargs")
    load(":pins.lock.bzl", "PINS")

    pinned_file(name = "docblocks", executable = True, **pin_kwargs(PINS, "docblocks", "linux-x86_64"))
    docs_check(name = "docs_check", docblocks = ":docblocks")

The check is one action on a linux x86_64 execution platform (the platform of the docblocks it runs): `docblocks selftest-pass --report
<output>`, whose output is the report it writes, `{"refusals":[]}`. A docblocks that cannot run there, or exits other than 0, fails the build.
`selftest-pass` is the one verb of docblocks today that finds nothing and exits 0; the verbs that read a repository's pages (`manifest`,
`links`, `run`) are not implemented yet (tools/docs/README.md).
"""

load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")

def _docs_check_impl(ctx):
    report = ctx.actions.declare_output(ctx.label.name + ".json")
    ctx.actions.run(
        cmd_args(ctx.attrs.docblocks[RunInfo], "selftest-pass", "--report", report.as_output()),
        category = "docblocks",
        identifier = ctx.label.name,
    )
    return [DefaultInfo(default_output = report)]

_docs_check = rule(
    impl = _docs_check_impl,
    attrs = {
        # The docblocks executable to run: a `pinned_file(executable = True)` of a release's asset, or any target that runs it.
        "docblocks": attrs.exec_dep(providers = [RunInfo]),
    },
)

def docs_check(name, docblocks, visibility = None):
    """The report of the docs check of the package, written by `docblocks`; see the module docstring. Its execution platform is fixed (linux x86_64)."""
    extra = {} if visibility == None else {"visibility": visibility}
    _docs_check(name = name, docblocks = docblocks, exec_compatible_with = LINUX_X86_64, **extra)
