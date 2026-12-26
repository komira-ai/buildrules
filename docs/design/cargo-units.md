# Cargo units: Rust crates built with no generated file in the tree

Status: design. Of the order of work in section 5, tasks 1 to 4 and 11 are built (`buildrules cargo units`; `cargo_shape`, section 3.3;
`:cargo_sources`, the graph targets and `:units` of `cargo_workspace(members = [...])` in the two example cells, sections 3.1, 3.2 and 3.4,
with the test of section 3.3, `rules/rust/tests:cargo_graphs_shape`; `:units_check`, section 4, check 1, `rules/rust/units_check.zig`; and
the graph targets and `:units_<platform>` of linux-arm64 and macos-arm64, each graph made on linux x86_64, the one host whose cargo is
pinned, `rules/rust/tests:cargo_graphs_platforms`); and so is task 9 as far as Buck2 allows: `:rust_analyzer_inputs` carries `units.json` and
`rust-project develop` reads its units and rows from it, held equal to its output over the table by `rules/rust/tests:rust_project_units`,
while the inputs still pick the targets they build from the table, by label, until the anonymous units of task 7. Tasks 5a, 5b, 6a and
6b are built in the engine and `rules/rust/unit_attrs.bzl`; tasks 7 and 8b are built for the engine, which reads `cargo_units = dynamic`
from RULES.toml (`rules/rust/derived.bzl`, held to the table form over both example cells by `engine/anon/examples/cargo_examples_test.zig`
and `engine/anon/examples/cargo_lint_examples_test.zig`), while Buck2 keeps the table form until the cutover; so is task 8a, `:test` and its one test
command, `rules/rust/rust_tests.zig`, held to the table form's test runs by the first of these; and task 8c, `:coverage`, `:coverage_floor` and
the named actions of the line (`cargo_package(actions = {...})`, question 5 (a)), held to the table form's coverage by
`engine/anon/examples/cargo_coverage_examples_test.zig` and `engine/anon/cargo_coverage_step_test.zig`. Nothing else is. Section 6
holds the questions that need an answer before the rest starts.

The aim: a Rust crate is one `cargo_unit` target per rustc unit, and the build works those targets out from `Cargo.toml` and
`Cargo.lock`, so no file that a tool derives from the tree is committed. That aim and the tree today disagree: `buildrules sync` writes
`buildrules.lock.bzl` and `third_party/buildrules/` and they are committed, because Buck2 builds the Rust examples from them. This design
keeps them until Buck2 is switched off and adds no new derived file in the meantime (question 10).

The engine has dynamic outputs (`engine/dynamic`) and anon targets with artifact promises (`engine/anon`), as Buck2 has them.
Where the design needs more of them than Buck2 offers, it says so (sections 3.6 and 3.7, questions 11 and 12).

## 1. The end state

### 1.1 What a person writes

Cargo's own files, written by a person or by cargo:

| file | written by | what it holds |
|---|---|---|
| `Cargo.toml` (the virtual workspace) and each member's `Cargo.toml` | the person, or `cargo new` | packages, dependencies, features, profiles, and the `[*.metadata.buildrules]` policy of `docs/contract.md` section 5 |
| `Cargo.lock` | cargo, with the network, when the person adds or updates a dependency | the resolved versions and the sha256 of every crates.io package |
| `rust-toolchain.toml` | the person | the exact Rust version |

One line in the build file of each package. The symbols come from the `globals` file that `RULES.toml` names (`docs/rules-toml.md`,
"globals": "Each build file can use the symbols that this file exports, with no `load()`"):

```text
# RULES at the workspace root
cargo_workspace()

# crates/hello/RULES
cargo_package()
```

(During side by side the root line also names the members, `cargo_workspace(members = ["crates/*"])`; question 4.)

Two more files are kept. Neither is derived from the tree; questions 1 and 3 settle where they live:

- the record of each git dependency's archive (today `third_party/buildrules/git_archives.tsv`): the sha256, size and top directory of
  GitHub's archive of a pinned commit. `Cargo.lock` has no hash for a git package, so this is measured once, with the network, and never
  rewritten. It is a lock, like `Cargo.lock`, not an output of the tree.
- the overrides of registry crates (today `third_party/buildrules/overrides.json`): hand-written, a `why` for each.

### 1.2 What the build derives

From those files alone, inside a build:

1. the list of every package `Cargo.lock` pins, and each one downloaded by its sha256;
2. cargo's unit graph for each member and verb (`build`, `test`, `build --release`), from the pinned cargo run as an action with no
   network;
3. one normalised description of every distinct unit, `units.json`: the content that `UNITS`, `MEMBERS`, `PACKAGES` and `WORKSPACE` of
   today's `buildrules.lock.bzl` hold, with the same unit ids;
