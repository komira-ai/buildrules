# engine/testdata

The data directories of Buck2's own tests (`tests/core` of facebook/buck2), run against the engine. Buck2's tests run the `buck2` command
over a small repository and check its exit status and output. This harness runs the engine's command over the same repository and checks the
same things. Each check is written by hand from the Rust test. A test the engine cannot run yet is listed with the reason.

This package is not an engine module (`../modules.bzl`). It is a Zig library, `testdata`, that reads every file through a `tree.Tree`. The
program that opens the directories, and the target that runs a group, are in `tools/buck2_cases`.

```
./buck2 build //tools/buck2_cases:run_interpreter --out -
./buck2 build //engine/testdata:tests
```

The first command prints the report of the interpreter group; `run_<group>` prints the report of each other group of `_GROUPS` in `BUCK`.
The PR check builds each and prints it into its log. The second command builds the tests of the harness.

## Layout

| path | what |
|---|---|
| `buck2/` | the files of Buck2, copied byte for byte: `buck2/<group>/<test>_data/...`, `buck2/bundled/<cell>/...` and Buck2's licence files (`LICENSE-MIT`, `LICENSE-APACHE`) |
| `buck2/PINS.tsv` | one row for each file of `buck2/`: its upstream path, the commit it was read at, its sha256 and its size |
| `<group>/cases.tsv` | the cases of the group that the harness runs, one row for each check |
| `<group>/exclusions.tsv` | every other test of the group, one row for each test, with the reason |
| `runner.zig` | one group run (`run`) and the program's command line (`entry`) |
| `tables.zig` | how `PINS.tsv`, `cases.tsv` and `exclusions.tsv` are read |
| `buckconfig.zig` | a data directory's `.buckconfig` as `RULES.toml` |
| `engine.zig` | Buck2's command as the engine's command, and the engine that runs it |
| `build.zig` | Buck2's `build`: target jobs that run every action through the executor, in a store in memory |
| `sandboxes.zig` | what the two sandboxes of a build share, and the fake one, in memory |
| `toolbox.zig` | the programs of both sandboxes: a launcher that lays out the declared inputs, and `cp`, `true`, `false` |
| `verdict.zig` | whether a run is what its case expects; Buck2's golden comparison |

The commit is the one the buck2 release of `tools/buck2` was built from. `buck2 --version` prints it after the date. At that commit the
tests of `tests/core` are Rust (`test_*.rs`), so a row cites `FILE.rs:LINE`.

Each group is the directory `tests/core/<group>` of Buck2; `_GROUPS` in `BUCK` lists them. These groups are exceptions. `cfg_constructor` is `tests/e2e/configurations/cfg_constructor` (the modifier tests of `tests/core/configurations` live there at this commit), copied to `buck2/cfg_constructor/`. `audit` is `tests/core/audit`, its data directories copied to `buck2/audit/`. `build` is `tests/core/build` and its `actions/`,
`macros/` and `paging/` subdirectories, as one group: the data directories of the tests chosen as cases are copied side by side to
`buck2/build/`, also where every row of such a test has since become an exclusion (every other test of the group is an exclusion, which reads no data). `query` is `tests/core/query` but its `cquery/` subdirectory (the group `cquery`): the tests of the directory and of its `uquery/` and `aquery/` subdirectories, their data directories copied side by side to `buck2/query/`. The `configurations` group is the top-level
`test_*.rs` of `tests/core/configurations`: its `transition/` subdirectory is the group `transition` (`tests/core/configurations/transition`, copied to `buck2/transition/`). The bundled cells of
Buck2 that a `.buckconfig` names with `[external_cells] <cell> = bundled` are copied to `buck2/bundled/`: `nano_prelude`
(`tests/e2e_util/nano_prelude`) and `test_bundled_cell` (`app/buck2_external_cells_bundled/test_data`). `cquery` is `tests/core/query/cquery`, copied to `buck2/cquery/`.

