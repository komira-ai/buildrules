# docs

The rules of the documentation tools (`tools/docs/README.md`). The examples of a repository's documentation are tested by the build,
the descriptor set of a repository's protobuf API is written by its own code, and a repository runs the docblocks it pins. `defs.bzl`
has these rules:

| rule | what it does |
|---|---|
| `doc_examples` | lists example files (`srcs`) and runs a test program (`run`) over them as a build action. Its output, the marker `<name>.sha256`, holds the sha256 of the srcs and exists only if the run passed. |
| `doc_examples_check` | fails the build with `example-untested` for each file under a root of `[examples]` in a `docs.toml` that no `doc_examples` target lists. |
| `docs_check` | runs the docblocks a repository pins from a release, on a linux x86_64 execution platform, and writes its report. |
| `docs_site` | a macro: the checks of a repository's documentation, one target each, from its `docs.toml`, its pages, its example targets and the programs it binds; the reference pages of its API and its command line; the site written behind them; and the MCP server of a `docs.toml` that declares one, the program and its catalog. |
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

## docs_site

A repository adds the checks of its documentation with one call in the BUCK file of the package that holds its `docs.toml` (the root, as a
rule): the pages are found by a glob of that package, and `docs.toml` names the bindings, which the call binds to targets (`docs.toml` holds
no label).

```text
load("@buildrules//rules/docs:defs.bzl", "doc_examples", "docs_site")

doc_examples(
    name = "greet",
    srcs = ["examples/greet.conf", "examples/greet.conf.expected"],
    run = ":example_check",
    args = ["examples/greet.conf"],
)

docs_site(
    name = "docs",
    manifest = "docs.toml",
    tools = {"demo-cli": ":demo"},
    runners = {"demo-sql": ":sql_runner"},
    interpreters = {"sh": "buildrules//rules/pins:busybox"},
    examples = [":greet"],
    example_roots = ["examples"],
    descriptors = ":descriptors",
    skill = True,
    cli = "demo-cli",
)
```

The targets it makes, each on a linux x86_64 execution platform with the docblocks of buildrules (tools/docs/README.md has every code):

| target | what it runs | red with |
|---|---|---|
| `:docs_manifest` | `docblocks manifest`: `docs.toml` against its schema and the pages, each `--bind` both ways, and `cli` against `[api] cli` both ways | `page-unlisted`, `runner-unbound`, `binding-missing`, `binding-unused`, `cli-reference-missing` and the other codes of `manifest` |
| `:docs_links` | `docblocks links`: every link and anchor of the pages | `link-dead`, `anchor-dead`, `link-escape`, `link-http` |
| `:docs_examples` | `doc_examples_check` over the files under `example_roots` and the targets of `examples` | `example-untested`, or a run of an example that failed |
| `:docs_blocks_<page>` | `docblocks run` over one page: one action and one report per page | a block that failed (`output differs`, `exit 1, expected 0`, ...) and the `fence-*` and `hidden-*` codes |
| `:docs_api` (with `descriptors`) | `protodoc pages --require-comments [--allow-undocumented FILE]` on the descriptor set: the API pages, a directory | `undocumented-new` (an element with no comment that the allow file does not list), `allowlist-stale` (a name the allow file lists that has a comment now or names nothing), and the other refusals of `protodoc pages` |
| `:docs_check` | all of the above | what any of them is red with |
| `:docs_cli` | `cli_reference`, when `cli` is given: the command reference page of that tool, from the `--help` of each command (tools/docs/README.md, "cli_reference") | a code of `cli_reference` (`help-exit`, `help-stderr`, `help-differs`, `help-path`, ...) |
| `:docs_skill` | `skillbundle assemble`, when `skill = True`: the bundle of the skill of `docs.toml`'s `[skill]`, its tree and tarball, with the command reference of `:docs_cli` as `references/cli.md` when `cli` is given | a code of `assemble` (`skill-link-outside`, `link-dead`, ...) |
| `:docs` | `docsite render`: the site, `dist`, written only once every check above passed | what any check is red with, or a refusal of `render` |
| `:docs_check_dist` | `docsite check-dist` on `dist` | a code of `check-dist` |
| `:docs_publish` | `docsite publish-script` on `dist`, once `:docs_check_dist` passed: the bundle of the held publish script | a code of `publish-script` |
| `:docs_repro` | `docsite render` twice, from copies of the tree at two paths into two directories, then `dist_same` on the two | `docs_repro: <path>: ...`, a path or a byte that differs |
| `:docs_mcp` | the site's MCP server: `docsite mcp-flags`, `protodoc catalog` and a copy of `protomcp`; its outputs are `docs-mcp` and `docs-mcp.catalog.json` | `mcp-off`, when `docs.toml` declares no `[api.mcp]`; `mcp-needs-api` and `mcp-instructions-long` of the manifest; `mcp-descriptors-missing`, when the call gives no `descriptors` |

