# The CI BXL scripts and their replacements

Status: design. The pull request that adds this page builds the first replacement (the coverage check of `ci/completeness.bxl`) and the
side-by-side check; the other rows say what each script needs before it can follow.

Each CI guard of this repository that runs as a BXL script becomes a query plus a small program: the query prints a graph as JSON
(`buck2 uquery ... --output-all-attributes --json`, the format `buildrules uquery --json` writes too), the program reads it into the
engine's query module (`engine/query/json_graph.zig`), evaluates the script's own queries there and prints the lines the script prints.
What the script loaded from a `.bzl` file reaches the program as the `values` of a `guard_data` target (`tools/guards/defs.bzl`) made from
the same constants, so both read one list. Where a script builds an output (`ctx.output.ensure`) or expects a build to fail, a client
command builds it instead.

While both exist, CI runs both on the same tree and fails on a difference (`guards ... --old`, tools/guards/compare.zig); a difference
ruled acceptable is a row of `tools/guards/exclusions.tsv` with its reason, and a row that accepts no difference fails too (so the fixture's
run has a file of its own, `ci/guards_fixture/exclusions.tsv`). Each
replacement also runs on a fixture with one of each defect the script reports, and must give exactly the lines the fixture lists.

## The scripts

| script | the question it answers | new command | what must match | state |
|---|---|---|---|---|
| `ci/completeness.bxl` (`check`) | Is every target of the tree built by `//ci:all` or `//ci:mojo`, of a kind that only describes a configuration, or excluded in `ci/all.bzl` with a reason, and is every package read by the scrub and the no-shell lint? It also holds the known defects red, the selector's and the pull-request selection's cases, and the `[graph]` sub-targets, and fails with every problem line. | the coverage part: `buck2 uquery 'deps(PACKAGE_TREE)' --output-all-attributes --json`, then `guards completeness --graph FILE` | the problem lines of `buck2 bxl //ci:completeness.bxl:problems` (the coverage part, one a line), as a set, on the tree and on `ci/guards_fixture` | the coverage part replaced and compared in CI; the other parts are those of `ci/negative.bxl` and the rows below |
| `ci/negative.bxl` | Do the known-defect fixtures stay red for the reason each carries, with their controls green? Is the wiring the rules require (the Mojo gate, coverage floors and branch targets, hang limits, defines, native links, unpack pins, per-subdir and per-version graphs) still in place? | the wiring parts that read the target graph alone (the gate's dependencies, the coverage targets of each package): a query and a `guards` command; the reds and their controls: a client command that builds each and requires its failure | each problem line, as a set | not yet: most parts read action command lines (`ctx.audit`/actions) or build outputs, which a query does not print; `buck2 aquery --json` and a client build command come first |
| `ci/exec_select.bxl` | Are the Mojo actions of a package placed on, and their tools built for, the host of each target platform? Is a platform with no workers (or the switched-off linux arm64) refused or skipped as documented? | `buck2 cquery --target-platforms P ... --output-all-attributes --json` per platform and state, then a `guards` command | the problem lines, per state, as a set | not yet: two of its parts read the providers of the analysis (`ExecutionPlatformRegistrationInfo`, an analysis that fails with its message), which no query prints |
| `ci/root_keys.bxl` | Does a cell whose own configuration has no `[buildrules_re]` section see the root cell's keys? Do its execution platforms and its helpers answer from the root cell's values, in each state? | `buck2 uquery --output-attribute ... rootcell//...` for the probe's answers; the platforms registered need the providers of `rootcell//:exec` | the problem lines, per state | not yet: half of it reads `ExecutionPlatformRegistrationInfo` |
| `ci/tool_exec.bxl` | Are the tools of the Mojo rules placed on the right execution platform with the right pins, and does a macOS compile name the right hosts, in each configuration state? Is a compile that misuses the local-host sentinel refused at analysis with its message? | `buck2 cquery ... --output-all-attributes --json` per state for the placements; the refusals and the Mac package's analysis need an analysis command | the problem lines, per state | not yet: two of its parts read analysis results and refusals |

## What a replacement may differ in

Nothing, by default. The program's lines are compared with the script's as sets (the order the script appends in is the query's, which
the engine follows; a set comparison keeps a different order from failing the check). An accepted difference is listed in
`tools/guards/exclusions.tsv` with its reason, and only when it is ruled acceptable: a test or an expectation is never edited to make the
two agree.
