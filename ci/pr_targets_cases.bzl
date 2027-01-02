"""The cases of the targets a run of the public CI builds (ci/pr_targets.bzl).

The table cases hold `pr_labels`, the decision, over answers written out here. The real-graph cases hold `pr_targets`, the shipped
configuration over Buck2's answers for this repository at the checked-out commit: a pull request that touches only engine/ builds engine's
targets and the checks that read engine's files, one that touches engine/query also the command line, engine/client and the farm runner's library over
it (each imports it) but not a module below it, one that touches engine/client also the farm runner's library and the command line, one that touches the command line
nothing of engine; a .bzl no BUCK file loads builds the targets that own it and their dependents; a shared rule file, the list of //ci:all,
a deleted BUCK file and a file no target owns build //ci:all; a run that is not a pull request, and a pull request that names no file,
build //ci:all.

The shard cases hold ci/shards.bzl: its rows, `shard_of`, `flatten` and `shard_labels` over tables written out here, and over the real
graph that every label the whole set builds, and every label an engine change selects, is in exactly one shard, the long actions of the
set in theirs. The configuration cases hold `configuration_problems` over tables written out here, and over the real graph that the docs
consumer fixture reaches the command line, the engine and the graph store in the root cell's platform alone.

`pr_targets_problems(ctx)` returns one line per case that answered otherwise. ci/completeness.bxl reports them (the public CI runs it);
alone: `buck2 bxl //ci:pr_targets.bxl:check`.
"""

load("@buildrules//ci:all.bzl", "COVERAGE_ONLY")
load("@buildrules//ci:pr_targets.bzl", "AGGREGATE", "built_as", "expect_problems", "group_members", "pr_labels", "pr_shard", "pr_targets")
load("@buildrules//ci:shards.bzl", "DOCS_CONSUMER_TEST", "SHARDS", "configuration_problems", "flatten", "shard_labels", "shard_names", "shard_of", "shards_problems")
load("@buildrules//rules/affected:defs.bzl", "AFFECTED", "BROKEN", "EMPTY", "VACUOUS", "WIDENED")

def _answer(kind, labels = [], reason = "", log = ""):
    return struct(kind = kind, labels = labels, reason = reason, log = log)

def _expect(problems, name, got, labels, why = None):
    if got.labels != labels:
        problems.append("{}: labels {} (want {})".format(name, got.labels, labels))
    if why != None and got.why != why:
        problems.append("{}: why {!r} (want {!r})".format(name, got.why, why))

_REACHED = ["buildrules//engine/client:unit", "buildrules//engine:tests", "buildrules//platforms:linux_x86_64", "buildrules//tools/scrub:scrub"]
_GROUPS = {"buildrules//engine:tests": True, "buildrules//platforms:linux_x86_64": True}

# `built_as` over the labels a//x:y and a//x:z: how the dependents of each in the check set name it decides how it is built.
_BUILT_AS_CASES = [
    ("a label no dependent names is built whole", {}, ["a//x:y", "a//x:z"]),
    ("a label a dependent names whole is built whole", {"a//x:y": {"": True}}, ["a//x:y", "a//x:z"]),
    ("a label named whole and by a sub-target is built whole", {"a//x:y": {"": True, "[s]": True}}, ["a//x:y", "a//x:z"]),
    ("a label named only by a sub-target is built as it", {"a//x:y": {"[s]": True}}, ["a//x:y[s]", "a//x:z"]),
    ("a label named by two sub-targets is built as both, sorted", {"a//x:z": {"[w]": True, "[s]": True}}, ["a//x:y", "a//x:z[s]", "a//x:z[w]"]),
]

