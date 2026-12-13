# engine/testdata

The data directories of Buck2's own tests (`tests/core` of facebook/buck2), run against the engine. Buck2's tests run the `buck2` command
over a small repository and check its exit status and output. This harness runs the engine's command over the same repository and checks the
same things. Each check is written by hand from the Rust test. A test the engine cannot run yet is listed with the reason.

This package is not an engine module (`../modules.bzl`). It is a Zig library, `testdata`, that reads every file through a `tree.Tree`. The
program that opens the directories, and the target that runs a group, are in `tools/buck2_cases`.

```
./buck2 build //tools/buck2_cases:run_configurations --out -
./buck2 build //tools/buck2_cases:run_interpreter --out -
./buck2 build //engine/testdata:tests
```

The first two commands print the report of a group (`configurations`, `interpreter`). The PR check builds them and prints them into its
log. The last command builds the tests of the harness.

## Layout

| path | what |
|---|---|
| `buck2/` | the files of Buck2, copied byte for byte: `buck2/<group>/<test>_data/...`, the bundled nano prelude (`buck2/e2e_util/nano_prelude/`), and Buck2's licence files (`LICENSE-MIT`, `LICENSE-APACHE`) |
| `buck2/PINS.tsv` | one row for each file of `buck2/`: its upstream path, the commit it was read at, its sha256 and its size |
| `<group>/cases.tsv` | the cases of the group that the harness runs, one row for each check |
| `<group>/exclusions.tsv` | every other test of the group, one row for each test, with the reason |
| `runner.zig` | one group run (`run`) and the program's command line (`entry`) |
| `tables.zig` | how `PINS.tsv`, `cases.tsv` and `exclusions.tsv` are read |
| `buckconfig.zig` | a data directory's `.buckconfig` as `RULES.toml` |
| `engine.zig` | Buck2's command as the engine's command, and the engine that runs it |
| `verdict.zig` | whether a run is what its case expects; Buck2's golden comparison |

The commit is the one the buck2 release of `tools/buck2` was built from. `buck2 --version` prints it after the date. At that commit the
tests of `tests/core` are Rust (`test_*.rs`), so a row cites `FILE.rs:LINE`.

The groups are `configurations` (the top-level `test_*.rs` of `tests/core/configurations`; its `transition/` subdirectory is a group of its
own, not copied yet) and `interpreter` (`tests/core/interpreter`). The data of `configurations` also needs Buck2's bundled nano prelude,
`tests/e2e_util/nano_prelude/`, copied to `buck2/e2e_util/nano_prelude/` (see the translation of `[external_cells]` below). Its `BUCK` file
is pinned and not copied: a file of that name would make the directory a package of this repository, and the harness reads only the `*.bzl`
files.

A few files of `interpreter` are pinned and not copied (their rows have `-` for the file), because the scrub (`//tools/scrub:scrub`)
refuses something in them:
- `test_load_toml_data/example.toml` holds a date.
- Some golden files of the visibility, `within_view` and peak-allocation tests hold a log line with the address of a host of Buck2's
  maintainers.

The tests that read those files are listed in `exclusions.tsv`.

## A group run

1. Every file of `buck2/` must be a row of `PINS.tsv` with that size and sha256, and every row (except a `-` row) must be a file. A symlink is
   refused. A file that is not pinned is refused by name. This check runs before any case.
2. The tables are read. Each case's data directory must exist under `buck2/<group>/`, and each golden must be a file in it. An id cannot be
   in both tables. A group with no case is refused.
3. Each case runs over a copy of its data directory in memory: the files as they are, each build file renamed `BUCK`, a `RULES.toml`
   translated from the directory's `.buckconfig`, and, when the `.buckconfig` names the bundled cell, that cell's files.
4. The run is judged, and the report gets one line for each case, then one line for each exclusion.

A refusal in step 1 or 2 is an error of the data: nothing runs, and the program exits 2. A case that fails is not skipped: its line says
why, and the program exits 1. The program exits 0 only when every case passes.

The report:

```
pass ID (SOURCE)
fail ID (SOURCE): WHY
excluded ID (SOURCE): REASON
excluded as daemon-only: K
cases P/N excluded M
```

## The translation

