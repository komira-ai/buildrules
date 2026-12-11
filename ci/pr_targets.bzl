"""The targets a run of the public CI (.github/workflows/ci.yml) builds and tests: for a pull request, the targets its change can affect; for
every other run (the push to main that release.yml tests, a merge group), and whenever the change cannot be mapped, the whole set //ci:all.

The mapping is the selector of rules/affected (rules/affected/README.md) over this repository's own graph:

  - the check set is the dependency closure of //ci:all (what the whole build builds), without //ci:all itself, which depends on everything;
  - the answer is the targets that own a changed file and everything in the check set that depends on them;
  - a file of a WIDEN row below, a file in the package of //ci:all (its list, ci/BUCK, and the checks beside it), a file no target owns,
    a deleted BUCK file and a `.bzl` no BUCK file loads widen to //ci:all;
  - a change of no file (EMPTY), or of files that reach no target (VACUOUS), is //ci:all too: the check is never smaller than it can stand
    behind;
  - a target //ci:all leaves out on purpose (EXCLUDED of ci/all.bzl) is left out of the answer, and a change that reaches only such targets
    builds //ci:all: the checks of a documentation site join the answer when a changed page is theirs, and the red docs_site fixtures are
    such targets;
  - a target that builds nothing of its own is left out of the answer: a group (rules/matrix.bzl), whose every member the change reaches is
    in the answer itself, and the configuration rules (NOT_BUILT_KINDS of ci/all.bzl). Building a group would build its unaffected members.

A failed query fails the run with Buck2's own error: a broken graph is never read as a small change.

`pr_labels` is the decision, a pure function the table cases of ci/pr_targets_cases.bzl hold; `pr_targets` asks the real graph. The
script that prints the labels is ci/pr_targets.bxl.
"""

load("@buildrules//ci:all.bzl", "EXCLUDED", "NOT_BUILT_KINDS")
load("@buildrules//rules/affected:defs.bzl", "AFFECTED", "EMPTY", "VACUOUS", "WIDENED", "affected_answer", "affected_config", "make_graph", "without_left_out")

# The whole set: the build of every target the public runner can build (ci/BUCK).
AGGREGATE = "buildrules//ci:all"

# The one event whose run is narrowed to its change. Every other event builds AGGREGATE.
PULL_REQUEST = "pull_request"

# The check set: what the whole build builds. `make_graph` takes AGGREGATE out of it.
UNIVERSE = ["deps(" + AGGREGATE + ")"]

# Rule kinds left out of an answer: they build nothing of their own (`_group` is the rule of `group` in rules/matrix.bzl).
NOT_BUILT = "^(_group|" + NOT_BUILT_KINDS + ")$"

# A changed file matching one of these widens to AGGREGATE (pattern syntax: rules/affected/README.md). Each acts on targets the graph does
# not show as its dependents, or is loaded by nearly every BUCK file of the tree; a file the rows miss is still mapped by the graph.
WIDEN = [
    (".buckconfig", "the cells, the platform of every target and the execution platforms"),
    (".github/workflows/ci.yml", "the check itself"),
    ("platforms/**", "the platforms every target is configured for"),
    ("rules/affected/**", "the selector that chooses the targets of a pull request"),
    ("rules/core/**", "the platform, test-runtime and unpack rules most BUCK files load through rules/zig"),
    ("rules/coverage/**", "the coverage rules most BUCK files load"),
    ("rules/graph/**", "the graph rules every library rule loads"),
    ("rules/matrix.bzl", "the groups and the configuration matrix the aggregates are built of"),
    ("rules/zig/**", "the Zig rules most BUCK files load"),
    ("rust-toolchain.toml", "the Rust toolchain pin"),
    ("toolchains/**", "the toolchains cell: the compilers and tools every rule runs"),
    ("tools/buck2", "the pinned buck2, and with it the bundled prelude, runs every build"),
    ("tools/scrub/defs.bzl", "`scrub_files`, which every BUCK file loads"),
]

# The targets //ci:all leaves out on purpose (EXCLUDED of ci/all.bzl, each with its reason) are left out of every answer too. The check set
# never holds them, but the checks of a documentation site join the answer when a changed page is theirs (rules/affected/README.md, "The
# mapping"): a page of the red docs_site fixtures must not put their red checks in a pull request's set. A change that reaches only such
# targets builds AGGREGATE.
CONFIG = affected_config(universe = UNIVERSE, aggregate = AGGREGATE, widen = WIDEN, excluded = sorted(EXCLUDED.items()))

def pr_labels(event, r, not_built):
    """The labels a run builds, and why: struct(labels, why).

    `event` is the GitHub event of the run; `r` the selector's answer (`affected_answer`) for a pull request, None for any other event;
    `not_built` a dict whose keys are the labels of targets that build nothing of their own."""
    if event != PULL_REQUEST:
        return struct(labels = [AGGREGATE], why = "the whole set: a run of event `{}` builds every target".format(event))
    if r.kind == AFFECTED:
        kept = [l for l in r.labels if l not in not_built]
        if kept:
            return struct(labels = kept, why = "{} target(s) the change can affect: {}".format(len(kept), r.log))
        return struct(labels = [AGGREGATE], why = "the whole set: the change reaches only targets that build nothing of their own")
    if r.kind == WIDENED:
        return struct(labels = [AGGREGATE], why = "the whole set: " + r.reason)
    if r.kind in [EMPTY, VACUOUS]:
        return struct(labels = [AGGREGATE], why = "the whole set: {}: {}".format(r.kind, r.reason))
    return struct(labels = [AGGREGATE], why = "the whole set: the selector answered {}: {}".format(r.kind, r.reason))

def pr_targets(ctx, event, changed):
    """`pr_labels` over the real graph: the selector's answer for `changed` (paths relative to the root of this repository) when `event`
    is a pull request. The graph is not read for any other event."""
    if event != PULL_REQUEST:
        return pr_labels(event, None, {})
    g = make_graph(ctx, CONFIG.universe, AGGREGATE)
    left_out = [p for p, _ in CONFIG.excluded]
    r = affected_answer(CONFIG, changed, g, lambda targets: without_left_out(ctx, targets, left_out))
    not_built = {}
    if r.kind == AFFECTED:
        q = ctx.uquery()
        for t in q.eval("kind('{}', {})".format(NOT_BUILT, " + ".join(["(" + u + ")" for u in CONFIG.universe]))):
            not_built[str(t.label)] = True
    return pr_labels(event, r, not_built)

def expect_problems(labels, expect):
    """One line per expectation of `expect` the labels `labels` do not meet, in order; none when they meet them all.

    An expectation is `has:<label>` (the label is among them), `not:<label>` (it is not) or `only:<label>` (it is the one label). The
    public CI passes them to ci/pr_targets.bxl with `--expect` to run the selection through the script's own arguments, as the run that
    builds does."""
    problems = []
    for e in expect:
        kind, sep, label = e.partition(":")
        if not sep or not label:
            problems.append("expectation {!r} is not `has:`, `not:` or `only:` and a label".format(e))
        elif kind == "has":
            if label not in labels:
                problems.append("{} is not selected (selected: {})".format(label, labels))
        elif kind == "not":
            if label in labels:
                problems.append("{} is selected".format(label))
        elif kind == "only":
            if labels != [label]:
                problems.append("selected {} (want only {})".format(labels, label))
        else:
            problems.append("expectation {!r} is not `has:`, `not:` or `only:` and a label".format(e))
    return problems