def _table_problems():
    problems = []
    affected = _answer(AFFECTED, _REACHED, log = "AFFECTED: 2 file(s), 4 target(s), 0 left out (EXCLUDED), 0 left out (HEAVY)")

    _expect(
        problems,
        "a pull request builds the targets its change reaches, without the groups and configuration rules among them",
        pr_labels("pull_request", affected, _GROUPS),
        ["buildrules//engine/client:unit", "buildrules//tools/scrub:scrub"],
        "2 target(s) the change can affect: AFFECTED: 2 file(s), 4 target(s), 0 left out (EXCLUDED), 0 left out (HEAVY)",
    )
    _expect(problems, "a pull request with nothing to leave out builds every target it reaches", pr_labels("pull_request", affected, {}), _REACHED)
    program = _answer(AFFECTED, ["a//p:all_unit", "a//p:coverage", "a//p:coverage_floor", "a//p:one_unit"], log = "AFFECTED: 1 file(s), 4 target(s)")
    _expect(
        problems,
        "a pull request leaves out a coverage program it reaches, and keeps its coverage and the scenario test",
        pr_labels("pull_request", program, {}, {}, {"a//p:all_unit": "why"}),
        ["a//p:coverage", "a//p:coverage_floor", "a//p:one_unit"],
        "3 target(s) the change can affect: AFFECTED: 1 file(s), 4 target(s)",
    )
    _expect(problems, "a coverage program that is not listed is built", pr_labels("pull_request", program, {}, {}, {"a//q:all_unit": "why"}), program.labels)
    _expect(
        problems,
        "a change that reaches only a coverage program builds the whole set",
        pr_labels("pull_request", _answer(AFFECTED, ["a//p:all_unit"], log = "AFFECTED: 1 file(s), 1 target(s)"), {}, {}, {"a//p:all_unit": "why"}),
        [AGGREGATE],
        "the whole set: the change reaches only targets that build nothing of their own or coverage programs",
    )
    _expect(problems, "the push to main builds every target, coverage programs or not", pr_labels("push", program, {}, {}, {"a//p:all_unit": "why"}), [AGGREGATE])
    _expect(
        problems,
        "the push to main that release.yml tests builds every target, whatever the change",
        pr_labels("push", affected, _GROUPS),
        [AGGREGATE],
        "the whole set: a run of event `push` builds every target",
    )
    _expect(
        problems,
        "a merge group builds every target, whatever the change",
        pr_labels("merge_group", affected, _GROUPS),
        [AGGREGATE],
        "the whole set: a run of event `merge_group` builds every target",
    )
    for event in ["", "workflow_call", "workflow_dispatch", "pull_request_target", "Pull_Request"]:
        _expect(problems, "a run of event `{}` builds every target".format(event), pr_labels(event, None, {}), [AGGREGATE])
    _expect(
        problems,
        "a widened change builds every target",
        pr_labels("pull_request", _answer(WIDENED, [AGGREGATE], "'.buckconfig' matches widen rule .buckconfig: the cells"), {}),
        [AGGREGATE],
        "the whole set: '.buckconfig' matches widen rule .buckconfig: the cells",
    )
    _expect(
        problems,
        "a pull request that names no file builds every target",
        pr_labels("pull_request", _answer(EMPTY, reason = "the change names no file"), {}),
        [AGGREGATE],
        "the whole set: EMPTY: the change names no file",
    )
    _expect(
        problems,
        "a pull request whose files reach no target builds every target",
        pr_labels("pull_request", _answer(VACUOUS, reason = "the 1 changed file(s) reach no target: x.md"), {}),
        [AGGREGATE],
        "the whole set: VACUOUS: the 1 changed file(s) reach no target: x.md",
    )
    _expect(
        problems,
        "a pull request that reaches only groups and configuration rules builds every target",
        pr_labels("pull_request", _answer(AFFECTED, ["buildrules//engine:tests", "buildrules//platforms:linux_x86_64"]), _GROUPS),
        [AGGREGATE],
        "the whole set: the change reaches only targets that build nothing of their own or coverage programs",
    )
    _expect(
        problems,
        "a pull request builds a target its dependents name only by sub-targets as those sub-targets, sorted, in its place",
        pr_labels("pull_request", affected, _GROUPS, {"buildrules//tools/scrub:scrub": {"[b]": True, "[a]": True}}),
        ["buildrules//engine/client:unit", "buildrules//tools/scrub:scrub[a]", "buildrules//tools/scrub:scrub[b]"],
    )
    for name, references, want in _BUILT_AS_CASES:
        got = built_as(["a//x:y", "a//x:z"], references)
        if got != want:
            problems.append("{}: {} (want {})".format(name, got, want))
    _expect(
        problems,
        "an answer of any other kind builds every target",
        pr_labels("pull_request", _answer(BROKEN, reason = "a hold was dropped"), {}),
        [AGGREGATE],
        "the whole set: the selector answered BROKEN: a hold was dropped",
    )
    return problems

