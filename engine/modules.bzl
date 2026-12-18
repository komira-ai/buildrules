# The modules of the build engine (engine/README.md), in dependency order: a module imports only the modules before it, and `client` imports
# them all. One module is one package, engine/<module>/BUCK, which calls `engine_module()` (engine/defs.bzl). //ci:docs_check holds the list in
# engine/README.md to this one, line for line and in this order, and each name to a package of the tree.
ENGINE_MODULES = [
    "toml",
    "regex",
    "rules_toml",
    "labels",
    "tree",
    "attrs",
    "npm_lock",
    "rule",
    "select",
    "config",
    "analysis",
    "actions",
    "tset",
    "dynamic",
    "analyze",
    "key",
    "store",
    "job",
    "sandbox",
    "fetch",
    "test",
    "query",
    "graph_use",
    "client",
]
