"""The real-graph cases of the selector (rules/affected): `select` and `without_left_out` over Buck2's own answers for the fixture
ci/affected_fixture, through `make_graph`. What they hold: the owner query, the build-file and reverse build-file queries, the
reverse-dependency query within a scope that leaves the aggregate's package out, and `exists` read from the root of the cell of the
BXL script that runs them. The table cases (rules/affected/tests/cases.bzl) hold the rules over graphs written out.

The docs cases hold the selector to the checks of a repository's documentation (`docs_site`, rules/docs/defs.bzl), over the fixtures
rules/docs/tests/fixture (green) and rules/docs/tests/fixture_faulty (one defect each), with a scope that leaves both out, as a consumer's
may: `failing_block_turns_pr_check_red` (a change set holding the page of a block that fails selects that page's checks, and building the
selected set fails with the block's `output differs`; the same change of a green page selects its checks and builds) and
`docs_target_unaffected_when_no_doc_changes` (a change to a file no page or check reads selects no docs_site target, with the green site in
the universe).

The universe cases (`universe_problems`) hold the answer to the universe's own targets: `dependency_outside_universe_not_in_answer` (a
dependency of the universe that no pattern names is not answered, though it depends on a seed) and `aggregate_not_brought_back` (a target of
the universe that depends on the aggregate does not bring the aggregate back).

`affected_problems(ctx)` returns one line per case that answered otherwise. ci/completeness.bxl reports them (the public CI runs it);
run alone: `buck2 bxl //ci:affected.bxl:check`.
"""

load("@buildrules//rules/affected:defs.bzl", "AFFECTED", "VACUOUS", "WIDENED", "make_graph", "select", "without_left_out")

FIXTURE = "buildrules//ci/affected_fixture"
_DIR = "ci/affected_fixture/"
_AGG_PKG = "ci/affected_fixture/agg"
_PLUS = FIXTURE + "/plus"
_SCOPE = ["{}:{}".format(FIXTURE, n) for n in ["leaf_src", "lonely_src", "vendored_src", "leaf", "mid", "top", "lonely", "vendored"]] + [_PLUS + ":"]
_RULES = struct(
    widen = [(_DIR + "widen*", "a fixture row")],
    inert = [],
)

def _real_case(g, name, changed, kind, targets = None):
    v = select(_RULES, changed, g, _AGG_PKG)
    problems = []
    if v.kind != kind:
        problems.append("kind {} (reason: {}), wanted {}".format(v.kind, v.reason, kind))
    if targets != None:
        got = [t for t in v.targets if t.startswith(FIXTURE + ":")]
        want = ["{}:{}".format(FIXTURE, t) for t in targets]
        if got != want:
            problems.append("targets {}, wanted {}".format(got, want))
    return [] if not problems else ["{}: {}".format(name, "; ".join(problems))]

# The docs_site fixtures (rules/docs/README.md, "docs_site") and the platform the pull request check builds them for.
_DOCS = "buildrules//rules/docs/tests/fixture"
_DOCS_FAULTY = "buildrules//rules/docs/tests/fixture_faulty"
_PLATFORM = "buildrules//platforms:linux_x86_64"

def _built(ctx, labels):
    """(artifacts built, the text of every failure) of building `labels` on _PLATFORM, as the pull request check builds the set it is given."""
    built = 0
    why = ""
    for _, result in ctx.build(labels, target_platform = _PLATFORM).items():
        ok = result.artifacts()
        bad = result.failures()
        built += len(list(ok)) if ok else 0
        for f in (list(bad) if bad else []):
            why += str(f) + "\n"
    return built, why

def _docs_case(ctx, g, name, changed, want, red):
    """A change set `changed` must select exactly the labels `want` (AFFECTED), and building them must fail with `red` in the failure,
    or, `red` empty, build with no failure."""
    v = select(_RULES, changed, g, _AGG_PKG)
    if v.kind != AFFECTED or v.targets != sorted(want):
        return ["{}: {} {} (reason: {}), wanted AFFECTED {}".format(name, v.kind, v.targets, v.reason, sorted(want))]
    built, why = _built(ctx, v.targets)
    if red and red not in why:
        return ["{}: building the selected set {} gave {} artifact(s) and failures {!r}, wanted a failure with {!r}".format(name, v.targets, built, why, red)]
    if not red and (why or not built):
        return ["{}: building the selected set {} gave {} artifact(s) and failures {!r}, wanted it green".format(name, v.targets, built, why)]
    return []

