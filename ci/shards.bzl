"""The shards of a run of the public CI (.github/workflows/ci.yml): the labels ci/pr_targets.bzl selects, split into parts that build and
test in parallel, each on a hosted runner of its own (the `shard` job, one per row below).

A row is (name, directories). A label of the root cell is in the first row that names its package's directory or a directory above it;
the last row names none and holds every other label (another cell's too). The set is first flattened: a `group` (rules/matrix.bzl) is
replaced by its members, as it names them (a sub-target stays one), until none is left, so //ci:all becomes the targets it builds. A
group builds its members' default outputs and nothing of its own, so the shards together build what the set builds.

The rows follow the longest actions of the whole set, as the logs of its runs show them: the evaluator's tests and their coverage
(starlark/), the engine's tests and the runs of Buck2's test data on the engine (engine/, tools/buck2_cases), the graph store's tests and
coverage (graphstore/), the command line's coverage and its builds for each host (cli/), and the rules' examples and tests (rules/). The
command line is built on the graph store and the engine, so the last row (the crates syncs and the docs run it) builds it too. ci/workflow_check.zig
holds the matrix of the `shard` job to these names, in this order; the cases in ci/pr_targets_cases.bzl hold that every label of the set
is in exactly one shard.
"""

SHARDS = [
    ("starlark", ["starlark"]),
    ("engine", ["engine", "tools/buck2_cases"]),
    ("graphstore", ["graphstore"]),
    ("cli", ["cli"]),
    ("rules", ["rules"]),
    ("rest", []),
]

# The cell whose directories the rows name.
ROOT_CELL = "buildrules"

def shard_names(shards = SHARDS):
    return [name for name, _ in shards]

def shards_problems(shards = SHARDS):
    """One line per defect of the rows `shards`; none for rows a run can split a set with: every name non-empty and its own, one row that
    names no directory and is the last (it holds every label no other row names), and every directory a plain path named by one row."""
    problems = []
    seen = {}
    dirs = {}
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
            dirs[d] = name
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
