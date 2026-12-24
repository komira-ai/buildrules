"""The rows of FAULTY (ci/negative.bzl) that build the command line of this commit, and the parts of the completeness check they make.

`//cli:buildrules` waits for the tests of every engine module and of its own sources, each module's after those of the modules it imports (an
importer of a module waits for the module's tests): built cold on a hosted runner, that chain of tests is most of two hours. The rows whose
faulty target or control is built with it (the repository's own site, //:docs and //:docs_blocks_README, and the docs_site fixture whose block
runs `buildrules check` with a misspelt flag) are the part `cli` of `buck2 bxl //ci:completeness.bxl:check`; every other part of the check is
the part `without_cli`. The public CI (.github/workflows/ci.yml) runs each in a job of its own, `cli_checks` and `completeness`, so the
checks that do not run the command line do not wait for it; `cli_checks` also builds it for the side-by-side check of tools/query_checks.

`--part all`, the default, checks both. A row is put in its part by a query (`rdeps` of CLI over the rows' targets), never by a list, so a row
that comes to build the command line moves to the part `cli` by itself; `part_cases_problems` holds `rows_of_part` to a table.
"""

# The command line of this commit, which the rows of the part `cli` build.
CLI = "//cli:buildrules"

# The values of `--part`.
PARTS = ["all", "without_cli", "cli"]

def bare(label):
    """`label` without its sub-target (`//p:t[graph]` is `//p:t`): a query names targets, not sub-targets."""
    return label.split("[", 1)[0]

def rows_of_part(rows, slow, part):
    """The rows of `rows` (each a faulty target, its control or None, and a reason) that `part` checks, in their order: every row for `all`;
    for `cli`, each whose faulty target or control, less its sub-target, is a key of `slow`; for `without_cli`, every other row."""
    if part not in PARTS:
        fail("--part {} is none of {}".format(part, PARTS))
    if part == "all":
        return rows
    return [r for r in rows if (bare(r[0]) in slow or (r[1] != None and bare(r[1]) in slow)) == (part == "cli")]

def slow_labels(ctx, rows):
    """The targets of `rows` (as the rows write them, less a sub-target) whose dependency closure holds CLI, as the keys of a dict."""
    q = ctx.uquery()
    labels = {}
    for r in rows:
        for label in [r[0], r[1]]:
            if label:
                labels[bare(label)] = True
    names = sorted(labels.keys())
    reach = {str(t.label): True for t in q.eval("rdeps(set({}), {})".format(" ".join(names), CLI))}
    return {name: True for name in names if any([str(t.label) in reach for t in q.eval(name)])}

# The table `part_cases_problems` holds `rows_of_part` to: a row of neither part's targets, one whose control is slow, one whose faulty target is
# slow and that has no control, one whose faulty target is slow through its sub-target, and one with no control and nothing slow.
_ROWS = [
    ("//a:red", "//a:green", "neither"),
    ("//b:red", "//b:site", "the control"),
    ("//c:red_blocks", None, "the faulty target, no control"),
    ("//d:red[graph]", "//d:green", "the faulty target, through its sub-target"),
    ("//e:red", None, "neither, no control"),
]
_SLOW = {"//b:site": True, "//c:red_blocks": True, "//d:red": True}

def part_cases_problems():
    """The cases of `rows_of_part` over _ROWS: one line per case that answered otherwise."""
    cases = [
        ("every row in the part all", _ROWS, _SLOW, "all", _ROWS),
        ("the rows that build a slow target, by the faulty target or the control, in the part cli", _ROWS, _SLOW, "cli", [_ROWS[1], _ROWS[2], _ROWS[3]]),
        ("every other row in the part without_cli", _ROWS, _SLOW, "without_cli", [_ROWS[0], _ROWS[4]]),
        ("no slow target: the part cli is empty", _ROWS, {}, "cli", []),
        ("no slow target: every row in the part without_cli", _ROWS, {}, "without_cli", _ROWS),
        ("a control that is only named like a slow target is not slow", [("//x:red", "//b:site_of_another", "r")], _SLOW, "cli", []),
    ]
    problems = []
    for name, rows, slow, part, want in cases:
        got = rows_of_part(rows, slow, part)
        if got != want:
            problems.append("{}: rows_of_part gave {}, wanted {}".format(name, got, want))
    return problems