def docs_problems(ctx):
    """The docs cases: one line per case that answered otherwise."""
    out = []
    g = make_graph(ctx, _SCOPE, "buildrules//" + _AGG_PKG + ":")

    # failing_block_turns_pr_check_red: the page's block action, the manifest and links checks (they read every page), the site's group,
    # and the site written behind the checks (it renders every page) with check-dist on it, its publish bundle and its reproducibility
    # check (it renders every page twice), and no other site's, though the scope holds none of them; the build of that set is red with the
    # block's code. The control: a page of the green site selects its own block action (not the other page's), the same targets of its own
    # site and the bundle of its skill (which reads every page a link of the skill may name), and builds. The gate of the MCP server
    # (`_mcp`) carries no docs_site label and is never selected.
    faulty = _DOCS_FAULTY + ":failing_block"
    out += _docs_case(
        ctx,
        g,
        "failing_block_turns_pr_check_red",
        ["rules/docs/tests/fixture_faulty/failing_block/index.md", _DIR + "lonely.txt"],
        [faulty + s for s in ["", "_blocks_failing_block_index", "_check", "_check_dist", "_links", "_manifest", "_publish", "_repro"]] + [FIXTURE + ":lonely", FIXTURE + ":lonely_src"],
        "rules/docs/tests/fixture_faulty/failing_block/index.md:5: output differs",
    )
    out += _docs_case(
        ctx,
        g,
        "failing_block_turns_pr_check_red (control: a green page)",
        ["rules/docs/tests/fixture/docs/guide.md"],
        [_DOCS + ":docs" + s for s in ["", "_blocks_docs_guide", "_check", "_check_dist", "_links", "_manifest", "_publish", "_repro", "_skill"]],
        "",
    )

    # docs_target_unaffected_when_no_doc_changes: with the green site in the scope (so leaving it out of the answer is a choice the
    # selector made), a change to a file no check of it reads selects none of its targets.
    scope = _SCOPE + [_DOCS + ":"]
    held = [str(t.label) for t in ctx.uquery().eval("attrfilter(labels, docs_site, {}:)".format(_DOCS))]
    if _DOCS + ":docs_check" not in held:
        out.append("docs_target_unaffected_when_no_doc_changes: the scope must hold the site's targets by their label, and holds {}".format(held))
    v = select(_RULES, [_DIR + "leaf.txt"], make_graph(ctx, scope, "buildrules//" + _AGG_PKG + ":"), _AGG_PKG)
    docs = [t for t in v.targets if t in held]
    if v.kind != AFFECTED or docs or not v.targets:
        out.append("docs_target_unaffected_when_no_doc_changes: {} {} (reason: {}), wanted AFFECTED without the docs_site targets {}".format(v.kind, v.targets, v.reason, docs))
    return out

