"""The packages of the build engine (engine/README.md).

`engine_module(deps, srcs, test_srcs, test_deps, data, visibility)` is what every engine/<module>/BUCK calls. For the module `m` (the package's
directory name) it declares:

- `:m`, the Zig module (`zig_module`, root `m.zig`, which imports `srcs` beside it): what the modules after it import, by the name `m`, and
  what the packages outside engine/ that `visibility` names import. The executables that import it wait for its tests; the tests of the
  modules after it run beside them (rules/zig/zig.bzl, `ZigModuleInfo`).
- `:unit`, the module's tests (`zig_test` of `m_test.zig`, which imports `test_srcs` beside it, zig 0.15), a build action: the target exists
  only if every test passed. `data` ({destination: source or target}) is copied into the tests' directory, BUILDRULES_TEST_WORK.
- `:tests`, the same result as a `buck2 test` target: `./buck2 test buildrules//engine/m/...` builds `:unit` and passes when it passed.
- `:coverage` and `:coverage_floor` (rules/coverage/zig_cover.bzl): the module's line and branch coverage, held to `coverage_floor.txt`.
- `:scrub_files` (tools/scrub/defs.bzl): the package's files, for the scrub, the no-shell lint and `//engine:tree`.

`engine_tree` folds the files of every engine package into one directory, laid out as engine/ is, for the checks of ci/BUCK that read the
whole of engine/ (//ci:engine_names_check, //ci:docs_check): a test's data cannot stage engine/ and engine/<module>/ as two directories,
one inside the other.
"""

load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
load("@buildrules//rules/coverage:zig_cover.bzl", "zig_coverage")
load("@buildrules//rules/zig:zig.bzl", "zig_module", "zig_test")
load("@buildrules//tools/scrub:defs.bzl", "scrub_files")

# Zig 0.15, whose block counters give the branch figure of the coverage (rules/coverage/README.md, "Zig coverage").
_ZIG = "buildrules//rules/pins:zig_next"

def _tests_impl(ctx):
    passed = ctx.attrs.unit[DefaultInfo].default_outputs[0]
    return [
        DefaultInfo(default_output = passed),
        # The command reads the stamp `:unit` writes only when every test passed: running it builds `:unit` first, so a failing test fails
        # `buck2 test` at that build, and a passing one prints the stamp and exits 0.
        ExternalRunnerTestInfo(
            type = "custom",
            command = [cmd_args(ctx.attrs._toolbox[RunInfo], "cat", passed)],
            labels = ["test", "engine"],
        ),
    ]

_tests = rule(
    impl = _tests_impl,
    doc = "The result of a module's `zig_test` as a `buck2 test` target.",
    attrs = {
        "unit": attrs.dep(),
        "_toolbox": attrs.exec_dep(default = "buildrules//rules/toolbox:toolbox", providers = [RunInfo]),
    },
)

def engine_module(deps = [], srcs = [], test_srcs = [], test_deps = [], data = {}, visibility = []):
    """The targets of one engine module (see the file comment). `deps`: the modules it imports, labels of earlier modules (and, for `store`,
    graphstore's `buck2_graph`: engine/README.md). `srcs`: the module's files beside its root; `test_srcs`: the test files (and files they embed)
    beside `<module>_test.zig`; `test_deps`: the modules only the tests import (//tools/testkit's); `data`: what the tests read from
    BUILDRULES_TEST_WORK; `visibility`: the packages outside engine/ that may import the module, besides the modules of engine/."""
    package = native.package_name()
    name = package.split("/")[-1]
    zig_module(
        name = name,
        src = name + ".zig",
        imports = srcs,
        deps = deps,
        unit_tests = [":unit"],
        visibility = ["//engine/..."] + visibility,
    )
    zig_test(
        name = "unit",
        exec_compatible_with = LINUX_X86_64,
        src = name + "_test.zig",
        imports = [name + ".zig"] + srcs + test_srcs,
        data = data,
        deps = deps + test_deps,
        zig = _ZIG,
    )
    _tests(
        name = "tests",
        unit = ":unit",
        exec_compatible_with = LINUX_X86_64,
        visibility = ["//engine:"],
    )
    zig_coverage(
        test_targets = [":unit"],
        expect = [package + "/" + f for f in native.glob(["*.zig"], exclude = ["*_test.zig"])],
    )
    scrub_files()

def _tree_impl(ctx):
    files = {}
    for dep in ctx.attrs.packages:
        package = dep.label.package
        if package == "engine":
            where = ""
        elif package.startswith("engine/"):
            where = package[len("engine/"):] + "/"
        else:
            fail("{}: {} is not a package of engine/".format(ctx.label, dep.label))
        for f in dep[DefaultInfo].default_outputs:
            files[where + f.short_path] = f
    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, files))]

engine_tree = rule(
    impl = _tree_impl,
    doc = "One directory holding the files of every package in `packages` (their `:scrub_files`) at their paths below engine/.",
    attrs = {"packages": attrs.list(attrs.dep())},
)