4. one `cargo_unit` target per unit, declared as an anonymous target by the analysis of the member target that needs it, with one
   `crate_src` per registry crate or git commit beside it.

A person never sees a file for any of these. `buck-out` and the store hold them.

### 1.3 What goes away

| file or target today | why it is not needed |
|---|---|
| `buildrules.lock.bzl` | `units.json` is an action output |
| `buildrules.bzl` | the macros come from the `globals` file and take no table |
| `third_party/buildrules/BUCK` | its `cargo_unit` and `crate_src` targets are anonymous targets |
| `third_party/buildrules/crate_sizes.tsv` | a crate is downloaded by the sha256 of `Cargo.lock` alone, as `cargo_sync` already does (question 2) |
| `:check` (the stale-table validation), the table rows of `buildrules check`, `sync --check`, `:sync_check`, `:sync_patch` | no table is committed, so none can be stale |
| `buildrules sync` writing glue | `sync` keeps only what needs the network: measuring a new git archive (cargo itself updates `Cargo.lock`) |

`toolchains/rust_pins.bzl`, which `sync` renders from `buildrules-pins.toml`, is derived too; question 8 asks what replaces it.

## 2. What this replaces

`buildrules sync` runs the pinned cargo outside the build and commits what it learns (`cli/src/sync.zig:1-4`):

> `buildrules sync`: cargo's files in, the generated table and the glue out [...] cargo (the pinned one) captures `--unit-graph` JSON
> per member and verb; the generator (unitgen.zig and buckgen.zig, part of this program) turns Cargo.lock, the manifests and the graphs
> into buildrules.lock.bzl, third_party/buildrules/crate_sizes.tsv and third_party/buildrules/BUCK.

It is committed because of `rules/rust/cargo.bzl:16`:

> Starlark cannot read TOML and a `load` cannot name a computed path, so the table is passed in as a value.

The cost is in `docs/why.md` section 5.2: a person must run `sync` after changing a manifest, and two layers (`buildrules check` and the
`:check` validation) exist to make forgetting loud.

The committed sync output of this repository's two Rust example cells is 16,264 lines (`git ls-files examples/crates examples/gitcrates`
filtered to `buildrules.lock.bzl`, `buildrules.bzl`, `third_party/buildrules/*` and `toolchains/rust_pins.bzl`, then `wc -l`;
measured). `examples/crates/third_party/buildrules/BUCK` holds 268 `cargo_unit` and 92 `crate_src` calls, and the table beside it 339
units for 10 members (`grep -c` of `^cargo_unit(`, `^crate_src(` and `"crate":`; measured).

What this design keeps as it is:

- the unit graph comes from cargo; "buildrules does not re-implement Cargo's resolver or feature unification" (`docs/why.md` 5.3);
- the unit id `<crate>-<version>:<10 hex>`, "the content address of its body" with the ids of its dependencies
  (`cli/src/unitgen.zig:4-7`), and `-C metadata=` set to that hash (`rules/rust/cargo_unit.bzl:195-196`), so a unit's rlib is the same
  whichever member or verb needs it;
- `cargo_unit` and its modes (`build`, `test`, `run-custom-build`, `lint`, `typecheck`), `bs_runner` and the build-script contract,
  `rustc_launch`: what one unit runs does not change;
- the offline staging of `cargo_sync` (`rules/rust/sync.bzl:1-14`): list what `Cargo.lock` pins, download each file by its hash in a
  dynamic step, run cargo against those files only (`cli/src/sources.zig`), with the two fixes for git sources it already has: a git
  workspace member's manifest made to name its own workspace in the checkout, and a package held twice in a checkout laid out from the
  manifest cargo's own walk takes (`cli/src/cargo_walk.zig:1-17`).

## 3. How

### 3.1 The targets of one workspace, and what depends on what

```text
//:cargo_sources          list what Cargo.lock pins; a dynamic step downloads each by sha256        -> sources/
//:cargo_shape            the manifests, Cargo.lock, rust-toolchain.toml, .cargo/config.toml and
                          the names (not bytes) cargo's target discovery looks at                  -> shape/
//:graph_<member>_<verb>  the pinned cargo --unit-graph for one member and verb                    -> <member>.<verb>.json
//:units                  the generator over every graph                                           -> units.json
//crates/hello:lib ...    a dynamic step over units.json: one anon cargo_unit per unit it needs
```