The names start with `name`: a call with `name = "site"` makes `:site_manifest` and so on. The page `docs/run-a-query.md` (relative to the
package) is `:docs_blocks_docs_run_a_query`: the path without `.md`, each character but a letter or a digit made `_`; two pages that come
to one name are refused when the BUCK file is loaded. Each target writes its report only when it found nothing, so a cached build of it means
the check passed on exactly the same inputs. The action of a page takes `docs.toml`, that page and the programs bound, and no other page, so
an edit of one page runs one block action again (and the manifest and links checks, which read every page).

`:docs` is the site (tools/docs/README.md, "docsite"): each page as HTML and its raw twin, the reference pages (the API pages of
`:docs_api` under `/reference/api/` and the command reference of `:docs_cli` at `/reference/cli/`, each with its raw twin and
listed under `## Reference` of `llms.txt`), `llms.txt` and `llms-full.txt`, `sitemap.xml` and `robots.txt`, `404.html`, the style sheets
under their hash, the example files the pages link to and, with `skill = True`, the skill's tree and tarball under `skills/` (copied from
`:docs_skill`, whose bundle render is given by `--skill`), written by `docsite render` into
the directory `dist` in `buck-out`, never into the tree. The report of each check is a hidden input of the render: a check writes its
report only when it found nothing, so the render does not run while one is red, there is no `dist`, and a cached `dist` means every check
passed on the same inputs. `docs.toml` names its pages by their path from the repository's root, and render reads them from the directory
of `docs.toml`, so the action is given a directory of its own that holds `docs.toml` at its root and each page and example file at its
repository path. `:docs_publish` writes the bundle of `docsite publish-script` (its `publish_<name>.sh`, held: the owner runs it, and no
build does); its input is the marker of `:docs_check_dist`, so there is no bundle of a site check-dist refuses.

`:docs_repro` holds the site to depending on the bytes of its tree alone: the same tree, copied to two paths of two depths
(`first/tree` and `second/deeper/tree` in the target's directory), is rendered by two actions into two directories, and `dist_same`
(`dist_same.zig`) holds the two to each other. Its one output, the paths of the files of the site, sorted, one a line, is written only
when the two hold the same paths, each a file in both or a directory in both, and each file the same bytes; otherwise it is red, with one
line for each path that differs, in path order, and a last line that says what it means:

```text
docs_repro: index.html: the two renders differ at byte 2041 (2101 and 2112 bytes)
docs_repro: files.txt: in the first render only
docs_repro: assets: a directory in the first render and a file in the second
docs_repro: link: a sym_link in both renders; a site holds files and directories alone
```

So an absolute path, the clock or the order of a hash map written into the site turns it red, where it shows: a path differs between
the two renders, and the clock and a map's order between two runs. The renders do not wait for the checks of the site (their reports
are no input of them), so the target says whether the renderer is reproducible whatever the checks say; a site with reference pages is the
exception, as both renders are given the pages `:docs_api` and `:docs_cli` wrote (`--api`, `--cli`), the same for both, so its
`:docs_repro` waits for those two. `docs_repro` is also a rule of its own, with the attributes `docs`, `pages` and `example_files` of the
site, `api` and `cli`, the targets of its reference pages, `skill`, the `:<name>_skill` bundle that both renders are given as `--skill`
when docs.toml has `[skill]` (the macro passes it), and `renderer`, the program run as `<renderer> render --docs FILE --out DIR` (docsite
by default; its tests give a variant of docsite with a defect).

