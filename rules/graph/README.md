# graph

The `[graph]` sub-target of every library rule: what the knowledge graph needs to know about a library's sources, made by one action of the `graph_index` driver
(tools/graph_index) that runs an indexer over them.

    buck2 build //graphstore:table[graph]

| file | what it is |
|---|---|
| `graph.bzl` | `GRAPH_ATTRS` (the attributes of a rule that has a `[graph]`), `graph_sub_targets` (the action and the sub-target, called by each rule's implementation) and `dep_public_syms` (the `public.syms` of a dependency's `[graph]`, or None) |
| `checks.bzl` | `LIBRARY_KINDS` (which rules make libraries), `check_library_graph` (a library has a `[graph]`) and `check_graph_command` (every word of the action's command is a known flag or its value), as functions that take `refuse = fail` |
| `fallback.bxl` | the command of the fallback: the same outputs made by BXL from the configured graph, without the rules, what the sub-target is measured against (below) |
| `fallback.bzl` | the fallback's code, `fallback_index`, which ci/graph.bzl also runs to hold its outputs equal to the sub-target's |
| `tests/BUCK` | the refusal tests of `checks.bzl`, `//rules/graph/tests:all` |

## What a `[graph]` holds

The default output of `<lib>[graph]` is the directory `<name>.graph/files`: one `<source name>.kgfi` for each indexed source, named by its repository path
(`graphstore/table.zig`). Beside it, `<lib>[graph][public.syms]` is `<name>.graph/public.syms`, the symbols the library makes public, and `<lib>[graph][key]` is
`<name>.graph/graph.key`, the digests of the action's inputs: the indexer, each source, the `public.syms` of each direct dependency and the documentation JSON (tools/graph_index/README.md
has the formats). The action's category is `graph_index` and its identifier is the target's name.

The action reads, besides the indexer, the sources of the library and the `public.syms` of its direct dependencies, and nothing else of a dependency: a dependency's sources and its
compiled library are not inputs. A change to a dependency that leaves its public symbols as they were leaves the key of the library, and the action's own key, as they were. Every
input is named by a flag of the command (`--src`, `--src-tree`, `--dep-syms`, `--doc-json`, `--indexer`); the rule adds no hidden input. `check_graph_command` holds every word of the command to a known flag; it reads the command's words, so it cannot see an input
added beside them, and the driver refuses any file the indexer reports reading that no flag declared.

`graph_indexer` (a target with `RunInfo`) replaces the default indexer (`//tools/graph_index:syntactic`, a scanner of definitions that needs no compiler); `graph_doc_json` names the
documentation JSON of the library. The tools are executables of the execution platform's own kind (`graph_index_for_host`, `syntactic_for_host`).

## Which rules have it

| rule | language | sources | dependencies |
|---|---|---|---|
| `zig_module` (rules/zig/zig.bzl) | zig | `src` and the `.zig` files of `imports` | `deps` |
| `rust_library` (rules/rust/rust.bzl) | rust | `crate_root` and the `.rs` files of `srcs` | `deps` |
| `cargo_unit` in mode `build` that is an `rlib` or a `proc-macro`, not a build script (rules/rust/cargo_unit.bzl) | rust | the `.rs` files of `srcs`; a registry or git crate: the `.rs` files of the unpacked package, as a source tree named `<package>-<version>` | `deps` that are crates |
| `:lib_ungated` of `mojo_package`, the rule `mojo_unit_rule` of kind `lib` (rules/mojo/unit.bzl) | mojo | the `.mojo` files of `srcs` | `deps` |
| `:lib`, `mojo_gated_lib_rule` | mojo | the `[graph]` of `:lib_ungated`, as it is: it does not wait for the tests | |
| `:prebuilt_<import>`, `mojo_prebuilt_rule` | mojo | none: a registry package has no source to index, so its `public.syms` is empty and its key does not follow the pinned archive (a new version of the package changes no dependent's key) | `deps` |
| `native_archive`, with `native_static` and `native_library` (rules/cxx/native.bzl, rules/native/defs.bzl) | c | the C and C++ files of `graph_srcs`: `srcs`, `hdrs` and `exported_headers` | `needs` (`deps` and `exported_deps` of `native_library`) |
| `native_library_rule` (rules/native/library.bzl) | c | the `[graph]` of its archive, forwarded | |
| `c_shared` (rules/cxx/defs.bzl) | c | `src` | |

A binary, a test and a build script have none. `LIBRARY_KINDS` in `checks.bzl` is this table as data: the rule's name, and for a rule that is only sometimes a library the attributes that
make it one (a `cargo_unit` is one in mode `build` with a crate type of `rlib` or `proc-macro` and no build script name; a `mojo_unit_rule` is one when its kind is `lib`).

## Adding a library rule

Add `**GRAPH_ATTRS` to the rule's attributes, put `graph_sub_targets(ctx, language, srcs, deps)` in the `sub_targets` of its `DefaultInfo`, add the rule to `LIBRARY_KINDS` (a library
without a `[graph]` is refused by the CI check, ci/graph.bzl) and to this table.

