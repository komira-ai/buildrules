"""The coverage programs (COVERAGE_ONLY of ci/all.bzl) are built only as the coverage of their package.

A coverage program is a package's test files again in one `zig_test`, for its `zig_coverage` alone: the scenario programs, each a target
of its own, are what gates the package's libraries and executables. Anything else that depends on a coverage program makes its builds run
the whole package's tests again, as one action: a library that names one in `unit_tests` is a library every dependant's compile waits for
that action behind (rules/zig/zig.bzl, the `.passed` of a module's tests are inputs of every compile that imports it), in this repository
and in every repository that builds it as a cell.

`coverage_only_problems` is the decision, a pure function the table cases below hold; `coverage_only_real_problems` asks the real graph:
each listed label must be a `zig_test` some `zig_coverage` of the tree names, and every target of the tree that depends on it directly
must be a `zig_coverage`. `coverage_only_check(ctx)` returns one line per problem and per case that answered otherwise; ci/completeness.bxl
reports them (the public CI runs it); alone: `buck2 bxl //ci:coverage_only.bxl:check`.
"""

load("@buildrules//ci:all.bzl", "COVERAGE_ONLY", "TREE")

# How the `rule_type` of a uquery node of a `zig_coverage` ends.
_COVERAGE_KIND = ":zig_coverage_rule"

def coverage_only_problems(listed, programs, dependents):
    """One line per problem of the coverage programs `listed` (labels), in their order.

    `programs` is a dict whose keys are the labels of the `zig_test` targets some `zig_coverage` of the tree names; `dependents` maps a
    listed label to the (label, rule kind) of each target that depends on it directly, itself left out."""
    problems = []
    for label in listed:
        if label not in programs:
            problems.append("{} is listed in COVERAGE_ONLY (ci/all.bzl) and is no zig_test that a zig_coverage names (remove the entry)".format(label))
            continue
        for dep, kind in sorted(dependents.get(label, [])):
            if not kind.endswith(_COVERAGE_KIND):
                problems.append("{} is a coverage program (COVERAGE_ONLY in ci/all.bzl) and {} ({}) depends on it: every build of that target runs the package's tests again as one action; name the scenario tests instead, and the program only in the package's zig_coverage".format(label, dep, kind.rpartition(":")[2]))
    return problems

_COV = "buildrules//rules/coverage/zig_cover.bzl:zig_coverage_rule"
_MODULE = "buildrules//rules/zig/zig.bzl:zig_module"
_GROUP = "buildrules//rules/matrix.bzl:_group"
_EXE = "buildrules//rules/zig/zig.bzl:zig_exe_rule"

# (name, listed, programs, dependents, the problems wanted).
_CASES = [
    ("a program only its coverage depends on is accepted", ["a//p:all_unit"], {"a//p:all_unit": True}, {"a//p:all_unit": [("a//p:coverage", _COV)]}, []),
    ("a program two coverages depend on is accepted", ["a//p:all_unit"], {"a//p:all_unit": True}, {"a//p:all_unit": [("a//p:coverage", _COV), ("a//p:coverage_other", _COV)]}, []),
    ("nothing listed is accepted", [], {"a//p:all_unit": True}, {}, []),
    ("a program welded to a library is refused", ["a//p:all_unit"], {"a//p:all_unit": True}, {"a//p:all_unit": [("a//p:coverage", _COV), ("a//p:graph", _MODULE)]}, [
        "a//p:all_unit is a coverage program (COVERAGE_ONLY in ci/all.bzl) and a//p:graph (zig_module) depends on it: every build of that target runs the package's tests again as one action; name the scenario tests instead, and the program only in the package's zig_coverage",
    ]),
    ("each other dependent is a line of its own, in label order", ["a//p:all_unit"], {"a//p:all_unit": True}, {"a//p:all_unit": [("a//p:tool", _EXE), ("a//p:coverage", _COV), ("a//ci:all", _GROUP)]}, [
        "a//p:all_unit is a coverage program (COVERAGE_ONLY in ci/all.bzl) and a//ci:all (_group) depends on it: every build of that target runs the package's tests again as one action; name the scenario tests instead, and the program only in the package's zig_coverage",
        "a//p:all_unit is a coverage program (COVERAGE_ONLY in ci/all.bzl) and a//p:tool (zig_exe_rule) depends on it: every build of that target runs the package's tests again as one action; name the scenario tests instead, and the program only in the package's zig_coverage",
    ]),
    ("a listed label no coverage names is refused", ["a//p:gone"], {"a//p:all_unit": True}, {}, [
        "a//p:gone is listed in COVERAGE_ONLY (ci/all.bzl) and is no zig_test that a zig_coverage names (remove the entry)",
    ]),
    ("a listed test that no coverage names is refused", ["a//p:all_unit"], {}, {}, [
        "a//p:all_unit is listed in COVERAGE_ONLY (ci/all.bzl) and is no zig_test that a zig_coverage names (remove the entry)",
    ]),
    ("each listed program is held, in the order listed", ["a//p:all_unit", "a//q:all_unit"], {"a//p:all_unit": True, "a//q:all_unit": True}, {
        "a//p:all_unit": [("a//p:coverage", _COV)],
        "a//q:all_unit": [("a//q:coverage", _COV), ("a//q:lib", _MODULE)],
    }, [
        "a//q:all_unit is a coverage program (COVERAGE_ONLY in ci/all.bzl) and a//q:lib (zig_module) depends on it: every build of that target runs the package's tests again as one action; name the scenario tests instead, and the program only in the package's zig_coverage",
    ]),
]

def _table_problems():
    problems = []
    for name, listed, programs, dependents, want in _CASES:
        got = coverage_only_problems(listed, programs, dependents)
        if got != want:
            problems.append("coverage_only_problems: {}: {} (want {})".format(name, got, want))
    return problems

def coverage_only_real_problems(ctx):
    """`coverage_only_problems` of COVERAGE_ONLY over the tree at the checked-out commit."""
    q = ctx.uquery()
    tree = q.eval(TREE)
    programs = {}
    for t in q.eval("kind('^zig_test_rule$', deps(kind('^zig_coverage_rule$', {}), 1))".format(TREE)):
        programs[str(t.label)] = True
    listed = sorted(COVERAGE_ONLY.keys())
    dependents = {}
    for label in listed:
        if label not in programs:
            continue
        dependents[label] = [(str(n.label), n.rule_type) for n in q.rdeps(tree, q.eval('"{}"'.format(label)), 1) if str(n.label) != label]
    return coverage_only_problems(listed, programs, dependents)

def coverage_only_check(ctx):
    return _table_problems() + coverage_only_real_problems(ctx)
