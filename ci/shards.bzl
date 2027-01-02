"""The shards of a run of the public CI (.github/workflows/ci.yml): the labels ci/pr_targets.bzl selects, split into parts that build and
test in parallel, each on a hosted runner of its own (the `shard` job, one per row below).

A row is (name, directories). A label of the root cell is in the first row that names its package's directory or a directory above it;
the last row names none and holds every other label (another cell's too). The set is first flattened: a `group` (rules/matrix.bzl) is
replaced by its members, as it names them (a sub-target stays one), until none is left, so //ci:all becomes the targets it builds. A
group builds its members' default outputs and nothing of its own, so the shards together build what the set builds.

The rows follow the longest actions of the whole set, as the logs of its runs show them: the evaluator's tests and their coverage
(starlark/), the engine's tests and coverage in six parts (below), the graph store's tests and coverage (graphstore/), the command line's coverage and its builds for each host (cli/), the rules' examples and tests (rules/), and the
tools' tests and coverage (the directories of tools/ that do not run the command line). The command line is built on the graph store and the
engine, and each module's importers wait for its tests, so a row that builds the command line (the last row: the crates syncs and the docs run
it) runs the engine's tests one after another, and its other work delays the start of that chain: the tools have a row of their own so that
the last row starts it early, and the tools' row holds nothing that runs the command line, so it does not run that chain at all. ci/workflow_check.zig
holds the matrix of the `shard` job to these names, in this order; the cases in ci/pr_targets_cases.bzl hold that every label of the set
is in exactly one shard.

The engine's parts. A module's tests run after the tests of every module it imports, and its coverage runs its tests again under kcov
after the same ones (engine/defs.bzl), so a part that holds a module runs the tests, not the coverage, of everything that module imports,
again: a part is as long as the tests below its modules plus their own tests and coverage, on the four cores of a hosted runner. The
modules are split in three runs of the order of engine/modules.bzl (`engine_base`, `engine_analyze`, `engine_job`); aquery, whose tests and
coverage are the longest of a module that nothing imports, is a part alone (`engine_aquery`); `client` imports nearly every module, so it is
a part alone with the farm runner, the one package outside engine/ that imports it (`engine_client`); and the row `engine` holds the rest of
engine/ (its root package, testdata, and graph_use, which no module of engine/ imports) and the runs of Buck2's test data, none of which waits for the
tests of `client`. A label is in the first row that names its directory or one above it, so the modules' rows come before `engine`
(`shards_problems` refuses a row below an earlier row's directory); a module added to engine/ is in `engine` until a row above names it.
"""

SHARDS = [
    ("starlark", ["starlark"]),
    # The engine's parts (see the file comment): the modules' rows, then the rest of engine/ and the runs of Buck2's test data.
    ("engine_analyze", [
        "engine/analyze",
        "engine/anon",
        "engine/check_load",
    ]),
    ("engine_aquery", ["engine/aquery"]),
    ("engine_base", [
        "engine/actions",
        "engine/analysis",
        "engine/attrs",
        "engine/config",
        "engine/dynamic",
        "engine/labels",
        "engine/npm_lock",
        "engine/query_syntax",
        "engine/regex",
        "engine/rule",
        "engine/rules_toml",
        "engine/select",
        "engine/toml",
        "engine/tree",
        "engine/tset",
    ]),
    ("engine_client", ["engine/client", "farmrunner"]),
    ("engine_job", [
        "engine/cquery",
        "engine/events",
        "engine/fetch",
        "engine/job",
        "engine/key",
        "engine/query",
        "engine/runner",
        "engine/sandbox",
        "engine/store",
        "engine/test",
    ]),
    ("engine", ["engine", "tools/buck2_cases"]),
    ("graphstore", ["graphstore"]),
    ("cli", ["cli"]),
    ("rules", ["rules"]),
    # Every directory of tools/ with a package but tools/docs itself, whose test reads the command line of every release target
    # (//cli:release_binaries): a shard that builds the command line runs the engine's tests one after another, and the last row does.
    # (tools/buck2_cases is the engine's.) A directory added to tools/ is in the last row until it is named here.
    ("tools", [
        "tools/bootstrap",
        "tools/buck2_contract",
        "tools/channels",
        "tools/deploy",
        "tools/docs/browser",
        "tools/docs/cli_reference",
        "tools/docs/docblocks",
        "tools/docs/docsite",
        "tools/docs/fixture_gate",
        "tools/docs/protodoc",
        "tools/docs/protomcp",
        "tools/docs/skillbundle",
        "tools/farm_probe",
        "tools/graph_index",
        "tools/guards",
        "tools/harness",
        "tools/held",
        "tools/install",
        "tools/query_checks",
        "tools/release",
        "tools/scrub",
        "tools/stage",
        "tools/testkit",
    ]),
    ("rest", []),
]

# The cell whose directories the rows name.
ROOT_CELL = "buildrules"

def shard_names(shards = SHARDS):
    return [name for name, _ in shards]

