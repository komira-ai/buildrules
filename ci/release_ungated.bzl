"""What the build of the released binaries runs (RELEASING.md, "The tests of the released binaries"), read off the action graph: `//cli:release_binaries[ungated]`, which the
jobs `build-cli` and `verify` of the release build, reaches no test of the programs it holds, and `//cli:release_binaries`, which //ci:all builds, reaches them.

It reads the actions behind the files. A `zig_test` that runs a tool is also a validation, which Buck2 runs for every build whose graph holds it; those are not in this list.

The tests that remain are those of the pinned tools a build runs: every test `[ungated]` reaches is one the browser modules of the docs tools (`DOCS_BROWSER`), the one
part of the directory that is not a `zig_exe`, reach too. `//cli:header_unit` holds the two directories to the same bytes, and the rows of FAULTY
(ci/negative.bzl) hold that a `zig_exe` does not exist when a test it waits for fails.

The black-box tests of the release (`BLACKBOX`, cli/blackbox) pack the same `[ungated]` files: each of their packages reaches no test that `RELEASE` reaches and the
tools do not. On the farm those tests would run one after another, each compiling the closure of its module from nothing, for longer than `stage blackbox`
lets a command go without finishing an action; `gate` runs them at the same commit.

`release_ungated_problems` is a part of ci/negative.bxl, which the public CI runs as a part of ci/completeness.bxl.
"""

load("@buildrules//tools/docs:release.bzl", "DOCS_BROWSER")

RELEASE = "//cli:release_binaries"

# The packages of the release's black-box tests (cli/blackbox/BUCK), which run the command line the release ships.
BLACKBOX = ["//cli/blackbox:release_linux_x86_64_deb", "//cli/blackbox:release_macos_arm64_tar_gz"]

_PLATFORM = "buildrules//platforms:linux_x86_64"
_TEST_CATEGORY = "zig_test"

def tests_problems(gated, ungated, tools):
    """Every way the tests the two directories reach are not as the header says: a list of strings. Each argument is a list of labels: the tests
    RELEASE reaches, those its `[ungated]` reaches, and those of the tools."""
    problems = []
    if not [t for t in gated if t not in tools]:
        problems.append("{} waits for no test of the programs it holds: nothing gates them".format(RELEASE))
    extra = [t for t in ungated if t not in tools]
    if extra:
        problems.append("{}[ungated] waits for {} test(s) the gate of the release has run: {}".format(RELEASE, len(extra), ", ".join(extra)))
    return problems

# Lists `tests_problems` must refuse, each with the text of its one problem, and one it accepts (None).
_CASES = [
    (["//cli:a", "//rules:t"], ["//rules:t"], ["//rules:t"], None),
    (["//cli:a", "//rules:t"], ["//cli:a", "//rules:t"], ["//rules:t"], "[ungated] waits for 1 test(s) the gate of the release has run: //cli:a"),
    (["//rules:t"], ["//rules:t"], ["//rules:t"], "waits for no test of the programs it holds"),
    ([], [], [], "waits for no test of the programs it holds"),
]

def blackbox_problems(gated, tools, package, reached):
    """The problem of a black-box package that waits for a test of the programs: a list of at most one string. `gated` and `tools` are as for
    `tests_problems`; `reached` is the tests `package` reaches."""
    extra = [t for t in reached if t in gated and t not in tools]
    if extra:
        return ["{} waits for {} test(s) of the programs, which the gate of the release has run: {}".format(package, len(extra), ", ".join(extra))]
    return []

# The same for `blackbox_problems`: (gated, tools, reached, the text of its one problem or None).
_BLACKBOX_CASES = [
    (["//cli:a", "//rules:t"], ["//rules:t"], ["//rules:t", "//rules/blackbox:p"], None),
    (["//cli:a", "//rules:t"], ["//rules:t"], [], None),
    (["//cli:a", "//engine/b:unit", "//rules:t"], ["//rules:t"], ["//engine/b:unit", "//rules:t"], "//cli/blackbox:p waits for 1 test(s) of the programs, which the gate of the release has run: //engine/b:unit"),
    (["//cli:a", "//engine/b:unit"], [], ["//cli:a", "//engine/b:unit"], "//cli/blackbox:p waits for 2 test(s) of the programs"),
]

def _case_problems():
    problems = []
    for gated, ungated, tools, want in _CASES:
        got = tests_problems(gated, ungated, tools)
        if (want == None and got) or (want != None and (len(got) != 1 or want not in got[0])):
            problems.append("ci/release_ungated: tests_problems({}, {}, {}) gave {}, wanted {}".format(gated, ungated, tools, got, want))
    for gated, tools, reached, want in _BLACKBOX_CASES:
        got = blackbox_problems(gated, tools, "//cli/blackbox:p", reached)
        if (want == None and got) or (want != None and (len(got) != 1 or want not in got[0])):
            problems.append("ci/release_ungated: blackbox_problems({}, {}, {}) gave {}, wanted {}".format(gated, tools, reached, got, want))
    return problems

def tests_reached(ctx, label, sub_target = None):
    """The labels of the targets whose tests run when `label` (or its sub-target) is built, sorted."""
    node = ctx.configured_targets(label, target_platform = _PLATFORM)
    # `all_outputs`, not `all_actions`: the second gives every action of the target, whichever sub-target it is asked for.
    actions = ctx.aquery().all_outputs(node.label.with_sub_target([sub_target]) if sub_target else node.label)
    return sorted({str(a.action().owner().raw_target()): True for a in ctx.aquery().deps(actions) if str(a.attrs.category) == _TEST_CATEGORY}.keys())

def release_ungated_problems(ctx):
    """Every way the build of the released binaries, or of the packages of its black-box tests, runs a test it must not, or the gate runs none: a
    list of strings, empty when all holds."""
    gated = tests_reached(ctx, RELEASE)
    tools = tests_reached(ctx, DOCS_BROWSER)
    problems = _case_problems() + tests_problems(gated, tests_reached(ctx, RELEASE, "ungated"), tools)
    for package in BLACKBOX:
        problems += blackbox_problems(gated, tools, package, tests_reached(ctx, package))
    return problems
