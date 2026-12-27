# The engine library's C interface: version and symbols

`//farmrunner:libfarmrunner` is the build engine's one C library, declared by one header, [`farmrunner.h`](../farmrunner.h). This page
gives its version, the rule that moves the version, and the meaning of every symbol it exports. [`symbols.txt`](../symbols.txt) lists the
same symbols, one a line; it is kept by hand and reviewed with each change of the library.

## The version

The library's version is a semantic version, `MAJOR.MINOR.PATCH`. It is **1.1.0**.

- **MAJOR** is the ABI version: `FARMRUNNER_ABI_VERSION` in the header, `fr_abi_version()` in the library, the number every open takes
  and checks. It moves on a breaking change, one a program built against the header before would misread: a function removed or renamed,
  a signature, a code, an option or a `FR_RULE_FILES_` number changed, an ownership rule changed, a code given a new meaning. A breaking
  change moves it by one in the same pull request; each open then refuses a caller built for the version before with `FR_E_ABI_VERSION`.
- **MINOR** moves on an addition that leaves every existing caller as it was: a new function, a new code, option or `FR_RULE_FILES_`
  number. A caller of the version before keeps its version number; what it never calls changes nothing for it. A caller that needs a
  function of a later minor version looks the symbol up when it loads the library.
- **PATCH** moves on a fix that changes no symbol and no number.

Version 1.0.0 was the farm runner and the input tree encoder. 1.1.0 adds the affected targets of an edit: `fr_graph_open_head`,
`fr_graph_open_trunk`, `fr_graph_open_digest`, `fr_affected` and the `fr_plan_` accessors; the codes `FR_E_INDEX_OUT_OF_RANGE` (16),
`FR_E_NO_GRAPH` (50), `FR_E_UNKNOWN_TRUNK` (51), `FR_E_GRAPH_REFUSED` (52) and `FR_E_UNKNOWN_TARGET` (53); and `FR_RULE_FILES_LOADS` (1)
and `FR_RULE_FILES_UNRECORDED` (2).

## How the list is held to the library

- `//farmrunner:symbol_list_matches_exports` reads the dynamic symbol table of the built library (each defined symbol of global or weak
  binding and default visibility) and fails on any symbol the table has and `symbols.txt` lacks, or the other way round, and on a line of
  `symbols.txt` out of order or given twice.
- `//farmrunner:unit` compares `symbols.txt` with the exported functions of `capi.zig` the same way, and the header with the library:
  every function declared once, every number the same.

A change to the library's symbols therefore changes `symbols.txt`, the table below and, when it breaks a caller, `FARMRUNNER_ABI_VERSION`,
in the pull request that makes it.

## The symbols

Every function but `fr_abi_version` and `fr_last_error` returns a code. Bytes the library returns are views into memory a handle owns;
the caller frees nothing the library returns, and closes each handle it opened, once, with `fr_close`.

| symbol | meaning |
|---|---|
| `fr_abi_version` | the library's ABI version, the major version above |
| `fr_affected` | the targets an edit of a set of paths affects in a graph, as a new plan |
| `fr_close` | closes any handle and frees what it holds: the one free function |
| `fr_graph_open_digest` | opens a reader of a stored build graph at the manifest with a digest |
| `fr_graph_open_head` | opens a reader of a stored build graph at the manifest its head names |
| `fr_graph_open_trunk` | opens a reader of a stored build graph at the manifest of one trunk |
| `fr_last_error` | the name of the error behind the last failing call on this thread |
| `fr_message` | what the last call on a run, a tree or a graph has to say |
| `fr_plan_note` | one note of a plan |
| `fr_plan_note_count` | the number of notes of a plan |
| `fr_plan_rule_files` | how the plan's graph marks targets for an edited rule file: through table `loads`, or unrecorded |
| `fr_plan_target` | one target of a wave: its label, its rule type and its number of tests |
| `fr_plan_test` | one test of a target |
| `fr_plan_trunk` | the trunk of the graph a plan was read from |
| `fr_plan_wave_count` | the number of waves of a plan |
| `fr_plan_wave_size` | the number of targets of a wave |
| `fr_run_begin` | begins a run: reads RULES.toml, captures the repository, opens the request |
| `fr_run_build` | builds the targets of a pattern on the farm |
| `fr_run_open` | opens a run with no option set |
| `fr_run_set` | sets an option of a run |
| `fr_run_summary` | counts the jobs of every pattern a run built |
| `fr_run_tree` | the digest of the root record of a run's captured tree |
| `fr_tree_add_file` | adds a file that is not in the captured tree to an input tree list |
| `fr_tree_add_path` | adds a path of the captured tree to an input tree list |
| `fr_tree_encode` | the bytes and the digest of an input tree list |
| `fr_tree_open` | opens an empty input tree list over a captured tree |

## What a plan says, and what it does not

A plan is engine/query's `affected` answer (engine/query/affected.zig), read from the build graph tables of one trunk: the trunk, the
waves in dependency order (each target with its label, rule type and tests), the notes, and `fr_plan_rule_files`.

- `fr_plan_rule_files` is a property of the **graph**, not of the edit: whether its manifest lists table `loads`. It is the same for every
  plan of one graph, a source edit's and a rule file edit's alike.
- An edited rule file (a `.bzl` file) marks the targets of each package whose build file loads it, as table `loads` records; with no
  `loads` recorded, only the targets whose sources hold it. It is **not evaluated**: the library reads the graph and nothing of the
  repository. A build file (`RULES`, `BUCK`, `TARGETS`) marks every target of its package.
- A plan does not say whether an edit was a rule file. A caller that must refuse rule file edits checks the paths it passes.
- A plan holds no target key.

## Not exported yet

- **Predicted target keys.** A predicted key (engine/key/docs/target-key.md, "What a dependency contributes") is made by engine/key's
  `gather.of` from the configured node of a target. The stored build graph tables do not hold it: they hold the rule type but not the
  rule's `.bzl` file and name, the coerced (unconfigured) attribute values but not the configured values in engine/attrs's canonical text,
  no configuration and no execution platform, and not the `.bzl` files the package's session loaded. The library exports no key until
  those reach it.
- **The evaluated RULES files of an edit.** engine/graph_use holds only the name of that summary today; nothing is exported for it.
- **Stores other than a directory.** A graph is read from a directory store; graphstore's HTTP store is not offered here.