Each line is its own target with its own result. `:cargo_shape` depends on every member's `:sources`; `:cargo_sources` on `Cargo.lock`
and the git record; each graph target on `:cargo_shape` and `:cargo_sources`; `:units` on the graphs; a member target on `:units` and
on the `:sources` of the members (question 9). No member target depends on `:cargo_shape` directly, so a change that stops at
`units.json` stops there (section 3.8).

The first five are ordinary rules with ordinary actions. Buck2 builds them as it builds `cargo_sync` today; that is what lets the check
of section 4 run long before the engine can analyse anything.

### 3.2 The sources of `Cargo.lock`

The first two steps of `cargo_sync` (`rules/rust/sync.bzl`), split out of it:

1. an action runs `buildrules sync --list-sources`, which reads `Cargo.lock` and the git record, runs no cargo, and writes
   `{"sources": [{file, url, sha256, size}]}` (`cli/src/sources.zig`): a crate's `size` is `null`, a git archive's comes from the record;
2. a dynamic step downloads each file by its sha256 (and size when there is one) into `sources/`, as `_fetch_impl` does today
   (`rules/rust/sync.bzl:40-52`). A download whose bytes are not the pinned ones fails, naming the URL and so the crate.

In the engine the download is the `fetch` module's ("pinned downloads, checked against their pin before anything is stored",
`engine/README.md`); a download with no size needs a size limit there (question 2). Nothing here reads a member's source files, so an
edit to code never runs it again.

### 3.3 The shape of the workspace

`cargo --unit-graph` compiles nothing. It reads every manifest of the workspace, `Cargo.lock`, `.cargo/config.toml`, and the names of
the files its target discovery looks at (`src/lib.rs`, `src/main.rs`, `src/bin/`, `tests/`, `examples/`, `benches/`, `build.rs`), and
checks that an explicit `path` of a `[lib]`, `[[bin]]` or `[[test]]` exists. A Zig tool, run as an action over the root's files and the
members' `:sources` (each member declares that filegroup today, `rules/rust/cargo.bzl:450`), copies those files and writes an empty file
for each discovery name, into `shape/` (`rules/rust/cargo_shape.zig`, which says which names, and the rule `cargo_shape` of
`rules/rust/shape.bzl`; `examples/crates` and `examples/gitcrates` declare `:cargo_shape`, and `rules/rust/tests:cargo_shape_tree` holds
each against its full tree). A workspace path package that is not a member is refused today ("every workspace package must
be listed in `members`", `docs/contract.md` section 9), so the members' files are all there is.

That cargo reads no other bytes is a fact of the pinned cargo, not a promise of cargo's: it is checked, not assumed. The test of task 3
builds each example cell's graphs twice, over `shape/` and over the whole tree, and requires them byte for byte equal; a cargo bump that
starts reading a file's bytes turns it red. The cargo version the check was made with is written beside the pin.

This action runs again after every edit, and it is cheap. Its output changes only when a manifest, the lock, the toolchain file, a
cargo config or the set of discovery names changes.

### 3.4 The unit graphs and the generator

One action per member and verb, as `sync` runs them now (`cli/src/sync.zig:338`):

```text
cargo build|test|build --release -p <member> --locked --offline --target <triple> -Z unstable-options --unit-graph
```

under `RUSTC_BOOTSTRAP=1` and a `CARGO_HOME` of its own, in a staged copy of `shape/` whose cargo config replaces crates.io and each git
source with the directories of `sources/` (`sync --sources` does this today, `cli/src/sources.zig`). Inputs: `shape/`, `sources/`, the
pinned cargo and rustc of the workspace's Rust version (`toolchains//:cargo_<v>` and `:sysroot_<v>`, as `cargo_sync` uses). It stays one
invocation per member and verb, not one `--workspace` run: cargo unifies features over the packages it is asked to build, so `-p
<member>` is what makes `:debug` the build `cargo build -p <member>` makes. The graphs run in parallel.

Then `:units` runs the generator over every graph: a new verb of the `buildrules` program,

```text
buildrules cargo units --graphs DIR --shape DIR --pins FILE --overrides FILE --out units.json
```

which does what `unitgen.zig` does now: content ids, relative paths, `links` read from the manifests (the unit graph does not carry
it), member policy and lints, the toolchain record, and the refusals of `unitgen.zig` (incremental, alternate registries, a public or
noprelude edge). The refusals that `buckgen.zig`'s `emitUnit` makes today (lto, a codegen backend, rpath and split debuginfo, a crate
type not in v0) move into it, since no BUCK file is emitted any more, and so does the edge check of `unit_deps`
(`rules/rust/cargo.bzl`: "The same edge listed twice is taken once", and `two dependencies named <name>` for two different units): a unit
is shared by members, so its refusal is made once, here.

