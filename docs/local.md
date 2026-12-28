# Building on your own machine

`buildrules build`, `buildrules test` and `buildrules run` build on the machine they run on when no farm is given: the command line is
the whole build. It reads the repository's `RULES.toml`, evaluates the build files the targets need, builds each target in the order of
its dependencies and keeps every result in a store directory, so a second build of the same sources runs nothing. No service, daemon or
account is involved. The only network requests it makes are the downloads a rule pins by URL and sha256.

The blocks of this page run, in this order, in an empty directory with no network, and their output is held to what is printed here.

## 1. What you need

- Linux on x86_64, and the `buildrules` program on your `PATH` ([how.md](how.md), "Get the command line").
- A clone of your repository, with a `RULES.toml` at its root. Nothing else: there is no farm to configure and nothing to start.

## 2. A repository to build

The blocks below write a small repository of one package, at its root. `RULES.toml` names the cell, the file of globals every build
file reads, and the platforms:

```toml file=RULES.toml group=tour
execution_platforms = ["exec"]
globals = "prelude.bzl"

[cells]
root = "."

[platforms]
exec = "root//:exec"
linux = "root//:linux"
```

The globals define the configuration rules the platforms are made of, and `defs.bzl` one rule, `note`, which writes a file of text and
may depend on other notes:

```sh group=tour
printf '%s\n' \
  'def _impl(ctx):' \
  '    return [DefaultInfo()]' \
  'constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})' \
  'constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {' \
  '    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),' \
  '})' \
  'platform = rule(impl = _impl, is_configuration_rule = True, attrs = {' \
  '    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),' \
  '})' > prelude.bzl
printf '%s\n' \
  'def _note(ctx):' \
  '    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", ctx.attrs.text))]' \
  'note = rule(impl = _note, attrs = {' \
  '    "text": attrs.string(),' \
  '    "deps": attrs.list(attrs.dep(), default = []),' \
  '})' > defs.bzl
```

The build file, `RULES`, holds the platforms and three notes: `banner` depends on `greeting`, and `other` on nothing:

```sh group=tour
printf '%s\n' \
  'load("//:defs.bzl", "note")' \
  'constraint_setting(name = "os")' \
  'constraint_value(name = "linux_os", constraint_setting = ":os")' \
  'constraint_value(name = "exec_os", constraint_setting = ":os")' \
  'platform(name = "linux", constraint_values = [":linux_os"])' \
  'platform(name = "exec", constraint_values = [":exec_os"])' \
  'note(name = "greeting", text = "hello")' \
  'note(name = "banner", text = "*** hello ***", deps = [":greeting"])' \
  'note(name = "other", text = "other")' > RULES
```

## 3. Build

Each build prints `Request: ID` first, an id of its own each time; the blocks below leave that line out (the `while` loop). Then a line
for each target, `ran` (built now) or `hit` (its result was in the store), and the summary line:

```sh group=tour
buildrules build //:greeting //:banner //:other --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
ran root//:greeting
ran root//:banner
ran root//:other
Jobs: 3 (cached: 0, ran: 3, failed: 0)
```

The same build again runs nothing: every result is found in the store.

```sh group=tour
buildrules build //:greeting //:banner //:other --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
hit root//:greeting
hit root//:banner
hit root//:other
Jobs: 3 (cached: 3, ran: 0, failed: 0)
```

Change what `greeting` writes and build again: `greeting` and `banner`, which depends on it, are built again; `other` is found.

```sh group=tour
printf '%s\n' \
  'load("//:defs.bzl", "note")' \
  'constraint_setting(name = "os")' \
  'constraint_value(name = "linux_os", constraint_setting = ":os")' \
  'constraint_value(name = "exec_os", constraint_setting = ":os")' \
  'platform(name = "linux", constraint_values = [":linux_os"])' \
  'platform(name = "exec", constraint_values = [":exec_os"])' \
  'note(name = "greeting", text = "hello, world")' \
  'note(name = "banner", text = "*** hello ***", deps = [":greeting"])' \
  'note(name = "other", text = "other")' > RULES
buildrules build //:greeting //:banner //:other --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
ran root//:greeting
ran root//:banner
hit root//:other
Jobs: 3 (cached: 1, ran: 2, failed: 0)
```

Each output is written below the root of the repository, at the path the target's result names. `--out DIR` copies them to a
directory of your choice, and `buildrules run TARGET` builds one target and runs the command line of its `RunInfo`.

## 4. The store

The results are kept in `~/.cache/buildrules`: content by its sha256 under `cas/`, folders under `trees/`, and the result of each target
job under `ns/shared/`, the layout of every store of buildrules. `--store DIR` keeps them somewhere else. A result is keyed by what the
target reads, never by where the repository is, so two clones of one repository at different paths share the results of one store.

Each request also keeps its events in the store under `requests/`, and `buildrules log ID` prints them again: the `ID` of the
`Request:` line.

`--jobs N` runs up to N targets at once, each in a process of its own (`buildrules job-build`); the default is one at a time, in the
process of the command. A target whose result is in the store starts no process.

What a target's actions run, they run in the sandbox of buildrules: a namespace of its own, with only the action's inputs in it and no
network. A target fails with the exit and the log of its action; a target whose dependency failed is not built.
An install script of an npm package (`npm_modules` with `"run"`) starts in its package's directory, which holds the package's files and
is the one directory it may write. On Linux such a script does not run locally yet: the pinned node needs the C library of the machine,
which the sandbox does not hold, so the action fails as node starts.

## 5. Queries

`buildrules targets`, `deps`, `rdeps`, `owners`, `uquery` and `affected` read a stored graph when given `--store DIR`, or
`--endpoint URL --bucket NAME`. With neither, they read the repository itself: every package of its root cell is evaluated first, and
the query runs on the graph that gives.

```sh group=tour
buildrules rdeps //:greeting
```

```output
root//:banner
root//:greeting
```

## 6. Limits

- Evaluating every package is slow in a big repository: a query with no store reads every build file of the root cell each time it
  runs. `build`, `test` and `run` evaluate only the packages their targets and the dependencies of those need.
- Only the root cell is queried with no store, and `--space`, `--trunk` and `--at`, which name a stored graph, are refused there.
  `affected` with no store does not know which build files load which `.bzl` file: an edited `.bzl` file marks only the targets of the
  package it is in, and its rule-type column is the rule's name alone (`node`), where a stored graph gives the file that defines it
  too (`root//rules/defs.bzl:node`).
- `--tree T`, which names a captured tree, is refused by the local runner: it builds the working directory. Of `--config`, it takes
  the key `rerun` alone.
- One person, one store: every result is in the shared namespace, written by the principal `local`. Results from a farm are not read.
