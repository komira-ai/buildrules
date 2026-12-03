"""The `[graph]` sub-target of the library rules (rules/graph/README.md), held against the real build graph: `graph_problems`, run by ci/completeness.bxl (so by the first step of the
public CI).

Three things are held, each by reading what the build graph says and building nothing:

  1. every target of a library rule (`LIBRARY_KINDS`, rules/graph/checks.bzl) in the closure of //ci:all and //ci:mojo has a `graph` sub-target in each
     configuration that analyses, and analyses in at least one (a Mojo library configured for a platform without an executor refuses in analysis by design);
  2. the action of each is one `graph_index` action whose command is only known flags, each with its value (`check_graph_command`); a rule that hands on the graph of another target
     (`FORWARDING`) has none of its own;
  3. each kind of library rule has one real example (`GRAPH_RULE_EXAMPLES`) with the sub-target, so a rule added to `LIBRARY_KINDS` without a library to show for it is red.

And one thing by building: the BXL fallback (rules/graph/fallback.bzl, the code of `fallback.bxl:index`) gives the libraries of `FALLBACK_EXAMPLES` the same `public.syms`
and `graph.key` bytes as their sub-target (`fallback_same`: one `check same` action per file, which the command builds and which fails on the first byte that differs).

A target the query cannot analyse is a problem that names it: it is never left out of the check.
"""

load("@buildrules//rules/graph:checks.bzl", "LIBRARY_KINDS", "check_graph_command", "check_library_graph", "is_library")
load("@buildrules//rules/graph:fallback.bzl", "FALLBACK_TOOLS", "fallback_index", "fallback_tools")

GRAPH_CATEGORY = "graph_index"

# The closure the libraries are read from: what the public runner builds and the Mojo packages (which it cannot build, but whose rules are analysed all the same).
SCOPE = "deps(//ci:all) + deps(//ci:mojo)"

# The rules whose `[graph]` is the one of another target: they run no `graph_index` action of their own.
FORWARDING = ["mojo_gated_lib_rule", "native_library_rule"]

# One real library of each rule of `LIBRARY_KINDS`: (the rule, a target of it). Its `[graph]` is read in the build graph (and, for the kinds the build reads, by
# //ci/graph:graph_subtarget_each_rule). A cargo unit is named by its content id, which `buildrules sync` writes.
GRAPH_RULE_EXAMPLES = [
    ("c_shared", "//examples/mojo/shared_native:engine"),
    ("_cargo_unit", "crates//crates/linked:linked-0.1.0_c0433ab04e"),
    ("_rust_library", "//examples/hello:hello_lib"),
    ("mojo_gated_lib_rule", "//examples/mojo/reexport:lib"),
    ("mojo_prebuilt_rule", "//examples/mojo/versions/reg:prebuilt_nsshim"),
    ("mojo_unit_rule", "//examples/mojo/reexport:lib_ungated"),
    ("native_archive", "//examples/mojo/copy_of_cshim:native_shim"),
    ("native_library_rule", "//examples/native/deps:top"),
    ("zig_module", "//graphstore:graph"),
]

def _cmd_tokens(action):
    """The words of an action's command, quotes taken off: `[a, "b", c]` is `["a", "b", "c"]`. An action that runs no command has none."""
    if not hasattr(action.attrs, "cmd"):
        return []
    return [w.strip("\"") for w in str(action.attrs.cmd).lstrip("[").rstrip("]").split(", ")]

def _kind(node):
    """The entry of `LIBRARY_KINDS` for the rule of a configured target: the last part of its rule type (`buildrules//rules/zig:zig.bzl:zig_module` is `zig_module`)."""
    return node.rule_type.split(":")[-1]

def _name(node):
    """The label of a configured target without its configuration."""
    return str(node.label).split(" ")[0]

def _attrs_the_kind_reads(node, kind):
    """The attributes of `node` that `LIBRARY_KINDS` says tell a library of this rule from another target of it."""
    want = LIBRARY_KINDS[kind]
    eager = node.attrs_eager()
    return {a: getattr(eager, a).value() if hasattr(eager, a) else None for a in want.get("attrs", {}).keys() + want.get("unset", [])}

def _graph_actions(ctx, node):
    return [a for a in ctx.aquery().all_actions([node]) if str(a.attrs.category) == GRAPH_CATEGORY]

def _sub_target_names(ctx, node):
    """(the names of the sub-targets of the node's DefaultInfo, None) or (None, why the node does not analyse)."""
    got = ctx.lazy.analysis(node).catch().resolve()
    if not got.is_ok():
        return None, str(got.unwrap_err())
    return sorted(got.unwrap().providers()[DefaultInfo].sub_targets.keys()), None

