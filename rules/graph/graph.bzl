"""The `[graph]` sub-target every library rule has (rules/graph/README.md).

A library target `//p:lib` has a sub-target `//p:lib[graph]`: what the knowledge graph needs to know about its sources, made by one action of the `graph_index`
driver (tools/graph_index). The driver runs an indexer over the library's sources and writes three outputs, all below `<name>.graph/`:

    files/       one `<source name>.kgfi` per indexed source
    public.syms  the symbols the library makes public, one per line, sorted
    graph.key    the digests the outputs follow: the indexer, the sources, the `public.syms` of the direct dependencies and the documentation JSON

A library's action reads the `public.syms` of its direct dependencies and nothing else of them, so a change in a dependency that leaves its public symbols the same
leaves the key of every dependent the same. The language rules call `graph_sub_targets` from their implementation and put what it returns in the `sub_targets` of their
`DefaultInfo`, and add `GRAPH_ATTRS` to their attributes.
"""

# The attributes of a rule that has a `[graph]`.
GRAPH_ATTRS = {
    # The documentation JSON of the library (an input the key follows), when it has one.
    "graph_doc_json": attrs.option(attrs.source(), default = None),
    # The indexer, instead of the default one (`_graph_syntactic`).
    "graph_indexer": attrs.option(attrs.exec_dep(providers = [RunInfo]), default = None),
    "_graph_index": attrs.exec_dep(default = "buildrules//tools/graph_index:graph_index_for_host", providers = [RunInfo]),
    "_graph_syntactic": attrs.exec_dep(default = "buildrules//tools/graph_index:syntactic_for_host", providers = [RunInfo]),
}

def dep_public_syms(dep):
    """The `public.syms` artifact of the `[graph]` of the dependency `dep`, or None when it has no `[graph]`."""
    subs = dep[DefaultInfo].sub_targets
    if "graph" not in subs:
        return None
    return subs["graph"][DefaultInfo].sub_targets["public.syms"][DefaultInfo].default_outputs[0]

def _source_name(ctx, artifact):
    """The repository path of a source: its package's directory and its path in it. A generated file is named by its own path."""
    if artifact.is_source and ctx.label.package:
        return ctx.label.package + "/" + artifact.short_path
    return artifact.short_path

def graph_sub_targets(ctx, language, srcs, deps, src_trees = []):
    """The `sub_targets` entry of `DefaultInfo` for the library `ctx`: `{"graph": [...]}`, made by one `graph_index` action.

    `language` is the indexer's language (`zig`, `rust`, `mojo` or `c`). `srcs` are the source artifacts, each named by its repository path (a name given twice, as one
    file reached by two attributes, is indexed once; two different files with one name are refused). `deps` are the dependencies (targets) whose `public.syms` the key follows: one without a `[graph]` is left out.
    `src_trees` are `(name, directory)` pairs: every file of the language below the directory is a source named `<name>/<path>`.
    """
    named = {}
    for s in srcs:
        n = _source_name(ctx, s)
        if n in named and named[n] != s:
            fail("{}: two sources of the library are both named {}: {} and {}; the graph names a source by its repository path, so each must have its own".format(ctx.label.raw_target(), n, named[n], s))
        named[n] = s
    indexer = ctx.attrs._graph_syntactic if ctx.attrs.graph_indexer == None else ctx.attrs.graph_indexer
    name = ctx.label.name
    files = ctx.actions.declare_output(name + ".graph/files", dir = True)
    syms = ctx.actions.declare_output(name + ".graph/public.syms")
    key = ctx.actions.declare_output(name + ".graph/graph.key")
    cmd = cmd_args(
        ctx.attrs._graph_index[RunInfo],
        "--language",
        language,
        "--package",
        str(ctx.label.raw_target()),
        "--indexer",
        indexer[DefaultInfo].default_outputs[0],
    )
    for n in sorted(named.keys()):
        cmd.add("--src", cmd_args(n, named[n], delimiter = "="))
    for n, d in src_trees:
        cmd.add("--src-tree", cmd_args(n, d, delimiter = "="))
    for dep in deps:
        s = dep_public_syms(dep)
        if s != None:
            cmd.add("--dep-syms", s)
    if ctx.attrs.graph_doc_json:
        cmd.add("--doc-json", ctx.attrs.graph_doc_json)
    cmd.add("--files-out", files.as_output(), "--syms-out", syms.as_output(), "--key-out", key.as_output())
    ctx.actions.run(cmd, category = "graph_index", identifier = name)
    return {"graph": [DefaultInfo(
        default_output = files,
        other_outputs = [syms, key],
        sub_targets = {
            "key": [DefaultInfo(default_output = key)],
            "public.syms": [DefaultInfo(default_output = syms)],
        },
    )]}
