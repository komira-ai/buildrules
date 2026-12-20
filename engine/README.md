# engine

The build engine of buildrules, as a Zig library: it reads a repository's rules and BUCK files, analyses targets, runs their actions and
stores their results. A build on this machine and a build on the farm use the same client; the farm is one configuration of it.

A module holds its name only until the change that builds it fills it. This page is the map they fill in.

## Modules

One module is one directory and one Buck2 package, `engine/<module>/`. Its BUCK file calls `engine_module()` (`defs.bzl`), which declares:

| target | what |
|---|---|
| `:<module>` | the Zig module (root `<module>.zig`, and the files beside it that it imports: `srcs`), imported by that name |
| `:unit` | its tests (`<module>_test.zig`, and the test files beside it: `test_srcs`), run as a build action with the files of `data` in their directory: the target exists only if every test passed |
| `:tests` | the same result as a `buck2 test` target |
| `:coverage`, `:coverage_floor` | its line and branch coverage, held to `coverage_floor.txt` (99.00 and 99.00 at least) |

The modules, in dependency order (`modules.bzl` holds the same list):

```modules
toml
regex
rules_toml
labels
query_syntax
tree
attrs
npm_lock
rule
select
config
analysis
actions
tset
dynamic
anon
analyze
key
store
events
job
sandbox
fetch
test
query
cquery
graph_use
client
```