# The two files of an engine-only pull request (engine/testdata, the harness of Buck2's test data: a package of engine/ the command line does
# not reach, for every module is imported by the command line or by a module it imports, so a change to one also builds the command line, as
# the engine/query case below holds; a case names real files, so a rename of one renames it here too). It builds the targets of
# engine/testdata, the program and the runs of tools/buck2_cases that read them, the tree of engine, and checks of the whole tree that read
# engine's files (in ci/ and tools/scrub/): nothing of the command line, of the modules, no group and not //ci:all. A new check of the tree
# that reads engine's files joins the answer without a change here.
_ENGINE_CHANGE = ["engine/testdata/buckconfig.zig", "engine/testdata/buckconfig_test.zig"]
_ENGINE_PACKAGES = ["ci", "engine", "engine/testdata", "tools/buck2_cases", "tools/scrub"]
_ENGINE_MUST = [
    "buildrules//ci:engine_names_check",
    "buildrules//ci:no_shell",
    "buildrules//engine/testdata:all_unit",
    "buildrules//engine/testdata:buckconfig_unit",
    "buildrules//engine/testdata:coverage_floor",
    "buildrules//engine:tree",
    "buildrules//tools/scrub:scrub",
]
_ENGINE_NEVER = [AGGREGATE, "buildrules//ci:floors", "buildrules//ci:workflow", "buildrules//engine:modules", "buildrules//engine:tests"]

def _package(label):
    return label.split("//", 1)[1].split(":", 1)[0]

# Files every target depends on in a way the graph does not show, or that nearly every BUCK file loads, the check itself and its selector:
# each builds //ci:all.
_SHARED = [
    ".buckconfig",
    ".github/workflows/ci.yml",
    "ci/pr_targets.bxl",
    "ci/pr_targets.bzl",
    "platforms/BUCK",
    "rules/affected/select.bzl",
    "rules/core/platform.bzl",
    "rules/coverage/zig_cover.bzl",
    "rules/graph/graph.bzl",
    "rules/matrix.bzl",
    "rules/zig/zig.bzl",
    "rust-toolchain.toml",
    "toolchains/BUCK",
    "tools/buck2",
    "tools/scrub/defs.bzl",
]

