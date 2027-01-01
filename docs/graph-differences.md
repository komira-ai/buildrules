# Differences between the graph tables of Buck2 and of the build engine

The build graph tables of a checkout (`graphstore/docs/build-graph-tables.md`) are written by two
producers: `buildrules graph from-buck2` reads what `buck2 uquery` printed, and `buildrules graph build` evaluates the packages with the
build engine. Written to two spaces of one store for the same checkout, they should hold the same rows. `buildrules graph diff` compares the
tables `targets`, `edges` and `files` of the two row by row:

```text
buildrules graph diff --store DIR --space SPACE --against SPACE [--listed docs/graph-differences.md]
```

`--space` is the engine's graph and `--against` the one compared with, Buck2's. Each is read at its head. It prints one line per difference,
then the counts (the rows of `--space`):

```text
unlisted: | targets | `buildrules//a:b` | kind | `zig_library` | `zig_test` |
targets 12, edges 30, files 40, differences 1 (listed 0, unlisted 1, stale 0)
```

A difference is a row of the page's table: `| table | node | field | against | space |`, then the cause when it is listed. The node is the
label of a target, `SRC -> DST` (the labels of the two ends) of an edge, or the path of a file. The field is one of these:

- `targets`: `row`, `kind`, `deps`, `srcs`
- `edges`: `row`
- `files`: `row`, `owners`, `language`, `state`, `sha256`

- `row`: the row is in one graph and not in the other. Its two values are the words `absent` and `present`: `against` is `present` and `space`
  `absent` for a row only Buck2's graph has.
- any other field: both graphs have the row, and the field differs. The values are code spans: what `--against` has, then what `--space` has.
  A list is its items joined by one space (a path with a space in it reads as two), a state is `file`, `directory` or `absent`, a digest is
  64 lowercase hex digits, and an empty list or an empty string is `(none)`.

A row of `edges` holds the destination alone; the source is named by its `targets` row in either graph, or by the hex digits of its h64 when
neither has one. The symbol count of a `files` row is not compared.

The CI of this repository runs the command over this checkout, after the engine wrote the tables with `graph build` and Buck2's uquery
output was written with `graph from-buck2` to the same store. The command fails on a difference this page does not list, and on a row of
this page that no difference matches. A difference whose cause is in the engine is fixed in the engine. A difference that comes from a
behaviour of Buck2 is listed here: one row, the line the command printed for it, followed by its cause. The command reads the first table of this page, the one below, so no other table comes before it.

| table | node | field | against | space | cause |
|---|---|---|---|---|---|
