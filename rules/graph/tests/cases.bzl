"""Fixtures and one helper of the tests of rules/graph/checks.bzl (a BUCK file may not define a function)."""

load("//rules/graph:checks.bzl", "is_library")

# The command of a `graph_index` action as graph.bzl writes it, with every flag.
GOOD_COMMAND = [
    "graph_index",
    "--language",
    "zig",
    "--package",
    "//p:lib",
    "--indexer",
    "buck-out/syntactic",
    "--src",
    "p/a.zig=p/a.zig",
    "--src-tree",
    "vendor=buck-out/vendor",
    "--dep-syms",
    "buck-out/dep.graph/public.syms",
    "--doc-json",
    "p/doc.json",
    "--files-out",
    "buck-out/lib.graph/files",
    "--syms-out",
    "buck-out/lib.graph/public.syms",
    "--key-out",
    "buck-out/lib.graph/graph.key",
]

def without(tokens, flags):
    """`tokens` less each of `flags` and the value after it."""
    out = [tokens[0]]
    i = 1
    for _ in range(len(tokens)):
        if i >= len(tokens):
            break
        if tokens[i] in flags:
            i += 2
        else:
            out.append(tokens[i])
            i += 1
    return out

def check_is_library(label, kind, attrs, want, refuse = fail):
    """Refuses unless `is_library(kind, attrs)` is `want`: what a test of the table of library rules says about a target."""
    got = is_library(kind, attrs)
    if got != want:
        refuse("{}: a target of {} with {} is {}a library, and the table says it is {}".format(label, kind, attrs, "" if got else "not ", "" if want else "not "))
