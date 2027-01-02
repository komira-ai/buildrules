"""The packages of the build engine (engine/README.md).

`engine_module(deps, srcs, test_srcs, test_deps, data, visibility)` is what every engine/<module>/BUCK calls. For the module `m` (the package's
directory name) it declares:

- `:m`, the Zig module (`zig_module`, root `m.zig`, which imports `srcs` beside it): what the modules after it import, by the name `m`, and
  what the packages outside engine/ that `visibility` names import. Its importers wait for its tests.
- `:unit`, the module's tests (`zig_test`, zig 0.15): the cases of `m_test.zig` and of each test file of `test_srcs` beside it, each file compiled
  and run in a build action of its own, all at once (`split` of rules/zig/zig.bzl), so the module waits for its slowest file and not for their sum.
  The target exists only if every test passed. A file whose name ends in `kit_test.zig` is what the test files share: it holds no case and has no
  action. `data` ({destination: source or target}) is copied into the tests' directory, BUILDRULES_TEST_WORK.
- `:tests`, the same result as a `buck2 test` target: `./buck2 test buildrules//engine/m/...` builds `:unit` and passes when it passed.
  Its analysis refuses a test file of the directory whose cases `:unit` does not run (checks.bzl).
- `:coverage` and `:coverage_floor` (rules/coverage/zig_cover.bzl): the module's line and branch coverage, held to `coverage_floor.txt`: each test
  file run again on its own, in as many actions as its `shards` give it (`coverage_whole`: all in one program), their reports added up.
- `:scrub_files` (tools/scrub/defs.bzl): the package's files, for the scrub, the no-shell lint and `//engine:tree`.

`engine_tree` folds the files of every engine package into one directory, laid out as engine/ is, for the checks of ci/BUCK that read the
whole of engine/ (//ci:engine_names_check, //ci:docs_check): a test's data cannot stage engine/ and engine/<module>/ as two directories,
one inside the other.
"""

load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
load("@buildrules//rules/coverage:zig_cover.bzl", "zig_coverage")
load("@buildrules//rules/zig:zig.bzl", "ZigTestInfo", "zig_module", "zig_test")
load("@buildrules//tools/scrub:defs.bzl", "scrub_files")
load(":checks.bzl", "case_files", "check_runs_every_test_file")

# Zig 0.15, whose block counters give the branch figure of the coverage (rules/coverage/README.md, "Zig coverage").
_ZIG = "buildrules//rules/pins:zig_next"

def _tests_impl(ctx):
    ran = [p.src.removeprefix(ctx.label.package + "/") for p in ctx.attrs.unit[ZigTestInfo].parts]
    check_runs_every_test_file(ctx.label.raw_target(), ctx.attrs.files, ran, ctx.attrs.mac)
    return [
        DefaultInfo(default_output = ctx.attrs.unit[DefaultInfo].default_outputs[0]),
        # The command reads the stamps `:unit`'s actions write only when their tests passed: running it builds `:unit` first, so a failing test
        # fails `buck2 test` at that build, and a passing one prints a stamp per action and exits 0.
        ExternalRunnerTestInfo(
            type = "custom",
            command = [cmd_args(ctx.attrs._toolbox[RunInfo], "cat", [s for p in ctx.attrs.unit[ZigTestInfo].parts for s in p.passed])],
            labels = ["test", "engine"],
        ),
    ]

_tests = rule(
    impl = _tests_impl,
    doc = "The result of a module's `zig_test` as a `buck2 test` target.",
    attrs = {
        # The Zig files of the module's directory, from the package.
        "files": attrs.list(attrs.string()),
        # Those whose cases are for a Mac alone (`mac_test_srcs`).
        "mac": attrs.list(attrs.string(), default = []),
        "unit": attrs.dep(providers = [ZigTestInfo]),
        "_toolbox": attrs.exec_dep(default = "buildrules//rules/toolbox:toolbox", providers = [RunInfo]),
    },
)

def engine_module(deps = [], srcs = [], test_srcs = [], mac_test_srcs = [], shards = {}, test_deps = [], data = {}, coverage_whole = False, visibility = []):
    """The targets of one engine module (see the file comment). `deps`: the modules it imports, labels of earlier modules (and, for `store`,
    graphstore's `buck2_graph`: engine/README.md). `srcs`: the module's files beside its root; `test_srcs`: the test files (and files they embed)
    beside `<module>_test.zig`, which imports each (so the whole test is also one program: engine/sandbox's on a Mac); `mac_test_srcs`: the test files it
    imports on a Mac alone, whose cases `:unit` does not run; `shards`: how many actions the cases of a test file are spread over, for one whose
    cases take long (`zig_test`'s; a module's tests run after those of the modules it imports, so its slowest action is waited for by all after it); `test_deps`: the modules
    only the tests import (//tools/testkit's); `data`: what the tests read from BUILDRULES_TEST_WORK; `coverage_whole`: `:coverage`
    runs the tests as one program, not one per file (`zig_coverage`'s `whole`); `visibility`: the packages outside engine/ that may import the module, besides the modules of engine/."""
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
        imports = [name + ".zig"] + srcs + test_srcs + mac_test_srcs,
        data = data,
        deps = deps + test_deps,
        split = case_files(test_srcs),
        shards = shards,
        zig = _ZIG,
    )
    _tests(
        name = "tests",
        files = native.glob(["*.zig"]),
        mac = mac_test_srcs,
        unit = ":unit",
        exec_compatible_with = LINUX_X86_64,
        visibility = ["//engine:"],
    )
    zig_coverage(
        test_targets = [":unit"],
        whole = coverage_whole,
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
