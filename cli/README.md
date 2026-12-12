# buildrules CLI

Zig, built by the pinned zig behind its unit tests (`buildrules//cli:buildrules`). It writes and reads exactly what
`docs/contract.md` (branch `contract` of the buildrules repository) says; `src/contract.zig` holds the file names and the
generated texts as constants, and `src/contract_test.zig` checks them against a real generator run (`src/fixture/`).

| command | what it does |
|---|---|
| `init [DIR] (--path RELPATH \| --git ORIGIN --commit SHA)` | `.buckconfig` (buildrules cell, pinned; `--git` takes https or `file:///abs`), `toolchains/BUCK`, `platforms/BUCK`, `.buckconfig.local.example`, `rust-toolchain.toml` (exact), a virtual-workspace `Cargo.toml` with the policy, `.gitignore` lines; never overwrites |
| `cargo new PATH` / `cargo init [PATH]` `[--cargo CARGO] [--lib]` | the pinned cargo (`new --vcs none`), then adopt |
| `cargo adopt [PATH...]` | for packages that already build with cargo: `[package.metadata.buildrules]`, a BUCK file with `cargo_package(path = ".")`, the workspace `members` entry; no PATH = every member |
| `cargo graph --shape DIR [--third-party DIR] --sources DIR --cargo CARGO --rustc RUSTC --member PATH --verb VERB [--target TRIPLE] --work DIR --out DIR` | for the build rules: one member's unit graph for one verb and one target triple (default `x86_64-unknown-linux-gnu`), made by the pinned cargo with no network in a copy of the shape laid out in `--work` against the packages of Cargo.lock in `--sources` (`cargo_graph.zig`); written as `<package>.<verb>.json` with the copy's path replaced by a fixed token |
| `cargo units --graphs DIR... --shape DIR --pins FILE [--overrides FILE] [--member PATH...] [--sources DIR --work DIR [--third-party DIR]] [--host TRIPLE] [--target TRIPLE] --out FILE` | for the build rules: `units.json` of one host and target (each `x86_64-unknown-linux-gnu` by default) from cargo's unit graphs for that target (`cargo_units.zig`, through `unitgen.zig`; a unit for another target is refused): every unit, and under `refused` each unit a `cargo_unit` cannot build, with the reason; `--member` held to Cargo.toml's members; with `--sources`, the graphs of `cargo graph`, read in a copy laid out the same way |
| `sync [--check]` | pinned cargo captures `--unit-graph` per member and verb; the generator (part of this program: `unitgen.zig`, `buckgen.zig`) writes `buildrules.lock.bzl` and `third_party/buildrules/`; this command writes `buildrules.bzl` and the root `BUCK` |
| `check` | offline, read-only; exit 1 when `rust-toolchain.toml`, `Cargo.lock` or any `Cargo.toml` differ from what `sync` recorded, or a generated file is hand-edited; also the Mojo check below when the repository has Mojo packages |
| `graph from-buck2 --uquery FILE --cell CELL --trunk N --out DIR [--base DIGEST] [--repo DIR] [--space SPACE]` | the build graph tables (`attrs`, `targets`, `edges`, `edges_rev`, `files`) of one `buck2 uquery --output-all-attributes --json '//...'` output, written to the directory store DIR as a base set for trunk N, or with `--base` as a delta on that manifest; then the manifest and the head (`graphstore/graph_cmd.zig`, `graphstore/docs/build-graph-tables.md`) |
| `graph check --buck2 BUCK2 --cell CELL --out DIR [--repo DIR] [--space SPACE] [--trunk N] [--sample N] [--buck2-config KEY=VALUE]...` | runs that uquery on the checkout, writes the base set, and compares deps, rdeps and owner read from the tables with Buck2's answers for a fixed sample; exit 1 on any difference |
| `deps TARGET [--depth N]`, `rdeps TARGET [--universe PATTERN] [--depth N]`, `owners PATH...`, `targets PATTERN...`, `uquery EXPR`, each with `STORE GRAPH [--json] [--output-attribute REGEX]...` | the answer of `buck2 uquery` (`deps(TARGET)`, `rdeps(//..., TARGET)`, `owner(fileset(PATH...))`, `set(PATTERN...)`, any uquery expression) read from the graph tables of an object store (the engine's `query` module, `engine/query/command.zig`; `src/query_cmd.zig` opens the store). STORE is `--store DIR` (a directory store) or `--endpoint URL --bucket NAME` (an S3 front; signed when `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` are set, with `AWS_REGION` when it is set, anonymous otherwise); exactly one. GRAPH is `--cell CELL [--space SPACE] [--trunk N \| --at DIGEST]`, at the head's trunk by default; exit 2 on a usage error |
| `targets --json PATTERN...`, with no STORE | each target of the patterns as `buck2 targets --json --output-all-attributes` prints it, the build files of the working directory evaluated (RULES.toml at its root; the engine's `rule` module, `engine/rule/targets.zig`): `cell//pkg:name`, `cell//pkg:` and `cell//pkg/...`, read as Buck2's command line reads them; no daemon, no graph store, no network; exit 1 when a pattern, RULES.toml or a package is refused, 2 on a usage error |
| `affected --paths PATH... [--needed-for TARGET]`, with `STORE GRAPH [--json]` | the targets an edit of the paths affects, read from the same graph tables (`engine/query/affected.zig`): a build file marks its package's targets, a `.bzl` file the targets of the packages whose build files load it (when the graph has a `loads` table), a path the context's directory lacks every target of the package above it, any other path its owners, and every target that depends on a marked one is affected; printed one line per target in dependency waves (`WAVE TARGET KIND TESTS...`, wave 0 depending on no affected target), notes on stderr, or one JSON object with `--json`; `--needed-for TARGET` keeps the affected targets TARGET needs |
| `rust-project develop [--dir DIR] [--buck2 B] [--inputs DIR] [--project FILE]` | builds `//:rust_analyzer_inputs` with `buck2` into `buck-out/buildrules/ra` (or reads `--inputs`) and writes `rust-project.json` for rust-analyzer from the inputs' `index.json` and their `units.json` (the table when they hold none) (`src/rust_project.zig`) |
| `rust-project check [--dir DIR] [--buck2 B] TARGET` | builds a member's `:flycheck` into `buck-out/buildrules/flycheck` and prints rustc's diagnostics, one JSON object per line, file names absolute: rust-analyzer's check on save |
| `mojo sync [--check] [--toolchains DIR] [--mopm M] [--buck2 B] [PKG...]` | for each package whose BUCK file calls `mojo_package(`: the pinned mopm's `plan --unit-graph --locked` (mopm-toolchain.toml gives mopm and Mojo) written verbatim as `buildrules.mojo.lock.bzl` beside `mopm.toml`, with `buildrules.mojo.bzl`; `toolchains/mojo_pins.bzl` (mopm's toolchain section) and `toolchains/mopm_pins.bzl` (`buildrules-pins.toml` `[mopm."V"]`). The two files go to the directory of the `toolchains` cell, `[cells] toolchains = DIR` in the root `.buckconfig` (`toolchains/` without that line), for `sync`, `check` and `buildrules check` alike; it must exist, be inside the root and not inside a Mojo package, and a root `.buckconfig` with an include line is refused. `--toolchains DIR` only asserts that directory (exit 1 if it differs) |
| `mojo check [--toolchains DIR]` | offline, read-only; exit 1 when a manifest, a source, a new test or library file, a toolchain version or a generated file is not what the table was made from |
| `autopin compute --event FILE --out DIR --set DIR=KIND ... [--dir DIR]` | for CI: regenerate the pin tables (`buildrules.lock.bzl`, `pins.lock.bzl`) of the named directories from their `package-lock.json` (strict lock, registry tarballs only, capped downloads), write the changed tables and a `manifest.json` under `--out`; the output is untrusted for whatever reads it next (`src/autopin_*.zig`) |
| `autopin commit-check --event FILE --out DIR --set DIR=KIND ... [--github-output FILE]` | for CI, with a read-only token (`GH_TOKEN`): read the artifact of a compute run as untrusted bytes and the pull request, its commits, files, lock, package.json and tables from the GitHub API (each file by blob hash), and write under `--out` the tables it re-made itself and a `plan.json`; skips a pull request that is not Dependabot's to touch, refuses an artifact that is not what it claims to be (`src/autopin_check.zig`) |
| `autopin commit-push --plan DIR --set DIR=KIND ... --author-name N --author-email E` | for CI, with a write token (`GH_TOKEN`): one commit of the checked tables on the pull request's branch through the Git Data API, parent the head commit, the branch moved with `force: false`; GitHub's non-fast-forward answer is a skip, any other failure is red (`src/autopin_push.zig`) |
| `autopin verify-pins --set DIR=KIND ... [--dir DIR]` | for CI, with no token: download every row of each table from the registry and compare sha512 (with the lock), sha256 and size (with the row) |

Exit codes of every command: 0 ok, 1 failed or stale, 2 usage.

`sync` runs the generator in process (`unitgen.zig` turns the graphs, `Cargo.lock` and the manifests into the table; `buckgen.zig` turns the table into the
registry package and writes the sizes; `toml.zig` and `val.zig` read and write the formats). Its content ids are byte for byte the Python generator's it replaced, so no committed table
changed. It gets the pinned cargo, the pinned rustc and the Rust version table by building `toolchains//:cargo_<v>`, `:sysroot_<v>` (`<v>` = the version of
`rust-toolchain.toml`, `_` for `.`) and `buildrules//rules/rust:pins.bzl` with `buck2` unless `--cargo`, `--rustc`, `--pins` are given. Nothing needs an interpreter.

Reused from kpin: `diag.zig`, `valid.zig`, `cargo_lock.zig`. kpin's crates generator (`cargo.zig`,
`cargo_trim.zig`) belongs to the other Rust engine and is retired here: the contract's engine is `cargo_unit`.
`rules/zig/zig.bzl` is a stand-in `zig_exe`/`zig_test` until the seed track's Zig rules land.