def _real_problems(ctx):
    problems = []
    engine = pr_targets(ctx, "pull_request", _ENGINE_CHANGE)
    name = "a pull request that touches only engine/testdata builds engine/testdata's targets, the runs that read them and the checks that read engine's files"
    for label in engine.labels:
        if not label.startswith("buildrules//") or _package(label) not in _ENGINE_PACKAGES:
            problems.append("{}: {} is built, outside {} ({})".format(name, label, ", ".join(_ENGINE_PACKAGES), engine.why))
    for want in _ENGINE_MUST:
        if want not in engine.labels:
            problems.append("{}: {} is not built ({})".format(name, want, engine.why))
    for gone in _ENGINE_NEVER:
        if gone in engine.labels:
            problems.append("{}: {} is built, the whole set or a group ({})".format(name, gone, engine.why))

    cli = pr_targets(ctx, "pull_request", ["cli/src/autopin.zig"])
    if "buildrules//cli:autopin_api_unit" not in cli.labels:
        problems.append("a change to the command line builds its tests: buildrules//cli:autopin_api_unit is not built ({})".format(cli.why))
    for label in cli.labels:
        if label == AGGREGATE or label.startswith("buildrules//engine"):
            problems.append("a change to the command line builds {}, which depends on nothing of it ({})".format(label, cli.why))

    # A change to the graph store builds its scenario tests, its libraries and its coverage, and not its coverage program as a test of its
    # own: //ci:all builds that program only as the package's coverage (COVERAGE_ONLY of ci/all.bzl). No coverage program is in any answer.
    store = pr_targets(ctx, "pull_request", ["graphstore/merge.zig"])
    name = "a change to the graph store builds its scenario tests and its coverage, not its coverage program"
    for want in ["buildrules//graphstore:merge_newest_wins_and_tombstone", "buildrules//graphstore:graph", "buildrules//graphstore:coverage_floor"]:
        if want not in store.labels:
            problems.append("{}: {} is not built ({})".format(name, want, store.why))
    for answer in [store, cli]:
        for label in answer.labels:
            if label in COVERAGE_ONLY:
                problems.append("a pull request builds the coverage program {} as a test of its own ({})".format(label, answer.why))

    # A target //ci:all reaches only through sub-targets is built as those sub-targets: the sync patch of examples/gitcrates whose own output
    # is a refusal by design, which //rules/rust/tests:sync_patch_new_member reads by its `[sources]` and `[workspace]`, is never built
    # whole by a change to the command line (that sync runs it).
    name = "a change to the command line builds a target //ci:all reads only by sub-targets as those sub-targets"
    unlocked = "gitcrates//:new_member_unlocked_patch"
    for want in ["buildrules//rules/rust/tests:sync_patch_new_member", unlocked + "[sources]", unlocked + "[workspace]"]:
        if want not in cli.labels:
            problems.append("{}: {} is not built ({})".format(name, want, cli.why))
    if unlocked in cli.labels:
        problems.append("{}: {} is built whole ({})".format(name, unlocked, cli.why))
    # A target named whole by one dependent (the group //ci:gitcrates lists it in a list written out with `, `) is built whole, however
    # many others name it by a sub-target.
    if "gitcrates//:sync" not in cli.labels:
        problems.append("a change to the command line builds gitcrates//:sync whole, which //ci:gitcrates lists: it is not built ({})".format(cli.why))

    # A change to the package of the cargo rules reaches the targets of the glue, whose labels hold a crate's version, `+` included
    # (`src-zstd-sys-2.0.9+zstd.1.5.5`): how the check set names each is asked with each label quoted, so the selection answers.
    rust = pr_targets(ctx, "pull_request", ["rules/rust/BUCK"])
    if "buildrules//engine/anon:unit" not in rust.labels:
        problems.append("a change to rules/rust/BUCK builds the tests that read its exports: buildrules//engine/anon:unit is not built ({})".format(rust.why))

    query = pr_targets(ctx, "pull_request", ["engine/query/query.zig"])
    for want in [
        "buildrules//cli:buildrules",
        "buildrules//engine/client:unit",
        "buildrules//engine/graph_use:unit",
        "buildrules//engine/query:unit",
        "buildrules//farmrunner:unit",
    ]:
        if want not in query.labels:
            problems.append("a change to engine/query reaches the modules, the command line and the farm runner's library that import it: {} is not built ({})".format(want, query.why))
    for gone in [AGGREGATE, "buildrules//engine/tree:unit", "buildrules//engine:tests"]:
        if gone in query.labels:
            problems.append("a change to engine/query builds {}, which it cannot affect or which is a group ({})".format(gone, query.why))

    # A change to engine/client reaches the farm runner's library over it and the command line, which import it.
    client = pr_targets(ctx, "pull_request", ["engine/client/capture_test.zig", "engine/client/kit_test.zig"])
    for want in ["buildrules//cli:buildrules", "buildrules//engine/client:unit", "buildrules//farmrunner:unit"]:
        if want not in client.labels:
            problems.append("a change to engine/client reaches the farm runner's library and the command line that import it: {} is not built ({})".format(want, client.why))
    for gone in [AGGREGATE, "buildrules//engine/query:unit", "buildrules//engine:tests"]:
        if gone in client.labels:
            problems.append("a change to engine/client builds {}, which it cannot affect or which is a group ({})".format(gone, client.why))

    # The checks of the documentation of a page: a change to a page of the green docs_site fixture builds that page's block check, the
    # manifest and links checks, the site's group, its skill's bundle, its site, check-dist, the publish bundle and the reproducibility
    # check, and not the other page's block check, the gate of the MCP server nor the whole set; a change to a page of a red fixture, whose
    # checks //ci:all leaves out (ci/all.bzl), builds the other targets that read the page (the scrub, the lints) and never a red check.
    docs = pr_targets(ctx, "pull_request", ["rules/docs/tests/fixture/docs/guide.md"])
    fixture = "buildrules//rules/docs/tests/fixture:docs"
    for want in [fixture + s for s in ["", "_blocks_docs_guide", "_check", "_check_dist", "_links", "_manifest", "_publish", "_repro", "_skill"]]:
        if want not in docs.labels:
            problems.append("a change to a docs page builds its checks: {} is not built ({})".format(want, docs.why))
    for gone in [AGGREGATE, fixture + "_blocks_docs_index", fixture + "_mcp"]:
        if gone in docs.labels:
            problems.append("a change to a docs page builds {}, which it cannot affect ({})".format(gone, docs.why))
    red = pr_targets(ctx, "pull_request", ["rules/docs/tests/fixture_faulty/failing_block/index.md"])
    name = "a change to a page of a red docs_site fixture builds no red check"
    if "buildrules//tools/scrub:scrub" not in red.labels:
        problems.append("{}: the scrub, which reads the page, is not built ({})".format(name, red.why))
    for label in red.labels:
        if label == AGGREGATE or label == "buildrules//rules/docs/tests/fixture_faulty:failing_block" or label.startswith("buildrules//rules/docs/tests/fixture_faulty:failing_block_"):
            problems.append("{}: {} is built ({})".format(name, label, red.why))
    if "8 left out (EXCLUDED)" not in red.why:
        problems.append("{}: why {!r} does not leave out the site's targets that read the page: its four checks, its site, check-dist, the publish bundle and the reproducibility check".format(name, red.why))

    for path in _SHARED:
        _expect(problems, "a change to the shared file {} builds every target".format(path), pr_targets(ctx, "pull_request", [path]), [AGGREGATE])
    _expect(
        problems,
        "an engine change together with a shared file builds every target",
        pr_targets(ctx, "pull_request", _ENGINE_CHANGE + ["rules/zig/zig.bzl"]),
        [AGGREGATE],
        "the whole set: 'rules/zig/zig.bzl' matches widen rule rules/zig/**: the Zig rules most BUCK files load",
    )
    listed = pr_targets(ctx, "pull_request", ["ci/BUCK"])
    _expect(problems, "a change to the list of //ci:all builds every target", listed, [AGGREGATE])
    if "is in the aggregate's own package: its list changed" not in listed.why:
        problems.append("a change to the list of //ci:all builds every target: why {!r} does not name the aggregate's package".format(listed.why))
    _expect(
        problems,
        "a deleted BUCK file builds every target",
        pr_targets(ctx, "pull_request", ["engine/no_such_module/BUCK"]),
        [AGGREGATE],
        "the whole set: 'engine/no_such_module/BUCK' was deleted: its package is gone",
    )
    # prelude.bzl is loaded by no BUCK file of this repository (only a consumer that mounts it as its prelude cell loads it): what reads it
    # here is the scrub, through the root package's `scrub_files`, and the lints over the same packages.
    unloaded = pr_targets(ctx, "pull_request", ["prelude.bzl"])
    name = "a .bzl file no BUCK file loads builds the targets that own it and their dependents"
    for want in ["buildrules//:scrub_files", "buildrules//tools/scrub:scrub"]:
        if want not in unloaded.labels:
            problems.append("{}: {} is not built ({})".format(name, want, unloaded.why))
    if AGGREGATE in unloaded.labels:
        problems.append("{}: the whole set is built ({})".format(name, unloaded.why))
    _expect(
        problems,
        "a file no target owns builds every target",
        pr_targets(ctx, "pull_request", ["ci/affected_fixture/.unowned"]),
        [AGGREGATE],
        "the whole set: no target owns 'ci/affected_fixture/.unowned' and no inert row names it",
    )
    _expect(problems, "a pull request that names no file builds every target", pr_targets(ctx, "pull_request", []), [AGGREGATE], "the whole set: EMPTY: the change names no file")
    for event in ["push", "merge_group", ""]:
        _expect(
            problems,
            "an engine change in a run of event `{}` builds every target".format(event),
            pr_targets(ctx, event, _ENGINE_CHANGE),
            [AGGREGATE],
            "the whole set: a run of event `{}` builds every target".format(event),
        )
    return problems