**The command.** Buck2's `targets ARGS` is the engine's `targets --json ARGS`, with any `--json` in ARGS given once. Buck2's `cquery ARGS`
is the engine's `cquery ARGS`. Every other argument is passed as written, and the engine refuses a flag it does not have. Both commands
read the build files with the globals of the configuration rules and providers (`engine/config`). Any other command of Buck2 (`uquery`,
`build`, `audit`, ...) has no engine command over a tree yet. It is refused, and the case fails with that reason.

**The `.buckconfig`.** These parts are translated:

- `[cells]` and `[repositories]`: each cell and its path. A cell whose path an earlier cell has is an alias of that cell.
- `[cell_aliases]` and `[repository_aliases]`: each alias.
- `[buildfile] name`: the build file. The copy names it `BUCK`. Without it, the build file is `BUCK`, Buck2's default.
- `[external_cells] nano_prelude = bundled`: Buck2's bundled `nano_prelude` cell, which `[cells]` or `[repositories]` puts at a path. It is an
  ordinary cell at that path. Its files are the vendored `buck2/e2e_util/nano_prelude/*.bzl` (what Buck2 bundles: the `BUCK` file of that
  directory is `buck_filegroup(srcs = glob(["*.bzl"]))`), copied into the case's tree at that path. A case whose `.buckconfig` names the
  cell while the vendored files have none, or `[cells]` has no `nano_prelude`, is refused.
- the cell or alias `prelude`, when its directory (in the data directory, or the bundled cell) holds `prelude.bzl`: Buck2 loads that file
  into every build file, which is what RULES.toml's `globals` does.

Anything else is refused with its line: another section (`[buck2]`, `[build]`, `[project]`, ...), another external cell or another origin
than `nano_prelude = bundled`, another `[buildfile]` key, more than one build file name, an include, and a `.buckconfig` below the root of
the data directory. The case fails with that reason.

**The output.** A case reads stdout or stderr. It checks that the stream contains the text, lacks it, is exactly it (the byte where they
differ is reported), or matches a golden file. A golden is compared as Buck2's `golden()` compares one (tests/e2e_util/rust/src/golden.rs):
the output gets Buck2's header, each line ends in `\n`, and the lines that are a CI label (`"ci:...",`) are dropped from both texts. There
is one difference: before a CI label, only spaces and tabs are skipped. Buck2's pattern also skips the other Unicode spaces.

## The tables

The fields are separated by tabs, and every field is non-empty. A line that is empty or starts with `#` is skipped. Each table's header
comment describes its columns. An error names the table and the line.

- **cases.tsv**: id, data directory, Buck2's command (words separated by one space), exit (a number, or `nonzero` for
  `expect_failure()`), stream, match (`contains`, `lacks`, `exact`, `golden`), text (`\n`, `\t` and `\\` are escapes; for `golden`, the
  golden file's path), and source.
- **exclusions.tsv**: id, source, reason. The reason `daemon-only` marks a test of Buck2's daemon (preemption, the event log, a restart).
  The engine has no daemon, and the report counts these tests.

An id is `FILE::FUNCTION`. When one test gives more than one row (some of its checks run and others are excluded), each row's id ends in
`#LINE`, the line of that check. The source is the test's file and line.

A vendored file or an expectation is never edited to make a case pass. A test the engine cannot pass is listed in `exclusions.tsv` with the
first thing in it that the engine cannot do. When the engine can do it, the test moves to `cases.tsv`.

## Copying a group, re-pinning

To copy another group (`tests/core/<group>`), take the GitHub archive of the commit and copy every file of the group's `test_*_data`
directories to `buck2/<group>/`, byte for byte. Add one row to `PINS.tsv` for each file, in path order. Then write `<group>/cases.tsv` and
`<group>/exclusions.tsv` from the group's `test_*.rs`, one row for each check or test. Then add a `buck2_cases_run` target for the group in
`tools/buck2_cases/BUCK`, and build it where `//ci` and the PR workflow build `run_interpreter`. A file the scrub (`//tools/scrub:scrub`) refuses is pinned with `-` and not copied, and its test is excluded.

When `tools/buck2` moves to a new release, every file is copied again from that release's commit, and every row of `PINS.tsv` gets the
new commit, sha256 and size. The tables are then read again against the new tests.
