"""The cases of the targets a run of the public CI builds (ci/pr_targets.bzl).

The table cases hold `pr_labels`, the decision, over answers written out here. The real-graph cases hold `pr_targets`, the shipped
configuration over Buck2's answers for this repository at the checked-out commit: a pull request that touches only engine/ builds engine's
targets and the checks that read engine's files, one that touches engine/query also the command line, one that touches the command line
nothing of engine; a .bzl no BUCK file loads builds the targets that own it and their dependents; a shared rule file, the list of //ci:all,
a deleted BUCK file and a file no target owns build //ci:all; a run that is not a pull request, and a pull request that names no file,
build //ci:all.

`pr_targets_problems(ctx)` returns one line per case that answered otherwise. ci/completeness.bxl reports them (the public CI runs it);
alone: `buck2 bxl //ci:pr_targets.bxl:check`.
"""

load("@buildrules//ci:pr_targets.bzl", "AGGREGATE", "built_as", "expect_problems", "pr_labels", "pr_targets")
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
        "the whole set: the change reaches only targets that build nothing of their own",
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

# The two files of an engine-only pull request (engine/client's tests; a case names real files, so a rename of one renames it here too). It
# builds the targets of engine/client, the tree of engine, and checks of the whole tree that read engine's files (in ci/ and tools/scrub/):
# nothing of the command line, of the other modules, no group and not //ci:all. A new check of the tree that reads engine's files joins the
# answer without a change here.
_ENGINE_CHANGE = ["engine/client/capture_test.zig", "engine/client/kit_test.zig"]
_ENGINE_PACKAGES = ["ci", "engine", "engine/client", "tools/scrub"]
_ENGINE_MUST = [
    "buildrules//ci:engine_names_check",
    "buildrules//ci:no_shell",
    "buildrules//engine/client:coverage_floor",
    "buildrules//engine/client:tests",
    "buildrules//engine/client:unit",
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
    name = "a pull request that touches only engine/client builds engine/client's targets and the checks that read engine's files"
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
    if "buildrules//cli:all_unit" not in cli.labels:
        problems.append("a change to the command line builds its tests: buildrules//cli:all_unit is not built ({})".format(cli.why))
    for label in cli.labels:
        if label == AGGREGATE or label.startswith("buildrules//engine"):
            problems.append("a change to the command line builds {}, which depends on nothing of it ({})".format(label, cli.why))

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

    query = pr_targets(ctx, "pull_request", ["engine/query/query.zig"])
    for want in ["buildrules//cli:all_unit", "buildrules//engine/query:unit"]:
        if want not in query.labels:
            problems.append("a change to engine/query reaches the command line that imports it: {} is not built ({})".format(want, query.why))
    for gone in [AGGREGATE, "buildrules//engine/client:unit", "buildrules//engine:tests"]:
        if gone in query.labels:
            problems.append("a change to engine/query builds {}, which it cannot affect or which is a group ({})".format(gone, query.why))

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

def pr_targets_problems(ctx):
    return _table_problems() + _expect_problems_problems() + _real_problems(ctx)