A refused unit does not fail the whole workspace: `units.json` records it under `refused` with its message, and a member target fails
only when the units it needs include a refused one. A cargo failure of one graph (a manifest cargo will not load, a lock out of date)
fails that graph's target, and so `:units`; cargo loads the whole workspace for every `-p`, so such a failure is workspace-wide anyway.

`--locked` means no action changes `Cargo.lock`. An edit that needs a new resolution fails with cargo's own message, and the person runs
cargo with the network (`cargo update -p <name>`, or any cargo build) to update the lock, as in any cargo project.

### 3.5 `units.json`

The fields of today's table, as JSON, under one schema number:

```text
{
  "schema": 1,
  "rustc": "1.95.0",
  "host": "x86_64-unknown-linux-gnu",
  "target": "x86_64-unknown-linux-gnu",
  "toolchain": { ...the TOOLCHAIN record... },
  "workspace": { ...WORKSPACE... },
  "packages":  { "<member>": { ...a PACKAGES row... } },
  "members":   { "<member>": { "build": { "roots": [...], "units": [...] }, "test": {...}, "release": {...} } },
  "units":     { "<crate>-<version>:<10 hex>": { ...a UNITS body... } },
  "refused":   { "<crate>-<version>:<10 hex>": "<the refusal, as the generator words it>" },
  "sources":   { "<crate>-<version>": { "url": "...", "sha256": "..." },
                 "<repo>@<commit>":   { "url": "...", "sha256": "...", "size": 0, "top": "..." } },
  "overrides": { "<crate> <version>": { ...the entry of the overrides file... } }
}
```

Only rules of this repository read it, and it is never committed or released, so its schema changes with the rules that read it. The
unit bodies and ids of linux-x86_64's units.json are byte for byte the table's today; section 4 checks that. There is one units.json
per release platform (task 11), each naming its `host` and `target`; a unit compiled for another triple than `x86_64-unknown-linux-gnu`
(the target's for a target-side unit, the host's for a build script or proc macro) has a `triple` field in its body, so its id is
another, and no other body changes. It carries no absolute path, as the table carries none
(`cli/src/unitgen.zig:6-7`), so one workspace at two paths gives the same bytes and the same keys.

### 3.6 One `cargo_unit` per unit, declared at analysis time

A member target, `//crates/hello:test` say, declares its outputs when it is analysed: a directory per target, under a fixed name
(`test/`, `lib/`, `bin/`, `lint/`; never a name with a unit hash in it). Its providers are fixed too: `DefaultInfo` names that
directory, and `:test` carries one test command that runs every test binary the directory lists (question 5). It declares one dynamic
step whose inputs are `units.json` and the member's sources. The step:

1. reads `units.json` (an `ArtifactValue`, JSON);
2. takes `members.hello.test.roots`, walks their dependencies, and fails, naming it, if one of them is in `refused`;
3. requests one anonymous target for each unit: rule `cargo_unit`, attributes from the unit's body;
4. fills the declared directory from the results of the root units (each test unit's marker, each library's rlib).

The attributes of each anonymous `cargo_unit`:

| attribute | from |
|---|---|
| `pkg`, `version`, `crate_name`, `mode`, `side`, `crate_type`, `edition`, `root`, `cfgs`, profile fields, `links`, `test_flags` | the unit's body, mapped as `buckgen.zig`'s `emitUnit` maps it today |
| `crate_hash` | the 10 hex of the unit id |
| `src` | a registry or git unit: the anonymous `crate_src` request for its source (`url`, `sha256`, and `size` and `top` for a git archive, from `sources`) |
| `srcs` | a member unit: the member's source artifacts that `globs_for` (`rules/rust/unit_attrs.bzl`) selects for the unit, filtered in the step; for a path dependency on another member, that member's `:sources` (question 9) |
| `deps` | `{extern name: the anonymous request of the dependency unit}`, and `link_deps` for a run depending on a run, as `unit_deps` builds them today |
| `rustc_flags`, `lint_flags`, `deny_warnings`, `conf_dir` | the member's row in `packages`, as `cargo_package` reads them from the table today |
| `extra_srcs`, `stamp_env`, `stamp_rustc_env`, `coverage_branches` | arguments of the member's `cargo_package()` line, as today |

`:lint`, `:typecheck` and `:flycheck` request the same units in their modes (`cargo_package` makes `_lint`, `_typecheck` and
`_flycheck` twins today, `rules/rust/cargo.bzl:500-520`), and `:coverage` requests the target-side units again with `coverage = True`
(the `_cov` twins); their dependencies are the plain build units, so those are shared.

