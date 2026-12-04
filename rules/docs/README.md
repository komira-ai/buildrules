# docs

The examples of a repository's documentation are tested by the build, and a repository runs the docblocks it pins. `defs.bzl` has these rules:

| rule | what it does |
|---|---|
| `doc_examples` | lists example files (`srcs`) and runs a test program (`run`) over them as a build action. Its output, the marker `<name>.sha256`, holds the sha256 of the srcs and exists only if the run passed. |
| `docs_check` | runs the docblocks a repository pins from a release, on a linux x86_64 execution platform, and writes its report. |
| `doc_examples_check` | fails the build with `example-untested` for each file under a root of `[examples]` in a `docs.toml` that no `doc_examples` target lists. |

The code blocks of this page are not run yet; they are marked `text`.

## doc_examples

```text
load("@buildrules//rules/docs:defs.bzl", "doc_examples")

doc_examples(
    name = "greet",
    srcs = ["examples/greet.conf", "examples/greet.conf.expected"],
    run = ":example_check",
    args = ["examples/greet.conf"],
)
```

- `srcs`: the example files, files of the tree (a file a rule makes is refused at analysis), and any expected output the run compares
  with. At least one.
- `run`: an ordinary test program, any executable target: exit 0 is a pass, anything else a failure. `check marker` (rules/check) starts
  it with `args`, in the action's working directory, where each src is at its repository path, and with a scratch directory of its own
  (`TMPDIR` and `HOME`). Its output is held back and, when it fails, written to the action's output, so the failure says why.
- `args`: the arguments of the program, such as the examples by their repository paths. Nothing is added to them.

Two actions: the run (`doc_examples_run`), which writes `<name>.passed` only when the program exits 0, and then the marker
(`doc_examples_marker`): `docblocks digest` (tools/docs/docblocks) writes the sha256 of the srcs, sorted by path, each framed by its path
and length, as 64 hex digits and a newline. The marker action takes `<name>.passed` as an input, so it runs only after a run that passed,
and a cache hit of the marker means a run passed on exactly these srcs. A run that fails fails the build, and there is no marker.

The rule writes no file of the tree and no expected file. An expected output is a src written by hand; a run that needs one that is not
there fails, like any other failure of the run.

## doc_examples_check

```text
load("@buildrules//rules/docs:defs.bzl", "doc_examples_check")

doc_examples_check(
    name = "examples_listed",
    docs = "docs.toml",
    files = glob(["examples/**"]),
    examples = [":greet", ":farewell"],
)
```

- `docs`: the `docs.toml` whose `[examples] roots` are held (tools/docs/README.md has its keys).
- `files`: the files on disk under the roots, files of the tree of this package; a glob does not go into a package below (a directory
  with a BUCK file), so a root is held whole only by a check in the package that holds it.
- `examples`: the `doc_examples` targets. Their markers are inputs of the check, so it is green only when every example is listed and
  every run passed.

`docblocks examples --docs FILE --report FILE --file FILE... --listed FILE...` writes the report and exits 1 when it holds a refusal, which
fails the build. A file under a root that no target lists is refused at its line 1:

```text
rules/docs/tests/examples/farewell.conf:1:example-untested: no doc_examples target lists this file, which is under the example root `rules/docs/tests/examples` (rules/docs/tests/docs.toml:14): list it in the `srcs` of the doc_examples target whose run tests it
```

A file under no root is not judged, and a listed file under no root is no refusal. A `docs.toml` that does not read or decode is refused
with its own codes too (tools/docs/README.md), so the check never passes on roots it could not read.

## Tests

The fixtures are in `tests/BUCK`; every example and expected output there is written by hand. `tests/example_check.zig` is the test
program they run: it reads `name = "<text>"`, refuses any other key, and compares `hello, <text>` with `<example>.expected`.

| target | what it shows |
|---|---|
| `listed_file_passes` | every file under the root is listed, every run passed: green (built by `//ci:all`) |
| `untested_file_fails_with_example-untested` | a file under the root no target lists: red with `example-untested` and the file |
| `bad_key_in_example_file_turns_examples_red` | a hand-written example with a key the run refuses: red, no marker |
| `absent_expected_file_fails` | a run that needs an expected file and none exists: red, no marker |
| `marker_absent_when_run_fails` | a run that exits 1: red, no marker |

The red ones are left out of `//ci:all` (ci/all.bzl) and held by `buck2 bxl //ci:completeness.bxl:check`, which builds each, requires
the failure and its text, and requires its control to build (ci/negative.bzl, `FAULTY`). The verbs of docblocks the rules run are tested
in tools/docs/docblocks (`examples_unit`, `docblocks_driver`).

## docs_check

A repository pins the docs tools of a release by the sha256 and size the release's pins file states (RELEASING.md, "The docs tools"), and
names the docblocks download here:

```text
load("@buildrules//rules/core:pinned_file.bzl", "pinned_file")
load("@buildrules//rules/docs:defs.bzl", "docs_check")
load("@buildrules//rules/kpin:pins.bzl", "pin_kwargs")
load(":pins.lock.bzl", "PINS")

pinned_file(name = "docblocks", executable = True, **pin_kwargs(PINS, "docblocks", "linux-x86_64"))
docs_check(name = "docs_check", docblocks = ":docblocks")
```

The check is one action on a linux x86_64 execution platform (the platform of the docblocks it runs): `docblocks selftest-pass --report
<name>.json`, whose output is the report it writes, `{"refusals":[]}`. A docblocks that cannot run there, or exits other than 0, fails the
build. `selftest-pass` is the verb of docblocks that needs no input; the verbs that read a repository's pages take its `docs.toml` and
pages. `tests/docs_consumer` is a repository that loads this rule and builds it with this commit's docblocks.
