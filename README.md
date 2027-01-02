# buildrules (v0 proof of concept)

Hermetic Buck2 rules, Apache-2.0. v0: Rust, Node, Zig, C/C++ and Mojo on linux-x86_64 only.

```text
rules/core        pinned_file (sha256 + size download), run_check
rules/rust        pins.bzl (the Rust version table: RUST_VERSIONS, RUST_DEFAULT, RUST_OLDEST), toolchain.bzl (one toolchain per version), rust.bzl, cargo.bzl
                  (cargo_workspace, cargo_package), cargo_unit.bzl, test_run.bzl, isa_audit.bzl, rustc_launch.zig, bs_runner.zig, sync.bzl (`buildrules sync` on a farm, and `:sync_patch`, its patch), sync_patch.zig,
                  rust_analyzer.bzl (`:rust_analyzer_inputs`, what `buildrules rust-project develop` downloads for rust-analyzer)
rules/isa.bzl     ISA_LEVELS: one table of -march flags (rustc, zig cc, Mojo) and the selects that use it, and DEFAULT_X86_64_LEVEL, every language's level on a platform with none; rules/matrix.bzl: CI matrix transitions
rules/zig, rules/gate, rules/kpin, rules/node, rules/pins
                  generic rules; kpin is pins.toml / npm only
rules/node        node_dist, npm_tarball (one pinned tarball), npm_modules, tsc_*, jest_test, ...; npm.bzl: the front door `npm_package(path = ".")` (docs/contract.md section 13)
rules/npm         the build engine's npm rules (docs/design/npm-from-package-lock.md), which Buck2 does not load: npm_modules, the node_modules tree of a package-lock.json; npm_test and npm_build, a package.json script run in that tree by npm_run (run.zig) without a shell
rules/cxx, third_party/aws-lc   hermetic C/C++ on the pinned zig (binaries carry no debug info and no build path); AWS-LC 1.39.0 (crypto[static-pic]) with prefix, symbol and glibc-floor gates
rules/mojo        mojo_package (docs/contract.md section 12): one `mopm unit build` action per unit of mopm's graph, tests, coverage, `:check`; mojo_launch, prebuilt_unpack
rules/mopm        the pinned mopm (pins.bzl, toolchain.bzl)
rules/postgres    the Postgres fixture of the Rust tests: pins.bzl (Postgres 17 and its conda-forge closure), pg_prefix (one tree of them), pg_run (a private
                  server for one test run, on a Unix socket in the action's TMPDIR, or /tmp when that is too long)
rules/coverage    kcov v42 built from source and the coverage path tools, cov_run, cov_summary; branch/: the branch coverage of Mojo tests (cov_branch, the IR classifier, the LLVM pieces)
rules/affected    the affected-target selector (README.md in it, docs/contract.md section 15): the files of a change -> the targets a pull request check builds; a consumer keeps a thin `affected.bxl`
cli/              the `buildrules` command line (Zig): init, cargo new/init/adopt, sync, check, npm sync/check, mojo sync/check, rust-project develop/check, and build, test and run through a runner (cli/build). The unit-graph generator is part of it
farmrunner/       the build engine's C library: the farm runner (engine/client), its input tree encoder, and the affected targets of an edit (engine/query) and their predicted keys behind a C ABI, farmrunner.h and libfarmrunner (farmrunner/README.md, farmrunner/docs/engine-api.md)
graphstore/       the graph table library (Zig): the KGTBL001 table format (graphstore/docs/table-format.md), its writer, range-read reader and merge iterator; the manifest, head pointer and reader of a graph in an object store (graphstore/docs/manifest-and-head.md); leveled compaction (graphstore/docs/compaction.md); the reader's and writer's C ABI, graphstore.h and libgraphstore (graphstore/docs/capi.md)
rules/platforms.bzl   the execution platforms: remote by default (properties come from .buckconfig.local), local on request (`-c buildrules_re.mode=local`, docs/contract.md section 14)
toolchains/       the `toolchains` cell: rust_toolchains(), cxx_toolchains(), mopm_toolchains(), mojo_toolchains() (the last from mopm's graphs)
platforms/        linux_x86_64, linux_aarch64 and macos_aarch64 (the other hosts: pins only, docs/pins.md), linux_x86_64_v1..v4 and linux_armv8_*, linux_x86_64_rust_<v>; platforms/exec (the execution platforms: agnostic + one per ISA level)
tools/release     the release tool (Zig): version, deterministic source archive, checks, GitHub release, the release page (RELEASING.md); tools/scrub: the public-repository scrub
tools/stage       the beta and gamma stages of the release (Zig): hello-world repositories that consume the candidate as a user does, and our own repositories on the farm
tools/channels    the build half of the release channels (Zig): the .deb, the apt index of a .deb and the Homebrew formula, byte for byte (vendored from the sibling tool's release; RELEASING.md)
tools/deploy      the deploy half (Zig): the signed apt index and its upload, and the pull request that adds the formula to the tap; both do nothing until their settings are made (RELEASING.md)
packaging/deb     the metadata of the command line's .deb (control fields, copyright, lintian overrides)
beta/             the files and commands (STEPS) of those hello-world repositories, per language; not built by //ci:all (README.md in it)
ci/               the CI matrix (`buck2 build //ci:matrix`): examples on the default and oldest Rust, both zigs, ISA default, v1 and v3, the refusals, examples/crates, examples/gitcrates;
                  `//ci:mojo`: the Mojo examples; ci/negative known defects; `//ci:no_shell`: the lint that keeps shells and busybox out of the rules (ci/no_shell_allow.tsv lists what is left)