## The BXL fallback

`fallback.bxl` makes the same outputs from outside the rules, the way a rule that cannot be changed would get them: it reads each library's sources and dependencies from the
configured build graph and runs the same driver, with the default indexer, in actions of its own. It reads Zig modules, `rust_library` and native archives; the
documentation JSON is the file a library's `graph_doc_json` names, and a dependency on a `native_library` is read as its archive, whose `[graph]` the rule forwards. The
code is `fallback.bzl`; `fallback.bxl` is its command.

    buck2 bxl //rules/graph:fallback.bxl:index -- --target //graphstore:table --target //examples/hello:hello_lib

It prints, per library, the paths of its `public.syms` and `graph.key`. It cannot see what only a rule knows: a generated source is not in the configured graph, so a library
built from one (`//cli:buildrules_version`, whose `version.zig` is written by `cli_version`) is indexed without it. The sub-target has every source, because the rule hands
the driver the artifacts it compiles.

### Measured on 20 libraries

The libraries: `//cli:buildrules_version`, `//engine/actions:actions`, `//engine/analysis:analysis`, `//engine/attrs:attrs`, `//engine/client:client`,
`//engine/config:config`, `//engine/dynamic:dynamic`, `//engine/fetch:fetch`, `//engine/key:key`, `//engine/query:query`, `//engine/rules_toml:rules_toml`,
`//engine/select:select`, `//engine/toml:toml`, `//engine/tset:tset`, `//examples/hello:hello_lib`, `//examples/isa:isa_lib`,
`//examples/mojo/copy_of_cshim:native_shim`, `//graphstore:buck2_graph`, `//graphstore:graph` and `//graphstore:table` (17 Zig modules, two Rust libraries, one native
archive). The sub-target is `buck2 build <each>[graph][public.syms]`; the fallback is the `buck2 bxl` command above with the 20 `--target` flags. Every run is on the
build farm (`local: 0`); the run id is the Buck2 build id of the command.

| run | path | wall time (s) | commands | run id |
|---|---|---|---|---|
| daemon of the checkout, tools built | sub-target | 26.6 | 21 (cached: 3, remote: 18, local: 0) | `6bdbe26a-dce0-4df2-8f85-fbcd4f4a3d98` |
| daemon of the checkout, tools built | fallback | 30.2 | 48 (cached: 30, remote: 18, local: 0) | `7dc3127f-c5e1-4cfa-b45a-833ef1ecb2ac` |
| new daemon, remote cache on | sub-target | 428.1 | 71 (cached: 0, remote: 71, local: 0) | `3daafa8c-a4a9-4a1a-b1ff-51e25c60bd87` |
| new daemon, remote cache on | fallback | 282.8 | 48 (cached: 0, remote: 48, local: 0) | `acd355fe-11b1-4d77-91e7-4fc58392529a` |
| new daemon, remote cache off | sub-target | 476.8 | 71 (cached: 0, remote: 71, local: 0) | `1b0a124e-d4be-48b7-bb12-409e8068142a` |
| new daemon, remote cache off | fallback | 461.6 | 48 (cached: 0, remote: 48, local: 0) | `dd8774e5-7850-4564-b3e2-bd3cea71884e` |

What the runs show:

- The outputs agree. For 19 of the 20 libraries the `public.syms` and the `graph.key` of the two paths are the same bytes (compared with `cmp` after the first two runs).
  The 20th is `//cli:buildrules_version`: the fallback misses its generated source, so its key has one `src` line fewer and its `public.syms` one symbol fewer.
- By construction both paths declare one `graph_index` action per library over the same inputs; the other commands build the toolchain and the two tools, which both
  paths need, and the fallback builds the tools a second time in its own configuration (the 30 cached commands of its first run).
- A new daemon (its own output directory, so no command line matched a cached result and the remote cache served nothing even when on) is dominated by building the
  Zig toolchain and the tools with their tests. The sub-target there also builds and checks the native archive (`c_compile`, `archive`, `archive_check` of
  `native_shim`): the archive's check is a validation of the target, and the build of its sub-target ran it. The fallback, which never asks the target for a
  provider, does not.
- The two runs of the same work in a new daemon differ by 179 s for the fallback (282.8 against 461.6), more than any difference between the paths: wall time on a cold
  farm is not a measure of either path. With the tools built, the two are within 4 s of each other.

The two are held to agree by CI: ci/graph.bzl (`fallback_same`, run by `//ci:completeness.bxl:check`) runs the fallback on a few libraries (one of each rule it reads,
`//examples/native/deps:top_archive` over a `native_library`, and the two of ci/graph/doc that name a documentation JSON and none) and builds a `check same` of each
of its files against the sub-target's, so a byte that differs fails the command and is named.

The sub-target is the one CI holds every library to (ci/graph.bzl): it sees generated sources, and it is cached per library with the rest of the build.
