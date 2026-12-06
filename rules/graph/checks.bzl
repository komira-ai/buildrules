"""What holds of the `[graph]` sub-targets (rules/graph/README.md), as plain functions that take the way to refuse (`refuse = fail`), so a test can record the refusal
(rules/rust/refusal.bzl) and the CI check (ci/graph.bzl) can pass what it read from the build graph.

`LIBRARY_KINDS` says which rules make libraries, and how a target of such a rule is told to be one; `check_library_graph` is the rule that a library has a `[graph]`;
`check_graph_command` is the rule that every word of the command of the `graph_index` action is a known flag or the value of one. It reads the words of the command;
an input added beside them (a hidden input of `cmd_args`) is not a word, and the driver's own check of what the indexer read is what holds the indexer to its declared inputs.
"""

# The rules that make a library, by the name of the rule (the last part of a target's rule type, without the file: `zig_module`), each with what a target of it must be
# to be a library: `attrs` maps an attribute to the values it may have, `unset` lists the attributes that must be empty or None. A rule without either is a library
# whatever its attributes. The same rules, each with `[graph]`:
#   zig_module               a Zig module
#   _rust_library            `rust_library`
#   _cargo_unit              a cargo unit in mode build that is an `rlib` or a `proc-macro` and not the compile of a build script
#   mojo_unit_rule           the compiled Mojo library (`:lib_ungated`); a unit of another kind is a test or a binary
#   mojo_gated_lib_rule      the Mojo library behind its tests (`:lib`), which hands on the `[graph]` of `:lib_ungated`
#   mojo_prebuilt_rule       a registry Mojo package (no sources)
#   native_archive           a native static library (C and C++)
#   native_library_rule      `native_library`, which hands on the `[graph]` of its archive
#   c_shared                 a C shared library
LIBRARY_KINDS = {
    "_cargo_unit": {"attrs": {"crate_type": ["rlib", "proc-macro"], "mode": ["build"]}, "unset": ["build_script_name"]},
    "_rust_library": {},
    "c_shared": {},
    "mojo_gated_lib_rule": {},
    "mojo_prebuilt_rule": {},
    "mojo_unit_rule": {"attrs": {"kind": ["lib"]}},
    "native_archive": {},
    "native_library_rule": {},
    "zig_module": {},
}

# The flags of the `graph_index` command, which each take one value, and the ones every command has.
GRAPH_FLAGS = ["--dep-syms", "--doc-json", "--files-out", "--indexer", "--key-out", "--language", "--package", "--src", "--src-tree", "--syms-out"]
GRAPH_REQUIRED_FLAGS = ["--files-out", "--indexer", "--key-out", "--language", "--package", "--syms-out"]

def is_library(kind, attrs):
    """Whether a target of the rule `kind` whose attributes are `attrs` (a dict of the values the target has) is a library: its rule is in `LIBRARY_KINDS` and it has what that
    entry asks of the attributes."""
    want = LIBRARY_KINDS.get(kind)
    if want == None:
        return False
    for attr, values in want.get("attrs", {}).items():
        if attrs.get(attr) not in values:
            return False
    for attr in want.get("unset", []):
        if attrs.get(attr):
            return False
    return True

def check_library_graph(label, kind, sub_target_names, refuse = fail):
    """A library (of the rule `kind`) has a `graph` sub-target among `sub_target_names`."""
    if "graph" not in sub_target_names:
        refuse("{}: the {} library has no [graph] sub-target; its sub-targets are {}: a library rule puts graph_sub_targets (rules/graph/graph.bzl) in its DefaultInfo".format(label, kind, sorted(sub_target_names)))

def check_graph_command(label, tokens, refuse = fail):
    """The command of a `graph_index` action (`tokens`: its words, the tool first) is the tool, then flags each followed by its one value: a flag of `GRAPH_FLAGS`, never a
    value without a flag, and every flag of `GRAPH_REQUIRED_FLAGS`. An input the action reads that no flag names is then not in the command."""
    if not tokens:
        refuse("{}: the graph_index action has an empty command".format(label))
        return
    seen = {}
    i = 1
    for _ in range(len(tokens)):
        if i >= len(tokens):
            break
        token = tokens[i]
        if not token.startswith("--"):
            refuse("{}: the graph_index command has the value {} that no flag names: every input is named by a flag ({})".format(label, token, ", ".join(GRAPH_FLAGS)))
            i += 1
            continue
        if token not in GRAPH_FLAGS:
            refuse("{}: the graph_index command has the flag {}, which is not one of {}".format(label, token, ", ".join(GRAPH_FLAGS)))
        else:
            seen[token] = True
        if i + 1 >= len(tokens) or tokens[i + 1].startswith("--"):
            refuse("{}: the graph_index command has the flag {} without a value".format(label, token))
            i += 1
        else:
            i += 2
    for flag in GRAPH_REQUIRED_FLAGS:
        if flag not in seen:
            refuse("{}: the graph_index command has no {}".format(label, flag))
