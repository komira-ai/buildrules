# tools/docs: the documentation tools

Five Zig programs, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. Only docblocks exists so far, and only
its skeleton; the rest of this table is the plan. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| docblocks | Now: writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal; reads `docs.toml` into a tree with the line of every key and value, or its refusals; reads the code blocks of a page, their info strings and output fences, or its refusals (no verb calls the two readers yet). Planned: `manifest` (holds `docs.toml` to the pages on disk), `links` (checks every relative link and anchor) and `run` (runs the code blocks of a page and compares their output with the page); today each exits 2 as not implemented. | `tools/docs/docblocks/` |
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

### Reading docs.toml

`src/toml.zig` reads a `docs.toml` through the one TOML parser of this repository, `engine/toml`, whose tree holds the line of every key,
table and array element (`Table.lines`, `Table.line`, `Array.lines`). It is not a second parser: it adds the limits a `docs.toml` is held to (4 MiB, tables and arrays
nested 16 deep), the codes below, and the one rule TOML does not have. What it returns is the tree and its lines, or refusals, each with the
file, its line and a code:

| code | refused |
|---|---|
| `toml-syntax` | anything the parser refuses that no code below names: a malformed key, value or header, an unclosed string, a control character, a file over the size limit or nested past the depth limit |
| `toml-dup` | a key defined twice, a table defined twice, a key that holds a value and is then used as a table |
| `toml-escape` | an escape sequence TOML does not define |
| `toml-utf8` | bytes that are not UTF-8 |
| `toml-date` | a date or time value: TOML has them, a `docs.toml` holds none (one that is not a valid date is refused with this code too) |

A parse failure is one refusal, its message the parser's column and text (``column 6: expected `=` after a key``); a tree that parses is
refused once for each date or time value in it, at the line the value starts on. Each code has a fixture in
`docblocks/testdata/toml/refused/<code>/`: a `docs.toml` with one defect and the report it gives, `expect.json`, written by hand; a test
fails when a code has no directory or a directory is no code.