A few files are pinned and not copied (their rows have `-` for the file):
- `test_load_toml_data/example.toml` holds a date, which the scrub (`//tools/scrub:scrub`) refuses.
- Some golden files of the visibility, `within_view` and peak-allocation tests, the stderr goldens of `test_ctargets_json_report` and
  `test_ctargets_keep_going`, two stderr goldens of `test_audit_providers` (`filter`), and the golden of
  `test_targets_error_categorization` and of `test_dynamic_output_analysis_failure` (`build`), hold a log line with the address of a host of Buck2's maintainers, which the scrub
  refuses.
- `bundled/nano_prelude/BUCK` would be a package of this repository, whose build files are named `BUCK`, and
  `bundled/nano_prelude/README.md` would be a page of engine/ that docs.toml must list. Neither is read by a case: the cell's build file
  is not evaluated by a `targets` of another cell, and the engine reads no README.

The tests that read the first two are listed in `exclusions.tsv`. The checks of the tree that read words (`//ci:no_shell`,
`//ci:engine_names_check`) do not read `buck2/`: its files are Buck2's text, never edited.

## A group run

1. Every file of `buck2/` must be a row of `PINS.tsv` with that size and sha256, and every row (except a `-` row) must be a file. A symlink is
   refused. A file that is not pinned is refused by name. This check runs before any case.
2. The tables are read. Each case's data directory must exist under `buck2/<group>/`, and each golden must be a file in it. An id cannot be
   in both tables. Tables with no row at all are refused; a group whose every test is excluded runs no case and passes.
3. Each case runs over a copy of its data directory in memory: the files as they are, changed first as the case's setup says, each build
   file also copied to `BUCK` (a rule may name the build file as a source), a `RULES.toml` translated from the directory's `.buckconfig`, and the files of each bundled cell it names at the
   cell's path.
4. The run is judged, and the report gets one line for each case, then one line for each exclusion, then the count of each reason.

A refusal in step 1 or 2 is an error of the data: nothing runs, and the program exits 2. A case that fails is not skipped: its line says
why, and the program exits 1. The program exits 0 only when every case passes.

The report:

```
pass ID (SOURCE)
fail ID (SOURCE): WHY
excluded ID (SOURCE): REASON: WHY
excluded as REASON: K
cases P/N excluded M
```

There is one `excluded as` line for each reason with at least one exclusion, in the order of the closed list below.

## The translation

**The command.** Buck2's `targets ARGS` is the engine's `targets --json ARGS`, with any `--json` or `--json-lines` in ARGS given once as
`--json` (the engine prints the same objects; the `labels` match reads either form). Every other argument
is passed as written, and the engine refuses a flag it does not have. Buck2's `cquery ARGS` is the engine's `cquery ARGS`: engine/cquery's command when its `wants` says the arguments are a query expression
(or have `--target-universe` or `--json`), else engine/config's, which takes target patterns. Buck2's
`ctargets ARGS` the engine's `ctargets ARGS` (engine/config: the text form of `buck2 ctargets`, with `--target-platforms` and no other
flag). Buck2's `uquery ARGS`, and `query ARGS` (its other name for the command), is engine/cquery's `uquery ARGS`, run twice: over the
graph in memory, each package evaluated when the query first reads it, and over the stored graph, the packages that run read written as
the build graph tables of an object store in memory and the query evaluated again over engine/query's view of that store. A query that failed over the tree (a directory that is none, a build file that fails) keeps the first run's answer: the stored graph has no
tree. The case
passes only when both runs are what it expects; a failure names the graph (`over the graph stored: ...`). Buck2's `build ARGS` is the
harness's build (`build.zig`): each target of the patterns configured as `cquery` configures it, then built after its dependencies by
engine/job's target job, which analyses it and runs every action through engine/job's executor into a store in memory. A command (a `run`
action) runs in a sandbox that holds the action's declared inputs and the harness's toolbox, and nothing else of the machine (see "The
sandboxes"). A build takes target patterns and `--target-platforms` and refuses every other flag. It exits 0 and prints nothing when every
target was built; a failed analysis exits 1 with the job's message and the analysis's `error:` diagnostic; a command that did not exit 0
exits 1 with `Action failed: <label> (<category> <identifier>)`, `Local command returned non-zero exit code <N>` and the command's
output; each failure ends with `BUILD FAILED` and `Failed to build '<label>'`, Buck2's words. Each build case runs twice, once in each
sandbox, and passes only when both runs are what it expects; a failure names the sandbox. Buck2's
`audit providers ARGS` is the engine's `analyze ARGS`, which prints each target's providers in the engine's own form, not Buck2's. Any
other command of Buck2 (`run`, `test`, `bxl`, another `audit`, ...) has no engine command over a tree yet. It is refused, and the case
fails with that reason.

**The `.buckconfig`.** These parts are translated:

- `[cells]` and `[repositories]`: each cell and its path. Buck2 reads a section's names in byte order and keeps the first name of a path,
  so of `root = .` and `prelude = .` the cell is `prelude` and `root` is its alias.
- `[cell_aliases]` and `[repository_aliases]`: each alias. An alias of a second name of a cell is an alias of that cell.
- `[buildfile] name`: the build file. The copy holds it at its own name and at `BUCK`. Without it, the build file is `BUCK`, Buck2's default.
- a cell's own `.buckconfig` (one below the root, at a cell's path) that holds nothing but the root's `[buildfile] name`: it changes
  nothing, and is taken.
