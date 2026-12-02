# tools/docs: the documentation tools

Five Zig programs, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. Only docblocks exists so far, and only
its skeleton; the rest of this table is the plan. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| docblocks | Now: writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal; ships in every release (below). Planned: `manifest` (holds `docs.toml` to the pages on disk), `links` (checks every relative link and anchor) and `run` (runs the code blocks of a page and compares their output with the page); today each exits 2 as not implemented. | `tools/docs/docblocks/` |
| docsite | Planned: renders the pages into the site: HTML, navigation, highlighting, diagrams, `llms.txt` and the skills each site carries. | `tools/docs/docsite/` (not added yet) |
| protodoc | Planned: writes the reference pages of a protobuf API: a page per RPC, an index per service, a conventions page per package. | `tools/docs/protodoc/` (not added yet) |
| protomcp | Planned: serves the same API to an agent as MCP tools over stdio, from a catalog built beside it. | `tools/docs/protomcp/` (not added yet) |
| skillbundle | Planned: assembles a skill directory and its tarball from `docs.toml` and the pages, and validates it against the Agent Skills rules. | `tools/docs/skillbundle/` (not added yet) |

## docblocks

    buck2 build //tools/docs/docblocks:docblocks

Only its skeleton exists so far: the flag parser, the refusal report (`src/report.zig`) and the verbs. `manifest`, `links` and `run` print
that they are not implemented and exit 2. `selftest-refuse --report FILE` writes a report of one fixed refusal and exits 1; it exists for the
tool's own tests. `selftest-pass --report FILE` writes the report of no refusal, `{"refusals":[]}`, and exits 0; it exists for the same tests and for
`docs_check` (rules/docs/defs.bzl), which runs it to show that the docblocks a repository pins runs where the build's actions run.

The report is one line of JSON and a newline:

    {"refusals":[{"file":"docs/a.md","line":3,"code":"stale","message":"..."}]}

The refusals are sorted by file, line, code and then message; a file is named relative to the repository (a refusal that names one by an
absolute path, or holds text that is not UTF-8, is not written, and the verb exits 2). Nothing in it depends on the machine or the run: no time, no path prefix, no map order.
Exit status: 0 with no refusal, 1 with one, 2 on bad usage or a report that cannot be written. Every setting is a flag; no environment variable
is read.

## In a release

Every release ships each docs tool that exists here as one static executable per release target, `buildrules-docs-<tool>-<version>-<target>`,
and a pins file, `buildrules-docs-<version>.pins.toml`, that states the sha256 and size of each (RELEASING.md, "The docs tools"). The tools a
release ships are listed in `release.bzl` (the executables `//cli:release_binaries` puts beside the command line) and in the release tool's set
(tools/release/docs.zig). `//tools/docs:release_set_lists_every_docs_tool` is red when a tool this table lists as added is missing from either,
or from the directory of any release target. tests/docs_consumer is a repository with such a pins file that builds its docs check with this commit's docblocks, the bytes its pins file states.
