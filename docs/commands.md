# Commands and flags

`buildrules` is one program with a command for each task: `buildrules <command> [flags]`. Each command is one process. There is no daemon,
so there is no command to start or stop one. `buildrules --help` lists the commands, and `buildrules <command> --help` gives the flags
and the exit codes of one command.

You give settings as flags. The local runner finds its default store under `HOME`, and a query of a store behind an S3 front signs its
requests with `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_REGION` when they are set.

The exit codes: `0` ok, `1` failed, stale or refused (the message tells the fix), `2` usage. `build`, `test` and `run` also exit `3` when
the runner failed (its store did not answer): you can try the same command again. `run` exits with the code of its program once the
program runs.

## Build, test and run

| command | what it does |
|---|---|
| `build TARGET...` | builds each target, in the order given, and prints a line for each: `ran`, `hit`, `failed` or `skipped`, then the summary line `Jobs: N (cached: N, ran: N, failed: N)` |
| `test TARGET...` | builds the targets and runs the tests they select, then prints a line for each test and the line `Tests: N (pass: N, fail: N, timeout: N, skip: N, refused: N)` |
| `run TARGET [-- ARGS...]` | builds one target, then runs the command line of its `RunInfo` with `ARGS` after it, and exits with the code of the program |
| `log REQUEST --store DIR` | prints the events of a request again, then its summary line; `REQUEST` is the ID of the `Request:` line |

A `TARGET` is `cell//package:name`, or `cell//package:name[sub]` for a sub-target. `build` and `test` also take a pattern of many targets:
`cell//package:` (each target of a package) or `cell//package/...` (each target of a package and of the packages below it). The cells are
the cells of `RULES.toml` in the working directory.

The flags of the three commands:

| flag | what it does |
|---|---|
| `--platform LABEL` | the target platform; with no flag, the platform that the detectors of `RULES.toml` give |
| `--config KEY=VALUE` | sets a key that `RULES.toml` declares in `[config]`; a key that it does not declare is refused (exit 2) |
| `--store DIR` | the directory of the store; the local runner uses `~/.cache/buildrules` when no flag is given |
| `--jobs N` | how many target jobs run at one time, from 1 to 1024; each job is a process of its own when `N` is more than 1 |
| `--keep-going`, `--no-keep-going` | `build` and `test`: go on past a target that failed (the default), or stop at the first pattern with a failed target |
| `--out DIR` | `build`: copy the outputs to `DIR`, and print `LABEL PATH` for each; `-` writes the one output to standard output |
| `--json` | `build` and `test`: print one JSON object in place of the lines |
| `--build-report FILE` | write the build report, a JSON object with an entry for each target, with the field names of Buck2's `--build-report` |
| `--tree T` | build the captured tree with the SHA-256 digest `T`, not the working directory; the local runner refuses it |

The local runner takes only the config key `rerun` ([local-cache.md](local-cache.md)).

Each command prints its flags with `--help`. The build runs this block with the `buildrules` of the same commit and compares what it
prints with the text below, byte for byte:

```sh
buildrules run --help
```

```output
usage: buildrules run TARGET [--tree T] [--platform LABEL] [--config KEY=VALUE]... [--jobs N] [--store DIR]
                       [--build-report FILE] [-- ARGS...]

Builds TARGET, then runs the command line of its RunInfo, its artifacts at the paths the runner put them, with ARGS after it,
verbatim, in the working directory. `Request: ID`, the target's line and the summary line `Jobs: N (cached: N, ran: N, failed:
N)` go to standard error; standard output is the program's.
A TARGET is a target (`cell//pkg:name`, or `cell//pkg:name[sub]` for one of its sub-targets) or, but for `run`, a pattern of
many (`cell//pkg:`, `cell//pkg/...`), read as Buck2's command line reads it, against the cells of RULES.toml in the working
directory. There is no daemon, so no command to stop one.

  --tree T             build the captured tree whose SHA-256 digest is T (64 lowercase hexadecimal digits), not the
                       working directory; the local runner refuses it, as it builds the working directory
  --platform LABEL     the target platform (default: the platform RULES.toml's detectors give)
  --config KEY=VALUE   set a config key that RULES.toml declares in [config], VALUE read as the key's type (an int in
                       decimal, a bool true or false, a list its items between commas); a key it does not declare is
                       refused with the keys it declares; the local runner takes the key rerun alone
  --jobs N             how many target jobs run at once, each its own process above 1 (1 to 1024; default 1)
  --store DIR          the directory the runner keeps its results in (default ~/.cache/buildrules for the local runner)
  --build-report FILE  write the request's build report to FILE: a JSON object with an entry per target, with the field
                       names of Buck2's --build-report where a reader reads them