# `expect_problems`, which the public CI uses to drive ci/pr_targets.bxl through its own arguments: each expectation met gives nothing, each
# missed one line naming the label, and an expectation it cannot read is a problem, never a pass.
_EXPECT_CASES = [
    ("every expectation met gives no problem", ["a//x:y", "a//x:z"], ["has:a//x:y", "not:a//x:w"], []),
    ("no expectation gives no problem", ["a//x:y"], [], []),
    ("`only:` met by the one label gives no problem", ["a//x:y"], ["only:a//x:y"], []),
    ("a label `has:` names that is not selected is a problem", ["a//x:z"], ["has:a//x:y"], ["a//x:y is not selected (selected: [\"a//x:z\"])"]),
    ("a label `not:` names that is selected is a problem", ["a//x:y"], ["not:a//x:y"], ["a//x:y is selected"]),
    ("`only:` with another label beside it is a problem", ["a//x:y", "a//x:z"], ["only:a//x:y"], ["selected [\"a//x:y\", \"a//x:z\"] (want only a//x:y)"]),
    ("`only:` with nothing selected is a problem", [], ["only:a//x:y"], ["selected [] (want only a//x:y)"]),
    ("an expectation of another kind is a problem", ["a//x:y"], ["some:a//x:y"], ["expectation \"some:a//x:y\" is not `has:`, `not:` or `only:` and a label"]),
    ("an expectation with no label is a problem", ["a//x:y"], ["has:"], ["expectation \"has:\" is not `has:`, `not:` or `only:` and a label"]),
    ("an expectation with no kind is a problem", ["a//x:y"], ["a//x:y"], ["expectation \"a//x:y\" is not `has:`, `not:` or `only:` and a label"]),
    ("each expectation missed is a problem of its own, in order", ["a//x:y"], ["not:a//x:y", "has:a//x:z"], ["a//x:y is selected", "a//x:z is not selected (selected: [\"a//x:y\"])"]),
]

def _expect_problems_problems():
    problems = []
    for name, labels, expect, want in _EXPECT_CASES:
        got = expect_problems(labels, expect)
        if got != want:
            problems.append("{}: {} (want {})".format(name, got, want))
    return problems

