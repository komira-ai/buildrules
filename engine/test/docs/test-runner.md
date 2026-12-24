# The test runner

The test runner of the build engine (`engine/test`, `runner.zig`) runs the tests of a request. A test target is built first, as any
target is (engine/job's target job). The runner then reads its `ExternalRunnerTestInfo`, runs its command once as an action of its own,
and keeps what the run gave as a record of the store. A second request at the same inputs finds that record and runs nothing.

The rules of this repository build `ExternalRunnerTestInfo` with `type = "custom"`. For such a provider, a passed test is a fact about its
inputs: the runner keeps that fact, and a library whose tests passed at its inputs does not run them again.

## Which tests run

The request names targets, each already built. `selection.zig` turns them into tests:

| target named | tests |
|---|---|
| a test: it gives `ExternalRunnerTestInfo` | itself |
| a target of a rule named `test_suite` that is not a test | each of its dependencies: a test, or a `test_suite` expanded in turn |
| any other target | none; with `Filter.include_tests`, each target of its `tests` attribute, a test or a `test_suite` |

Each test runs once, in the order it was first reached, though a suite and the request name it both. A target reached through a suite or a
`tests` attribute that is not a test or a suite is refused by name, and so is a target that was not built.

The labels of a test filter it last (`Filter`). A label of `Filter.exclude` leaves the test out. When `Filter.labels` is not empty, only
the tests that have one of its labels run. `exclude` wins over `labels`. The filter applies to a test the request names, too.

## What the runner reads of a test

`spec.zig` reads these fields of `ExternalRunnerTestInfo`:

| field | what the runner does |
|---|---|
| `test_type` | runs the command when it is `custom`; refuses any other type (`junit`, `gtest`, ...), naming it, until a rule needs one |
| `command` | renders it as a `run` action's command is rendered; refuses None or a command line with no argument |
| `env` | renders each value as one argument |
| `labels` | gives the labels for the filter; a label `timeout=<seconds>` gives the test's timeout |
| `local_resources` | refuses a resource whose value is a label: the runner does not set up local resources yet |
| `run_from_project_root`, `use_project_relative_paths` | refuses `False`: the command runs from the project's root, its paths relative to it |

The other fields do not change what the runner does.

The command runs with no output declared. Each artifact that the command or the environment names is an input. A source comes from the
tree. An output comes from the result record of the target that built it: the test target, or one of its dependencies.

### Timeouts

`ExternalRunnerTestInfo` has no timeout field. A test gives its timeout with one label `timeout=<seconds>`, a decimal number from 1 to
4294967295. A second such label, or one with another value, refuses the test. A test with no such label takes the timeout of the request
(`Inputs.timeout_seconds`). With neither, the test has no timeout.

The sandbox enforces the timeout. When the time passes, it kills every process the command started (engine/sandbox) and reports
`timed_out`. The runner records the status `timeout`.

## The test key

The record of a test is kept under its test key: the SHA-256 of these bytes:

1. the text `buildrules-test-key-1` and one byte 0;
2. the target key of the test target (32 bytes);
3. the action key of the test's command (32 bytes; engine/key/docs/action-cache.md): its arguments, its environment, the path, mode and
   digest of each input, and the properties of the execution platform;
4. the timeout: one byte 1 and the seconds as 4 bytes little-endian, or one byte 0 when there is none;
5. the value of the config key `rerun`: its length as 8 bytes little-endian, then its bytes.

### The config key `rerun`

`rerun` is a config key of type `string` that a repository declares in its RULES.toml; this repository's RULES.toml does not declare it.
The runner takes the value of the request, or the key's default when the request gives none (`rerunOf`). That value is in each test key
and in no target key; only the default is in the target keys. A repository declares it so:

```toml
[config.rerun]
type = "string"
default = ""
doc = "Change the value to run every test again."
```

A value not used before makes new test keys, so every test runs again while every target result stays. `rerunOf` refuses a value when
RULES.toml does not declare the key, and a key declared with another type than `string`; with neither a value nor the key, the value is
empty. The default value is also in every target key, as the default of each declared key is (docs/rules-toml.md), so a change of the
default in RULES.toml builds everything again.

## The record

A run writes two objects:

- the test result record, `TST` version 1 (`test_record.zig`), stored as a blob;
- an ordinary action cache record (`ACR`, engine/store's `ac_record.zig`) under the test key, whose one output, `test.tst`, is that blob. Its
  exit code is the command's (-1 when no exit code, after a signal or the timeout), and its stdout and stderr are the command's log.

The test result record holds the test key, the status, how the command ended, the duration and the log:

    "TST"  version u8 (1)  key (32 bytes)  status u8  end u8  code u8  duration_us uvarint  stdout blob  stderr blob

| status | the command |
|---|---|
| 1 `pass` | exited with 0 |
| 2 `fail` | exited with another code than 0 and 77, or was killed by a signal |
| 3 `timeout` | ran out of time |
| 4 `skip` | exited with 77, the code of a skipped test in Automake's and Meson's test drivers |

`end` is 1 for an exit (the exit code in `code`), 2 for a signal (its number in `code`), and 3 for the timeout (`code` 0). The status and
the end always agree; `decode` refuses a record where they do not.

Every status is written, so a second request finds a failure too, and fails again without running the test. Set a new value of `rerun`
to run it again. The write is create-only: when two runners write one key, the first record stays, and it is the result of both.

## Namespaces

The runner writes its records to the namespace of whoever runs the request, by the store's rule (docs/store-layout.md). A trusted runner
writes the shared namespace. Any other runner writes the private namespace of its principal, and looks up its own namespace and then the
shared one. An untrusted request therefore never writes a record, a pass or any other, that a shared lookup finds.

## The request

A request fails when one of its tests fails, runs out of time, or is refused. A refused test does not stop the others. A selection that
is refused runs no test. A skipped test lets the request pass.

Given an event stream, each test writes the events of an action of category `test` whose identifier is the test's label. A found record
writes `action_hit`. A run writes `action_start` and `action_end`, then `failure` with the log's digests when the test failed or ran out
of time.