def affected_problems(ctx):
    out = docs_problems(ctx)
    g = make_graph(ctx, _SCOPE, "buildrules//" + _AGG_PKG + ":")
    both = ["leaf", "leaf_src", "lonely", "lonely_src", "mid", "top", "vendored", "vendored_src"]

    # the owner query, then the reverse dependencies within the scope
    out += _real_case(g, "a leaf file selects its owner and every dependent, not the unrelated check", [_DIR + "leaf.txt"], AFFECTED, ["leaf", "leaf_src", "mid", "top"])
    out += _real_case(g, "the other leaf selects only its own chain", [_DIR + "lonely.txt"], AFFECTED, ["lonely", "lonely_src"])

    # a label with a `+` (a crate's version with build metadata, `<crate>-<version>+<build>`) is a seed of the reverse-dependency query
    # like any other: its file selects it, its dependent and the package's scrub_files (which reads every file of the package), and
    # nothing of the other package
    v = select(_RULES, [_DIR + "plus/versioned.txt"], g, _AGG_PKG)
    want = [_PLUS + ":scrub_files", _PLUS + ":versioned+build", _PLUS + ":versioned+build_src"]
    if v.kind != AFFECTED or v.targets != want:
        out.append("a file owned by a target with a + in its name: {} {} (reason: {}), wanted AFFECTED {}".format(v.kind, v.targets, v.reason, want))

    # the build-file queries: a BUCK file and a file deleted from the package select the package; a .bzl, the packages that load it
    out += _real_case(g, "a BUCK file selects its whole package", [_DIR + "BUCK"], AFFECTED, both)
    out += _real_case(g, "a file deleted from the package selects the package", [_DIR + "gone.txt"], AFFECTED, both)
    out += _real_case(g, "a bzl selects the packages that load it", [_DIR + "defs.bzl"], AFFECTED, both)
    out += _real_case(g, "a bzl loaded by another bzl selects the packages that load either, and nothing for the bzl between", [_DIR + "inner.bzl"], AFFECTED, both)

    # a .bzl no BUCK file loads: the targets that own it and their dependents; owned by no target either, it widens
    out += _real_case(g, "a bzl no BUCK file loads selects the targets that own it and their dependents", [_DIR + "vendored.bzl"], AFFECTED, ["vendored", "vendored_src"])
    out += _real_case(g, "a bzl no BUCK file loads and no target owns widens", [_DIR + ".unowned.bzl"], WIDENED)

    # a file no target owns widens (and exists: `exists` reads the root of this script's cell); inert, it is vacuous
    out += _real_case(g, "a file no target owns widens", [_DIR + ".unowned"], WIDENED)
    if not g.exists(_DIR + ".unowned") or g.exists(_DIR + "gone.txt"):
        out.append("exists: reads the fixture's files from the cell root: .unowned {}, gone.txt {}".format(g.exists(_DIR + ".unowned"), g.exists(_DIR + "gone.txt")))
    out += _real_case(g, "a widen row widens", [_DIR + "widen_me"], WIDENED)
    out += _real_case(g, "the aggregate's package widens", [_AGG_PKG + "/BUCK"], WIDENED)
    v = select(struct(widen = [], inert = [_DIR + ".unowned"]), [_DIR + ".unowned"], g, _AGG_PKG)
    if v.kind != VACUOUS:
        out.append("an inert unowned file: kind {}, wanted {}".format(v.kind, VACUOUS))

    # what the aggregate leaves out (the configuration's `excluded`) is never selected: a change to lonely.txt reaches `lonely` and
    # `lonely_src`; with a row naming `lonely` only the source stays
    v = select(_RULES, [_DIR + "lonely.txt"], g, _AGG_PKG)
    kept = without_left_out(ctx, v.targets, [FIXTURE + ":lonely"])
    if FIXTURE + ":lonely" not in v.targets or kept != [t for t in v.targets if t != FIXTURE + ":lonely"] or FIXTURE + ":lonely_src" not in kept:
        out.append("an excluded row naming `lonely` must drop it from the selection and keep `lonely_src`: selected {}, kept {}".format(v.targets, kept))
    if without_left_out(ctx, v.targets, []) != v.targets:
        out.append("no excluded row must leave the selection as it is")
    if without_left_out(ctx, v.targets, [FIXTURE + ":"]) != []:
        out.append("a package pattern in excluded must drop every target of the package")

    # the aggregate's package is left out of the reverse-dependency universe: over the whole fixture but `all` (which depends on the
    # aggregate: aggregate_not_brought_back below holds the fixture with it), a leaf reaches its chain and not the aggregate; with
    # nothing left out (the control) it reaches the aggregate too
    whole = [FIXTURE + "/... - " + FIXTURE + ":all"]
    chain = sorted(["{}:{}".format(FIXTURE, n) for n in ["leaf_src", "leaf", "mid", "top"]])
    left_out = sorted(make_graph(ctx, whole, "buildrules//" + _AGG_PKG + ":").rdeps([FIXTURE + ":leaf_src"]))
    if left_out != chain:
        out.append("the aggregate's package left out of the universe: rdeps {}, wanted {}".format(left_out, chain))
    control = sorted(make_graph(ctx, whole, "buildrules//rules/affected:").rdeps([FIXTURE + ":leaf_src"]))
    if control != sorted(chain + [FIXTURE + "/agg:agg"]):
        out.append("nothing left out of the universe (the control): rdeps {}, wanted the chain and the aggregate".format(control))
    return out + universe_problems(ctx)

def universe_problems(ctx):
    """The answer stays inside the universe patterns: the two cases of rules/affected/README.md, "Tests", one line each that answered
    otherwise."""
    out = []

    # dependency_outside_universe_not_in_answer: a universe of `top` and `leaf_src` alone. `top` reaches `leaf_src` through `mid` and
    # `leaf`, which no pattern of the universe names; Buck2's rdeps answers over the universe's dependency closure, so it holds them
    # too, and the answer must not: a change to leaf.txt selects `leaf_src` and `top` only
    outside = make_graph(ctx, ["{}:{}".format(FIXTURE, n) for n in ["top", "leaf_src"]], "buildrules//" + _AGG_PKG + ":")
    got = sorted(outside.rdeps([FIXTURE + ":leaf_src"]))
    want = sorted([FIXTURE + ":leaf_src", FIXTURE + ":top"])
    if got != want:
        out.append("dependency_outside_universe_not_in_answer: rdeps {}, wanted {}".format(got, want))
    out += _real_case(outside, "dependency_outside_universe_not_in_answer: select", [_DIR + "leaf.txt"], AFFECTED, ["leaf_src", "top"])

    # aggregate_not_brought_back: the whole fixture, `all` with it. `all` depends on the aggregate, whose package is left out of the
    # universe, and the aggregate reaches `leaf_src` through `top`; the answer holds the chain and `all`, and not the aggregate
    whole = make_graph(ctx, [FIXTURE + "/..."], "buildrules//" + _AGG_PKG + ":")
    got = sorted(whole.rdeps([FIXTURE + ":leaf_src"]))
    want = sorted(["{}:{}".format(FIXTURE, n) for n in ["all", "leaf_src", "leaf", "mid", "top"]])
    if got != want:
        out.append("aggregate_not_brought_back: rdeps {}, wanted {}".format(got, want))
    return out