Two requests with equal attributes are one analysis, so a crate that `:lib`, `:test` and `:lint` of one member all need is analysed and
built once. Between members, the same unit has the same attributes; question 7 asks that its result be found in the store, so it is
built once per workspace and not once per member, which is the per-crate cache of `docs/why.md` 5.3.

The Starlark that maps a unit body to `cargo_unit` attributes is today split between `buckgen.zig` (registry and git units, written to a
BUCK file) and `cargo.bzl` (member units, at load time). It becomes one Starlark function that both the dynamic step and the Buck2
macros call, so the two cannot disagree.

**What this needs of the engine beyond Buck2.** Two things, each a question for the owner (11 and 12), and each part of task 5:

- *Anonymous targets requested from a dynamic step.* The dynamic step of the engine is to register actions only for the outputs its
  target declared. Here the step also requests anonymous targets, whose actions and outputs (rlibs, build-script runs) belong to those
  targets and not to the member target. The rule becomes: a dynamic step may request anonymous targets; their outputs are theirs; the
  step's own actions still write only the declared outputs, and a stray output of the step is still refused. This design does not rely
  on Buck2 allowing the same, because Buck2 keeps building from the glue until the cutover (section 4).
- *A dependency named by its request.* A unit's `deps` are other units. An anonymous target's attributes are plain values, labels and
  artifacts, and an unresolved result is not one of them; chaining requests with `.map` would take one round of the dynamic loop per
  level of the unit graph. The engine instead accepts, as an attribute value, another anonymous request (a rule and its attributes). It
  resolves the requests of one step in dependency order within one round, and a dependency enters the requester's attributes digest by
  its own (rule, attributes) digest.

### 3.7 Keys