Exit codes: the program's; before it runs, 1 the target failed or has no RunInfo, a label or RULES.toml was refused, or the
report was not written, 2 usage, 3 the runner failed (retry).
```

## Queries

Each query answers as `buck2 uquery` does. With `--store DIR`, or `--endpoint URL --bucket NAME` for a store behind an S3 front, it reads
the stored build graph, and `--cell CELL` is necessary. With no store, it evaluates every package of the working directory first, and then
answers from that graph. That is slow in a big repository.

| command | what it prints |
|---|---|
| `deps TARGET [--depth N]` | `TARGET` and each target it depends on |
| `rdeps TARGET [--universe PATTERN] [--depth N]` | `TARGET` and each target of `PATTERN` (default `//...`) that depends on it |
| `owners PATH...` | the targets whose sources hold each path |
| `targets PATTERN...` | the targets of each pattern |
| `uquery EXPR` | the answer to any expression of the uquery language |
| `affected --paths PATH... [--needed-for TARGET]` | the targets that an edit of the paths affects, in waves of dependencies, with their tests |

`--json` prints a JSON array, and `--output-attribute REGEX` prints the attributes of each target whose names match.
[local.md](local.md), section "Queries", runs `rdeps` on a small repository.

## Move from Buck2

| command | what it does |
|---|---|
| `convert [--check] [DIR...]` | writes a `RULES` file beside each `BUCK` file and a `RULES.defaults` file beside each `PACKAGE` file, byte for byte; `--check` writes nothing and fails when a copy differs |
| `convert-config` | prints the `RULES.toml` that the `.buckconfig` of the working directory maps to, and lists each key that it could not map |
| `check-load --cell CELL [--cell-dir DIR]` | loads each `.bzl` file of a cell through the build engine, and lists the natives that the engine does not have yet |
| `check-corpus --repo DIR --against FILE` | evaluates each `BUCK` file of a checkout and compares the targets with the output of `buck2 uquery` for it |

[buck2-differences.md](buck2-differences.md) tells what changes in the repository when it moves.

## Generated files of a language

These commands write the files that the rules of a language read, and check that the files are current. [how.md](how.md) tells how to
use each of them.

| command | what it does |
|---|---|
| `init` | writes the buildrules cell, `toolchains/`, `platforms/`, lines of `.gitignore`, `rust-toolchain.toml` and a Cargo workspace into a repository |
| `cargo new`, `cargo init`, `cargo adopt` | makes or adopts a Cargo package that the build knows |
| `sync` | writes the table of a Cargo workspace (`buildrules.lock.bzl`), its macro wrapper and `third_party/buildrules` |
| `npm sync`, `npm check` | writes the table and the glue of an `npm_package`, and checks them offline |
| `mojo sync`, `mojo check` | writes the table of each Mojo package from the unit graph of mopm, and checks it offline |
| `check` | fails unless the generated files still agree with the files of Cargo, and of mopm for Mojo packages |
| `rust-project develop`, `rust-project check TARGET` | writes `rust-project.json` for rust-analyzer, and gives the diagnostics of a member |

## Commands for runners and CI

People do not usually run these: `job-analyze` evaluates one package at a tree for the graph of the tree as a delta on a stored graph
([Graph delta](graph-delta.md)), `job-build` builds one target at a tree into a store for a runner, `graph` writes and checks the build
graph tables of a store, and `autopin` writes the pin tables of a Dependabot pull request.