| module | what it owns |
|---|---|
| `toml` | a TOML 1.0 parser and writer that round-trips every shape `RULES.toml` uses, and the line of every key, table and array element it parsed |
| `regex` | the regular expressions of the query language and of `cmd_args` `replace_regex`: the `regex` crate's syntax read into a program, whether it matches a text, and the leftmost-first matches, captured groups and `$`-replacement of `Regex::replace_all`, in time linear in the text |
| `rules_toml` | reading and validating `RULES.toml`: cells, pinned external cells, aliases, platforms, toolchains, declared config keys and the `[npm]` settings (`registry`, an https URL, and `max_download_bytes`, each with its default), each malformed shape refused with a named error; the digest of an external cell's tree, and the refusal of a tree that is not the one its `sha256` pins |
| `labels` | labels, target patterns and configured labels, parsed and printed; paths, cell aliases and load strings resolved to cells |
| `query_syntax` | the grammar of Buck2's query language read into an expression with the span of every one, the signatures of its functions (their arguments' names and types), and the target literals of a query with their byte ranges |
| `tree` | the read-only file tree the interpreter reads through (a directory, in memory, or recording what was read), and `glob()`; of a directory, also what a capture keeps of a path: its mode bits, modification time and inode, and a link's target; the tree of an external cell, which answers no call until its tree is the pinned one; the loader, which reads the file a `load()` names from the tree of its cell |
| `attrs` | the `attrs.*` constructors of the value kinds (`string`, `int`, `bool`, `list`, `dict`, `tuple`, `set`, `option`, `enum`, `one_of`, `any`, `default_only`, ...) and of the dependency kinds (`dep`, `exec_dep`, `toolchain_dep`, `transition_dep`, `split_transition_dep`, `source`, `label`, `arg`, `query`, `plugin_dep`), attribute objects that are values of the Starlark evaluator, the coercion of a literal value to an attribute's type with Buck2's error texts (a label parsed by `labels` relative to the package, the providers a dependency requires kept, a source checked against the package's files through a recording `tree`, an `arg` read into its literals and macros by Buck2's parser and macro table), and the node value it gives: immutable, with equality, a hash, Buck2's text and a canonical text |
| `npm_lock` | reading a lockfileVersion 2 or 3 `package-lock.json` (docs/design/npm-from-package-lock.md, section 3), bytes in, values out: the entries of `packages`, the pin of each registry package from its `integrity` and the path of its tarball below the registry, or every refusal of the file with its message; and the agreement of package.json and each workspace member's package.json with the lockfile (section 7), or the message of the first difference; and the entries one target platform installs, by their `os`, `cpu` and `libc` (section 4) |
| `rule` | evaluating a package: `rule()` declarations (with an incoming transition, `cfg`), `transition()` objects with their arguments and `impl` signature checked, target nodes with their implicit attributes, the `native.*` package functions; the package files (`RULES.defaults`, and `PACKAGE`) of its directory and those above it, `package()` and the package values, the configuration modifiers (`set_modifiers`) and the configuration constructor of the root package file (`set_cfg_constructor`), read through the package's recorded tree; `npm_lock(path)`, the entries of a package's `package-lock.json` read through the same recorded tree with `npm_lock` (docs/design/npm-from-package-lock.md, section 3), a refusal failing the load with its message; `visibility` and `within_view`: a target refused when a dependency it names is outside its `within_view`, and `checkEdge`, which refuses a dependency edge whose dependency is not visible to the depender, for the module that makes the edges |
| `select` | `select()` values: building and concatenating them, and their coercion at any depth of an attribute |
| `config` | constraints, platforms, `config_setting` and execution platforms; configuring a target for a platform, resolving `select()` by the most specific match; a target configured with its dependencies: its compatibility, its execution platform, its `exec_dep`s and `toolchain_dep`s; transition objects applied: a rule's incoming transition (a forward node), each `transition_dep` and `split_transition_dep`; configuration modifiers: the constructor of the root package file called for a target a command asks for and for an exec dep |
| `analysis` | the analysis of one configured target from its dependencies' providers: `provider()` and `provider_field()`, user provider types and their instances; Buck2's builtin providers (`DefaultInfo`, `RunInfo`, `ExternalRunnerTestInfo`, the configuration providers, ...) with their fields, types, defaults and checks, and `cmd_args` with Buck2's options, methods and refusals, its inputs and outputs, rendered when an action asks to an argument list, an environment, and the sorted inputs, outputs and hidden inputs; the provider collection a rule's implementation returns, refused with Buck2's texts; a dependency subscripted by provider type, and on a sub-target (`:t[a][b]`) the collection `DefaultInfo.sub_targets` selects; an `attrs.arg` value resolved to a `ResolvedStringWithMacros`, each macro from the providers of the target it names (`DefaultInfo`, `RunInfo`, `TemplatePlaceholderInfo`), the query macros from the result of the query; an `attrs.query` value a list of `Dependency`, one per target of the query's result; `Inputs.queries`, the interface through which the analysis evaluates a query of a node (engine/cquery implements it); `ctx` (`attrs`, `label`, `actions`, `plugins`); artifacts (a source file, an output `ctx.actions.declare_output` declares, a projection of one, the output artifact of `as_output()`) with Buck2's attributes and refusals, each output bound to an action by the end of the analysis, and the path of each output, made from its target and name only (and, for an output a dynamic step declares, the step's number) ([analysis/docs/output-paths.md](analysis/docs/output-paths.md)); and whether each provider holds only what a store can keep. The artifacts an action's result carries (associated artifacts), the hook through which the module of actions makes its records once the analysis is done, `WriteJsonCliArgs`, and an output bound to a dynamic step are here; the steps themselves come with `dynamic`. A promise artifact (an artifact an anon target promises, resolved by `anon`) is an artifact here too, with Buck2's attributes and refusals before it is resolved |
| `actions` | `ctx.actions` as Buck2 has it: `write` (a string, a `cmd_args` or a list, `is_executable`, `allow_args`, `with_inputs`, `absolute`), `write_json` (serde_json's bytes, compact or `pretty`, `with_inputs`, `absolute`), the `write_macros_to_file` a write registers for its macros, `copy_file`, `symlink_file`, `copy_dir`, `copied_dir`, `symlinked_dir`, `download_file` (pinned by `sha1`, `sha256` or `sha512`, hexadecimal or SRI; a download with no hash refused) and `cas_artifact` (a blob of the store by its SHA-256 and size), each with Buck2's parameters, results and refusals; `run`, with every argument Buck2's takes, checked as Buck2 checks it and recorded, each argument's effect here in [actions/docs/run-arguments.md](actions/docs/run-arguments.md): its command (`exe`'s arguments, then `arguments`) and environment rendered once the analysis is done, every artifact they read, hidden ones and the tool's too, an input; two actions for one output, and two actions under one category and identifier, refused; and each action one record with one canonical encoding ([actions/record.zig](actions/record.zig)), its inputs, its outputs and its rendered content |
| `tset` | transitive sets as Buck2 has them: `transitive_set()` definitions with arguments and json projections and reductions; `ctx.actions.tset`, a `ctx.actions` with `tset` over the analysis's; each node's projected and reduced values made once, when it is made; the orders `preorder`, `postorder`, `topological`, `bfs` and `dfs`, each giving a node once; a projection as an element of `cmd_args` (one input) and of a JSON value; and the sets a value holds as a graph a store keeps, each node once with its digest |
| `dynamic` | `ctx.actions.dynamic_output(dynamic, inputs, outputs, f)` and `ctx.actions.dynamic_output_new(...)` with `dynamic_actions(impl, attrs)` and `dynattrs`: each registers a step, a second analysis run once the artifacts it reads exist, bound to the outputs it was given and to no other, its function's module, name and captures kept, a capture, default or argument a store cannot keep refused by name; `DynamicValue` (the providers a step returned, read by a later step) and `ArtifactValue` (`read_string`, `read_json`); `step`, which runs one step with the content of what it reads and gives its records and the steps it registers, or what it still waits for; a step's `ctx.actions` with what a module after it adds (`anon`'s anon targets), what the step's function returned read through that module |
| `anon` | `ctx.actions.anon_target(rule, attrs)` and `anon_targets(rules)`, and the rules `anon_rule(...)` declares: an anon target is analysed inside the job that asks for it, once for each key (its rule, name, execution configuration and the digest of its attributes, each coerced as Buck2 coerces an anon target's and refused by name when it cannot be), its records following the target's own in its action list; asked for from a dynamic step of `dynamic` too, its outputs its own and its records following the step's, the step's own outputs still the only ones the step's actions bind; an attribute of type `dep` that is another anon target's request, that one analysed first in the same run and its digest in the requester's; each value of the attributes that names something of the job (a dependency, a request, an artifact, a promise artifact) recorded with the bytes that name it; an anon target's stored result asked of the job's `Results` before its analysis, and found, not analysed, its providers the stored ones; `Promise` (`map`, `join`), resolved once the implementation returned; the promise artifacts of an anon rule's `artifact_promise_mappings`, `assert_short_path` and `assert_has_content_based_path`, checked once the artifact each promises is known |
| `analyze` | the analysis of one configured target as the job that builds it runs it (`analyze`): its rule's implementation run once, in its package's session, with a `ctx.actions` that has the methods of `actions`, `tset` and `dynamic`; each dependency's providers read once from `DepProviders` (the job binds it to the store, a test to a table) and never made by running the dependency's rule, a dependency with none refused by name; a forward node given the providers of the target it stands for; the queries its attributes hold evaluated through the `Queries` the job gives (`Inputs.queries`); the providers, the record of each action, the pending dynamic steps and the validity set (the files of the package's tree read, the `.bzl` modules loaded, the toolchains' digests and the config keys read) as `Result`, the same bytes for the same analysis; a step cap and a memory cap (`--analysis-max-steps`, `--analysis-max-bytes`, with defaults) that stop a runaway rule; each failure naming the target, its rule and the implementation's file and line |
| `key` | the target key ([key/docs/target-key.md](key/docs/target-key.md)): the SHA-256 of one canonical encoding of a configured target's label, rule and attributes (in engine/attrs's canonical text), the source files it reads, the `.bzl` modules its package loaded, its toolchains' digests, the declared config keys' digest, its configuration, the engine's version, its execution platform, and what each dependency contributes: the digest of its stored result once it has one (so a dependency built again to the same result leaves the key the same), its own key before (a predicted key, never stored); made from the node and, once it is analysed, its analysis (`of`); the key of an anon target (`anon_key.zig`): its rule, its attributes with each reference to the job written by its content (a request and a promise artifact by the stored result of their anon target, a dependency by its record, a source by its path and read), its sources, modules, config keys, engine and execution configuration, and no name; and its validity set, the package's calls and the key's own reads, and whether they hold at another tree (`validAt`); and the action key (`action_key.zig`): a hash of an action's command line, environment, input digests (each input at its sandbox path, with its mode), tool digests, outputs and execution platform, its category and identifier left out, an input a dep file leaves out not counted, the name of the cache record `ac/<key>` that answers it, with an encoding and golden files ([key/docs/action-cache.md](key/docs/action-cache.md)) |
| `store` | target result records, action records and blobs, read and written through an object store interface (`records.zig`), each record in the shared namespace or in one principal's private namespace, a shared lookup reading the shared namespace alone and a private one the principal's then the shared, a record whose blobs the store lacks a miss ([store/docs/store-layout.md](store/docs/store-layout.md)); a local directory is one store; the target result record (`TRR` version 1, `tr_record.zig`): its providers' blob, its outputs' digests by name, its action keys, its test result keys, its key's validity set and the engine's version, with golden files; the folder records (`TSTR`, `tstr.zig`) of a tree, read and written in their canonical form; and the input tree of a job (`input_tree.zig`): the version 2 tree list (`TSTREE`) of the paths a job reads, made from the folder records of a tree, reading only the records on those paths; and what an analysis gives a store to keep, its providers, the transitive set nodes they hold (each once) and its action records, in one canonical format with golden files ([store/docs/provider-format.md](store/docs/provider-format.md)), a value a store cannot keep refused with its path inside the collection and the rule to change; and the action cache record (`ACR` version 1, `ac_record.zig`): what one run of an action gave (its outputs' digests, tree digests for directories, its exit code, its stdout and stderr, its duration) and the key it answers, a record read under another key refused, and the objects a record needs that the store lacks (`blobs_missing`), with golden files ([key/docs/action-cache.md](key/docs/action-cache.md)) |
| `events` | the event log of a request ([events/docs/events.md](events/docs/events.md)): the event record (`EVT` version 1: a job's start, a hit of its result record, an action found in the cache, started, ended with its duration and how it ended, or failed with the digests of its log, a round of dynamic steps, the job's finish with its result's digest and outputs or why it was refused; the client's start and end of a request and each target it skipped), each written create-only as one object under `requests/<request>/<job>/<seq>`, a stream's slot taken in `requests/<request>/jobs/` so a reader that cannot list finds every stream, a kind or a field a reader does not know stepped over; the log read back and followed, each stream's events in their order and the streams merged by time, a line rendered for each event, and the summary line `Jobs: N (cached: N, ran: N, failed: N)`; and the build report, a JSON object of each target's status (`hit`, `ran`, `failed`, `skipped`), key, result, outputs, failing action and log digests, with Buck2's `--build-report` field names where a reader of that report reads them |
| `job` | the job that builds one target (`target_job.zig`): the result record under the key its caller expects if the store holds one, with no file of the tree read; else the target loaded, the result record of each dependency read under the key its caller gives and its providers read back, the target alone analysed, its final key made and a key that is not the expected one refused before anything runs, its actions run in the order they read from each other (each input a source stored from the tree, an output of the target, or an output of a dependency's record; `action_inputs.zig`), and its result record written create-only (the first of two jobs for one key gives the result); a trusted job in the shared namespace, any other in its principal's private one; a failed command or a dynamic step not run leaves no result record; and the paths and the dependency output files of a target's input tree (`input_paths.zig`); the stored results of its anon targets (`anon_results.zig`): each looked up under its key before it is analysed, found and not analysed, its providers read back by what the job hands in, and the result of each anon target it analysed written under its key once built, a request before the anon target that names it; and the action executor (`executor.zig`): one action record in, its outputs out, its key made and its cache record `ac/<key>` looked up (a hit when the store holds every object it names, and nothing runs), else its inputs checked in the store, the action run (a `run` in a sandbox the job hands in, given no store; the writes, `copy` and `symlinked_dir` in-process; a `download_file` by the fetcher the job hands in, `fetch`'s), its outputs hashed (a directory as the digest of the folder record of its root, made from its entries) and stored create-only, then its record written; with `verify_repeat` a `run` runs twice in fresh sandboxes and outputs that differ are refused by name; a command that fails writes no record and its stdout and stderr are kept as blobs |
| `sandbox` | running one action process with only its declared inputs, read-only, a writable output directory, a clean environment and no network: on Linux with namespaces, on macOS with a Seatbelt profile |
| `fetch` | pinned downloads, checked against their pin before anything is stored: a `download_file` is an ordinary action, run through the executor of `job` (`fetch`), its key made from its pins and size and never its URL, so a second fetch, from any mirror, finds its action record `ac/<key>` and makes no request; on a miss, one GET through an `Http` the job hands in (`Client`: the standard library's, TLS, redirects bounded, no compressed answer, no list of hosts: where a job may connect is its network's rule), at most the pin's size or `max_download_bytes`, the bytes hashed as they arrive with SHA-256 and each pin's kind in one pass and refused unless their length and every pin (SHA-1, SHA-256, SHA-384, SHA-512) match, then stored create-only as the blob of that SHA-256 and the record written; an SRI string (an npm `integrity`) read into a pin (`sriPin`), the strongest of its SHA-512, SHA-384 and SHA-256 hashes; a refusal stores nothing, and there is no index from a pin to a blob |
| `test` | running a target's test command as an action, and its result record |
| `query` | the query language of `buck2 uquery` (its functions and set operators) evaluated over a graph read through `GraphView`, and its output formats; the graph `buck2 uquery --output-all-attributes --json` prints, read into memory (`json_graph.zig`) |
| `cquery` | the query language evaluated over the configured graph, as `buck2 cquery` evaluates it: a `GraphView` over a universe of configured targets (a target literal names every configuration of the target the closure holds), the command `cquery EXPR` with `--target-platforms`, `--target-universe` and `--json`, the `GraphView` over the configured closure of one target's dependencies, through which an analysis evaluates its `attrs.query()` values and `$(query_*)` macros; and the command `uquery QUERY` over a tree, as `buck2 uquery` evaluates one: a `GraphView` over the unconfigured targets of the tree's build files, each package evaluated when the query first reads it, and the same query over engine/query's stored view of the packages it read, written to an object store in memory |
| `graph_use` | re-evaluating only the packages that edited files touch, over the stored graph of the trunk |
| `client` | driving builds and tests through a runner: one that runs here, and one that sends each build to the farm; and the capture of a working tree (`capture.zig`): its files, links and directories stored as file blobs and folder records, only what the store lacks, named by the digest of the root's record (the tree T a build reads), reading the directory through `tree` and leaving out what RULES.toml's `ignore` and the tree's `.gitignore` files name (`ignore.zig`), with a cache of the digests of the files it read, as bytes its caller keeps (`digest_cache.zig`) |

**Dependency direction.** A module imports only modules before it in the list above, and `client`, the last, imports them all;
nothing imports `client` but the binary. `engine_module(deps = [...])` names a module's imports; a change that fills a module adds the `deps`
it imports. The imports from outside engine/ are graphstore's build graph tables (`//graphstore:buck2_graph`), which `query` reads, and the
object store interface they re-export as `graph`, which `store`, `job` and `fetch` read through and `client` writes a captured tree through (one module,
so that the `buildrules` command, which imports `query` and `job`, holds one copy of graphstore's files); and the Starlark evaluator
(`//starlark/eval:starlark_eval`), whose values `attrs` and `select` make and read and in which `rule` evaluates a package.
Outside engine/, these programs import a module: docblocks (`tools/docs/docblocks`) reads `docs.toml` through `toml`, the `buildrules` command (`cli/`) imports `query`
for its commands `deps`, `rdeps`, `owners`, `targets`, `uquery` and `affected`, and `rule` for `targets --json` with no graph store, and the CI checks of
`tools/guards` import `query` to evaluate a BXL script's queries over a graph a query printed (docs/bxl-replacements.md); `toml`,
`query` and `rule` name them in `engine_module(visibility = [...])`.
The `buildrules` command also imports `job` for its command `job-build`, and `events` for `job-build --request` and its command `log`; each names it in `engine_module(visibility = [...])`.

**Buck2's test data.** `engine/testdata` is a package of engine/ that is not a module: the harness that runs the data directories of Buck2's
own tests against the engine ([testdata/README.md](testdata/README.md)). It imports `config`, `cquery`, `rule` and `tree`, and nothing imports it but its
program, `tools/buck2_cases`. `cquery` imports the modules before it that it reads (`analysis`, `attrs`, `config`, `labels`, `query`, `query_syntax`, `rule`,
`rules_toml`, `tree`), and nothing but that harness imports it.

**Two roots.** The library's root is `client` (`//engine/client:client`): what a program that drives builds imports. The binary's root is the
`buildrules` command (`cli/`), which imports the `query` module for the commands `deps`, `rdeps`, `owners`, `targets`, `uquery` and `affected`,
and the `rule` module for `targets --json` over the build files of the working directory.
It imports the `job` module for the command `job-build`, which runs the target job, and the `events` module for the events `job-build` writes
and the command `log`, which reads them; no other command reaches the engine.

**The farm is named in two places only.** No code, BUCK file or document under `engine/` names a service of the farm or a word of the
remote build protocol buck2 speaks, except in `engine/store/farm` (the store of the farm) and `engine/client/farm` (the runner that sends
builds to it): a directory of that name, or the files `farm.zig` and `farm_*.zig` beside it. Everything else reaches the farm through the store and runner interfaces, so a build here and a build there are the same code.
Below `engine/actions/`, the Buck2 names of the two `ctx.actions.run` parameters that begin with the protocol's name (`buck2_names` in
`ci/engine_names_check.zig`) are not hits as whole names: the engine records those arguments and speaks no protocol with them.
`//ci:engine_names_check` (`ci/engine_names_check.zig`, which holds the list of words) reads every file of `engine/` and fails with the file
and the line of each word it finds outside those two directories.

**Files are read through `tree`.** The engine reads a file of a repository only through a `Tree` (`engine/tree`): a directory, a tree in
memory, or a recording of what was read, listed and stat-ed, which is the file part of what a stored result depends on. No Zig file under
`engine/` names the parts of the standard library that reach the operating system's files (a member `fs`, `posix` or `os` of `std`, or
`std.c`), except three exact files and the tests, which read their data from disk: `engine/tree/dir_tree.zig`, the tree that is a
directory; `engine/sandbox/os.zig`, the sandbox's one seam to the system (Linux's kernel, macOS's libSystem), through which every other file
of the sandbox makes its system calls; and `engine/sandbox/fixture/escape.zig`, the program the sandbox's tests run inside the sandbox to probe the kernel. A new file
beside them is still ruled.
`//ci:engine_names_check` names the file and the line of each.

## Running a module's tests

On the farm, for one module (`<module>` is a name from the list above):

```sh
./buck2 test buildrules//engine/<module>/...
```

`//engine:tests` holds every module's `:tests`, and `//ci:all` builds it with the floors of `//ci:floors`. A pull request that changes a module
builds that module's `:tests` and `:coverage_floor` and what depends on the module (`ci/pr_targets.bzl`).

## The documents

`docs.toml`, at the root of the repository, lists the documents of this directory, this page included: `//ci:docs_check` fails when a
listed file is missing or a Markdown file under `engine/` is not listed. It also runs every code block of this page against the tree: the
module block must be `modules.bzl`'s list, line for line, each name the directory of a module; a command block's line, run once per module
for `<module>`, must name a package of the tree that declares the module's targets. A block of any other kind is refused, since the test
cannot run it.