| target or action | its key covers | runs again when |
|---|---|---|
| list sources | `Cargo.lock`, the git record | the lock or the record changes |
| each download | its sha256 | never, once stored |
| `:cargo_shape` | the root's files and every member's `:sources` | any file of the workspace changes (cheap: it copies manifests and writes empty files) |
| a graph | the digest of `shape/` (so of `Cargo.lock`, every `Cargo.toml`, `rust-toolchain.toml`, the cargo config and the discovery names), `sources/`, the pinned cargo and rustc, the host and target triple, the tool | `Cargo.lock`, a manifest, the toolchain file, a cargo config or a discovery name changes |
| `:units` | the graphs, the overrides, the pins file, the tool | a graph or an override changes |
| a member target | its rule files, toolchain, config keys, `units.json`'s digest, its sources and the sources of the members it lists | `units.json` or a member's sources change |
| an anonymous `cargo_unit` | the target-key ingredients of any target (the digests of the rule's `.bzl` files, the toolchain, the declared config keys, the execution platform) and its attributes digest: the unit body with its dependency requests' digests, the digests of its source artifacts | the unit's sources, flags, rule files, toolchain or dependency units change |

The lock-file digest keys the unit graphs through `shape/`: a change to `Cargo.lock` is a change to its bytes there. A dependency
contributes to a dependent's key its result digest once it is built, so early cutoff does the rest. A manifest edit that leaves
`units.json` the same bytes (a comment, a `description`, a policy key no unit reads) runs `:cargo_shape`, the graphs and `:units` again
and nothing after them. That is what `:check` and `MANIFEST_SHA256` approximate today with a validation. The invariant of
`rules/rust/cargo.bzl:46-48` stays: no compile action takes a `Cargo.toml` as an input.

A one-line edit in a leaf member's `src/lib.rs`: `:cargo_shape` runs and gives the same bytes, so no graph runs. The member targets that
take that member's `:sources` are analysed again and request their units; every unit but the edited crate's has unchanged attributes and
is found, and the edited crate and the units that depend on it are built.

### 3.8 Failures

| failure | where it shows | what the message says |
|---|---|---|
| `Cargo.lock` missing, or out of date with a manifest | the graphs, so `:units` | cargo's `--locked` refusal, and that the fix is a cargo command with the network |
| a download not the pinned bytes | `:cargo_sources` | the URL and the sha256 expected |
| a git dependency not pinned by commit | `:cargo_sources` (the listing) | the refusals of `cli/src/git_source.zig`, with the fix |
| a git commit with no row in the record | `:cargo_sources` | the repository and commit, and `buildrules sync` (with the network) as the fix |
| a unit not in v0 (lto, incremental, a cdylib-only crate, an alternate registry, a public edge) | the member targets that need it | the generator's refusal recorded in `refused`, with the unit id |
| two different dependencies under one extern name | the member targets that need the unit | `two dependencies named <name>`, with both unit ids |
| the members of the root line and of `Cargo.toml` differ (side by side) | `:units` | both lists (question 4) |
| `shape/` gives a graph other than the tree's | the test of task 3 | the member, verb and first differing line |

Each is a failed target with a message; none is a silent fallback.

## 4. Side by side with Buck2 while the committed glue exists

Until Buck2 is switched off, the committed glue stays and Buck2 builds from it, unchanged. The engine and Buck2 read the same build
files (`docs/rules-toml.md`: "The engine accepts `BUCK` because the two build systems run side by side for some time").

Three checks make the two agree before the glue is deleted. The first is a target in the existing build of the example cells (the
`crates` and `gitcrates` groups of `ci/BUCK`), so it adds no job; the other two run in the comparison of the engine with Buck2, not in
the pull-request check:

1. `//:units_check`: builds `//:units` and compares `units.json` with the committed `buildrules.lock.bzl`: the same unit ids and bodies,
   the same members and roots per verb. It needs no engine analysis, so it lands early and finds a difference in the generator long
   before the cutover. It replaces `:sync_check` for the table: a stale table fails it, by unit id. Its negative case is a copy of the
   table with one unit body changed, which it must refuse naming that unit.
2. The actions: for each member target, the engine's anonymous `cargo_unit` actions against Buck2's `cargo_unit` targets of the glue,
   matched by unit id (the labels differ: an anonymous target has no package, Buck2's is in `third_party/buildrules`).
3. The outputs: with the same unit id, `-C metadata`, flags and inputs, a unit's rlib is expected to be the same bytes from either
   system (inferred, not measured); the comparison reports each difference by unit id.

How the build files read in this time: a member's build file stays `load("//:buildrules.bzl", "cargo_package")` and
`cargo_package(path = ".")`, read by both systems. `cargo_package` reads one configuration key, `cargo_units`, with
`read_config("buildrules", "cargo_units", "table")`. Buck2 reads `.buckconfig`, which does not set it, so it gets `table`. `RULES.toml`
declares it in the form of `docs/rules-toml.md` ("config"):

```toml
[config.cargo_units]
type = "string"
default = "dynamic"
doc = "How cargo_package finds its units: table reads buildrules.lock.bzl, dynamic derives them from Cargo.lock in the build."
```

With `dynamic`, `cargo_package` ignores the table it is given and takes the form of section 3.6. The key is in the config digest, so the
two forms have different target keys, as they should. When Buck2 is switched off, one change removes the `load` lines, the key and the
glue together (task 12).

## 5. Order of work

Each task is one pull request under 1,500 changed lines (deleted derived files not counted), with its own tests. The sizes are
estimates from the files they replace (`wc -l` of `rules/rust/cargo.bzl` 676 and `cli/src/buckgen.zig` 548; measured), not
measurements of work done.

| # | task | depends on | size |
|---|---|---|---|
| 1 | `buildrules cargo units`: the generator over a directory of graphs, writing `units.json` with `refused`; the `buckgen.zig` refusals and the `unit_deps` edge check moved in. Tests: for `cli/src/fixture`, the ids and bodies equal the table's; each refusal lands in `refused` with the unit id | - | 900 |
| 2 | `cargo_shape`: the Zig tool and rule. Tests: a code edit gives the same bytes; a new `tests/x.rs`, a manifest edit, a lock edit and a `.cargo/config.toml` edit each change them | - | 600 |
| 3 | the rules `:cargo_sources`, the graph targets and `:units`, in `examples/crates` and `examples/gitcrates`; the test that the graphs over `shape/` equal the graphs over the tree | 1, 2 | 600 |
| 4 | `//:units_check` against the committed table, by unit id, with its negative case; added to the `crates` and `gitcrates` groups | 3 | 400 |
| 5a | engine: a dynamic step may request anonymous targets, whose outputs are theirs (a stray output of the step is still refused); an attribute may be another anonymous request, resolved in dependency order in one round. Tests by name for each rule | the engine's dynamic outputs and anonymous targets | 1,200 |
| 5b | engine: an anonymous target's result stored under its key (section 3.7) and found by another job | 5a, the engine's target key and its stored result records | 900 |
| 6a | one Starlark function from a unit body to `cargo_unit` attributes; `cargo_package` and the tests of `rules/rust/tests` use it under Buck2 | - | 500 |
| 6b | `cargo_unit` and `crate_src` attributes accepted for an anonymous target (plain values, artifacts, requests) | 5a, 6a | 400 |
| 7 | `cargo_package` derived form, part 1: `:lib`, `:bin`, `:debug`, `:release`, chosen by the `cargo_units` key | 3, 5a, 6b | 1,200 |
| 8a | part 2: `:test`, its one test command and per-binary report | 7 | 1,000 |
| 8b | part 3: `:lint`, `:typecheck`, `:flycheck`, `:fmt` | 7 | 900 |
| 8c | part 4: `:coverage` and `:coverage_floor`, and the named actions (question 5) | 8a | 1,000 |
| 9 | `rust-project develop` and `:rust_analyzer_inputs` read `units.json` instead of the table | 3 | 500 |
| 10 | the engine side-by-side comparison of section 4, checks 2 and 3, for the two example cells | 7, 8a | 600 |
| 11 | one set of graphs per release platform (`linux-arm64`, `macos-arm64`): host and target triple inputs of the graph targets, `units.json` per (host, target), and which execution platform runs each | 3 | 800 |
| 12 | the cutover: delete the glue from the example cells and `cli/src/fixture`; `sync` keeps only the git record; drop `:check`, `:sync_check`, `:sync_patch`, the table rows of `check`, the `cargo_units` key and the `members` argument (question 4); drop the two entries of `NO_SHELL_EXCLUDED` (`ci/no_shell.bzl`), the sentence on the generated package in `tools/scrub/README.md` and `gitcrates//third_party/buildrules:files` in `ci/BUCK`; rewrite `docs/contract.md` sections 1 to 4 and 8, `docs/how.md`, `README.md` and `docs/why.md` 5.2 and 5.3 | 4, 8c, 9, 10, Buck2 switched off | 1,400 |

Tasks 1, 2 and 6a can start now, in parallel; 3 and 4 follow. Task 5a waits for the engine's dynamic outputs and anonymous targets,
5b for its target key and result records. Task 12 is last; nothing before it removes a file a person or Buck2 reads.

## 6. Open questions

Each has the options found, what the code says, and a recommendation.

**1. Is the git archive record a derived file?**
`cli/src/git_archive.zig:3-4`: "Cargo.lock pins a git package by commit and records no hash of anything a download could check, so
`buildrules sync` measures one itself." A build has no network to measure one.
Options: (a) keep the record, committed, as a lock: written once per new commit by a command with the network, and "A recorded row is
never rewritten" (`git_archive.zig:8`); (b) let the build fetch the commit unpinned and trust the commit hash alone; (c) refuse git
dependencies.
Recommendation: (a). It records a measurement nothing in the tree can reproduce, as `Cargo.lock` records a resolution. The cost: a person
who moves a git dependency to a new commit runs cargo and then `buildrules sync`, and forgetting the second fails `:cargo_sources` by
name. One verb that runs `cargo update` and measures the archive in one go removes that.

**2. Crate sizes.**
`cli/src/buckgen.zig:6-7`: "The sizes file (`name version bytes` per line) is what a registry download needs besides its sha256." But
`cargo_sync` already downloads crates without one: `_fetch_impl` passes no `size_bytes` when the listing's size is `null`, which it is
for every crate (`rules/rust/sync.bzl:47-50`, "a crate's comes from the server").
Options: (a) download a crate by sha256 alone, as `cargo_sync` does; in the engine, under a size limit that is a flag of the `fetch`
module, refused by name above it; (b) keep `crate_sizes.tsv` committed; (c) read sizes from the crates.io index (the network, unpinned).
Recommendation: (a), keeping the sizes the git record already holds. The sha256 is the pin; a size only bounds a download.

**3. Where do the overrides live once `third_party/buildrules` is gone?**
`cli/src/buckgen.zig:10-11`: overrides are "the one place a registry crate is told apart from what its build script would do".
Options: (a) keep `third_party/buildrules/overrides.json`; (b) move it to the workspace root as `buildrules-overrides.json`; (c) move it
into `[workspace.metadata.buildrules]` of `Cargo.toml`.
Recommendation: (b). One file at the root beside `rust-toolchain.toml`, and the directory named after generated files goes. (c) needs
nested tables in the generator's reader and puts build policy into a file cargo publishes.

**4. How does the root know the members?**
Starlark cannot read `Cargo.toml` (`rules/rust/cargo.bzl:16`), and a glob does not cross into a member's package (`rules/rust/cargo.bzl:449`:
"a glob cannot cross into a member's package"), which is why the root BUCK of `examples/crates` lists each member's `:sources` for
`cargo_sync` today.
Options: (a) `cargo_workspace(members = [...])` with the same entries as `Cargo.toml`'s `members` (plain paths and `dir/*`, the forms
`cli/src/workspace.zig` accepts), compared by `:units` as written, a difference refused naming both; (b) an engine builtin that gives a
rule the subtree of the source tree below its package; (c) one build file for the whole workspace, with no member build files.
Recommendation: (a) while Buck2 runs, because it works in both; (b) for the end state, dropping the argument in task 12, so a new member
is one `Cargo.toml` entry and one `cargo_package()` line. (c) changes every target label (`//crates/hello:test`).

