# rules/docs

The rules of the documentation tools (`tools/docs/README.md`). So far one: `proto_descriptors`.

## proto_descriptors

    load("@buildrules//rules/docs:defs.bzl", "proto_descriptors")

    proto_descriptors(
        name = "descriptors",
        dump = ":dump_descriptors",
    )

The target is `descriptors.binpb`: the one `FileDescriptorSet` of a repository's protobuf API, as the repository's own code holds it. `protodoc pages`
(`tools/docs/README.md`) makes the reference pages from it, and the planned MCP catalog is to be made from it too, so the API the reference describes is the API the code was built with: the same
bytes, not a second compile of the `.proto` files by another compiler with other flags.

`dump` is a program the repository builds (a Rust binary in the proto crate, say): a target whose one default output is the executable,
built for the platform the action runs on. Analysis refuses a target with no default output or more than one.

The action is `proto_descriptors_run` (`proto_descriptors_run.zig`), which runs

    <dump> --out descriptors.binpb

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

```rust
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

## Tests

| target | what it proves |
|---|---|
| `:run_unit` | the runner in-process (`proto_descriptors_run_test.zig`) over a fixture dump built once per behaviour (`dump_fixture.zig`, `dump_<behaviour>`): the dump sees no variable, an empty directory and only `--out descriptors.binpb`, is found by a relative path from the runner's working directory (not from its own), and its bytes are kept exactly (an empty file too); a dump that cannot be started, exits non-zero, is killed, writes no file, writes a directory or a link, leaves other files, or removes its directory fails with its message; a directory that is not empty, cannot be made or is a file, and every bad command line, are refused; every allocation that fails ends the run with `OutOfMemory` |
| `:rule_e2e` | the rule built by buck2 like any user's target (`rule_test.zig`): the targets `:env_set`, `:cwd_set`, `:args_set`, `:bytes_set` and `:empty_set` over the fixture hold an empty environment, an empty directory, the one flag, the exact bytes and an empty file |
| `:dump_with_one_output_is_accepted`, `:dump_with_no_output_is_refused`, `:dump_with_two_outputs_is_refused` | the analysis refusal of a dump that is not one program (`checks.bzl`) |
| `:coverage_floor` | the runner's line and branch coverage, held to `coverage_floor.txt` |
