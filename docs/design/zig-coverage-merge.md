# Zig coverage over several test programs: why a package still has a coverage program

Status: design, not built. What is built is in `rules/coverage/README.md` ("Zig coverage"); this page says why packages such as
`graphstore` measure their coverage on one program of all their test files (`COVERAGE_ONLY` in `ci/all.bzl`), what a merge of the
per-scenario programs would need to replace it, and what stands in the way.

## What the merge does today

`zig_cover` writes one row per source position and `k` (`# blocks v3`: file, line, column, `k`, blocks that ran, blocks): `k` numbers
the blocks of one function at one position, and the row counts that block in every function that has it. Two functions have the same
block at one position when they are instantiations of one generic function (an `anytype` or `comptime` parameter: one per argument type,
or per format string), so a row of a generic function says "N copies, h of them ran". `cov_summary` folds the reports of a package's
programs by position and `k`, keeping the larger hit count and the larger total (`addBlocks`).

Within one program that is exact. Across programs it is not: two programs that each compile the same nine instantiations of
`say(io, comptime fmt, args: anytype)` and each run seven of them, different ones, give 7/9 and 7/9, and the merge says 7/9 where nine ran.
Lines do not have the problem: kcov's report is per line, and a line is hit when any report hit it.

## Measured on graphstore

The same tests, measured once as one program (`:all_unit`, today's `:coverage`) and once as the scenario programs merged: a
`zig_coverage(name = "coverage_parts", test_targets = [every scenario target of `graphstore/BUCK` but the C programs'], expect = the same)`
added to `graphstore/BUCK` for the measurement and not committed, both built with `buck2 build //graphstore:coverage //graphstore:coverage_parts`
and their `coverage.txt` compared (measured; the rows named below come from comparing each `.blocks` report of `[reports]` row by row):

| | one program | scenario programs merged |
|---|---|---|
| lines total | 2657/2657 | 2657/2657 |
| branches total | 2475/2496 (99%) | 2452/2496 (98%) |
| `graph_cmd.zig` branches | 289/290 | 270/290 |
| `verify.zig` branches | 139/141 | 135/141 |

Every row that differs is a row of a generic function: `Io.say`, `Io.fail` and `Io.usage` in `graph_cmd.zig` (one instantiation per
format string; rows of 9 to 13 copies) and `sample` in `verify.zig` (`g: anytype`, 2 copies). The totals agree: each program compiles
every copy; only which copies ran is lost. The scenario figure is under the package's floor (`branches 99.00`), so the scenario programs
cannot replace `:all_unit` with today's merge.

## What an exact merge needs

A row per block keyed by its function, `<file> <line> <column> <function> <k> <ran>`, and a merge that is a union: a block counts as run
when any program ran it, the total is the number of distinct keys. Two things stand in the way:

- **The runner's name is not the instantiation.** `zig_cov_runner` resolves a block to the DWARF `DW_AT_name` of its function. For an
  instantiation over a type (`Box(u8).get`, `Box(u16).get`) that name is `get` for both; the qualified name is the ELF symbol and
  `DW_AT_linkage_name`, which the runner would have to read instead (std's symbol lookup gives only the short name).
- **An `anytype` or `comptime` value instantiation has no stable name at all.** Its name is `say__anon_<n>`, and `n` is a number of the
  whole compilation: the same instantiation was `__anon_449` in one program and `__anon_438` in another, built from the same sources. The
  three helpers that cost graphstore its figure are of this kind. Nothing in the debug information names the arguments, so the copies of
  two programs cannot be matched.

Two ways out, neither built:

1. **Count a source block once.** Key a row by file, position and `k` without the function, run when any copy in any program ran. The
   union is then exact and needs no name. It changes every package's denominator (a block of a generic function counts once, not once per
   copy), so the figure of a package measured on one program moves too, up or down, and every `coverage_floor.txt` is measured again; a
   floor that would fall is lowered, which the floors forbid (T3) unless the measurement itself is the change being made.
2. **Name instantiations by what they compile.** Read the linkage name for type instantiations, and match `__anon` copies by something
   the two programs share (the call site that instantiated them, from the debug information of the caller). This keeps today's figures
   for single-program packages and makes multi-program merges exact, at the cost of a runner that reads more of the debug information.

Until one is built, a package whose tests reach generic code from several scenario programs keeps a coverage program, and
`ci/coverage_only.bzl` holds that only its coverage builds it.