**5. Targets whose existence depends on the unit graph.**
Today `cargo_package` declares at load time, from the table: `:bin` "only if the member has some" (`rules/rust/cargo.bzl:21`); one test
target per test binary; and ":<action>  one per action named in [workspace.metadata.buildrules] / [package.metadata.buildrules]"
(`rules/rust/cargo.bzl:35`). With no table, a build file cannot know these before a build.
Options: (a) a fixed set per member: `:bin` always (empty for a library), `:test` one test target whose command runs every test binary
and reports each by name, and named actions given on the line (`cargo_package(actions = {"ci": ["fmt", "test"]})`); (b) keep named
actions in `Cargo.toml` and have `buildrules` run them as lists of the fixed targets; (c) let the engine declare targets from data.
Recommendation: (a). A target's name is a fact of the build file. What is lost: running one test binary as its own target. (c) makes
the target graph depend on a build, so it cannot be read before building.

**6. What is an anonymous unit called?**
Today a unit's label carries its content hash (`unit_name`, `rules/rust/unit_attrs.bzl`), so it changes with every dependency bump, and
anything keyed by label (a history of action times, a diagnostic, a query) sees a new target each time.
Options: (a) the display name is `<crate>-<version>` with its mode and side, and the hash stays in the key only; (b) the hash in the name,
as today.
Recommendation: (a). The key carries identity; the name is for people.

