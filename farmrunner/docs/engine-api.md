# The engine library's C interface: version and symbols

`//farmrunner:libfarmrunner` is the build engine's one C library, declared by one header, [`farmrunner.h`](../farmrunner.h). This page
gives its version, the rule that moves the version, and the meaning of every symbol it exports. [`symbols.txt`](../symbols.txt) lists the
same symbols, one a line; it is kept by hand and reviewed with each change of the library.

## The version

The library's version is a semantic version, `MAJOR.MINOR.PATCH`. It is **1.3.0**.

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
and `FR_RULE_FILES_UNRECORDED` (2). 1.2.0 adds the predicted key of a target: `fr_graph_predicted_key` and the code
`FR_E_NO_CONFIGURED_NODE` (54). 1.3.0 adds the graph of a checkout as a delta on a stored graph: `fr_graph_overlay`, which takes no new
code.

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
| `fr_graph_overlay` | writes the graph of a checkout as a delta on a graph, and gives the digest of its manifest |
| `fr_graph_predicted_key` | the predicted key of a target of a graph, made from its table `configured` |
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
- A plan holds no target key: the key of a target of a plan is asked of the graph the plan was read from, by the label `fr_plan_target`
  gives (below).

## The predicted key of a target

`fr_graph_predicted_key` gives the predicted key of one target of a graph (engine/key/docs/target-key.md, "What a dependency
contributes"): engine/key's encoding (`target_key.key`, before an analysis) of the parts the target's configured node has in the graph's
table `configured` (graphstore/docs/build-graph-tables.md, "configured"), each dependency contributing its own predicted key. The library
reads nothing of the repository (farmrunner/keys.zig): the target's row names its configured node, whose row holds every part of the key
but its dependencies' contributions (what engine/key's `gather.parts` gives of a configured node); each dependency's key is made first,
from its own row. No producer in this repository writes table `configured` yet, so every graph it writes gives `FR_E_NO_CONFIGURED_NODE`. A graph handle keeps every key it
made, so a second call for a target, or for one that shares dependencies, reads only what it has not read.

- The target is a label, `cell//package:name` or `//package:name` (the graph's cell); a sub-target names its target. Anything else is
  `FR_E_BAD_PATTERN`; a label the graph has no target of is `FR_E_UNKNOWN_TARGET`.
- `FR_E_NO_CONFIGURED_NODE` names the target when the graph holds no configured node of it: its manifest lists no table `configured` (a
  graph written before configured targets were recorded, or by a producer that records none, as the uquery producer); or the target has no
  target row, because its producer could not configure it (incompatible with the platform it configured for, or a configuration that does
  not resolve) or could not make its key's parts; or a dependency of it has no node row.
- `FR_E_GRAPH_REFUSED`: table `configured` at a version other than 1, a read of it that failed, a row that does not decode or that holds
  another label than its key hashes, a failed read of a class the library does not know, or a dependency cycle among configured nodes.
- On every failure `key` is left as it was and `fr_message` of the graph says why.

A predicted key is not the name of a stored result: it says which targets an edit reaches and in which order, and a build makes each
target's final key after its analysis.

## The overlay of a checkout

`fr_graph_overlay` writes the graph of a checkout, whose edited paths since the graph's tree the caller lists, as a delta on the graph
(docs/graph-delta.md in this repository): the packages whose build file is edited, and those whose table `validity` row says an edited
path may change them, are evaluated again, in the calling process; the rows that differ from the graph's, and a tombstone for each row
the checkout no longer has, are written as delta tables of the graph's store and space, with a manifest listing them before the graph's
own tables. The head does not move. The digest it gives opens, with `fr_graph_open_digest`, a graph whose answers are those of the
checkout: `fr_affected` of it gives the waves of the checkout.

- `repo` is a directory with RULES.toml at its root, read as the checkout; the edited paths are from its root, and a directory made or
  removed lists the paths in it too. A path not listed is read from the graph, not from `repo`.
- `FR_E_BAD_TREE`: `repo` cannot be opened, or its RULES.toml cannot be read or is refused. `FR_E_GRAPH_REFUSED`: the graph was not
  written by `buildrules graph build` (it lacks one of the tables the overlay diffs); RULES.toml is edited (every package changes: the
  graph is made again in full); an edited path is no path; a read of the graph or of the checkout failed; a row does not decode; a write
  failed.
- An overlay that differs from the graph lists no table `configured`: `fr_graph_predicted_key` of its graph gives
  `FR_E_NO_CONFIGURED_NODE`. When no row differs (no edit, or edits that change no row), the digest is the graph's own manifest and
  nothing is written.
- On every failure `digest` is left as it was and `fr_message` of the graph says why.

## Not exported yet

- **The evaluated RULES files of an edit.** No summary of the RULES files an edit makes the engine evaluate again is exported.
- **Stores other than a directory.** A graph is read from a directory store; graphstore's HTTP store is not offered here.
