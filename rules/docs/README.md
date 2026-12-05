# docs

The rules of the documentation tools (`tools/docs/README.md`). The examples of a repository's documentation are tested by the build,
the descriptor set of a repository's protobuf API is written by its own code, and a repository runs the docblocks it pins. `defs.bzl`
has these rules:

| rule | what it does |
|---|---|
| `doc_examples` | lists example files (`srcs`) and runs a test program (`run`) over them as a build action. Its output, the marker `<name>.sha256`, holds the sha256 of the srcs and exists only if the run passed. |
| `doc_examples_check` | fails the build with `example-untested` for each file under a root of `[examples]` in a `docs.toml` that no `doc_examples` target lists. |
| `docs_check` | runs the docblocks a repository pins from a release, on a linux x86_64 execution platform, and writes its report. |
| `proto_descriptors` | runs a repository's descriptor dump binary with an empty environment in an empty directory; its output is the `descriptors.binpb` the dump wrote, byte for byte. |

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

## proto_descriptors

```text
load("@buildrules//rules/docs:defs.bzl", "proto_descriptors")

proto_descriptors(
    name = "descriptors",
    dump = ":dump_descriptors",
)
```

The target is `descriptors.binpb`: the one `FileDescriptorSet` of a repository's protobuf API, as the repository's own code holds it. `protodoc pages`
(`tools/docs/README.md`) makes the reference pages from it, and the planned MCP catalog is to be made from it too, so the API the reference describes is the API the code was built with: the same
bytes, not a second compile of the `.proto` files by another compiler with other flags.

`dump` is a program the repository builds (a Rust binary in the proto crate, say): a target whose one default output is the executable,
built for the platform the action runs on. Analysis refuses a target with no default output or more than one.

The action is `proto_descriptors_run` (`proto_descriptors_run.zig`), which runs

```text
<dump> --out descriptors.binpb
```

- with an **empty environment**: no `PATH`, `HOME`, `TMPDIR`, `LANG`, nothing. The dump cannot read a setting from it, so it cannot write a
  different set on another machine.
- in an **empty directory**, its working directory, which is the action's output. The dump writes `descriptors.binpb` there, as a
  relative path.
- with stdin and stdout on `/dev/null`; stderr goes to the build's log.

The action passes when the dump exits 0 and the directory holds `descriptors.binpb`, a regular file, and nothing else. The target's output
is that file, holding the bytes the dump wrote: the action does not decode, rewrite or check them (`tools/docs/protodoc` is the reader). It fails, and the message names the dump, when:

| the dump | message |
|---|---|
| cannot be started | ``cannot run `<dump>`: <error>`` |
| exits with a status other than 0 | ``` `<dump>` exited with status <n>``` |
| is ended by a signal (or reported stopped) | ``` `<dump>` did not exit: Signal <n>``` (`Stopped <n>`, `Unknown <n>`) |
| exits 0 without writing the file | ``` `<dump>` exited 0 and wrote no descriptors.binpb: <error>``` |
| writes a directory, a symbolic link or any other non-regular file there | ``` `<dump>` wrote descriptors.binpb as something other than a regular file``` |
| leaves anything else in its directory | ``` `<dump>` left files beside descriptors.binpb: <names, sorted>``` |
| removes its directory | ``` `<dump>` removed the directory it ran in``` |

Every message starts with `proto_descriptors_run: `. The action has nothing in it that depends on the machine or the run: no time, no path in
the output, no variable. The same dump gives the same bytes, and the output directory holds only them.

### What a dump binary does

1. It takes `--out <path>` and writes one file at that path: the bytes of the `FileDescriptorSet` the crate's code is built with (its
   `FILE_DESCRIPTOR_SET` constant), unchanged. It writes nothing else, anywhere.
2. The set is complete. It holds every `.proto` file of the API **and every file they import** (protoc's `--include_imports`: the
   well-known types too), so every type name resolves inside the set.
3. It keeps the **source code info** (protoc's `--include_source_info`): the comments of the `.proto` files are the text of the reference.
4. It keeps **custom options**: an option defined by an extension of `google.protobuf.MethodOptions` (or any options message) stays in the
   options message as the extension field, by its number, as protoc writes it. The set is not decoded and encoded again on the way, which
   could drop a field the decoder does not know.
5. It is deterministic: the same build of the dump writes the same bytes every time. It reads no file, clock, network or variable; the
   constant is compiled into it.
6. It exits 0 when it wrote the file, and otherwise exits with another status and says why on stderr.

A dump in Rust, for a proto crate whose build script has protoc write the set (`prost_build::Config::file_descriptor_set_path`; prost-build
runs protoc with `--include_imports` and `--include_source_info`, and the file is protoc's own output) and whose `lib.rs` holds it as
`pub const FILE_DESCRIPTOR_SET: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/descriptors.binpb"));`:

```text
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [flag, out] = args.as_slice() else {
        eprintln!("usage: dump_descriptors --out FILE");
        return ExitCode::from(2);
    };
    if flag != "--out" {
        eprintln!("usage: dump_descriptors --out FILE");
        return ExitCode::from(2);
    }
    match std::fs::write(out, demo_proto::FILE_DESCRIPTOR_SET) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("dump_descriptors: cannot write {out}: {e}");
            ExitCode::FAILURE
        }
    }
}
```

`env!("OUT_DIR")` is read when the crate is compiled, not when the dump runs.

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

## Tests

### doc_examples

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

### proto_descriptors

In this directory (`BUCK`).

| target | what it proves |
|---|---|
| `:run_unit` | the runner in-process (`proto_descriptors_run_test.zig`) over a fixture dump built once per behaviour (`dump_fixture.zig`, `dump_<behaviour>`): the dump sees no variable, an empty directory and only `--out descriptors.binpb`, is found by a relative path from the runner's working directory (not from its own), and its bytes are kept exactly (an empty file too); a dump that cannot be started, exits non-zero, is killed, writes no file, writes a directory or a link, leaves other files, or removes its directory fails with its message; a directory that is not empty, cannot be made or is a file, and every bad command line, are refused; every allocation that fails ends the run with `OutOfMemory` |
| `:rule_e2e` | the rule built by buck2 like any user's target (`rule_test.zig`): the targets `:env_set`, `:cwd_set`, `:args_set`, `:bytes_set` and `:empty_set` over the fixture hold an empty environment, an empty directory, the one flag, the exact bytes and an empty file |
| `:dump_with_one_output_is_accepted`, `:dump_with_no_output_is_refused`, `:dump_with_two_outputs_is_refused` | the analysis refusal of a dump that is not one program (`checks.bzl`) |
| `:coverage_floor` | the runner's line and branch coverage, held to `coverage_floor.txt` |
