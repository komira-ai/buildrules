"""The BXL fallback of the `[graph]` sub-target (rules/graph/README.md, "The BXL fallback"): the `graph.key` and `public.syms` of libraries made from the
configured build graph, without the rules, by the same `graph_index` driver and default indexer. `fallback.bxl` is its command; ci/graph.bzl holds its outputs equal to
the sub-target's for libraries of each rule it reads.

It reads the graph, not the rules: a source is any file in the repository a target names that has the language's extension (a generated source is not one: the
configured graph names only files of the repository), the documentation JSON is the file the `graph_doc_json` attribute names, a dependency of a rule that hands on
another target's `[graph]` (`FALLBACK_FORWARDING`) is read as that target, and a library of a rule it does not know is no input.
"""

# The rules it can read a library of, each with the indexer's language and the extensions of its sources.
FALLBACK_RULES = {
    "_rust_library": ("rust", [".rs"]),
    "native_archive": ("c", [".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".hxx"]),
    "zig_module": ("zig", [".zig"]),
}

# The rules that hand on the `[graph]` of another target, each with the attribute that names it: a dependency of such a rule is read as that target.
FALLBACK_FORWARDING = {
    "native_library_rule": "archive",
}

# The driver and the indexer the fallback runs: the exec deps of `ctx.bxl_actions`.
FALLBACK_TOOLS = ["buildrules//tools/graph_index:graph_index", "buildrules//tools/graph_index:syntactic"]

def _rule(node):
    return node.rule_type.split(":")[-1]

def _forwarded(ctx, node):
    """The target whose `[graph]` a forwarding target hands on: the one its attribute (`FALLBACK_FORWARDING`) names, among its direct dependencies."""
    attr = FALLBACK_FORWARDING[_rule(node)]
    want = str(getattr(node.attrs_eager(), attr).value().raw_target())
    for dep in ctx.cquery().deps(node, 1):
        if str(dep.label.raw_target()) == want:
            return dep
    fail("{}: the target its `{}` names, {}, is not among its dependencies".format(node.label.raw_target(), attr, want))

def _source_name(node, artifact):
    """The repository path of a source, as the sub-target names it."""
    package = node.label.raw_target().package
    path = artifact.short_path
    if package and not path.startswith(package + "/"):
        return package + "/" + path
    return path

def _index(ctx, actions, tools, node, done):
    """Declare the `graph_index` action of `node`, after the ones of its library dependencies; its `(public.syms, graph.key)` artifacts."""
    label = str(node.label.raw_target())
    if label in done:
        return done[label]
    language, extensions = FALLBACK_RULES[_rule(node)]
    dep_syms = []
    for dep in ctx.cquery().deps(node, 1):
        if dep.label == node.label:
            continue
        if _rule(dep) in FALLBACK_FORWARDING:
            dep = _forwarded(ctx, dep)
        if _rule(dep) in FALLBACK_RULES:
            dep_syms.append(_index(ctx, actions, tools, dep, done)[0])
    named = {}
    for artifact in node.sources():
        if any([artifact.short_path.endswith(e) for e in extensions]):
            named[_source_name(node, artifact)] = artifact
    name = label.replace("//", "/").replace(":", "/")
    files = actions.declare_output("fallback/" + name + "/files", dir = True)
    syms = actions.declare_output("fallback/" + name + "/public.syms")
    key = actions.declare_output("fallback/" + name + "/graph.key")
    cmd = cmd_args(tools[0], "--language", language, "--package", label, "--indexer", tools[1])
    for n in sorted(named.keys()):
        cmd.add("--src", cmd_args(n, named[n], delimiter = "="))
    for s in dep_syms:
        cmd.add("--dep-syms", s)
    doc = getattr(node.attrs_eager(), "graph_doc_json", None)
    if doc != None and doc.value() != None:
        cmd.add("--doc-json", doc.value())
    cmd.add("--files-out", files.as_output(), "--syms-out", syms.as_output(), "--key-out", key.as_output())
    actions.run(cmd, category = "graph_index_fallback", identifier = name)
    done[label] = (syms, key)
    return done[label]

def fallback_tools(bxl_actions):
    """(the driver's RunInfo, the indexer's executable) from a `ctx.bxl_actions(exec_deps = FALLBACK_TOOLS)`."""
    deps = {str(label.raw_target()): dep for label, dep in bxl_actions.exec_deps.items()}
    return (deps[FALLBACK_TOOLS[0]][RunInfo], deps[FALLBACK_TOOLS[1]][DefaultInfo].default_outputs[0])

def fallback_index(ctx, actions, tools, targets):
    """The `(configured label, public.syms, graph.key)` of each configured target of `targets` (target patterns), after the actions of its library dependencies are
    declared in `actions`, each library's once. A target of a rule it cannot read fails, naming the rule."""
    done = {}
    out = []
    for target in targets:
        for node in ctx.cquery().eval(target):
            if _rule(node) not in FALLBACK_RULES:
                fail("{}: a target of the rule {}, which the fallback cannot read a library of (it reads {})".format(target, _rule(node), sorted(FALLBACK_RULES.keys())))
            syms, key = _index(ctx, actions, tools, node, done)
            out.append((node.label, syms, key))
    return out
