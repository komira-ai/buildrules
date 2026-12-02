# tools/docs: the documentation tools

Five Zig programs, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. Only docblocks exists so far, and only
its skeleton; the rest of this table is the plan. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| docblocks | Now: writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal; reads `docs.toml` into a tree with the line of every key and value, or its refusals (no verb calls the reader yet). Planned: `manifest` (holds `docs.toml` to the pages on disk), `links` (checks every relative link and anchor) and `run` (runs the code blocks of a page and compares their output with the page); today each exits 2 as not implemented. | `tools/docs/docblocks/` |
| docsite | Planned: renders the pages into the site: HTML, navigation, highlighting, diagrams, `llms.txt` and the skills each site carries. | `tools/docs/docsite/` (not added yet) |
| protodoc | Planned: writes the reference pages of a protobuf API: a page per RPC, an index per service, a conventions page per package. | `tools/docs/protodoc/` (not added yet) |
| protomcp | Planned: serves the same API to an agent as MCP tools over stdio, from a catalog built beside it. | `tools/docs/protomcp/` (not added yet) |
| skillbundle | Planned: assembles a skill directory and its tarball from `docs.toml` and the pages, and validates it against the Agent Skills rules. | `tools/docs/skillbundle/` (not added yet) |

## docblocks

    buck2 build //tools/docs/docblocks:docblocks

Only its skeleton exists so far: the flag parser, the refusal report (`src/report.zig`) and the verbs. `manifest`, `links` and `run` print
that they are not implemented and exit 2. `selftest-refuse --report FILE` writes a report of one fixed refusal and exits 1; it exists for the
tool's own tests.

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
