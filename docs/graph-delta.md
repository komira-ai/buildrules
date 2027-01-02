# The graph of a tree as a delta on a trunk graph

A build of a tree T that is a trunk plus some edits needs the build graph of T: which targets T holds, what each depends on, which
targets the edits affect. Evaluating every package of T again gives that graph and costs as much as the trunk's own graph did. An
**overlay** gives the same graph and evaluates only the packages the edits touch. It reads the stored graph of the trunk (the
[build graph tables](../graphstore/docs/build-graph-tables.md) that `buildrules graph build` wrote), evaluates those packages at T,
and writes what changed as a **delta**: one table of rows per table that changed, tombstones among them. A manifest then lists the
delta's tables before the trunk's own. A reader of that manifest reads the delta's row of a key where the delta has one, the trunk's row
where it has none, and no row where the delta holds a tombstone.

No process holds the whole graph. The overlay reads the trunk graph by point reads, prefix scans and one scan of table `validity`, a row
at a time, and it keeps only the rows of the packages it evaluates.

The code is `engine/graph_use/overlay.zig` (`overlay`), `overlay_rows.zig` (the rows) and `analysis.zig` (one package's analysis), and
the engine's C library exports it as `fr_graph_overlay` (`farmrunner/docs/engine-api.md`).

## Which packages are evaluated

The overlay is given the trunk graph, the tree T, and the paths edited since the trunk's tree, each from the root of the repository. A
directory that was made or removed lists the paths in it too: the overlay reads only what the list names. It evaluates at T:

- **the owners**: each package whose build file an edit names and T holds. That is a package of the trunk graph, or a new one: a
  directory of the root cell that holds a build file at T, that RULES.toml does not ignore, and that has no `validity` row in the trunk
  graph;
- **the dependents by validity**: each package of the trunk graph whose `validity` row names a path an edit affects, and whose calls
  of those paths, made again at T, no longer see what they saw. A call of a path is affected when the edit names the path, a directory
  above it, or a path below it. A package whose calls still see what they saw is **held**: it keeps its rows, and the overlay counts it;
- **the packages that failed in the trunk graph**: their row records no call to make again, and the files they failed on may be what
  was edited.

A package of the trunk graph whose build file is gone at T is **removed**: every row of it gets a tombstone. Every other package keeps
the trunk's rows. So the packages evaluated are the owners plus the dependents by validity (plus those that failed before), and no
other.

## The rows of an overlay

| table | rows of the delta |
|---|---|
| `validity`, `attrs`, `targets`, `edges`, `edges_rev` | A package's own rows: its `validity` row, its `attrs` package row, and, for each of its targets, the `targets` row, the `attrs` node row and the `edges` and `edges_rev` rows. For each package evaluated or removed, the new rows that differ from the trunk's, and a tombstone for each old row with no new one. |
| `files` | The row of each source path that a target of such a package names, before or after, and of each edited path, made again as the trunk's producer makes it: the targets that name the path and, for a file, those that name a directory above it. The state and digest of a path an edit affects are read from T. A path no target names has no row. |
| `loads` | Each `load()` edge the new evaluations followed. An edge only the old evaluations followed gets a tombstone, unless a package that was not evaluated again still follows it (its build file loads the edge's loader, directly or through other rule files). |

A row the delta would write with the value the trunk already holds is left out: a source edit that changes no target writes no
`targets`, `attrs` or `edges` row. A `files` row is made from the targets of the packages evaluated and of the packages of the trunk
graph that may name its path: those of the owners its trunk row lists, and the deepest package above it. This
follows Buck2's rule that a target's sources are files of its own package.

## The overlay manifest

The manifest is the graphstore manifest of [manifest-and-head.md](../graphstore/docs/manifest-and-head.md). It holds:

- the trunk graph's trunk, and no parent, because a parent is a trunk below;
- the delta's tables, level 0, kind `delta`, one for each table with a row, then every table of the trunk graph;
- the trunk graph's schema.

It is written under its digest, and no head names it: the head of the space does not move, and the next trunk is written as before.
The same trunk graph, tree and edits give the same manifest. When no row differs from the trunk graph's (no edit, or edits that change
no row), the overlay is the trunk graph's own manifest, its table `configured` kept, and nothing is written.

Any other overlay lists no table `configured`. The delta does not make that table's rows again, so a reader of the overlay answers that the
graph records no configured target (`fr_graph_predicted_key` gives `FR_E_NO_CONFIGURED_NODE`).

An overlay is read as any stored graph is: `buildrules affected` and the query commands take `--at DIGEST`, and the C library's
`fr_graph_open_digest` opens it.

## The analysis of a package

Each package is evaluated by one **analysis**, in the client's process or in a job, and the bytes are the same either way:
`buildrules job-analyze --tree DIR --out FILE PACKAGE` writes to FILE what the overlay makes of the package in its own process.

```text
0x00                          the version byte
validity (string)             the package's `validity` row, the value bytes the table holds
0x00, or 0x01 and a string    no package row (a package that failed to evaluate), or its `attrs` package row
targets (count)               then, for each target in the order of the package row:
  targets (string)              its `targets` row, dependencies and sources sorted, each once
  attrs (string)                its `attrs` node row
```

A string is its length as a varint, then its bytes, and a count is a varint, as in the graph's own rows. A package that failed to
evaluate has its `validity` row alone, which holds the message. A reader refuses another version byte, bytes that end inside a field or
go on past the last target, a row that does not decode, a failed package with a package row or a target, an evaluated package without
its package row, a target of another package, and a package row that does not name the targets given, in their order.

`job-analyze` analyses a package of the root cell, `//dir` or `cell//dir`, and exits 0 when it wrote the analysis, a failed package's
too; 1 when the tree or the package is refused; 2 on a usage error.

## What is refused

- A trunk graph whose manifest does not list `attrs`, `edges`, `edges_rev`, `files`, `loads`, `targets` and `validity` at version 1.
  graphstore's producer of Buck2's output writes no `validity` table, so an overlay is made on a graph `graph build` wrote.
- An edit of RULES.toml. It changes what every package is evaluated with: make the graph of T in full (`graph build`).
- An edited path that is not a path of a tree.
- A read of the trunk graph or of T that fails, and a row of the trunk graph that does not decode or names what the trunk graph lacks.
- A new label, package or path with the h64 of another one of the trunk graph that the overlay keeps.
- An analysis that cannot be read, or that is of another package than the one asked.
- A write to the store that fails.

Each refusal names what it refused. Nothing is written as the head, so a refused overlay leaves the space as it was.