## Tests and coverage

Every `src/*_test.zig` is a `zig_test` (`:<name>_unit`) that the executable is built behind. `src/testkit.zig` runs `main.run` in a temporary directory the way the binary
does, and replays every command line a test runs on copies of that directory: once with output streams that fail (the exit code must not change), and then with the
allocator failing at each place of the code that allocates (once per place, as `Harness.run` says): the command must end, and leave no half-written file. Functions
that take an allocator are swept the same way (`testkit.sweepOom`, `sweepRefusal`), over inputs of many sizes (`growth_test.zig`), because a buffer that grows by half
again fails at a different line for each size of its input.

`:all_unit` is all the test files in one program. Coverage (`:coverage`, held to `coverage_floor.txt`) is measured on it: for the instantiations of a generic function
(`Diag.add`, `Ctx.say`, one per call site) the figure keeps the largest count of blocks that ran in any one test program, so the tests of several files count together only
as one program.

A coverage build counts how often each block ran in one byte that wraps, so a block that ran 256 times reads as one that did not. `zig_cov_runner.zig` sets every non-zero counter to one between tests, so a wrap cannot span tests; it cannot repair a block that ONE test runs 256 or more times. `testkit.saturateCounters`
does that between the iterations of a loop inside a test (a replay or sweep); without it the figure differs by a few blocks from one run of the same tests to the next, and an exact floor would fail at random.
The replays and sweeps allocate from one fixed buffer, reset for each run: from a heap whose addresses change, the runs of one command line did not allocate the same things in the same order, and
the allocation that was failed was not the one that was meant.

What the figure cannot reach, and why (the floor is the number reached, not 99): the error exit of a `try` on an append that always fits in the capacity the previous append
made (no input makes it allocate); the safety-check blocks Zig's debug build appears to emit for an index or an unwrapped optional that cannot fail; code that no input reaches
(the array arm of `val.pyDumps`, which only a flat table reaches; the line after a successful https download in `buckgen` and `npm_cmd`, which needs a server with a certificate
the program trusts); a child that is killed by a signal (`Ctx.spawn`, `Ctx.execReal`).

Any change to a test or to the code can move the figure by a few blocks, and the floor is exact in both directions, so a change that moves it sets the new floor from the failure message.