# `shard_of` over the rows of SHARDS: a label of the root cell is in the row of its package's directory or one above it; anything else
# (another cell, the root package, a directory that only begins like one of a row) is in the last row.
_SHARD_OF_CASES = [
    ("a package of a row's directory", "buildrules//starlark:x", "starlark"),
    ("a package below a row's directory", "buildrules//starlark/eval:all_unit", "starlark"),
    ("a sub-target is in the shard of its target", "buildrules//engine/config:coverage[lcov]", "engine_base"),
    ("a module's package is in its own row, not the later row of the directory above it", "buildrules//engine/client:coverage_floor", "engine_client"),
    ("a package below a module's directory is in the module's row", "buildrules//engine/anon/examples:unit", "engine_analyze"),
    ("a directory outside engine/ that a module's row names", "buildrules//farmrunner:c_program_plans", "engine_client"),
    ("a package of engine/ no module's row names is in the row of engine/", "buildrules//engine/testdata:all_unit", "engine"),
    ("the package of a row's own directory", "buildrules//engine:unit_that_runs_every_test_file_is_accepted", "engine"),
    ("a package below a row's deeper directory", "buildrules//tools/buck2_cases:run_analysis", "engine"),
    ("a package beside a row's deeper directory", "buildrules//tools/channels:channels", "tools"),
    ("a package above a row's deeper directories is in the last row", "buildrules//tools/docs:release_set_test", "rest"),
    ("a directory that only begins like a row's", "buildrules//starlarkish:x", "rest"),
    ("the root package", "buildrules//:docs", "rest"),
    ("another cell's package of the same directory", "crates//starlark:x", "rest"),
    ("a label of no cell", "starlark:x", "rest"),
]

# `shards_problems` over rows with one defect each: the shipped rows have none.
_SHARDS_PROBLEMS_CASES = [
    ("rows with a last row that names no directory", [("a", ["x"]), ("b", [])], []),
    ("one row that names no directory", [("only", [])], []),
    ("a name twice", [("a", ["x"]), ("a", ["y"]), ("b", [])], ["row 1: the shard `a` is named twice"]),
    ("an empty name", [("", ["x"]), ("b", [])], ["row 0: a shard has a name"]),
    ("no row names no directory", [("a", ["x"])], ["the last row names no directory: it holds every label no other row names"]),
    ("the row that names no directory is not the last", [("a", []), ("b", ["x"])], [
        "row 0: the shard `a` names no directory and is not the last row (it would hold every label after it)",
        "the last row names no directory: it holds every label no other row names",
    ]),
    ("a directory in two rows", [("a", ["x"]), ("b", ["x"]), ("c", [])], ["row 1: the directory `x` is in the shards `a` and `b`"]),
    ("a directory below an earlier row's", [("a", ["x"]), ("b", ["x/y"]), ("c", [])], [
        "row 1: the directory `x/y` of the shard `b` is below `x` of the earlier shard `a`: its labels are that shard's",
    ]),
    ("a directory below a later row's", [("b", ["x/y"]), ("a", ["x"]), ("c", [])], []),
    ("a directory below another of its own row", [("a", ["x", "x/y"]), ("c", [])], []),
    ("a directory that only begins like an earlier row's", [("a", ["x"]), ("b", ["xy"]), ("c", [])], []),
    ("a directory with a trailing slash", [("a", ["x/"]), ("c", [])], ["row 0: the directory \"x/\" of the shard `a` is not a plain path of the root cell"]),
    ("an empty directory", [("a", [""]), ("c", [])], ["row 0: the directory \"\" of the shard `a` is not a plain path of the root cell"]),
    ("a label as a directory", [("a", ["//x:y"]), ("c", [])], ["row 0: the directory \"//x:y\" of the shard `a` is not a plain path of the root cell"]),
    ("no rows", [], ["the last row names no directory: it holds every label no other row names"]),
]

# `flatten` over the groups of _MEMBERS, labels of the root cell (which the rows name): //:all holds a group, a target and a sub-target;
# //:g holds a group again and a target that //:all also reaches.
_MEMBERS = {
    "buildrules//:all": ["buildrules//:g", "buildrules//x:t", "buildrules//x:u[s]"],
    "buildrules//:g": ["buildrules//:h", "buildrules//x:t"],
    "buildrules//:h": ["buildrules//y:v"],
}
_FLATTEN_CASES = [
    ("nested groups are replaced by their members, each once, sorted", ["buildrules//:all"], ["buildrules//x:t", "buildrules//x:u[s]", "buildrules//y:v"]),
    ("a label that is no group stays as it is", ["buildrules//z:w"], ["buildrules//z:w"]),
    ("a group and its member given together give the member once", ["buildrules//:h", "buildrules//y:v"], ["buildrules//y:v"]),
    ("no label gives none", [], []),
]