`:docs_mcp` is the MCP server of the site (tools/docs/README.md, "docsite mcp-flags", "protodoc" and "protomcp"), made of three actions in a
directory of the target's own, where `docs.toml` is at its root and each page at its repository path (the instructions page is one of the
pages, so it is in it):

1. `docsite mcp-flags --docs <tree>/docs.toml --out docs_mcp.flags [--descriptors SET]` writes the flags of `protodoc catalog`, one
   `--name=value` a line: the descriptor set, the server's name (`[api.mcp] server_name`, else the site's `name` of `docs.toml`), the
   instructions page and each method `[api.excluded]` names. The report of `:docs_manifest` is a hidden input, so the action runs only once the
   manifest passed, and the refusals only the manifest makes, `mcp-needs-api` (`[api.mcp]` with no `[api] protos` and `cli`) and
   `mcp-instructions-long` (an instructions page over 4096 bytes), fail the target. A `docs.toml` that declares no `[api.mcp]` is `mcp-off`, and
   one that does with no `descriptors` in the call is `mcp-descriptors-missing`; the paths in those lines are those of the tree.
2. `protodoc catalog --flags-file docs_mcp.flags --out docs-mcp.catalog.json` writes the catalog (tools/docs/README.md, "protodoc catalog"):
   the tools made from the descriptor set and the instructions in it, with the descriptor set and the tree as inputs.
3. `docs-mcp`, a copy of the protomcp executable (`protomcp`, `buildrules//tools/docs/protomcp:protomcp_cli`, linux x86_64, by default;
   `buildrules//tools/docs/protomcp:protomcp_macos_arm64` is the same program for a Mac). An executable stays one.

The program and the catalog are **two files side by side**, named for the site: `<name>-mcp` and `<name>-mcp.catalog.json`, in the target's
output directory (`:docs_mcp[binary]` and `:docs_mcp[catalog]` are one each; its default outputs are both, and `buck2 run :docs_mcp` runs the
program with the catalog beside it). protomcp started with no `--catalog` reads `<its own path>.catalog.json`, so the pair works wherever it is
copied to, as long as the two files keep their names and stay together. The catalog is not put in the program: bytes appended to a macOS
executable could break its ad-hoc signature, and the program stays the program of every site, byte for byte. The site's name is in
neither file but as the server's name, when `docs.toml` leaves `server_name` out: two sites of the same inputs and one `server_name` write the
same bytes.

`:docs_mcp` carries no `docs_site` label, so no change selects it, and a wildcard build of a package whose site declares no server is red:
build the targets by name.

- `manifest`: the `docs.toml`, a file of the package.
- `tools`: a `[[binding]]` of kind `command` for each name, bound to a target whose one default output is a program: it is on the PATH of
  every block by that name (`docblocks run --tool NAME=PROGRAM`).
- `runners`: a `[[binding]]` of kind `runner` for each name, bound to a target whose one default output is a program
  (`docblocks run --bind NAME=PROGRAM`). docs.toml says which language it runs (`runner = { sql = "demo-sql" }` of a section or of
  `[code]`), and docblocks runs each block of that language as `PROGRAM FILE DIR`. Every page's action is given every runner and docblocks
  picks the one docs.toml names for the page. A name is a tool or a runner, not both; a name given as both is refused when the BUCK file is
  loaded.