**7. Is an anonymous target's result shared between jobs?**
If equal requests share one analysis only inside one job, a crate ten members use is built in ten jobs, and only a cache of action
results would save the work.
Options: (a) store an anonymous target's result under its key (section 3.7), so a second job finds it; (b) rely on a cache of action
results by action key; (c) accept the rebuild.
Recommendation: (a), task 5b. It is the per-crate cache of `docs/why.md` 5.3 ("Nothing in the key names the workspace member being
edited. That is the per-crate cache."), moved from a committed target name to a key.

**8. `toolchains/rust_pins.bzl`.**
`sync` renders it from the hand-written `buildrules-pins.toml` (`docs/contract.md` section 3) because Starlark cannot read TOML.
Options: (a) the person writes the extra Rust versions as `.bzl` data, and `buildrules-pins.toml` goes; (b) they move to the
`toolchains` table of `RULES.toml`; (c) leave it until the engine replaces the toolchain cell.
Recommendation: (b) once the engine reads toolchains from `RULES.toml`, (c) until then. It is three lines in each example and off the
path of this design.

**9. Which member sources does a member target take?**
A member unit's path dependency on another member needs that member's sources, and only `units.json` says which members those are.
Options: (a) every member target depends on every member's `:sources` through the `members` list (question 4), so all labels are known
at load time; (b) a dynamic step may add a dependency on a label it computes, recorded in the result for the key.
Recommendation: (a). It needs nothing new of the engine. The cost, stated plainly: an edit in any member changes the inputs of every
member target, so each is analysed again (its step reads `units.json` and requests its units); the units themselves are found unchanged
except those whose sources changed and their dependents (section 3.7).

**10. The committed glue that exists today.**
The glue in `examples/crates`, `examples/gitcrates`, `examples/unpinned` and `cli/src/fixture` is derived from the tree, against the aim
of this design. Deleting it now leaves Buck2 nothing to build Rust from, and Buck2 builds this repository until the cutover.
Options: (a) keep it until task 12, add no new derived file meanwhile, and let `//:units_check` (task 4) replace `:sync_check` as its
freshness check; (b) delete it now and stop building the Rust examples under Buck2.
Recommendation: (a).

**11. Anonymous targets from a dynamic step.**
Section 3.6 needs a dynamic step to request anonymous targets whose actions are not among the outputs the step's target declared.
Options: (a) allow it, with the rule of section 3.6 (their outputs are theirs; the step's own stray outputs are still refused), in the
engine only; (b) no anonymous units: the member's step registers every unit's actions itself, as plain actions writing into one declared
directory keyed by unit id.
Recommendation: (a). (b) gives every member its own copy of every shared crate's actions, with no per-crate result to share between
members and no per-unit target to compare with Buck2's (section 4).

**12. A dependency between anonymous requests.**
Options: (a) an attribute may be another anonymous request, resolved in dependency order within one round (section 3.6); (b) chain
requests with `.map`, one round of the dynamic loop per level of the unit graph, under the engine's cap on rounds.
Recommendation: (a). (b) ties the number of rounds to the depth of the crate graph and leaves the attributes digest of a unit to be
defined over results rather than requests.