# `shard_labels` over rows of their own: the set's labels in the shard named, a group flattened first, and a shard no row names refused.
_SHARD_ROWS = [("x", ["x"]), ("y", ["y"]), ("other", [])]
_SHARD_LABELS_CASES = [
    ("the labels of the shard named, from the members of the groups", "x", ["buildrules//:all"], ["buildrules//x:t", "buildrules//x:u[s]"], ""),
    ("another shard's labels", "y", ["buildrules//:all"], ["buildrules//y:v"], ""),
    ("a shard none of whose rows' directories the set reaches is empty", "other", ["buildrules//:all"], [], ""),
    ("a shard no row names is refused", "z", ["buildrules//:all"], [], "ci/pr_targets: --shard is one of x, y, other, not `z`"),
    ("an empty shard name is refused", "", ["buildrules//:all"], [], "ci/pr_targets: --shard is one of x, y, other, not ``"),
]

# `configuration_problems` over closures written out here: the stand-ins reached in the root cell's platform, and each way a closure is not so.
_ROOT = "buildrules//platforms:linux_x86_64"
_HOST = "docs_consumer//platforms:host"
_STANDS = [("buildrules//cli:release_binaries", _ROOT), ("buildrules//tools/docs/docblocks:docblocks_linux_x86_64", _ROOT)]
_CONFIGURATION_CASES = [
    ("the stand-ins and what they wait for in the root cell's platform", _STANDS + [("buildrules//engine/config:unit", _ROOT), ("docs_consumer//:docs_check", _HOST)], []),
    ("a target of the root cell outside the directories in another platform", _STANDS + [("buildrules//tools/release:docs_unit", _HOST)], []),
    ("another cell's package of a directory's name in another platform", _STANDS + [("crates//engine:x", _HOST)], []),
    ("a directory that only begins like one", _STANDS + [("buildrules//engines:x", _HOST)], []),
    ("a stand-in in the consumer's platform", [("buildrules//cli:release_binaries", _HOST), _STANDS[1]], [
        "buildrules//cli:release_binaries is configured in docs_consumer//platforms:host, not buildrules//platforms:linux_x86_64: it is built again, with the tests its modules wait for",
    ]),
    ("a stand-in outside the directories in the consumer's platform", [_STANDS[0], ("buildrules//tools/docs/docblocks:docblocks_linux_x86_64", _HOST)], [
        "buildrules//tools/docs/docblocks:docblocks_linux_x86_64 is configured in docs_consumer//platforms:host, not buildrules//platforms:linux_x86_64: it is built again, with the tests its modules wait for",
    ]),
    ("a stand-in reached in both platforms", _STANDS + [("buildrules//cli:release_binaries", _HOST)], [
        "buildrules//cli:release_binaries is configured in docs_consumer//platforms:host, not buildrules//platforms:linux_x86_64: it is built again, with the tests its modules wait for",
    ]),
    ("an engine module's test in the consumer's platform", _STANDS + [("buildrules//engine/config:unit", _HOST)], [
        "buildrules//engine/config:unit is configured in docs_consumer//platforms:host, not buildrules//platforms:linux_x86_64: it is built again, with the tests its modules wait for",
    ]),
    ("the graph store in the consumer's platform", _STANDS + [("buildrules//graphstore:graph", _HOST)], [
        "buildrules//graphstore:graph is configured in docs_consumer//platforms:host, not buildrules//platforms:linux_x86_64: it is built again, with the tests its modules wait for",
    ]),
    ("a stand-in not reached", [_STANDS[0]], ["buildrules//tools/docs/docblocks:docblocks_linux_x86_64 is not in the closure"]),
    ("an empty closure reaches no stand-in", [], [
        "buildrules//cli:release_binaries is not in the closure",
        "buildrules//tools/docs/docblocks:docblocks_linux_x86_64 is not in the closure",
    ]),
]

def _configuration_table_problems():
    problems = []
    for name, configured, want in _CONFIGURATION_CASES:
        got = configuration_problems(configured)
        if got != want:
            problems.append("configuration_problems: {}: {} (want {})".format(name, got, want))
    return problems

# The docs consumer fixture's closure, as Buck2 configures it: (label, platform) of each target.
def _configuration_real_problems(ctx):
    configured = []
    for node in ctx.cquery().eval("deps({})".format(DOCS_CONSUMER_TEST)):
        platform = str(node.label).partition(" (")[2].partition("#")[0]
        configured.append((str(node.label.raw_target()), platform))
    return ["the docs consumer fixture builds the command line once, in the root cell's platform: " + p for p in configuration_problems(configured)]