- `[project] ignore`: the comma-separated paths, as RULES.toml's `ignore`.
- `[external_cells] <cell> = bundled`: the cell's files come from `buck2/bundled/<cell>/`, copied to the cell's path. `disabled` is
  skipped.
- the cell or alias `prelude`, when its directory (or its bundled cell) holds `prelude.bzl`: Buck2 loads that file into every build file,
  which is what RULES.toml's `globals` does.

Anything else is refused with its line: another section (`[buck2]`, ...), another `[buildfile]` or `[project]` key, an external cell of
another origin (`git`), a bundled cell that is not copied or has a `.buckconfig` of its own, more than one build file name, an include,
and any other `.buckconfig` below the root of the data directory. The case fails with that reason.

**The output.** A case reads stdout or stderr. It checks that the stream contains the text, lacks it, is exactly it (the byte where they
differ is reported), is exactly it once each configuration hash is `<HASH>` (`hashed`, Buck2's `replace_hash()`: each run of sixteen
lowercase hex digits with no word character on either side; a byte of a character beyond ASCII counts as a word character, where Buck2's
Unicode `\b` counts only a letter, mark, digit or connector), matches a golden file, is the JSON value of the text (`json`, Buck2's `assert_eq!` of parsed JSON: objects in any key
order, numbers by value), or lists the targets of the text (`labels`: each JSON object's `buck.package:name`, sorted, from a JSON array or
JSON lines; Buck2's `target_list()` and a plain `targets` label list). A build case can also read the one default output of a target the
build made, as a test of Buck2 reads it from the build report (`output_for_target`): the stream `output:LABEL` is its bytes and
`mode:LABEL` its permission bits as three octal digits (`755` for Buck2's `assert_executable`, `644` for `assert_not_executable`). The `exit` match checks the exit status alone (a bare `.await?` or
`expect_failure()`). A golden is compared as Buck2's `golden()` compares one (tests/e2e_util/rust/src/golden.rs):
the output gets Buck2's header, each line ends in `\n`, and the lines that are a CI label (`"ci:...",`) are dropped from both texts. There
is one difference: before a CI label, only spaces and tabs are skipped. Buck2's pattern also skips the other Unicode spaces.

## The tables

The fields are separated by tabs, and every field is non-empty. A line that is empty or starts with `#` is skipped. Each table's header
comment describes its columns. An error names the table and the line.

- **cases.tsv**: id, data directory, Buck2's command (words separated by one space; `\s` in a word is a space of the word, as `cquery attrfilter(text,\shello,\sroot//:plain)` holds the one word `attrfilter(text, hello, root//:plain)`, and the escapes of the text column are read in a word too), setup (`-`, `PATH=TEXT` to write a file, or
  `PATH+=TEXT` to append to one, as the test does before its command), exit (a number, or `nonzero` for `expect_failure()`), stream
  (`stdout`, `stderr`, `output:LABEL` or `mode:LABEL` of a build, or `-` for the `exit` match), match (`contains`, `lacks`, `exact`, `hashed`, `golden`, `json`, `labels`, `exit`), text (`\n`,
  `\t`, `\s` (a space) and `\\` are escapes, except in `json`, whose text is JSON as written; for `golden`, the golden file's path; for `labels`, the labels separated by spaces; `-` for `exit`), and source.
- **exclusions.tsv**: id, source, reason, why. The reason is one of a closed list, and anything else is refused:
  - `daemon-only`: the test is about Buck2's daemon (cancellation, a restart, state kept between commands). The engine has no daemon.
  - `console-only`: the test is about Buck2's console output.
  - `rage/log-only`: the test reads Buck2's event log (`log show`, recorded events).
  - `later:WORK`: the first thing in the test that the engine cannot do yet is the later work WORK, one of `audit`, `buckconfig`, `build`,
    `configurations`, `download`, `host-programs`, `load-data`, `package-visibility`, `query`, `sub-packages` and `targets` (tables.zig's `Later` says what
    each covers).

  The why says that first thing in words.

An id is `FILE::FUNCTION`. When one test gives more than one row (some of its checks run and others are excluded), each row's id ends in
`#LINE`, the line of that check. The source is the test's file and line.

A vendored file or an expectation is never edited to make a case pass. A test the engine cannot pass is listed in `exclusions.tsv` with the
first thing in it that the engine cannot do. When the engine can do it, the test moves to `cases.tsv`.

## The sandboxes

Buck2 runs an action's command on the host, with every program of the machine on its `PATH`. The engine's sandbox has none: only the
action's declared inputs. The harness gives the command one program, the toolbox (`toolbox.zig`), and builds each case in two sandboxes
behind engine/job's `Sandbox`:

- the fake sandbox (`sandboxes.zig`, `Fake`): a file system in memory, the toolbox run in-process. It runs on any machine.
- the Linux sandbox (tools/buck2_cases, `linux_sandbox.zig`): engine/sandbox's `linux.run`, the toolbox a static executable at `/toolbox`,
  each run in a directory of the target's own scratch output. It needs unprivileged user namespaces; on a machine without them the
  report says `no Linux sandbox: ...` once and each build case runs in the fake sandbox alone.

Both put each declared input at `/i/<path>` and run `toolbox --input PATH... --link PATH TEXT... --dir DIR... -- COMMAND` in the empty
working directory `/project`. The launcher links each input into the working directory at its path, makes the directory of each output,
runs the command, and removes its links, so that a file no flag names is not there and no input is read back as an output. The toolbox has `cp SRC DST`, `true` and `false`; any
other program exits 127, `PROGRAM: not a program of the sandbox (it has cp, false and true)`. A test whose target runs another program
(`fbpython`, `sh`, ...) is excluded as `later:host-programs`.

## Copying a group, re-pinning

To copy another group (`tests/core/<group>`; for `cfg_constructor`, `tests/e2e/configurations/cfg_constructor`), take the GitHub archive of the commit and copy every file of the group's `test_*_data`
directories to `buck2/<group>/`, byte for byte. Add one row to `PINS.tsv` for each file, in path order. Then write `<group>/cases.tsv` and
`<group>/exclusions.tsv` from the group's `test_*.rs`, one row for each check or test. Then add the group to `_GROUPS` in `BUCK` (`groups_test.zig`
reads the staged groups and holds them to the directories of `buck2/`), to the groups of `tools/buck2_cases/BUCK`, and its run to
`//ci:all` and the PR workflow. A file the scrub (`//tools/scrub:scrub`) refuses is pinned with `-` and not copied, and its test is excluded.

When `tools/buck2` moves to a new release, every file is copied again from that release's commit, and every row of `PINS.tsv` gets the
new commit, sha256 and size. The tables are then read again against the new tests.
