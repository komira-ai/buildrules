# BXL scripts and their query-based replacements

A BXL script asks Buck2 a question about the build graph and prints the answer a CI step reads. Each script this page lists is replaced by a
query of the stored graph (`buildrules uquery`, over the tables `buildrules graph from-buck2` writes) and a small program that reads the
query's JSON and prints what the CI step reads today (`tools/query_checks`). A script that builds an output (`ctx.output.ensure`) becomes a
command of the client that builds it instead; none of the scripts replaced here builds anything.

Until a script is deleted, the CI runs it and its replacement side by side on the same commit (`.github/workflows/ci.yml`, the steps after
"A black-box test runs the candidate a release passes"): the script's output and the program's are compared by
`query_checks side-by-side`, which fails on any difference that `tools/query_checks/exclusions.txt` does not name with its reason, and
on a side that printed nothing. An exclusion that no longer occurs fails the step too.

## The scripts replaced

| script | the question, in two sentences | the replacement | what must match |
|---|---|---|---|
| `ci/blackbox_candidate.bxl:check --state absent` | Which package does the black-box test `//ci/blackbox_candidate:released_package` run when no `[blackbox] released_*` key is set? It must be the package its build file pins, checked by that package's sha256 and size and downloaded from that package's address. | `buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' --store DIR --cell buildrules --space absent --json --output-attribute '^(pins\|url)$'`, read by `query_checks blackbox-candidate --state absent` | the line printed, byte for byte: `ok (absent): //ci/blackbox_candidate:released_package runs the package that state names` |
| `ci/blackbox_candidate.bxl:check --state given` | Which package does the same test run when the keys of `ci/blackbox_candidate.buckconfig` name a candidate? It must be the candidate, and the pinned package must not be named anywhere in what the test checks. | the same query on the graph Buck2 loads with that file (`--space given`), read by `query_checks blackbox-candidate --state given` | the line printed, byte for byte: `ok (given): ...` |
| `ci/mojo_versions.bxl:check` | Is a package built for several Mojo versions (`examples/mojo/versions`) built at each version with that version's toolchain, unit, graph and registry archive, and so is the package it imports? Do the packages of `ci/mojo_versions_golden.bzl` still build the same targets with the same default outputs as before versions existed? | `buildrules uquery 'set(//examples/mojo/versions/app:lib_ungated //examples/mojo/versions/util:lib_ungated //examples/mojo/versions/reg:lib_ungated //examples/mojo/versions/reg:prebuilt_nsshim)' --store DIR --cell buildrules --space absent --json --output-attribute '^(archive\|closure_ids\|deps\|graph\|mojo\|natives\|toolchain\|unit_id)$'`, read by `query_checks mojo-versions`: the first question's unconfigured half | the verdict; the two lines differ by the exclusion of `tools/query_checks/exclusions.txt`, as the program holds part of the script (below) |

Why a query of the unconfigured graph answers the black-box question: the package is chosen when the build file loads
(`rules/blackbox/defs.bzl`, `blackbox_package`), so the graph Buck2 loads with a state's keys holds the chosen pin in the test's `pins`
attribute and the download's `url`; the test's command is made of `pins` and nothing else, so where the script reads `--sha256 X --size N`
in the command, the program reads `X:N` in `pins`.

What the Mojo program holds, at each version: the toolchain, the unit id, the graph and the version of the libraries of `app`
and `util`; that `app` imports `util`'s library and its closure names `util`'s unit of that version; that the registry package unpacks an
archive of that version's own, says the id of the prebuilt unit of that version's graph and takes that unit's natives; and that the
registry library's closure names that unit. Each attribute is a `select` over the version, so the value on a platform is the branch of its
setting. What stays with the script alone, because it needs the configured graph or the analysis, which no command of the stored graph
answers yet: the directory each version's outputs go to, the name of `:conda`, that the library `app` imports is configured for `app`'s
platform, the `mojo_at` cells, that each library analyses, the archive's pin against the table, and the default outputs of the packages of
`ci/mojo_versions_golden.bzl`. The closure a graph pins is held to the table when the package loads (`rules/mojo/versions.bzl`,
`check_mojos`).

## The tests

Each script has a case on a fixture written as the query prints this repository's graph, which must give the script's line, and a case
for each defect the script flags in the part the program holds, which the program must flag too (`tools/query_checks/*_test.zig`; the
package's README names them).

## Every script of this repository, and what is left

The scripts under `engine/testdata/buck2/` are Buck2's own test data, copied byte for byte; they are no scripts of this repository.

| script | what it is | replaced |
|---|---|---|
| `ci/blackbox_candidate.bxl` | a CI guard: the package a black-box test runs, in two states of the configuration | here, whole |
| `ci/mojo_versions.bxl` | a CI guard: the Mojo versions of a package (also run inside `ci/completeness.bxl`) | here, the unconfigured half |
| `ci/pr_targets.bxl` | the affected targets: what a pull request builds, from the files of its change | not here: its replacement is `buildrules affected` (`engine/query/affected.zig`), held to it on its own |
| `ci/affected.bxl` | a test harness: the selector's cases on the real graph of a fixture | not here: it goes with `ci/pr_targets.bxl` |
| `ci/completeness.bxl` | a CI guard: every target of the tree is built by `//ci:all` or excluded with a reason | not yet: it reads the whole configured graph |
| `ci/negative.bxl` | a test harness: faulty fixtures stay red for their reason | not yet: it reads the analysis |
| `ci/exec_select.bxl`, `ci/tool_exec.bxl`, `ci/root_keys.bxl` | CI guards: the execution platform of actions and tools, and the root cell's keys seen from another cell, in states of the configuration | not yet: they read the configured graph |
| `rules/graph/fallback.bxl` | the reference the `[graph]` sub-target is compared with; it builds outputs (`ensure`) | becomes a client command that builds them |

Scripts of other repositories that use these rules are replaced in those repositories, each with a page like this one.