def _check_library(ctx, node, problems):
    """The library `node`: it has `[graph]` and runs one `graph_index` action with a command of known flags only (none when it hands on another's). Returns why the node
    does not analyse, or None when it does (and was checked)."""
    label = _name(node)
    kind = _kind(node)
    refuse = lambda why: problems.append(why)
    names, why = _sub_target_names(ctx, node)
    if names == None:
        return why
    check_library_graph(label, kind, names, refuse)
    actions = _graph_actions(ctx, node)
    want = 0 if kind in FORWARDING else 1
    if len(actions) != want:
        problems.append("{}: the {} library has {} `{}` actions, not {}".format(label, kind, len(actions), GRAPH_CATEGORY, want))
        return
    for action in actions:
        check_graph_command(label, _cmd_tokens(action), refuse)
    return None

def _check_configurations(ctx, nodes, problems):
    """The configurations of one library: each that analyses is checked. A configuration may not analyse by design (a Mojo library configured for a platform this
    machine has no executor for refuses in analysis); the library is a problem only when none of its configurations analyses, as its rule is the same in each."""
    failures = []
    for node in nodes:
        why = _check_library(ctx, node, problems)
        if why != None:
            failures.append(why)
    if len(failures) == len(nodes):
        problems.append("{}: the {} library does not analyse in any configuration, so its [graph] cannot be read: {}".format(_name(nodes[0]), _kind(nodes[0]), failures[0]))

def graph_problems(ctx):
    """Every way a library rule has no `[graph]`, or makes it by a command that does not name its inputs, or has no example: a list of strings, empty when all hold."""
    problems = []
    kinds = LIBRARY_KINDS.keys()
    found = {}
    by_label = {}
    pattern = "kind('^({})$', {})".format("|".join(kinds), SCOPE)
    for node in ctx.cquery().eval(pattern):
        kind = _kind(node)
        if kind not in LIBRARY_KINDS or not is_library(kind, _attrs_the_kind_reads(node, kind)):
            continue
        found[kind] = found.get(kind, 0) + 1
        by_label.setdefault(_name(node), []).append(node)
    for label in sorted(by_label.keys()):
        _check_configurations(ctx, by_label[label], problems)
    for kind in kinds:
        if kind not in found:
            problems.append("no target of the library rule {} is in the closure of //ci:all and //ci:mojo: a rule of LIBRARY_KINDS with no library cannot be held to have a [graph]".format(kind))

    examples = {}
    for named, label in GRAPH_RULE_EXAMPLES:
        kind = named
        examples[kind] = label
        nodes = ctx.cquery().eval(label)
        if len(nodes) != 1:
            problems.append("{}: the example of {} is not one target in the build graph ({} found)".format(label, kind, len(nodes)))
            continue
        node = nodes[0]
        if _kind(node) != kind:
            problems.append("{}: the example of {} is a target of the rule {}".format(label, kind, _kind(node)))
            continue
        _check_configurations(ctx, [node], problems)
    for kind in kinds:
        if kind not in examples:
            problems.append("GRAPH_RULE_EXAMPLES (ci/graph.bzl) has no example of the library rule {}: name a real target of it".format(kind))

    # An example is also a library of the closure, so a defect of it is found twice.
    return sorted({p: True for p in problems}.keys())

# The libraries the BXL fallback is held to agree with the sub-target on: one of each rule it reads, one over a forwarding dependency (top_archive needs the
# archive of the native_library `mid`), and the two of ci/graph/doc that name a documentation JSON and none.
FALLBACK_EXAMPLES = [
    "//ci/graph/doc:lib_a",
    "//ci/graph/doc:lib_none",
    "//examples/hello:hello_lib",
    "//examples/native/deps:top_archive",
    "//graphstore:table",
]

_CHECK = "buildrules//rules/check:check"

def fallback_same(ctx):
    """(problems, artifacts): the `check same` of the fallback's `public.syms` and `graph.key` of each of `FALLBACK_EXAMPLES` against its sub-target's, for the
    command to build (`ctx.output.ensure`); a problem when an example is not one library."""
    bxl_actions = ctx.bxl_actions(exec_deps = FALLBACK_TOOLS + [_CHECK])
    actions = bxl_actions.actions
    check = {str(label.raw_target()): dep for label, dep in bxl_actions.exec_deps.items()}[_CHECK][RunInfo]
    problems = []
    same = []
    got = fallback_index(ctx, actions, fallback_tools(bxl_actions), FALLBACK_EXAMPLES)
    if len(got) != len(FALLBACK_EXAMPLES):
        return ["the fallback examples {} are {} configured targets, not one each".format(FALLBACK_EXAMPLES, len(got))], []
    for label, syms, key in got:
        graph = ctx.analysis(label).providers()[DefaultInfo].sub_targets["graph"][DefaultInfo].sub_targets
        name = str(label.raw_target()).replace("//", "/").replace(":", "/")
        for sub, mine in [("public.syms", syms), ("key", key)]:
            theirs = graph[sub][DefaultInfo].default_outputs[0]
            out = actions.declare_output("same/" + name + "/" + sub)
            actions.run(
                cmd_args(check, "same", "--note", "the fallback's {} of {} and its [graph][{}]".format(sub, label.raw_target(), sub), "--out", out.as_output(), mine, theirs),
                category = "graph_fallback_same",
                identifier = name + "/" + sub,
            )
            same.append(out)
    return problems, same
