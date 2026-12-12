# buildrules

buildrules is a cell of Buck2 rules for Rust, Node, Zig, C and C++, and Mojo, each with toolchains pinned by sha256 and size, and a
command line, `buildrules`, that writes and checks the files those rules read. A repository uses it by pinning one commit of it as a
Buck2 cell. This skill says how to pin it, how to give a repository a documentation site the build checks, and the rules that hold
everywhere. The manual is [how.md](../../docs/how.md); the contract between the rules, the generated files and the command line is
[contract.md](../../docs/contract.md).

## Pin it

A repository pins buildrules to one commit, never a branch or a tag: a tag can move, a commit cannot. `buildrules init` writes the pin
and the rest of what a repository needs (`.buckconfig`, `toolchains/`, `platforms/`, a virtual Cargo workspace), and never overwrites a
file that is there:

```sh no_run
git ls-remote https://github.com/komira-ai/buildrules 'refs/tags/v0.0.1^{}'
```

```text
buildrules init . --git https://github.com/komira-ai/buildrules --commit <the 40-hex commit printed above>
```

The first line prints the commit a release tag points at (`^{}` peels an annotated tag); `--path RELPATH` pins a copy inside the
repository instead, a submodule or a vendored tree.

Its flags, as the command line prints them:

```sh
buildrules init --help
```

```output
usage: buildrules init [DIR] (--path RELPATH | --git ORIGIN --commit SHA) [flags]

  DIR                   the repository to set up (default .); created if absent
  --path RELPATH        buildrules is a local cell at RELPATH inside DIR (a submodule or a vendored copy; Buck2 refuses ..)
  --git ORIGIN          buildrules is a git external cell at ORIGIN (an https URL, or file:///abs/path for a local clone) ...
  --commit SHA          ... pinned at this full 40-hex commit
  --cell NAME           the name of DIR's own cell (default root)
  --rust-version N.N.N  the compiler rust-toolchain.toml pins if it is absent (default 1.95.0)

```

The pin is two lines of the `.buckconfig` it writes ([how.md, 2.2](../../docs/how.md#22-buckconfig) has the whole file):

```text
[external_cell_buildrules]
  git_origin = https://github.com/komira-ai/buildrules
  commit_hash = <40 hex>
```

To move to another release, change `commit_hash`, run `buildrules sync` (and `buildrules npm sync` or `buildrules mojo sync` when the
repository has those packages), read the diff and commit it. `buildrules check` is the offline gate that the generated files still match:
exit 0 in sync, 1 stale (each problem printed with its fix), 2 usage.

## Add a documentation site

The documentation of a repository is hand-written Markdown and one manifest, `docs.toml`. The build checks every page and writes the
site; nothing it writes goes into the source tree. One call of the macro `docs_site`, in the BUCK file of the package that holds
`docs.toml` (the root, as a rule), adds every check:

```text
load("@buildrules//rules/docs:defs.bzl", "docs_site")

docs_site(
    name = "docs",
    manifest = "docs.toml",
    tools = {"hello": "//cli:hello"},
    interpreters = {"sh": "buildrules//rules/pins:busybox"},
    pages = ["README.md"] + glob(["docs/*.md"]),
)
```

`tools` binds each `[[binding]]` of kind `command` that docs.toml declares to a target whose one default output is a program; it is on the
`PATH` of every block of every page by that name. `interpreters` runs the `sh` blocks. The call makes these targets, among others:

| target | what it is |
|---|---|
| `:docs_check` | every check of the pages: the manifest, each link and anchor, the example files, and the blocks of each page run and compared with their output byte for byte |
| `:docs` | the site, written only once every check passed: each page as HTML and its raw Markdown, `llms.txt` and `llms-full.txt`, the sitemap |
| `:docs_skill` | with `skill = True`: the skill bundle an agent installs, assembled from `[skill]` |
| `:docs_cli` | with `cli = NAME`: the command reference of the tool `NAME`, written from its `--help` |
| `:docs_publish` | the bundle of the held publish script; no build runs it |

Build them by name, `buck2 build //:docs_check //:docs`, never the whole cell.

## Write docs.toml

[An example docs.toml](examples/docs.toml) of a small repository names its home page and its one section; its pages are
[README.md](examples/README.md) and [docs/start.md](examples/docs/start.md). Its paths are from the root of the repository, as every path
of a docs.toml is. The build renders that site from those files on every change, and holds the `llms.txt` it writes to
[the one written by hand](examples/expected-llms.txt), byte for byte: one byte changed in the example or in that file is red.

A repository with a skill and a command line adds these tables:

```toml
[[binding]]
name = "hello"
kind = "command"

[api]
cli = "hello"

[examples]
roots = ["examples"]

[skill]
name = "hello"
use_when = "One line that says when an agent loads the skill."
text = "docs/skill.md"
include = ["cli"]
```

and gives the call `skill = True`, `cli = "hello"`, its `examples` (the `doc_examples` targets that run each file under a root) and
`example_roots = ["examples"]`. `cli_commands` names the commands of the reference in order, `""` the program itself; without it they are
read from a clap `Commands:` block of the program's help. Every `--help` is run twice, each in a new empty directory with an environment of
its own, and a help that writes to
stderr, exits other than 0, differs between the runs, or prints an absolute path, a colour or a hash fails the build.

The skill's text is a normal page: its blocks run and its links resolve like any page's. Each example file it links is copied into the
bundle's `examples/`, each page it links into `references/`, and the command reference becomes `references/cli.md`.

## Rules that hold everywhere

- Every action runs on the remote-execution farm `.buckconfig.local` names; a build that reports `local: 0` ran none on the machine. A
  machine with no farm opts in with `-c buildrules_re.mode=local`.
- Nothing the build writes goes into the source tree: pages, `docs.toml`, examples and expected outputs are written by hand, and the
  site, the skill bundle and the command reference go to `buck-out`.
- Every download is pinned by sha256 and size, every program by the commit of the cell.
- Every setting is a flag; an environment variable carries only a secret or a provider's standard credentials.
- Nothing publishes: `:docs_publish` writes a held script, and the owner of the site runs it.
- Every `buildrules` command exits 0 ok, 1 failed or stale, 2 usage.

## Where to read more

- [how.md](../../docs/how.md): getting started, configuration, and examples for each language.
- [contract.md](../../docs/contract.md): the files the rules read and the command line writes, their schemas and exit codes.