def shards_problems(shards = SHARDS):
    """One line per defect of the rows `shards`; none for rows a run can split a set with: every name non-empty and its own, one row that
    names no directory and is the last (it holds every label no other row names), every directory a plain path named by one row, and none
    below a directory of an earlier row (a label is in the first row that names its directory or one above it, so that row would hold none)."""
    problems = []
    seen = {}
    dirs = {}
    order = []
    for i, (name, ds) in enumerate(shards):
        if not name:
            problems.append("row {}: a shard has a name".format(i))
        elif name in seen:
            problems.append("row {}: the shard `{}` is named twice".format(i, name))
        seen[name] = True
        if not ds and i != len(shards) - 1:
            problems.append("row {}: the shard `{}` names no directory and is not the last row (it would hold every label after it)".format(i, name))
        for d in ds:
            if not d or d.startswith("/") or d.endswith("/") or "//" in d or ":" in d:
                problems.append("row {}: the directory {!r} of the shard `{}` is not a plain path of the root cell".format(i, d, name))
            elif d in dirs:
                problems.append("row {}: the directory `{}` is in the shards `{}` and `{}`".format(i, d, dirs[d], name))
            else:
                for above in order:
                    if d.startswith(above + "/"):
                        problems.append("row {}: the directory `{}` of the shard `{}` is below `{}` of the earlier shard `{}`: its labels are that shard's".format(i, d, name, above, dirs[above]))
                        break
            dirs[d] = name
        order += [d for d in ds if d not in order]
    if not shards or shards[-1][1]:
        problems.append("the last row names no directory: it holds every label no other row names")
    return problems

def shard_of(label, shards = SHARDS, cell = ROOT_CELL):
    """The name of the shard of `label` (`cell//package:name`, a sub-target included)."""
    c, sep, rest = label.partition("//")
    package = rest.split(":", 1)[0] if sep else ""
    for name, ds in shards:
        if not ds:
            return name
        if c != cell or not sep:
            continue
        for d in ds:
            if package == d or package.startswith(d + "/"):
                return name
    return None

def flatten(labels, members):
    """`labels` with every group replaced by its members until none is left, sorted and unique. `members` maps the label of each group to
    its members as it names them; a label not in it is not a group and stays as it is."""
    out = {}
    done = {}
    todo = list(labels)

    # A group never holds itself (Buck2 refuses a cycle), and each is expanded once: the bound is never reached by a real graph.
    for _ in range(1000000):
        if not todo:
            break
        label = todo.pop()
        if label in members:
            if label not in done:
                done[label] = True
                todo.extend(members[label])
        else:
            out[label] = True
    return sorted(out.keys())

def shard_labels(labels, shard, members, shards = SHARDS):
    """struct(labels, refusal): the labels of `labels`, flattened (`flatten`), that are in the shard named `shard`, sorted; `refusal` is ""
    or the message a run fails with, for a shard no row names."""
    names = shard_names(shards)
    if shard not in names:
        return struct(labels = [], refusal = "ci/pr_targets: --shard is one of {}, not `{}`".format(", ".join(names), shard))
    return struct(labels = [l for l in flatten(labels, members) if shard_of(l, shards) == shard], refusal = "")

# The test of the docs consumer fixture (tests/docs_consumer), a cell with a target platform of its own, and what it reaches of the root cell that
# the release builds: the command line of every release target with the docs tools beside it, and docblocks for linux-x86_64.
DOCS_CONSUMER_TEST = "docs_consumer//:consumer_fixture_pins_docblocks_and_builds_docs_check"
DOCS_CONSUMER_STAND_INS = ["buildrules//cli:release_binaries", "buildrules//tools/docs/docblocks:docblocks_linux_x86_64"]

# The platform the root cell's targets are configured in (.buckconfig, target_platform_detector_spec), and the directories of the root cell whose
# targets the command line waits for: the engine's modules, the graph store and the command line's own, each with tests that take minutes.
ROOT_PLATFORM = "buildrules//platforms:linux_x86_64"
ONE_CONFIGURATION_DIRS = ["cli", "engine", "graphstore"]

def configuration_problems(configured, stand_ins = DOCS_CONSUMER_STAND_INS, dirs = ONE_CONFIGURATION_DIRS, platform = ROOT_PLATFORM, cell = ROOT_CELL):
    """One line per defect of `configured`, the (label, platform) of each configured target of a closure: a stand-in of `stand_ins` it does not
    reach, and a stand-in or a target of the root cell under one of `dirs` configured in a platform other than `platform`. Such a target is built a
    second time, beside the one the root cell builds, with every test its modules wait for: the docs consumer reaches the command line and the docs
    tools as the release builds them (tests/docs_consumer/released.bzl), so its own platform configures none of them."""
    problems = []
    reached = {}
    for label, configured_in in configured:
        reached[label] = True
        if configured_in == platform:
            continue
        c, sep, rest = label.partition("//")
        package = rest.split(":", 1)[0] if sep else ""
        held = label in stand_ins or (c == cell and [d for d in dirs if package == d or package.startswith(d + "/")])
        if held:
            problems.append("{} is configured in {}, not {}: it is built again, with the tests its modules wait for".format(label, configured_in, platform))
    for s in stand_ins:
        if s not in reached:
            problems.append("{} is not in the closure".format(s))
    return problems