- `interpreters`: the interpreter of `sh`, `python` and `mojo` blocks, by language (`--sh`, `--python`, `--mojo`): a busybox runs `sh -eu
  FILE`, a CPython `python3 -I FILE`, a Mojo compiler `mojo run`. These are no `[[binding]]`. Any other language is refused when the BUCK
  file is loaded: it runs through a runner.
- `examples`: the `doc_examples` targets, and `example_roots` the directories of `[examples] roots`, relative to the package.
- `protomcp`: the program the server is a copy of, `buildrules//tools/docs/protomcp:protomcp_cli` by default.
- `pages`: the Markdown files on disk, every `.md` file of the package by default (a glob does not go into a package below). A package
  that holds other Markdown files gives its own glob: `pages = glob(["docs/**/*.md"]) + ["README.md"]`. Each check is given each page
  and `docs.toml` by its repository path, the path docs.toml names it with, also for a file of the root package (Buck2 writes `README.md`
  there as `./README.md`); this repository's own site, `//:docs` (docs/docs.toml), has README.md as a page.
- `protos`: the `.proto` files `[api] protos` of docs.toml names, files of the package: every `.proto` file of the package by default.
  They are inputs of `:docs_manifest`, which reads them at their repository paths: `api-proto-missing` for one that is not there, and
  `excluded-unused` for an `[api.excluded]` key (`"<Service>/<Method>" = reason`) that names no method they declare.
- `descriptors`: the target whose one default output is the `FileDescriptorSet` of `[api] protos` (a `proto_descriptors` target, below).
  `:docs_api` writes the API pages from it, and render puts them under `/reference/api/<path>/`: the page of a method at
  `/reference/api/<Service>/<Method>/`, of a service at `/reference/api/<Service>/`, of a message or enum a method reaches at
  `/reference/api/<package>/<Type>/`, of a package at `/reference/api/<package>/`. Render
  takes the pages exactly when `docs.toml` names `[api] protos` (exit 2 otherwise), so a site whose `[api]` names protos gives
  `descriptors`. The MCP catalog is made from the same set, so the API the reference describes is the API the server serves; left out,
  `:docs_mcp` is red with `mcp-descriptors-missing` for a `docs.toml` that declares `[api.mcp]`.
- `require_comments` (True by default) and `allow_undocumented`: `protodoc pages --require-comments` refuses each element a page shows
  with no comment, `undocumented-new`, unless its full name is a line of the `allow_undocumented` file (a file of the package, written by
  hand; `#` lines and blank lines are skipped); a name the file lists that has a comment now, or names nothing, is `allowlist-stale`. So
  the file may only shrink: a new element comes with its comment, and an element given its comment leaves the file in the same change.
  `allow_undocumented` with `require_comments = False`, or without `descriptors`, is refused when the BUCK file is loaded.
- `api_cli_style`: how a method page names its command line, protodoc's `--cli-style`: `none` (the default) writes no command line,
  `hk` writes `hk <service> <method>` and `call` writes `js call <package>.<Service>/<Method>`.
- `skill`: True exactly when `docs.toml` has `[skill]`: the call makes `:docs_skill` and gives its bundle to the render, which refuses a
  `[skill]` without one and one without `[skill]` (exit 2). A skill that includes `api` is not assembled by the call yet: `assemble` stops,
  exit 2, without `--api`.
- `cli`: the name `[api] cli` of `docs.toml` gives, one of `tools` (a name that is not is refused when the BUCK file is loaded), given
  exactly when `docs.toml` names `[api] cli`: `:docs_manifest` is given it as `--cli-reference` and is red with `cli-reference-missing`
  when `docs.toml` names `[api] cli` and the call gives none or another name, or the call gives one and `docs.toml` names none. The call
  makes `:docs_cli`, `cli_reference` run on the program of that tool, render puts the page at `/reference/cli/` (render takes it as
  `--cli`), and, with `skill = True`, the call gives the page to `assemble` as `--cli` too, so the skill must include `cli` (`assemble` refuses `--cli` for a skill that does not, and a skill that includes `cli` without it, exit
  2). `cli_commands`: the commands of the reference in order, each its words after the program's name, `""` the program itself; none,
  and they are discovered from the program's own help: its clap `Commands:` block, or the program alone when it has none. Commands without `cli` are refused
  when the BUCK file is loaded. This repository's own site names the commands of `buildrules` (the root BUCK), whose help lists them in a
  block of its own.