def _shard_table_problems():
    problems = []
    for name, label, want in _SHARD_OF_CASES:
        got = shard_of(label, SHARDS, "buildrules")
        if got != want:
            problems.append("shard_of: {}: {} is in {} (want {})".format(name, label, got, want))
    if shards_problems() != []:
        problems.append("shards_problems: the rows of ci/shards.bzl: {}".format(shards_problems()))
    for name, rows, want in _SHARDS_PROBLEMS_CASES:
        got = shards_problems(rows)
        if got != want:
            problems.append("shards_problems: {}: {} (want {})".format(name, got, want))
    for name, labels, want in _FLATTEN_CASES:
        got = flatten(labels, _MEMBERS)
        if got != want:
            problems.append("flatten: {}: {} (want {})".format(name, got, want))
    for name, shard, labels, want, refusal in _SHARD_LABELS_CASES:
        got = shard_labels(labels, shard, _MEMBERS, _SHARD_ROWS)
        if got.labels != want or got.refusal != refusal:
            problems.append("shard_labels: {}: {} {!r} (want {} {!r})".format(name, got.labels, got.refusal, want, refusal))
    return problems

# The long actions of the whole set, and the shard each is built in: their own (ci/shards.bzl).
_SHARD_HOMES = [
    ("buildrules//starlark/eval:coverage_floor", "starlark"),
    ("buildrules//engine/anon:coverage_floor", "engine_analyze"),
    ("buildrules//engine/aquery:coverage_floor", "engine_aquery"),
    ("buildrules//engine/config:coverage_floor", "engine_base"),
    ("buildrules//engine/analysis:coverage_floor", "engine_base"),
    ("buildrules//engine/client:coverage_floor", "engine_client"),
    ("buildrules//farmrunner:libfarmrunner", "engine_client"),
    ("buildrules//engine/job:coverage_floor", "engine_job"),
    ("buildrules//engine/testdata:coverage_floor", "engine"),
    ("buildrules//tools/buck2_cases:run_analysis", "engine"),
    ("buildrules//rules/core/tests:proc_unit", "rules"),
    ("buildrules//graphstore:coverage_floor", "graphstore"),
    ("buildrules//cli:coverage_floor", "cli"),
    ("buildrules//cli:buildrules_macos_arm64", "cli"),
    ("buildrules//tools/query_checks:coverage_floor", "tools"),
    ("crates//crates/covdemo:coverage[lcov]", "rest"),
]

def _shard_real_problems(ctx):
    problems = []
    members = group_members(ctx, [AGGREGATE])
    leaves = flatten([AGGREGATE], members)
    name = "the shards of the whole set build every label it builds, each in one shard"
    if len(leaves) < 100 or AGGREGATE in leaves:
        problems.append("{}: //ci:all flattens to {} label(s)".format(name, len(leaves)))
    seen = {}
    for shard in shard_names():
        part = pr_shard(ctx, [AGGREGATE], shard)
        if part.refusal or not part.labels:
            problems.append("{}: the shard `{}` builds {} label(s) ({})".format(name, shard, len(part.labels), part.refusal))
        for label in part.labels:
            if label in seen:
                problems.append("{}: {} is in the shards `{}` and `{}`".format(name, label, seen[label], shard))
            seen[label] = shard
    if sorted(seen.keys()) != leaves:
        problems.append("{}: the shards build {} label(s), the set {}: missing {}, more {}".format(
            name,
            len(seen),
            len(leaves),
            [l for l in leaves if l not in seen][:5],
            [l for l in seen if l not in leaves][:5],
        ))
    for group in [AGGREGATE, "buildrules//ci:floors", "buildrules//ci:matrix", "buildrules//starlark/eval:tests"]:
        if group in seen:
            problems.append("{}: the group {} is built whole in the shard `{}`".format(name, group, seen[group]))
    for label, shard in _SHARD_HOMES:
        if seen.get(label) != shard:
            problems.append("the long actions of the set are built in their own shard: {} is in `{}` (want `{}`)".format(label, seen.get(label), shard))

    # A pull request's labels hold no group: its shards together are its labels, each once.
    engine = pr_targets(ctx, "pull_request", _ENGINE_CHANGE)
    parts = []
    for shard in shard_names():
        parts += pr_shard(ctx, engine.labels, shard).labels
    if sorted(parts) != sorted(engine.labels):
        problems.append("the shards of an engine change build its labels, each once: {} label(s) in the shards, {} selected".format(len(parts), len(engine.labels)))
    return problems

def pr_targets_problems(ctx):
    return _table_problems() + _expect_problems_problems() + _shard_table_problems() + _configuration_table_problems() + _real_problems(ctx) + _shard_real_problems(ctx) + _configuration_real_problems(ctx)
