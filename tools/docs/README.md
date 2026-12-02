# tools/docs: the documentation tools

Five Zig programs, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. Only docblocks exists so far, and only
its skeleton; the rest of this table is the plan. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| docblocks | Now: writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal. Planned: `manifest` (holds `docs.toml` to the pages on disk), `links` (checks every relative link and anchor) and `run` (runs the code blocks of a page and compares their output with the page); today each exits 2 as not implemented. | `tools/docs/docblocks/` |
| docsite | Planned: renders the pages into the site: HTML, navigation, highlighting, diagrams, `llms.txt` and the skills each site carries. | `tools/docs/docsite/` (not added yet) |
| protodoc | Planned: writes the reference pages of a protobuf API: a page per RPC, an index per service, a conventions page per package. | `tools/docs/protodoc/` (not added yet) |
| protomcp | Planned: serves the same API to an agent as MCP tools over stdio, from a catalog built beside it. | `tools/docs/protomcp/` (not added yet) |
| skillbundle | Planned: assembles a skill directory and its tarball from `docs.toml` and the pages, and validates it against the Agent Skills rules. | `tools/docs/skillbundle/` (not added yet) |

## docblocks

    buck2 build //tools/docs/docblocks:docblocks

Only its skeleton exists so far: the flag parser, the refusal report (`src/report.zig`) and the verbs. `manifest`, `links` and `run` print
that they are not implemented and exit 2. `selftest-refuse --report FILE` writes a report of one fixed refusal and exits 1; it exists for the
tool's own tests.

The fence reader `run` is to use is in place, though no verb calls it yet. `src/fence.zig` finds the fenced code blocks of a page as a
CommonMark reader does, in list items and quotes too, each with the page line of its opening fence. `src/info.zig` reads an info string:

    info = lang *( SP attr )
    attr = word | word=value | ignore SP (reason)

The words are `no_run`, `module`, `ignore (reason)`, `exit=N`, `group=NAME` and `file=PATH`. `src/page.zig` joins them: it gives each block
the ```` ```output ```` (stdout) and ```` ```output stderr ```` fences after it (blank lines may come between), and refuses each malformed
fence with its file and line:

| code | the fence |
|---|---|
| `fence-attr-bad` | names an attribute twice, gives a value to a word that takes none, holds a word the grammar does not know, has a `group=` name that is not letters, digits, `_`, `.` and `-`, is not UTF-8, or is an output fence with a word other than `stderr` |
| `fence-exit-bad` | has an `exit=` that is not a decimal number from 0 to 255 without a leading zero |
| `fence-file-path` | has a `file=` path that is absolute or holds `..` |
| `fence-group-single` | names a group no other block of the page is in (checked once every info string of the page parses) |
| `fence-ignore-reason` | has an `ignore` without a reason in parentheses of 8 to 160 characters |
| `fence-no-lang` | has no info string, or an attribute where its language should be |
| `fence-no-run-unsupported` | says `no_run` where the language cannot be checked without running |
| `fence-output-orphan` | is an output fence with no code block just before it (blank lines may come between), after a block that does not run, or a second one for the same stream of a block |
| `fence-unclosed` | is never closed |
| `fence-unknown-lang` | names a language the runner table does not have |

A near miss (`mojo-module`, `noRun`, `Sh`) is refused with what it was probably meant to be.

The report is one line of JSON and a newline:

    {"refusals":[{"file":"docs/a.md","line":3,"code":"stale","message":"..."}]}

The refusals are sorted by file, line, code and then message; a file is named relative to the repository (a refusal that names one by an
absolute path, or holds text that is not UTF-8, is not written, and the verb exits 2). Nothing in it depends on the machine or the run: no time, no path prefix, no map order.
Exit status: 0 with no refusal, 1 with one, 2 on bad usage or a report that cannot be written. Every setting is a flag; no environment variable
is read.