- `visibility`: given to every target the call makes (a CI target that builds `:docs_check` must see it).

render is given the API pages exactly when docs.toml names `[api] protos`, and the command reference exactly when it names `[api] cli`
(`docsite render` exits 2 when they disagree), so a docs.toml and a call that do not match fail the site. The navigation's Reference
section lists the command reference and the pages directly under `/reference/api/` (the services and packages, whose pages link to the
methods and the types), and `## Reference` of `llms.txt` every reference page, after the sections of docs.toml.

Every target the call makes but `:docs_mcp` carries the label `docs_site` (`site_label.bzl`). The affected-target selector
(rules/affected/README.md, "The mapping") reads it: a pull request that changes a page builds that page's block check, `:docs_manifest`,
`:docs_links`, `:docs_check`, and `:docs_skill`, `:docs`, `:docs_check_dist`, `:docs_publish` and `:docs_repro`, which read every page, so a
block that fails turns the check red, and a change no check of the site reads builds none of them.

`tests/fixture/docs.toml` is the `docs.toml` side of such a call: its `[[binding]]`s, the `runner = { sql = "fixture-sql" }` of a section, its
`[examples] roots` and its `[api]` (`protos` and `cli`), each path relative to the repository.

`manifest` holds the bindings both ways: a `[[binding]]` the call does not bind is `binding-missing`, a name the call binds that no
`[[binding]]` declares is `binding-unused`, and a binding of another kind than the call gives it is `binding-missing` too.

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

### docs_site