AGENTS.md         the rules every change is written and reviewed against; CLAUDE.md imports it, `//ci:agents_check` holds its shared core to ci/shared_core.md
docs/             docs/why.md (the argument and the design) and docs/how.md (the manual);
                  docs/getting-started.md (RULES.toml, a RULES file, build, run and test with no farm) and the pages it links;
                  docs/contract.md, docs/pins.md, docs/cxx_defects.md; docs/docs.toml lists them and this page for the documentation site,
                  `buck2 build //:docs`: every block classified, the blocks that run run, then the site written (the docs tools of tools/docs, built here)
infra/            the hosting stack of the buildrules.dev site (CDK), whose steps a person runs
examples/hello    rust_binary + rust_library + rust_test (welded) + run_check
examples/isa      Rust and C built at an ISA level; isa_audit reads the machine code for ymm
examples/crates   a workspace of its own (the cell `crates`) with crates.io dependencies: a build script (cc) that compiles zstd and a crate that links it;
                  a member with a dev-dependency on itself, and a member build script reading the metadata of dependencies with `links`;
                  `buck2 build //ci:crates` lints and tests it and proves its generated files are what `buildrules sync` writes (no network: the crates Cargo.lock pins, fetched by hash)
examples/gitcrates a workspace of its own (the cell `gitcrates`) whose dependency is a git repository pinned by commit (thiserror: a build script and a proc-macro);
                  `buck2 build //ci:gitcrates` lints and tests it and proves its generated files are what `buildrules sync` writes (no network: the commit's archive, fetched by hash)
examples/p4ws     std-only crates for the build-script contract (links/DEP_*, undeclared reads), in the unit-level form
examples/unpinned a table for a Rust nobody pins: cargo_package must refuse it (rules/rust/refusal.bzl)
examples/mojo     ws: app -> util -> base (workspace members) and a registry package with a native C library; registry/cnative: its publisher's side
```

Build (copy .buckconfig.local.example to .buckconfig.local first; actions run on the remote-execution farm it names):

```sh no_run
buck2 build examples/hello:hello_runs
```

Without a farm, opt in to running every action on this machine, with the same pinned toolchains (docs/contract.md section 14):

```sh no_run
buck2 build -c buildrules_re.mode=local examples/hello:hello_runs
```

`.github/workflows/ci.yml` does that on GitHub's hosted runners (a pull request builds the targets its change can affect, `ci/pr_targets.bzl`); `.github/workflows/release.yml` calls it for every push to main, then the beta stage (`beta.yml`: hello-world repositories per language built as a user would, twice) and the gamma stage (our repositories on the farm), and releases a green one automatically (RELEASING.md: a tag and a source archive with its sha256; no binaries). `//ci:workflow` checks the three workflows.

`rust-toolchain.toml` selects the Rust version (1.95.0 here); `rules/rust/pins.bzl` holds every version buildrules can fetch (1.95.0 default, 1.85.0 oldest),
and `buildrules-pins.toml` adds your own (docs/contract.md section 6).
The buck2 binary is the release pinned in `tools/buck2` (dotslash file); `./buck2` is its gitignored extraction.

## Using it from another repository

```text
[cells]
  buildrules = buildrules-ext          # a git external cell needs no directory
  toolchains = toolchains
[external_cells]
  buildrules = git
[external_cell_buildrules]
  git_origin = <the repository>
  commit_hash = <the commit>
[parser]
  target_platform_detector_spec = target:<root>//...->buildrules//platforms:linux_x86_64 target:buildrules//...->buildrules//platforms:linux_x86_64 target:toolchains//...->buildrules//platforms:linux_x86_64
[build]
  execution_platforms = <root>//platforms/exec:exec
```

`buildrules init` writes this. `toolchains/BUCK`: `rust_toolchains()` (cargo_unit), plus `cxx_toolchains()` if C/C++ rules are used;
`platforms/exec/BUCK`: `buildrules_execution_platforms(name = "exec", linux_x86_64 = "buildrules//platforms:linux_x86_64")`.
The worker properties come from `[buildrules_re]` in the root `.buckconfig.local`.

## Registry crates whose build script a buildrules target replaces

`third_party/buildrules/overrides.json` (hand-written, read by `buildrules sync`): per `name version`, `why` (required),
`drop_build_script`, `cfgs`, `native_deps` (static archives a binary or test links) and `patch` (copy / sub / add on the
unpacked crate, `rules/rust/crate_patch.zig`). The example is `aws-lc-sys` -> `//third_party/aws-lc:crypto[static-pic]`.
Every other build script runs as it is, under `rules/rust/bs_runner.zig` (`examples/crates`: zstd-sys). A `cargo_package(extra_srcs = [...])` names files
outside the package that `#[path]`, `include_str!` or a build script reads (exported with `mode = "reference"`), or files of the package outside what
a unit sees (docs/contract.md, "What each unit of a member sees"); `stamp_env` and `stamp_rustc_env` give a build script a commit as an input in place of
`git rev-parse`; a `[[bin]]`/`[[test]]` whose path is in another top directory than its kind's (`tests/bin/hook.rs`, `tools/main.rs`) has that directory
as a source; every unit is compiled with `CARGO`, the pinned cargo. `examples/crates` holds a fixture of each: proc-macros (serde_derive, clap_derive,
tokio-macros), a protox and tonic-prost-build build script, a stamp and a `#[path]` outside the crate, a `[[bin]]` under `tests/` and a test that runs
`env!("CARGO")` (hook).

## The front door (`cargo_workspace`, `cargo_package`)

```text
BUCK                      cargo_workspace(path = ".")      :check, :lint :typecheck :debug :test :release :coverage, one target per action, :rust_analyzer_inputs
crates/<m>/BUCK           cargo_package(path = ".")
buildrules.bzl            written by `buildrules sync`: binds the table to the two macros
buildrules.lock.bzl       the generated table: units, lints, policy, manifest hashes; pure data
third_party/buildrules    the registry and git units (BUCK, crate_sizes.tsv, git_archives.tsv), generated
rules/rust/cargo.bzl      the macros; rules/rust/cargo_unit.bzl the one rule behind every unit
```

Per member: `:lib`, `:bin` (if any), `:debug`, `:release`, `:test` (one `.passed` marker per cargo test target), `:lint` (clippy-driver, the
member's `[lints]`, `clippy.toml`, `-D warnings` by policy), `:typecheck` (the pinned rustc to metadata only, as `cargo check`: no clippy), `:flycheck` (the same runs as rustc's JSON diagnostics, for an editor's check on save), `:coverage` (llvm-cov's line and branch figures of the member's sources under its own tests; `:coverage_floor` holds them to a `coverage_floor.txt`), `:sources` (the package's files) and one target per action named in
`[workspace.metadata.buildrules]` / `[package.metadata.buildrules]` (`actions = { ci = ["lint", "test"] }`). Every step carries the workspace's `:check`
as a validation: a Cargo.toml, Cargo.lock or rust-toolchain.toml that differs from what the table was made from is red, and no compile
action takes a Cargo.toml as an input. Doctests are out of v0. A package that declares `postgres = { url-env = "NAME" }` in the same tables runs
each of its tests with a private Postgres (rules/postgres: the pinned Postgres 17 from conda-forge, started on a Unix socket for that one run, its URL
in `NAME`, stopped after it; examples/crates/crates/pgdemo). A package that names a test target in `test-timeouts = { <target> = <seconds> }`
gives that test's run an explicit time limit, its action's own timeout.

## The contract

`docs/contract.md` is the contract between the rules, the generator and the `buildrules` command line (load paths, generated files,
table schema, `[*.metadata.buildrules]`, `rust-toolchain.toml`, the `.buckconfig` that `init` writes, exit codes). The command line and the generator
are Zig (`cli/`); nothing needs Python or any other interpreter.

Each command prints its flags and its exit codes with `--help`. `buildrules check`, the offline gate:

```sh
buildrules check --help
```

```output
usage: buildrules check [--dir DIR]

  --dir DIR   the repository root (default .)

Exit codes: 0 in sync, 1 stale or refused (each problem is printed with the fix), 2 usage.

```

The build runs this block with the `buildrules` of the same commit and compares what it prints with the output above, byte for byte
(`//:docs_blocks_README`, docs/docs.toml).

## Cells

The rules are used as a cell of another repository. facebook/buck2#683 (a `.bzl` file's types are distinct per loading cell) bites transitive
sets only: a tset declared in a rules cell fails when a second cell uses it. Providers made of lists, dicts and artifacts cross cells, so the rules here
use no tset (rules/mojo/providers.bzl says so), and a rules cell can sit next to any number of consumers. The earlier probes of this (nested projects with a
pinned external cell) were removed with their home-path origins; `examples/crates` is a second cell of this repository that builds with these rules.

## Before a push

`buck2 build //tools/scrub:scrub` reads every file of the repository and is red on a date before 2026-09-01, a personal name, an email, a home path,
a private host, an IP address, an endpoint, private-infrastructure vocabulary or the name of the project this one grew out of (tools/scrub/README.md).
