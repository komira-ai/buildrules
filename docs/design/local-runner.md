# The local runner: `buildrules build`, `test` and `run` on one machine, with a store directory and the sandbox

Status: built by the change that adds this page. Section 6 lists the decisions it takes and what it leaves for later.

A person with a clean clone of a repository that uses buildrules builds and tests it on their own machine: no service runs anywhere,
no account is needed, and nothing is fetched but the files the rules pin. The same job builds a target here as on a build farm: the
target job of engine/job, the same store records, the same sandbox. Only the runner differs: the local runner (`engine/client/local.zig`)
plans the request, makes each target's key and starts each target's job on this machine.

## 1. What a person runs

```
buildrules build //app:server            # build, keeping every result in ~/.cache/buildrules
buildrules build //app:server --jobs 8   # the same, up to 8 target jobs at once, each its own process
buildrules test //app/...                # build and run the tests the pattern selects
buildrules run //app:server -- --port 0  # build, then run its RunInfo
buildrules build //app:server --store DIR
```

The store is a directory with the record layout of every store of the engine (engine/store/docs/store-layout.md): blobs under `cas/`,
folder records under `trees/`, target and action records under `ns/shared/`, the events of each request under `requests/`. A second
build of the same tree finds every record and runs nothing. Two checkouts of one repository share the store's records: no key holds the
path of a checkout.

The commands `affected`, `rdeps` and `owners` (and the other query verbs) read a stored graph when given one; with none, they evaluate
every package of the working directory first. That is slow in a big repository; docs/local.md says so.

## 2. The layers, in the order a request goes through them

1. **The command line** (`cli/build`): `--jobs N` and `--store DIR` join the flags of `build`, `test` and `run`, and reach the runner in
   `runner.Request` with the patterns. The runner interface (`engine/runner`) gains `end`, called once every pattern was handed in, so the
   client's stream of events ends and `buildrules log` stops following it.
2. **The plan** (`engine/client/plan.zig`): RULES.toml read from the tree, each pattern resolved, each target configured as the target
   job configures it (the platform's configuration, no modifier), with its dependencies; each configured target once, a dependency before
   its dependents. A target pattern evaluates only the packages its closure reaches.
3. **The keys and the providers** (`engine/client/analyses.zig`): in that order, the target job's `finalKey` makes each key from the
   dependencies' keys and gives the providers of the analysis that made it. The runner keeps them by configured label and hands them
   back to the jobs of the dependents (`target_job.Providers`). A dependency found in the store needs no build and no decoder of the
   stored provider blob.
4. **The jobs** (`engine/client/local.zig`): a hit under the key is the answer; else the target job runs in this process (`--jobs 1`), or
   as a child `buildrules job-build` (`--jobs N`, at most N at once, each started once its dependencies are built). A child reads its
   dependencies' providers by analysing them itself (analyses.zig), since it holds no table. Each job writes its events under the request.
5. **The outputs** (`engine/client/place.zig`): the default outputs of the targets a pattern names, written below the project's root at
   the path their record names, as buck2 materialises `buck-out`.
6. **The machine** (`cli/src/local_host.zig`, `cli/src/sandbox_bridge.zig`): the store directory opened, the outputs written, the child
   processes started; and `run` actions run in engine/sandbox. The engine opens no file itself (`//ci:engine_names_check`), so these are
   the command's, behind `Host` and `executor.Sandbox`.

## 3. The sandbox bridge

The target job hands a sandbox a request whose inputs are store digests at paths below the project's root, and whose outputs are paths
below it too (`executor.Request`). engine/sandbox runs a command with inputs at absolute paths, read-only, and one writable output
directory that no input may lie in, and that may itself be below a directory input (`sandbox.Spec`). The bridge lays each input out from
the store in a scratch directory of the store, names it at its path below the project's root (the sandbox path of the project's root is
its path on this machine, so a command that names it finds it), makes the output directory the deepest directory that holds every output
of the action, and reads the outputs back.

An action that reads a file inside that directory cannot run so: the sandbox refuses an input in its output directory. The bridge refuses
such an action by name. A target whose actions write each to a directory of its own, or whose one action writes what it reads from
elsewhere, runs.

An `npm_scripts` command writes the directory of its package, which is inside its tree input and starts as the package's files
(`Request.writable`). The bridge lays that start out beside the inputs, and hands it to the sandbox as `Spec.out_start`, with the
package's directory as `Spec.out_path` and the whole tree as an input. The sandbox moves the start into place as its output directory and
puts that over what the tree holds there, so the links beside the package (a workspace member's, a bin's) resolve as they do in the tree.
What the command leaves in the directory, but for the sandbox's `.home` and `.tmp`, is the one output. A start that holds either name is
refused.

## 4. Failure

| what | what the person sees |
|---|---|
| a target whose dependency failed | `failed LABEL: its dependency DEP failed`; the client's stream says it skipped it, and no job runs |
| a command that fails | `failed LABEL: action ... exited N`, with the digests of its log |
| `--no-keep-going` after a failure | the targets not built are `skipped` |
| `--tree T` | refused: a local runner builds the working directory |
| a `--config` key other than `rerun` | refused: the target job takes RULES.toml's defaults, and a key the job does not hold would build another answer under the same key |
| a store directory that cannot be made | the runner fails (exit 3) |
| a child `job-build` that exits other than 0 | the target fails with the child's message |
| no platform for a target | refused, naming it: give `--platform`, a platform detector or `default_target_platform` |

## 5. Tests

The tests of engine/client run the runner over fixture repositories in scratch directories, with a fake host and the job kit's fake
sandbox; those of cli run the bridge in the real sandbox with a static program, and the command line over a fake runner; the docs test
runs every command block of docs/local.md; and a test on the farm runs the binary on a fixture of zig and write rules, twice.

## 6. Decisions

- `--jobs N` above 1 runs child processes, not threads: the evaluator's sessions are not shared between threads anywhere in the engine,
  and a process is what a job is on a farm. The parent plans, makes every key and reads every result; a child builds one target.
- The default store is `$HOME/.cache/buildrules`: `HOME` is set by the platform, and the location is the user's, as buck2's is.
- A local runner is trusted and its principal is `local`: there is one person.
- The events of a local request go to the store directory, so `buildrules log ID` reads a local request as it reads any other.
- The bridge's output directory rule (section 3) is the one this sandbox can hold; a sandbox that mounts inputs inside its output
  directory read-only would lift it, and that is engine/sandbox's change, not this one's.
- A `run` whose output directory is below a directory input stays refused, though the sandbox could run it: its output directory starts
  empty, and would hide what the input holds there from the command without a word.
- The tree input of an `npm_scripts` command is passed whole. Split into its entries around the package's directory, no input would hold
  the output directory, but each symbolic link on the way would be an input of its own, which the sandbox does not take.
