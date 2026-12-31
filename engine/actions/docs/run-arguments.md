# The arguments of `ctx.actions.run`

`ctx.actions.run` takes every argument Buck2's `run` takes (engine/actions/run.zig, at the Buck2 commit engine/analysis/analysis.zig
names), checks each as Buck2 does, and keeps it in the action's record (engine/actions/record.zig, `Run`). This table says what each
does here, one of:

- **executed**: the job that builds the target does what it says when it runs the action;
- **job attribute**: it sets what the job asks of the host it runs on;
- **cache rule**: it decides whether the action's result is written to the shared cache;
- **recorded only**: it is in the record, and nothing reads it: what it controls in Buck2 has no counterpart here;
- **accepted only**: only its empty value can be given, since the engine makes no value of its type yet or has nothing it would act on, and nothing is recorded.

Every argument run.zig takes has a row, and every row is an argument it takes (engine/actions/docs_test.zig).

| argument | effect | why |
|---|---|---|
| `arguments` | executed | The command the job runs, after `exe`'s arguments. Every artifact it reads, hidden ones too, is an input of the action, so it is present where the command runs. |
| `category` | recorded only | With `identifier`, the action's name: unique among the actions of one analysis, and what the job's log calls the action. |
| `identifier` | recorded only | See `category`. |
| `env` | executed | The job sets each variable, its value rendered as one argument, for the command. Every artifact a value reads is an input of the action. |
| `local_only` | recorded only | Every action runs in the job of its target, so there is no local or remote executor to choose per action. |
| `prefer_local` | recorded only | See `local_only`. |
| `prefer_remote` | recorded only | See `local_only`. |
| `low_pass_filter` | recorded only | Buck2 holds back cheap local actions while expensive ones run; the job schedules its own actions. |
| `always_print_stderr` | executed | The job prints what the command wrote to stderr even when it succeeds. |
| `weight` | job attribute | The cores the job asks for: the number given, never more than the host has (record.zig, `Weight.cores`). |
| `weight_percentage` | job attribute | The cores the job asks for: that percentage of the host's, rounded up (record.zig, `Weight.cores`). |
| `dep_files` | recorded only | A dict of a key to an `ArtifactTag` (`ctx.actions.artifact_tag()`), checked as Buck2 checks it: each key's dep file is the one output its tag tags, and the inputs it tags are those the dep file may leave out of the action's key. The record keeps both ([dep-files.md](dep-files.md)); engine/actions' dep_file.zig and engine/key narrow a key from what the dep file names, and no job runs actions by key yet. |
| `dep_file_fingerprints` | accepted only | A list of `DepFileFingerprint`, which the engine does not make yet: only `[]` can be given. |
| `metadata_env_var` | recorded only | Buck2 writes a file of the action's inputs and their digests for an incremental action to read; the job runs every action from nothing, so there is nothing to compare with. |
| `metadata_path` | recorded only | See `metadata_env_var`. Checked as a path; Buck2's claim of it among the target's outputs is not made. |
| `incremental_metadata_ignore_tags` | accepted only | A list of `ArtifactTag`, the inputs Buck2 leaves out of the metadata file of `metadata_path`; the engine writes no such file, so only an empty list can be given (``ctx.actions.run: `incremental_metadata_ignore_tags` is not supported by the engine yet``). |
| `no_outputs_cleanup` | executed | The job does not delete what the action's outputs held before it runs the command. |
| `incremental_remote_outputs` | recorded only | Outputs a remote executor keeps between runs of an action; the engine has no remote executor. Its checks (with `no_outputs_cleanup`, and of content-based outputs) are made. |
| `allow_cache_upload` | cache rule | Whether the action's result may be written to the shared cache: `True` and `False` decide it, `None` leaves it to the cache's default. |
| `allow_dep_file_cache_upload` | recorded only | Writes the dep-file entry of an action to Buck2's cache; the engine's cache has no dep-file entries: a dep file narrows the action key itself ([dep-files.md](dep-files.md)). |
| `allow_offline_output_cache` | recorded only | Buck2's cache of outputs for builds without the network; the engine has none. |
| `force_full_hybrid_if_capable` | recorded only | Buck2's hybrid executor races a local and a remote run; there is no executor to choose per action. |
| `exe` | executed | Its arguments (a `RunInfo`'s `args`, or a `WorkerRunInfo`'s `exe`) begin the command; every artifact they read is an input of the action, so the tool is present where the command runs. The engine runs no persistent worker. |
| `unique_input_inodes` | recorded only | Asks Buck2's local executor to copy inputs rather than link them; the job lays out each action's inputs itself. |
| `error_handler` | executed | Recorded by the module that defines it at its top level and its name; the job calls it when the command fails. |
| `remote_execution_dependencies` | recorded only | Read by Buck2's remote executor only, which the engine does not have; each dict is recorded as given. |
| `re_gang_workers` | recorded only | See `remote_execution_dependencies`. |
| `remote_execution_dynamic_image` | recorded only | See `remote_execution_dependencies`; recorded as JSON. |
| `timeout_seconds` | recorded only | Checked as Buck2 checks it (at least one second); the job does not stop an action at it yet. |
| `meta_internal_extra_params` | recorded only | See `remote_execution_dependencies`; recorded as JSON. |
| `outputs_for_error_handler` | executed | The outputs the job gives `error_handler`; each must be an output of the action. |
| `expect_eligible_for_dedupe` | recorded only | An assertion about Buck2's cache of actions across configurations; its check of the outputs is made, that of the inputs is not. |
| `exec_group` | recorded only | An `ExecGroup`: `None` and `DefaultExecGroup` are the default execution group. Refused, in Buck2's words, when the rule does not declare the group or no platform holds for it; recorded as `Record.exec_group` when the rule declares a named group (engine/analysis/docs/execution-groups.md). The job runs every action of its target on its one executor, so the group's platform does not choose where the action runs. |
