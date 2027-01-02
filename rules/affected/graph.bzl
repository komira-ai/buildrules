"""The graph of the check set, asked of Buck2 from a BXL script.

`make_graph` is the facade `select` (select.bzl) selects over: owners, packages, the loaders of a `.bzl` and reverse dependencies, all
unconfigured (uquery). `without_left_out` drops the targets the configuration's `excluded` rows name. Both take the `ctx` of the
consumer's BXL script: paths are relative to `ctx.cell_root()`, the root of the cell that script lives in.

The checks of a repository's documentation (`docs_site`, rules/docs/defs.bzl) are in the universe of the reverse-dependency query whenever
a seed is one of them, even when the consumer's scope leaves their package out: a change to a page seeds the checks that read it, and the
answer holds them and the target of their site that groups them (`<name>_check`), so a block of that page that fails turns the check red.
"""

load("@buildrules//rules/docs:site_label.bzl", "DOCS_SITE_LABEL")

def _label(node):
    return str(node.label)

def _is_buck_file(f):
    return str(f).split("/")[-1] == "BUCK"

def make_graph(ctx, scope, excluded):
    """The facade over the real graph. `scope` is a list of target patterns,
    `excluded` a pattern removed from the universe the reverse-dependency
    query answers over (the aggregate's package)."""
    uq = ctx.uquery()
    cell = ctx.cell_root()
    scope_expr = " + ".join(["(" + s + ")" for s in scope])
    state = {}

    def exists(path):
        return ctx.fs.exists(cell + "/" + path)

    def owners(path):
        return [_label(t) for t in uq.owner(path)]

    def package_targets(d):
        return [_label(t) for t in uq.targets_in_buildfile(d + "/BUCK" if d else "BUCK")]

    def including(bzl):
        if "buildfiles" not in state:
            state["buildfiles"] = uq.buildfile(uq.eval(scope_expr))
        loaders = [str(f) for f in uq.rbuildfiles(state["buildfiles"], bzl) if _is_buck_file(f)]
        if not loaders:
            return []
        return [_label(t) for t in uq.targets_in_buildfile(loaders)]

    def docs_sites(seeds):
        """The packages (`cell//package:`) of the seeds that are docs_site checks, sorted. Each seed is quoted in the query, as a label may
        hold a character the query language reads as an operator (a `+` in `<crate>-<version>+<build>`)."""
        marked = uq.eval("attrfilter(labels, {}, set({}))".format(DOCS_SITE_LABEL, " ".join(['"{}"'.format(s) for s in seeds])))
        return sorted({"{}//{}:".format(t.label.cell, t.label.package): True for t in marked}.keys())

    def rdeps(seeds):
        sites = docs_sites(seeds) if seeds else []
        key = "universe " + " ".join(sites)
        if key not in state:
            docs = ["attrfilter(labels, {}, {})".format(DOCS_SITE_LABEL, p) for p in sites]
            universe = uq.eval("(({})) - {}".format(" + ".join([scope_expr] + docs), excluded))
            state[key] = struct(targets = universe, labels = {_label(t): True for t in universe})

        # Buck2 answers rdeps over the universe's dependency closure, which holds the dependencies of the universe that its patterns do
        # not name (the aggregate's package among them, when a target of the universe depends on it): only the universe's own targets
        # are answered.
        u = state[key]
        return [label for label in [_label(t) for t in uq.rdeps(u.targets, seeds)] if label in u.labels]

    return struct(exists = exists, owners = owners, package_targets = package_targets, including = including, rdeps = rdeps)

def without_left_out(ctx, targets, left_out):
    """`targets` (labels) without those the patterns of `left_out` match: the
    selector leaves out what the aggregate leaves out (the `excluded` rows of
    the configuration), so a change to a file an excluded target owns never
    selects it."""
    if not left_out or not targets:
        return list(targets)
    gone = {str(t.label): True for t in ctx.uquery().eval(" + ".join(["(" + p + ")" for p in left_out]))}
    return [t for t in targets if t not in gone]