`tests/fixture` is a repository's documentation written by hand: a `docs.toml`, two pages (one of shown blocks and the install block of
the skill, one of blocks that run, one of them calling the bound tool `example-check`, and an sql block run by the bound runner
`fixture-sql`, docblocks' fixture runner), the text of its skill (`docs/skill.md`, linking the guide and the example; the skill includes the command reference, `include = ["cli"]`), an example and its
`doc_examples` target, and an API: `proto/greeter.proto`, the descriptor set of it (`:descriptors`, a `proto_descriptors` target whose
dump is `tests/greeter.zig`, which writes the set in code and whose `--help` is the command reference of the bound tool `greeter`), and
`api_undocumented.txt`, the allow file, which lists the one method with no comment, `Wave`. `//rules/docs/tests/fixture:docs_check`
builds green (built by `//ci:all`). `tests/fixture_faulty` holds the same with one defect each; each red target is left out of `//ci:all`
and held by `buck2 bxl //ci:completeness.bxl:check`, which builds it, requires its code in the failure, and requires its control in
`tests/fixture` (for `wrong_flag`, in this repository's own site) to build (ci/negative.bzl, `FAULTY`):

| target | the defect | red with | control |
|---|---|---|---|
| `failing_block_blocks_failing_block_index` | a block prints `hello` and its output fence holds `hellp` | `output differs` | `docs_blocks_docs_guide` |
| `dead_link_links` | a link to a page that is not there | `link-dead` | `docs_links` |
| `unlisted_page_manifest` | a page under the root that no section lists | `page-unlisted` | `docs_manifest` |
| `unbound_runner_manifest` | the runner of `sql` names no `[[binding]]` | `runner-unbound` | `docs_manifest` |
| `unused_binding_manifest` | the call binds a tool no `[[binding]]` declares | `binding-unused` | `docs_manifest` |
| `missing_binding_manifest` | a `[[binding]]` the call does not bind | `binding-missing` | `docs_manifest` |
| `wrong_flag_blocks_wrong_flag_index` | README.md's block that runs `buildrules check --help`, the flag misspelt `--hlep` (the tool `buildrules` is `//cli:buildrules`) | `exit 2, expected 0` | `//:docs_blocks_README`, the same block in this repository's README.md |
| `failing_block` (row failing_block_means_no_dist) | the site of `failing_block`: its block check is red, so render does not run | `output differs` | `docs` |
| `dead_link` (row failing_link_means_no_dist) | the site of `dead_link`: its links check is red, so render does not run | `link-dead` | `docs` |
| `undocumented_new_api` | comments are required and no allow file lists `Wave`, which has none | `undocumented-new` | `docs_api` |
| `undocumented_new` | the site of `undocumented_new`: its API pages are not written, so render does not run | `undocumented-new` | `docs` |
| `allowlist_stale_api` | the allow file lists `Hello`, which has a comment | `allowlist-stale` | `docs_api` |
| `excluded_unused_manifest` | `[api.excluded]` names `Greeter/Gone`, which `greeter.proto` does not declare | `excluded-unused` | `docs_manifest` |
| `cli_without_reference_manifest` | `[api] cli` names `demo-cli`, and the call gives no `cli`, so the build writes no command reference | `cli-reference-missing` | `docs_manifest` |
| `cli_without_reference` | the site of `cli_without_reference`: its manifest check is red, so render does not run | `cli-reference-missing` | `docs` |
| `repro_map_order_turns_red` (row map_order_dependence_turns_red) | the renderer writes `files.txt` in the order of a hash map keyed by where each file was written | `docs_repro: files.txt: the two renders differ at byte ` | `repro_without_fault` |
| `repro_absolute_path_turns_red` (row absolute_path_turns_red) | the renderer writes the absolute path of `--out` at the end of `index.html` | `docs_repro: index.html: the two renders differ at byte ` | `repro_without_fault` |
| `repro_clock_turns_red` (row clock_turns_red) | the renderer writes the clock's time at the end of `sitemap.xml` | `docs_repro: sitemap.xml: the two renders differ at byte ` | `repro_without_fault` |
| `wrong_flag` | the site of `wrong_flag`: its block check is red, so render does not run | `exit 2, expected 0` | `//:docs`, this repository's site |

The `repro_*` targets are `docs_repro` over `tests/fixture_faulty/repro` (a `docs.toml` and one page), each given
`//tools/docs/docsite:repro_variant` with one `--fault` (`tests/flagged.bzl` puts the flag before docsite's arguments): a program written
by hand for these tests and never shipped, docsite (its `cli.zig`) with a defect only this flag turns on, so the shipped docsite has
no such flag. `repro_without_fault`, the variant with `--fault none`, builds green: the variant writes what docsite writes but for its
defect (its own test, `repro_variant_unit`, holds that byte for byte), so each red row is red for its defect alone.

`tests/fixture`'s own `:docs_mcp` is red with `mcp-off` (the FAULTY row mcp_false_fails_mcp_off): its `docs.toml` declares no
`[api.mcp]`. It is left out of `//ci:all` and held the same way, its control the fixture's site, `:docs`.

### The MCP server of docs_site

`tests/fixture_mcp` is a repository's documentation with an MCP server, written by hand: a `docs.toml` whose `[api]` names `proto/demo.proto`
(a service of two methods, one read and one excluded by name in `[api.excluded]`) and the binding `demo-cli`, `[api.mcp]` with a `server_name`
and the page `docs/mcp.md` as the instructions, and the catalog it must write, `expect.catalog.json`, written by hand byte for byte. Its
descriptor set is the `proto_descriptors` target `:descriptors`, whose dump (`dump.zig`, started by `dump_main.zig`, with its tests in
`dump_test.zig` and its own coverage floor) writes the set of `demo.proto` with a few lines of protobuf encoding done at compile time: the
file, its messages, the service, the method option 50300 (`ACCESS_READ`) on the read method and the comment of each message, field,
service and method in the source code info, so its API pages need no allow file. `docs_site` is called twice there, `docs` and `again`,
with the same inputs, each with `cli = "demo-cli"`, the binding `[api] cli` names, bound to the program of the green fixture
(`tests/greeter.zig`), whose help is the command reference. Everything in it is green (`//ci:all`).

| target | what it shows |
|---|---|
| `//rules/docs/tests:mcp_output` `mcp_true_builds_binary_and_catalog` | `docs-mcp` and `docs-mcp.catalog.json` exist (the test is handed each file in a directory of its own, so it holds the names), the catalog is named for the program, the program is executable, the catalog is `expect.catalog.json` byte for byte and its `instructions` are the text of `docs/mcp.md` whole |
| `//rules/docs/tests:mcp_output` `catalog_is_a_separate_file` | the program is the protomcp executable byte for byte and holds neither the catalog nor its instructions |
| `//rules/docs/tests:mcp_output` `same_inputs_equal_bytes` | `again-mcp` and `again-mcp.catalog.json` are the same bytes as the files of `docs`, each named for its site |
| `//rules/docs/tests:mcp_start` | the program and the catalog copied into a directory of the test's own as `site-mcp` and `site-mcp.catalog.json` and started with `serve --call`, no `--catalog`: `initialize` carries the instructions, `tools/list` lists `greeter_greet` |
| `//rules/docs/tests:mcp_start_macos` (`_macos_bin`) | the same test compiled for macOS and run on a farm's Mac with `protomcp_macos_arm64`; no pull request builds it (`farm-macos.yml`, after the merge) |

The red ones are in `tests/fixture_faulty` and `tests/fixture`, left out of `//ci:all` and held by `buck2 bxl //ci:completeness.bxl:check`
(ci/negative.bzl, `FAULTY`), the control of each `//rules/docs/tests/fixture_mcp:docs_mcp`:

| target | the defect | red with |
|---|---|---|
| `fixture:docs_mcp` (row mcp_false_fails_mcp_off) | `docs.toml` declares no `[api.mcp]` | `mcp-off` |
| `fixture_faulty:mcp_without_protos_fails_mcp` | `[api.mcp]` and `[api]` with a `cli` and no `protos` | `mcp-needs-api` |
| `fixture_faulty:instructions_over_4kib_refused_mcp` | an instructions page of 4097 bytes | `mcp-instructions-long` |

`//rules/docs/tests:docs_site_output` (`tests/site_test.zig`) reads back what the green fixture's targets wrote: `docs_green_makes_dist`
(`dist` holds each page and its raw twin, the reference pages and theirs, `llms.txt` and `llms-full.txt`, `sitemap.xml` and `robots.txt`,
`404.html`, the two style sheets under their hash, the example file a page links to and the skill's tree and tarball, and no other file;
the sitemap and robots.txt byte for byte; the `## Skills` line of `llms.txt`), `reference_pages_of_the_descriptor_set` (`llms.txt` has
`## Reference` of the command reference and the API pages after the sections of docs.toml and just before `## Skills`; a method page is
protodoc's, with the comment of the proto and the fields of its request and response; each message a method reaches has its page,
which the package page lists and links; the service page links to its package and its methods; `Wave`, which the allow file lets through, shows no comment; the command reference is the program's help; the navigation lists the
reference; the green fixture's allow file lists exactly its one element with no comment, so `:docs_api` builds, as protodoc's
`allowlist_shrinks_ok` holds in its unit tests), `dist_passes_check_dist` (the marker `:docs_check_dist` writes only when check-dist passed
on that `dist` is there: every link and anchor of the reference pages protodoc and cli_reference wrote resolves, as docsite's
`reference_links_resolve` holds on hand-written pages), `publish_bundle_of_the_checked_dist` (the bundle holds `dist` byte for byte, a
manifest line for each file and `publish_docs.sh`), `dist_skill_md_equals_bundle` (the skill's tree and tarball in `dist` are the bundle
`:docs_skill` wrote, byte for byte, its links rewritten to their places in the tree), `tarball_in_dist_equals_tree` (the tarball in `dist`
unpacks to the tree in `dist`, file for file and byte for byte) and `repro_green_for_fixture_site` (`:docs_repro` wrote its listing, so
the two renders of the fixture at two paths, each given the same reference pages and skill, were the same bytes, and it names the same
files as `dist`).

`dist_same_unit` (`dist_same_test.zig`, in this directory's `BUCK`) runs `dist_same` in-process: two renders the same in their paths,
kinds and bytes pass and list their files; a path in one render only, a path of two kinds, a link, and bytes that differ (at the first
byte, the last, past 64 KiB and after the end of the shorter file) are each named at their place, in path order, and nothing is written;
a render that cannot be opened, a listing that cannot be written and each bad command line exit 2; and every allocation failing ends the
run with `OutOfMemory`. Its coverage is held to `coverage_floor.txt` with the runner's.

`one_page_change_reruns_one_action` (ci/docs_site.bzl, run by the same check) reads the action graph of `tests/fixture`: each block action
takes exactly one page, and each page is taken by its own block action and by no other. An action runs again exactly when one of its inputs
changes, so an edit of one page runs one block action again. `check_page_actions` (checks.bzl), the check it applies, has analysis tests in
this directory (`BUCK`): `page_in_its_own_action_only_is_accepted`, `action_taking_two_pages_is_refused`, `page_in_no_action_is_refused`,
`page_in_another_action_is_refused` and `action_taking_no_page_is_refused`; and `check_program`, the refusal of a tool or runner that is not
one program, has `program_with_one_output_is_accepted`, `program_with_no_output_is_refused` and `program_with_two_outputs_is_refused`.
The refusals of a call when its BUCK file is loaded are `check_api`, `check_bindings`, `check_cli`, `check_interpreters` and
`check_page_targets` (checks.bzl), held the same way: `api_of_descriptors_and_an_allow_file_is_accepted`, `site_without_api_is_accepted`,
`allow_file_without_required_comments_is_refused`, `allow_file_without_descriptors_is_refused`,
`tools_and_runners_apart_are_accepted`, `name_bound_as_tool_and_runner_is_refused`, `cli_of_a_tool_is_accepted`,
`no_cli_and_no_commands_are_accepted`, `cli_that_is_no_tool_is_refused`, `cli_commands_without_cli_are_refused`,
`interpreters_of_their_languages_are_accepted`, `interpreter_of_another_language_is_refused`, `pages_of_distinct_targets_are_accepted` and `pages_of_one_target_are_refused` (`docs/a-b.md` and `docs/a_b.md`, both
`docs_blocks_docs_a_b`).

### proto_descriptors

In this directory (`BUCK`).

| target | what it proves |
|---|---|
| `:run_unit` | the runner in-process (`proto_descriptors_run_test.zig`) over a fixture dump built once per behaviour (`dump_fixture.zig`, `dump_<behaviour>`): the dump sees no variable, an empty directory and only `--out descriptors.binpb`, is found by a relative path from the runner's working directory (not from its own), and its bytes are kept exactly (an empty file too); a dump that cannot be started, exits non-zero, is killed, writes no file, writes a directory or a link, leaves other files, or removes its directory fails with its message; a directory that is not empty, cannot be made or is a file, and every bad command line, are refused; every allocation that fails ends the run with `OutOfMemory` |
| `:rule_e2e` | the rule built by buck2 like any user's target (`rule_test.zig`): the targets `:env_set`, `:cwd_set`, `:args_set`, `:bytes_set` and `:empty_set` over the fixture hold an empty environment, an empty directory, the one flag, the exact bytes and an empty file |
| `:dump_with_one_output_is_accepted`, `:dump_with_no_output_is_refused`, `:dump_with_two_outputs_is_refused` | the analysis refusal of a dump that is not one program (`checks.bzl`) |
| `:coverage_floor` | the runner's line and branch coverage, held to `coverage_floor.txt` |
