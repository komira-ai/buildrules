# Differences between Buck2's targets and the build engine's

`buildrules check-corpus` evaluates every `BUCK` file of a checkout through the build engine and compares the targets it gets with those
`buck2 uquery //... --output-all-attributes --json` prints for the same checkout:

```text
buildrules check-corpus --repo DIR --against FILE --listed docs/corpus-differences.md [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]...
```

It prints one line per difference, then the counts:

```text
unlisted: | attribute | `root//pkg:a` | `out` | `"x"` | `"y"` |
packages 12, nodes 40, differences 1 (listed 0, unlisted 1, stale 0)
```

A difference is of one of these kinds:

- `package`: a package the engine could not evaluate. The Buck2 text is how many targets Buck2 printed for it, and the engine text is
  the error. Its targets are not also reported as missing.
- `missing node`: a target Buck2 printed and the engine did not.
- `extra node`: a target the engine printed and Buck2 did not.
- `attribute`: an attribute of a target both printed, whose two values differ, or that only one of them printed (`absent` on the other
  side).

Values are compared as JSON values. Lists keep their order, except where Buck2 documents an attribute as a set (`attrs.set`,
`attrs.named_set`): there the members of the list are compared in any order, and so are those of each branch of a `select` and each part
of a concatenation in it.

The CI of this repository runs the command over this checkout. `--config buildrules_re.mode=local` is the `-c` its query was run with, and
`--cell-dir` gives the tree of the prelude. The command fails on a difference this page does not list, and on a row of this page that no
difference matches. A difference whose cause is in the engine is fixed in the engine. A difference that comes from a Buck2 behaviour the
owner has not ruled on is listed here: one row, the line the command printed for it, followed by the question that ruling would answer.
`check_corpus page` (engine/check_corpus/page_test.zig) checks that each row is well formed.

| kind | node | attribute | Buck2 | engine | question |
|---|---|---|---|---|---|
