# tools/docs: the documentation tools

The Zig programs below, built by the pinned Zig of `rules/pins` like the rest of this repository's tools. The table says of each what it does
now and what is planned. The documentation they work on is hand-written (`README.md`, `docs/*.md` and a `docs.toml`
manifest); what they are to generate goes to `buck-out` and to the site or release outputs, not into the source tree.

| tool | what it does | where it lives |
|---|---|---|
| browser | Now: the scripts a docs site runs in the browser, the only TypeScript of the docs tools: `copy.js`, a copy button on each code block that puts its text on the clipboard (none where the browser has no clipboard API), and `docs-menu.js`, which closes the docs menu, open in the markup, below 60rem and opens it again at 60rem or more; compiled by the pinned tsc and tested in jsdom on the farm, each passes `docsite check-dist`'s script scan; ships in every release as modules, the same for every platform (below). | `tools/docs/browser/` (browser modules) |
| cli_reference | Now: writes the command reference page of a program from its `--help`, each help run twice in a sandbox and refused when it is not the same bytes both times or holds what would tie the page to the machine. Ships in every release (below). | `tools/docs/cli_reference/` |
| docblocks | Now: `manifest` holds `docs.toml` to its schema and to the pages on disk, writes the JSON refusal report of file, line and code, and exits 1 when it holds a refusal; ships in every release (below); `examples` and `digest` are what the doc_examples rules (rules/docs) run; `links` checks every link and anchor of the pages and lists the external links in its report; `run` runs the code blocks of one page in fresh directories under the runner contract, compares their output with the page byte for byte and writes a report row for each block; with `--mojo PROGRAM` it runs a ```mojo block as a program whose line n is page line n, with its `<!-- mojo-hidden -->` lines, and names a compiler error by its page line; a block of a language docs.toml binds a runner to runs as `RUNNER FILE DIR`, toml and json blocks are checked by docblocks itself, and a language of `[code] skip` is not run, with its reason in the report; with `--sh`, `--python`, `--rustc`, `--zig`, and `--node` with `--tsc`, sh, python, Rust, Zig and TypeScript blocks run with the programs given. Planned: language runners for other languages. | `tools/docs/docblocks/` |
| docsite | Now: `render` writes the site of a `docs.toml` into a directory: each page as an HTML document with the navigation of its sections, its H1 as its title and a link to its raw twin, its body by cmark-gfm, GitHub's parser, with an id on each heading, each `diagram` block drawn as an inline SVG and each link made its URL on the site, and an example file of 80 lines or fewer shown folded under a link to it; the raw twin of each page, its Markdown with its links made absolute; `404.html`; the style sheets under the hash of their bytes; the example files the pages link to, byte for byte; the reference pages the build writes (protodoc's API pages and cli_reference's command reference, given by `--api` and `--cli`) under `/reference/`; the skill's tree and tarball, given by `--skill`, under `skills/`; `llms.txt` and `llms-full.txt`; and `robots.txt` and `sitemap.xml` (the page URLs at the site's `domain`, no date). `llms-lint` holds `llms.txt` and `llms-full.txt` to their rules, a parser of its own; `check-dist` holds the whole built site to the rules of a published site (a scanner that reads tags as a browser does, the Content-Security-Policy, links, raw twins, contrast, budgets), llms-lint's among them. `publish-script` writes the bundle that publishes a site: its files, their manifest and a held script, `publish_<name>.sh`, which the owner runs to upload the site to an S3 bucket and invalidate its CloudFront distribution, a dry run unless given `--go`. `mcp-on` exits 1, `mcp-off`, for a `docs.toml` that declares no MCP server (`[api.mcp]`). `mcp-flags` writes the flags of `protodoc catalog` for that server. The highlighter (`highlight/`) writes a code block of ten languages as HTML with a span for each token, which no verb calls yet. Planned: in a release once it is built for every release target (below); highlighting. | `tools/docs/docsite/` (not in a release yet) |
| protodoc | Now: reads a FileDescriptorSet (decodes it, indexes every full name, resolves every type name, gives the comments of each element) and writes the reference pages of a protobuf API: a page per RPC, an index per service, a page per message and enum the RPCs reach, a conventions page per package (`pages`), or only checks them (`check`); ships in every release (below); the library also writes the JSON Schema of each message by the canonical proto3 JSON mapping; `catalog` writes the tool list of the MCP server from the same set and the method option `(buildrules.mcp.access)`. | `tools/docs/protodoc/` |
| protomcp | Now: `serve` answers MCP over stdio from the catalog `protodoc catalog` writes, in both protocol eras (a session opened by `initialize`, and requests that each carry their protocol version): `tools/list` of the catalog's read tools (its write tools only with `--allow-writes`), and `tools/call` with the call's arguments checked against the tool's input schema and then run through the repository's own command line. Planned: in a release once it is built for every release target (below). | `tools/docs/protomcp/` (not in a release yet) |
| skillbundle | Now: `assemble` writes a skill's bundle directory and its tarball from `docs.toml`, the skill's text page, the files it links and the reference pages it includes; `validate` holds a skill bundle, its directory and its tarball, to the Agent Skills rules and the design's. Each writes the JSON refusal report and exits 1 when it holds a refusal, and what `assemble` writes is what `validate` takes. | `tools/docs/skillbundle/` (not in a release yet) |

## cli_reference

    buck2 build //tools/docs/cli_reference:cli_reference
    cli_reference --exe FILE --name NAME --scratch DIR --out FILE [--command WORDS]...

A program's `--help` is the one source of its command reference: cli_reference runs `FILE <words> --help` for each command and writes the
page to `--out`, an H1 (`# NAME command reference`), then each command as an H2 of NAME and its words and its help, byte for byte, in a
`text` fence (a longer fence when the help holds one). Nothing it writes goes into the source tree.

Each help runs twice (`src/sandbox.zig`), each run apart from the machine: an environment of `LC_ALL=C` and `NO_COLOR=1` and nothing else, a
new empty directory `DIR/<n>` of its own as the working directory, and a closed stdin; stdout and stderr are read up to 1 MiB each. A help is
refused, and no page is written, when (`src/reference.zig`, `src/scan.zig`):

| code | the help |
|---|---|
| `help-long` | printed more than 1 MiB to stdout or stderr (the process is killed) |
| `help-exit` | exited other than 0, or was ended by a signal |
| `help-stderr` | wrote anything to stderr |
| `help-differs` | the second run ended otherwise, or printed or wrote other bytes, than the first (a time, a process id, a directory) |
| `help-empty` | printed nothing |
| `help-utf8` | is not UTF-8 |
| `help-escape` | holds an escape byte (a colour or a cursor move) |
| `help-hex` | holds 40 hex digits or more in a row (a commit or a hash) |
| `help-path` | holds an absolute path: a `/` that starts a word and a letter, digit, `_` or `.` after it (`https://host/x` and `a/b` are not) |
| `commands-layout` | has a `Commands:` block discovery cannot read |
| `commands-deep` | lists a command more than 8 words deep |
| `commands-many` | lists a command past the 256th of the program |

With `--command` (any number of times; `--command ""` is the program itself, `--command "remote add"` a command of two words) the commands
are those, in that order. With none, they are discovered: the program's own help first, then each command its `Commands:` block lists, and
theirs, depth first in the order listed. The block is clap's (version 4, `src/help.zig`): it starts at the line `Commands:` and ends at the
next line that does not start with a space; a line of two spaces and a name starts a command, a line of three spaces or more continues its
description, and clap's own `help` is left out. A layout other than that is refused, not read as fewer commands;
`golden_discovery_of_clap_help` holds the reading to clap's short and long help, written by hand in `src/testdata/`.

Each refusal is printed as `<command> --help: <code>: <message>`. Exit status: 0 and nothing printed when the page is written; 1 when a help
is refused; 2 on bad usage, a command given twice, a program that cannot be found or run, or a directory or page that cannot be made. Every
setting is a flag; no environment variable is read. The tests run it on `src/fake_cli.zig`, a program whose commands each answer `--help`
as one kind of program does, good or bad.

## docblocks

    buck2 build //tools/docs/docblocks:docblocks

Its verbs: `manifest`, `links` and `run` (below); `examples` and `digest` (below), which the doc_examples rules run (rules/docs/README.md);
and `selftest-refuse --report FILE`, which writes a report of one fixed
refusal and exits 1 and exists for the tool's own tests. `selftest-pass --report FILE` writes the report of no refusal,
`{"refusals":[]}`, and exits 0; it exists for the same tests and for `docs_check` (rules/docs/defs.bzl), which runs it to show that the
docblocks a repository pins runs where the build's actions run.

`run` reads a page with the fence reader, and `links` uses its first part (`src/scan.zig` skips the fenced blocks `src/fence.zig` finds).
`src/fence.zig` finds the fenced code blocks of a page as a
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
| `hidden-layout` | is a ```mojo block whose hidden lines start on page line 1; or the comment there is a `<!-- mojo-hidden` comment with text after its `-->`, with code on the first line of a comment of more than one line, or never closed |
| `hidden-marker` | is an HTML comment that starts `<!-- mojo` but is not exactly `<!-- mojo-hidden`, or holds a `<!-- mojo` comment inside it |
| `hidden-orphan` | is a `<!-- mojo-hidden` comment that touches no ```mojo fence (it must end on the line before one or start on the line after one's closing fence), or touches two |

A near miss (`mojo-module`, `noRun`, `Sh`) is refused with what it was probably meant to be. The `fence-*` and `hidden-*` codes are the
refusals of `run`; a `hidden-*` refusal names the line of the comment, not of a fence.

The report is one line of JSON and a newline:

    {"refusals":[{"file":"docs/a.md","line":3,"code":"stale","message":"..."}]}

The refusals are sorted by file, line, code and then message; a file is named relative to the repository (a refusal that names one by an
absolute path, or holds text that is not UTF-8, is not written, and the verb exits 2). Nothing in it depends on the machine or the run: no time, no path prefix, no map order.
Exit status: 0 with no refusal, 1 with one, 2 on bad usage, a file given that cannot be read, or a report or marker that cannot be
written or removed (a run that exits 2 before its report writes and removes nothing). Every setting is a flag; no environment variable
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

### docblocks manifest

    docblocks manifest --docs docs.toml --page FILE... --bind NAME=KIND... [--cli-reference NAME] --report FILE

Holds a `docs.toml` to its schema (`src/schema.zig`) and to the files the build gives it, in this order (`src/manifest.zig`):

1. Read `docs.toml` (the codes above stop the check there) and decode it: a key it does not have, a value of the wrong type, and a key a
   table needs and lacks are `type`, at the key's line (or the table's).
2. Every path it names is there: `home`, each root and each exclude holds a page, each page a section lists, `skill.text`, each of
   `api.protos`, `api.mcp.instructions`.
3. Every Markdown page under a root is listed by a section, is the skill text or the MCP instructions, is the repository's `README.md`,
   or is excluded.
4. No page is listed twice.
5. Each page that is not excluded has one H1, on line 1, no front matter, and no raw HTML but comments, `details`, `summary`, `br` and
   `kbd` (`src/pages.zig`); each page of a section of `blocks = "run"` holds a block to run. `manifest` does not use the fence reader
   above: `src/pages.zig` reads fences line by line (fences up to three spaces in and indented code, none in list items or quotes), as
   far as page-h1, page-raw-html and blocks-none need. The `fence-*` codes are not codes of `manifest`; `run` raises them.
6. Bindings both ways: each `[[binding]]` is given as `--bind NAME=KIND`, each `--bind` is a `[[binding]]`, each runner names one. The
   command reference the build writes is of `api.cli`: `--cli-reference NAME` (docs_site gives it exactly when the call has `cli`) is
   given exactly when `docs.toml` names `api.cli`, with that name.
7. No page holds `summary` or `skill.use_when` whole, anywhere in its text (white space compared as one space): `docs.toml` is their one home.
8. The report goes to `--report`. When it holds no refusal, the marker `FILE.sha256` beside it holds the sha256 of the inputs (`docs.toml`,
   each page and proto by path and bytes, each binding, sorted by name) and a newline; when it holds one, the marker is removed.

The pages on disk are the `--page` files: the build passes every Markdown file under the roots, excluded ones too, and the README and the
skill text. `--page` and `--bind` take one value or more each and may be given again; `--docs` or a `--page` that is not a relative
path, a page given twice, a `--bind` that is not `NAME=KIND`, a binding name given twice, and a file that cannot be read are exit 2. The keys of `docs.toml`:

    schema = 1                         # required; this docblocks reads schema 1
    name = "tierstore"                 # required; 1 to 64 of a-z, 0-9 and -, no - at either end or twice
    summary = "One sentence."          # required; one line of 1 to 200 characters, ending in .
    domain = "docs.example.org"        # a lower-case host name: no scheme, port or path
    repo = "https://host/owner/name"   # no trailing / or .git
    license = "Apache-2.0"             # required; SPDX ids joined by AND, OR or WITH
    lang = "en"                        # required; a language tag: en, en-GB, fr, yue
    home = "docs/index.md"             # required

    [pages]
    roots = ["docs"]                   # required; each holds a page
    exclude = ["docs/design"]          # each holds a page

    [[section]]
    name = "Start"                     # required; one line, not Reference or Skills, no two alike (case ignored)
    pages = ["docs/index.md"]          # at least one
    blocks = "run"                     # or "text"
    runner = { sh = "demo-cli" }       # language = a [[binding]]
    note = "One line."                 # 1 to 160 characters; llms.txt's note of each page of the section
    optional = true                    # llms.txt lists the pages under its one ## Optional; a section named Optional must be

    [skill]
    name = "tierstore"                 # required, as name
    use_when = "One line."             # required; 1 to 1024 characters
    text = "docs/skill.md"             # required; at most 400 lines
    include = ["docs/configure.md"]    # pages a section lists, cli, api
    compatibility = "One line."        # 1 to 500 characters
    mcp = false                        # true needs [api] with protos and cli

    [[binding]]
    name = "demo-cli"                  # required
    kind = "command"                   # required

    [code]
    timeout_secs = 60                  # 1 to 3600
    runner = { toml = "demo-config" }
    skip = { mojo = "A reason of 8 to 160 characters." }

    [examples]
    roots = ["examples"]               # relative paths; docblocks examples reports example-untested

    [api]
    protos = ["proto/demo.proto"]
    cli = "demo-cli"                   # a [[binding]]
    [api.mcp]
    server_name = "demo"               # the MCP server's name (1 to 64 of a-z, 0-9 and `-`); the site's `name` when left out
    instructions = "docs/mcp.md"       # at most 4096 bytes
    [api.excluded]
    "Demo/Internal" = "A reason of 8 to 160 characters."

| code | refused |
|---|---|
| `schema-version` | `schema` missing or not 1 |
| `name-bad` | `name` missing, or not 1 to 64 of a-z, 0-9 and `-` with no `-` at either end or twice |
| `summary-bad` | `summary` missing, or not one line of 1 to 200 characters ending in `.` |
| `summary-copy` | a page holding `summary` whole (white space compared as one space) |
| `domain-bad` | `domain` not a lower-case host name |
| `repo-bad` | `repo` not `https://<host>/<owner>/<name>` |
| `license-bad` | `license` missing, or not SPDX ids joined by `AND`, `OR` or `WITH` |
| `lang-bad` | `lang` missing, or not a language tag (two or three lower-case letters, then optionally `-` and two upper-case) |
| `home-missing` | `home` missing, not a relative path, or not a page |
| `root-missing` | no `[pages]` or no `roots`; a root that is not a relative path or holds no page |
| `exclude-unused` | an exclude that is not a relative path or holds no page |
| `section-twice` | each section whose name another section has too (case ignored) |
| `section-reserved` | a section named `Reference` or `Skills` (case ignored): the tools write those sections; a section named `Optional` (case ignored) that is not `optional = true`: llms.txt merges the optional sections under that name |
| `type` | an unknown key, a value of the wrong type, a key a table needs and lacks; a timeout, blocks or MCP server name out of range; a runner or skip of `text`, `message`, `diagram` or `output` |
| `section-empty` | a section with no page |
| `page-missing` | a page of a section, or `api.mcp.instructions`, that is not a relative path or not a page |
| `page-twice` | each listing of a page listed more than once |
| `page-unlisted` | a page under a root that no section lists and is not the skill text, the MCP instructions, `README.md` or excluded |
| `page-h1` | a page whose line 1 is not `# `, or with an H1 after it (also one underlined with `=`, refused once when on line 1) |
| `page-front-matter` | a page that starts with `---` or `+++` |
| `page-raw-html` | each HTML tag in a page outside code, but comments, `details`, `summary`, `br` and `kbd` |
| `note-bad` | a section note that is not one line of 1 to 160 characters |
| `blocks-none` | a page of a section of `blocks = "run"` with no fenced block of a language that runs (not `text`, `output`, `message` or `diagram`) |
| `runner-unbound` | a runner naming no `[[binding]]` |
| `skip-reason-bad` | a reason of `[code.skip]` or `[api.excluded]` that is not one line of 8 to 160 characters |
| `skill-name-bad` | `skill.name` missing or not a name |
| `skill-use-when-bad` | `skill.use_when` missing or not one line of 1 to 1024 characters |
| `use-when-copy` | a page holding `skill.use_when` whole (white space compared as one space) |
| `skill-text-missing` | `skill.text` missing, not a relative path, or not a page |
| `skill-text-long` | a skill text of more than 400 lines |
| `skill-include-bad` | an include named twice, the skill text itself, `cli` without `api.cli`, `api` without `api.protos`, or a page no section lists |
| `skill-compat-bad` | `skill.compatibility` not one line of 1 to 500 characters |
| `api-proto-missing` | a proto that is not a relative path or not a file of the tree |
| `binding-missing` | a `[[binding]]` not given as `--bind` of its kind; `api.cli` naming no `[[binding]]` |
| `binding-unused` | a `--bind` naming no `[[binding]]` |
| `cli-reference-missing` | `api.cli` with no `--cli-reference`, or one of another name; a `--cli-reference` for a `docs.toml` with no `api.cli` |
| `mcp-needs-api` | `skill.mcp = true` or `[api.mcp]` without `api.protos` and `api.cli` |
| `mcp-instructions-long` | MCP instructions over 4096 bytes |
| `excluded-unused` | an `[api.excluded]` key that no proto declares as `<Service>/<Method>` (`src/proto.zig` reads the `service` and `rpc` names); not judged while a proto is missing |

Each code has a fixture in `docblocks/testdata/manifest/refused/<code>/`: a repository with one defect and the report it gives,
`expect.json`, written by hand; a test fails when a code has no directory or a directory is no code. `docblocks/testdata/manifest/accepted/`
holds the manifests of six repositories that must give no refusal.

### docblocks examples and docblocks digest

    docblocks examples --docs docs.toml --report FILE [--file FILE...] [--listed FILE...]
    docblocks digest --out FILE --src FILE...

`examples` (`src/examples.zig`) holds the roots of `[examples]` to the files the doc_examples targets list: each `--file` (the build globs
the roots) under a root that is not a `--listed` (the srcs of every target) is refused at its line 1:

| code | refused |
|---|---|
| `example-untested` | a file under a root of `[examples]` that no doc_examples target lists |

Only names are compared; the verb reads `docs.toml` and no other file. `docs.toml` is read and decoded as `manifest` reads it, and its
refusals (the codes above) are in the report too. A `--file` under no root is not judged, and a `--listed` that is not a `--file` is no
refusal. It writes the report to `--report` and no marker. `digest` writes to `--out` the sha256 of the `--src` files, sorted by path and
each fed as a page is to the marker of `manifest` (the kind `src`, the path, the length, the bytes), as 64 hex digits and a newline, and
prints nothing: the marker of a doc_examples target. Each `--file`, `--listed` and `--src` is a relative path of the tree given once, and
`--docs` too; a `--src` that cannot be read and an `--out` that cannot be written are exit 2.

### docblocks links

    docblocks links --docs docs.toml --report FILE [--page FILE...] [--example-root DIR...]

Checks every link and anchor of the `--page` files (`src/linkcheck.zig`), as GitHub resolves them, so that a page works both on GitHub and
on the site. Nothing is fetched: the build has no network, so an external link is listed in the report, not checked.

1. `docs.toml` must pass its schema (`docblocks manifest` reports why when it does not; `links` exits 2). The `--example-root` directories
   are its `[examples] roots`, both ways (exit 2 when they differ).
2. The links of a page are found outside code (`src/scan.zig`): inline links and images, link reference definitions, autolinks and GFM bare
   links (`https://...`, `http://...`, `www.`), each at the line its destination starts on. Fenced and indented code, code spans and HTML
   comments are not read.
3. The anchors of a page are its headings' anchors as GitHub makes them (`src/slug.zig`): the heading's text as it renders (a code span's
   text, a link's text, no image, no HTML), in lower case, every character dropped but letters, marks, digits, `_`, `-` and spaces, each space
   `-`; a repeat gets `-1`, then `-2`, the first that no heading of the page has yet. ``## The `--page` flag`` is `#the---page-flag`.
4. Each link, by its destination:

| destination | what it must be | code |
|---|---|---|
| `https:`, `mailto:` | nothing: a row of the report's `listed` array, not a refusal | `link-external-listed` |
| `http:`, or a bare `www.` link (GitHub makes it http:) | refused: an external link is https: | `link-http` |
| any other scheme, `//host`, a path from `/` | refused: a link is relative to its page | `link-escape` |
| a relative path that climbs above the repository | refused | `link-escape` |
| `#anchor` | an anchor of the page | `anchor-dead` |
| a page given (`--page`) | that page; its `#anchor` one of the page's | `anchor-dead` |
| a path under an example root | a file or directory there; `#anchor` on its Markdown file one of its headings', on any other file a line, `#L<n>` or `#L<n>-L<m>`; a directory has none | `link-dead`, `anchor-dead` |
| a Markdown path, or a path under a `[pages]` root, that is no page | refused | `link-dead` |
| any other path | refused: it leaves the site, which carries the pages and the example files | `link-escape` |

A path is percent-decoded and its `?query` dropped before it is resolved against the page's directory; an anchor is percent-decoded and
compared exactly. The report is the one above with a second array, `listed`, of the same keys and order:

    {"refusals":[],"listed":[{"file":"docs/a.md","line":9,"code":"link-external-listed","message":"https://example.com/"}]}

The rows of `listed` are not refusals: they are not printed and do not change the exit status. A page or example file that cannot be read
is exit 2. Each code has a fixture in `docblocks/testdata/links/<name>/`: a repository and the report it gives, `expect.json`, written by
hand.

What the anchors do not model: Unicode case and categories past the tables of `src/slug.zig` (Latin, Greek, Cyrillic, Armenian, Georgian,
full-width Latin, and the punctuation and symbol blocks it names; a capital of any other script is kept as it is, so a link to it is
refused as a dead anchor rather than accepted wrongly), a named character reference to a letter (`&eacute;`), and a heading on a list item's
marker line (`- # x`). The lines of an HTML block are read as text, so a link written in one is checked though GitHub shows it as HTML; and
a bare link after a `[` still open in its paragraph is not read.

### docblocks run

    docblocks run --docs docs.toml --page FILE --work DIR --report FILE [--runner LANG=PROGRAM...] [--sh PROGRAM] [--python PROGRAM]
                  [--rustc PROGRAM] [--node PROGRAM --tsc FILE] [--zig PROGRAM] [--mojo PROGRAM] [--tool NAME=PROGRAM...]
                  [--bind NAME=PROGRAM...]

Runs the code blocks of one page and holds what they print to the page (`src/run.zig`). Its steps:

1. Read `docs.toml` (a refusal of it is the report's refusals, and nothing runs): the time limit of a run is `[code] timeout_secs` (60
   when it says none), the page must run a block when a section of `blocks = "run"` lists it, and each runner of `[code]` and of a
   section must be bound with `--bind` (`runner-unbound` at its line otherwise, a refusal of docs.toml).
2. Read the page with the fence reader against the runner table. A page with a `fence-*` or `hidden-*` refusal runs nothing; its report
   is those refusals.
3. For each block, in page order: `ignore (reason)` is the row `ignored` with its reason; a language of `[code] skip` is `skipped` with
   the reason of docs.toml; a language docblocks checks itself (toml, json) is `checked`; a language that is only shown is `shown`;
   `file=PATH` writes the text to PATH in the block's directory and does not run it (the language's check runs on the file when it has
   one, else the row is `written`); `no_run` runs the check on the text; any other block runs (a language with a build step builds it
   first, and the block runs only when the build passes).
4. A block that runs passes when it exits with its `exit=N` (0 without one) and each stream with an output fence printed exactly the
   fence's bytes; a check passes when it exits 0.
5. A page of a `blocks = "run"` section of which no block ran is refused with `blocks-none` at line 1 (a block docblocks checks itself,
   not written to a file, counts as run).
6. The report goes to `--report`; each row that failed is printed as `README.md:27: output differs` and the diff.

**Directories.** `DIR` (made when missing) holds `bin/` (the PATH of every run: a link `bin/NAME` to each `--tool NAME=PROGRAM`, and
nothing else), `lang/` (a link to each program of each language runner bound, outside PATH), `text/<line>.<lang>` (the text of each
block that runs or is checked; `text/b<line>.<ext>` for a language that compiles it, `mojo`, `rs`, `zig` or `ts`, a name its compiler
takes for a module's or a crate's) and `dirs/`: a block runs in `dirs/b<line>/`, fresh and empty, and the blocks of a page with the same
`group=NAME` share `dirs/g-NAME/` and run in it in page order, so one can write a file the next reads. `bin`, `lang`, `text` and `dirs`
must not be there yet when the page has blocks to run (a page with a `fence-*` refusal makes none of them), and a link that cannot be
made stops the run (exit 2).

**The runner contract** (`src/sandbox.zig`). A runner is a program given the path of the block's text. It runs with the block's
directory as its working directory and HOME, an environment of exactly `PATH`, `HOME`, `LC_ALL=C` and `NO_COLOR=1`, standard input
from `/dev/null`, and in a process group that is killed whole when it ends. It writes under its directory and nowhere else (but `/dev/null`), and it has
no network, held one of two ways, the first the kernel has. With Landlock, which needs no privilege: no_new_privs, a seccomp filter
that refuses every socket but a unix one (and io_uring), and a Landlock ruleset that grants the rights of writing beneath its directory
and on `/dev/null`. Without Landlock: a user, mount and network namespace of its own, where every mount it can see is read-only but its directory
(a host whose AppArmor restricts unprivileged namespaces refuses this way, `refused: setgroups: EACCES` or `unshare: EPERM`, so a
hosted runner takes the first). On a kernel that is not Linux, as in the macOS build of a release, every block that would run is
`refused` with `sandbox: macos is not linux`, and no system call is made. Its limits are
`timeout_secs` and 1 MiB of stdout and stderr together; a process it started that still holds its output open keeps the block
running, so the block is a hang when that lasts past `timeout_secs`. Neither way can be undone by the program: Landlock and the filter
hold root too, and in a namespace its uid and gid are the caller's mapped to themselves (a caller's 0 is 65534), so the exec drops the
namespace's capabilities and it cannot undo the mounts. What happened is its class:

| class | what happened |
|---|---|
| `ran` | it exited, with its status |
| `hang` | it ran past `timeout_secs` and was killed; a hang is its own class, never exit 124 |
| `output-too-big` | it printed more than 1 MiB and was killed |
| `signal` | a signal other than SIGKILL ended it |
| `oom` | a SIGKILL `docblocks` did not send ended it: the kernel's out-of-memory killer sends one |
| `refused` | it never started: the sandbox could not be made, or the runner could not be executed |

Five more classes are for a block that no runner runs: `ignored`, `written`, `shown`, `checked` (docblocks parsed it itself) and
`skipped` (a language of `[code] skip`).

**The output compare** (`src/compare.zig`). An output fence holds the bytes: each of its lines and one `\n` after it, so an empty fence
means no output. No trim, no case fold, no ellipsis. A difference names the page line of the first fence line that differs:

    README.md:27: output differs
    README.md:31: the first line that differs
    -hello
    +hellp
    the whole output, 12 bytes:
    hello
    hellp

**The runner table.** It is the interface of the language runners (`run.Runner`): for each language, the program that runs a block and
the one that checks it without running it, each given the path of the text as its last argument. It holds `text`, `message` and
`diagram`, which are only shown, a language for each `--runner LANG=PROGRAM`, run as `PROGRAM FILE`, which cannot be checked without
running, `mojo` with `--mojo PROGRAM` (`--runner mojo=` is refused: it would run the block without its program; see Mojo blocks below),
and the language runners of `src/langs.zig` whose flags are given:

| language | flags | runs | `no_run` and a `file=` block are checked by |
|---|---|---|---|
| `python` | `--python PROGRAM` | `python3 -I FILE` | `python3 -I -c '<compile the file>' FILE`: compiled, not run, no `.pyc` written |
| `rust` | `--rustc PROGRAM` | `rustc --edition 2024 --crate-name docblocks_block -o docblocks-run.out FILE`, then `docblocks-run.out` | the same rustc with `--crate-type lib --emit=metadata=docblocks-check.rmeta`: type-checked, not linked or run |
| `sh` | `--sh PROGRAM` | `sh -eu FILE` | `sh -n FILE`: read, not run |
| `typescript` | `--node PROGRAM --tsc FILE` | `node tsc --noEmit --strict --target es2022 --erasableSyntaxOnly FILE`, then `node --disable-warning=ExperimentalWarning FILE` | the same tsc: type-checked, not run |
| `zig` | `--zig PROGRAM` | `zig run FILE`, or `zig test FILE` for a block with no `pub fn main(` | `zig ast-check FILE`: parsed and lowered, not compiled |

Each program is linked as `lang/<name>` (`lang/sh`, `lang/python3`, `lang/rustc`, `lang/node`, `lang/tsc`, `lang/zig`) and run through
that link, so `--sh` may be a busybox (it picks its applet by the name it runs as). `-e` stops a block at the first command that fails,
`-u` makes a name that is not set an error. `-I` is Python's isolated mode: no `PYTHON*` variable is read, the user's site directory
(under HOME, the block's directory) is not added, and neither the working directory nor the script's directory (`text/`) is on
`sys.path`. A language whose flag is not given is not in the table, so its fences are refused as `fence-unknown-lang`; `--runner
sh=PROGRAM` is the bare form (run as `PROGRAM FILE`, no `no_run`), and giving it with `--sh` is bad usage. `--node` and `--tsc` bind
`typescript` together: one without the other is bad usage. No Python was pinned before these runners; the tests pin conda-forge CPython
3.12.8 (`docs/pins.md`), and nothing binds an interpreter by default.

A Rust, Zig or TypeScript block is compiled, so its text is written as a file in which line n is page line n (`src/program.zig`): a
comment naming the page on line 1 when there is room, blank lines, and the block's lines on their page lines, so a compiler's
`b27.rs:29:5` is page line 29. In what these runners print, a path in `DIR` is written relative to it (`text/b27.rs:29:5`), so the
report does not hold where `DIR` is. The step before the run, when a language has one (rustc's build, tsc's check), runs on that file as
a check does; when it does not pass, the row is its, its diff starting `build: `, and nothing runs. A check's stdout is in its diff, as
tsc writes what it refuses there.

- **Rust.** A block is statements, as rustdoc reads one: unless a line of it starts (after its spaces) with `fn main(` or
  `pub fn main(`, or it says `module`, its lines go inside `fn main() {`, written on the line of the opening fence, and `}`, written on
  the line after its last. Edition 2024, the standard library only. `--rustc` is a rustc that links on its own: rustc runs `cc` to
  link, and PATH holds only the tools bound, so a page binds a launcher that gives rustc its linker, as this repository's pinned rustc is
  run through `rules/rust/rustc_launch.zig`. The build writes `docblocks-run.out` in the block's directory, and that program runs, with
  no argument. `no_run` and a `file=` block are compiled as a library to its metadata: types and borrows are checked, nothing is linked,
  and a module with no `main` passes. All blocks take one crate name, `docblocks_block`, so a `file=` path need not be one.
- **Zig.** `zig run` of the one file, the standard library only; a block with no line starting with `pub fn main(` is a file of tests
  and runs as `zig test`. `zig ast-check` parses a block and lowers it: what only the compiler finds, such as a `@compileError` or a
  type that does not hold, passes it. Zig's cache is under HOME, the block's directory.
- **TypeScript.** tsc checks the block, strict, against the language and libraries of ES2022 (whose default libraries hold the DOM's
  `console`), and with `--erasableSyntaxOnly`, which refuses what Node cannot strip (an `enum`, a `namespace`); then node runs the
  block, stripping its types. `--tsc` is the `lib/tsc.js` (or `bin/tsc`) of the typescript package, run by `--node`. The block cannot
  import a package or Node's own modules with types, as no `@types` are given.

A block that needs a crate, an npm package or a browser (jsdom) is not these runners' to run: docs.toml binds a runner of its own for
its language (a `[[binding]]`, given with `--bind NAME=PROGRAM`), the page is run with `--runner LANG=PROGRAM` in place of the language
runner's flags, the language is in `[code] skip` with its reason, or the block is `no_run` or `ignore (reason)`.

Each `--tool NAME=PROGRAM` is linked as `bin/NAME`, and `bin` is the PATH of every block, so a block finds the tools bound and no
other: an sh block that calls a name not bound exits 127. A tool name is 1 to 64 letters, digits, `_`, `-`, `.` and `+`, not starting
with `.` or `-`; a name given twice is bad usage. A relative PROGRAM of any of these flags is taken from the working directory.

**Bound runners, checks and skips** (`src/bound.zig`, `src/syntax.zig`). docs.toml names the runner of a language by a `[[binding]]`
(`[code] runner = { sql = "demo-sql" }`, or a section's `runner`, which goes for the pages of that section), never by a path, and the
build gives the program of each binding as `--bind NAME=PROGRAM` (a name given twice is bad usage). The row of a language is the first
of these that has it:

1. `[code] skip = { yaml = "A reason of 8 to 160 characters." }`: no block of the language runs, whatever it says; each is the row
   `skipped` with the reason.
2. the `runner` of the first section that lists the page;
3. `[code] runner`;
4. `--runner`, `--sh`, `--python`, `--rustc`, `--zig`, `--node` with `--tsc`, `--mojo`, and `text`, `message` and `diagram`, which are
   only shown (docs.toml gives them no runner and no skip, nor `output`, an output fence: `type`);
5. toml and json, which docblocks checks itself.

So a bound runner replaces the check of toml or json and the runner a flag gives its language, and a language with none of these is
refused as `fence-unknown-lang`. A diagram is not run here. A bound runner runs a block as `RUNNER FILE DIR`, the path of the block's
text and of its directory, under the runner contract; the block passes when it exits with its `exit=N` (0 without one) and prints what
its output fences hold, and the stderr of a failure is in the diff. A bound runner has no check, so `no_run` is refused and a `file=`
block of it is `written`. A runner that does not run the block to its end, because it is absent (`exec: ENOENT`), not executable
(`exec: EACCES`) or past a limit of the contract (`hang`, `output-too-big`), is the row `refused` with that reason, and the page has the
refusal `runner-failed` at the block's line: the runner failed, not the block. A signal or the out-of-memory killer is the block's own
row, as for any runner.

A toml block is parsed by this repository's TOML parser (engine/toml) and a json block by Zig's JSON scanner, each whole, as one
document; nothing runs. A fault is the row's diff, at its page line: `toml syntax error at README.md:13, column 1: a key is defined
twice`. A `file=` block of either is written to its path and checked there. A checked block prints nothing, so an output fence after it
must be empty.

**Mojo blocks** (`src/mojo.zig`, `src/hidden.zig`). The compiler is the program of `--mojo`, never looked for on the PATH. A Mojo block
runs as a program written to `text/b<line>.mojo` in which line n is page line n: a header comment on line 1 when there is room, blank
lines, and then

- for ```mojo, `def main() raises:` on the line before the block's first line and each line of the block indented four spaces (`pass`
  when it holds no code), so statements run in `main`;
- for ```mojo module, the block's lines as they are: the block is the whole program and defines its own `main`.

The lines of a `<!-- mojo-hidden -->` comment that ends on the line just before the opening fence, or starts on the line just after the
closing fence, run with the block on their own page lines; the page keeps the comment, so its raw text shows them and GitHub hides them.
A comment is one line, `<!-- mojo-hidden CODE -->`, or several: `<!-- mojo-hidden` alone on its first line, then the code, then `-->`.
The block runs as `PROGRAM run -I . FILE`, and `no_run` builds it, `PROGRAM build -I . -o docblocks-check.out FILE`, and runs nothing,
both in the block's directory. A `file=PATH` Mojo block writes its program to PATH there, where a later block of its group imports it,
and is `written`: it is compiled by the block that imports it. In what a block prints, each path of a Mojo program of the page followed
by `:` is the page's name, so an error on line 41 of a program reads `README.md:41`.

**The report** (`src/results.zig`) is one line of JSON and a newline:

    {"page":"README.md","counts":{"blocks":1,"failed":0,"ran":1,...,"refusals":0},
     "rows":[{"line":27,"lang":"sh","class":"ran","exit":0}],"refusals":[]}

`counts` holds `blocks`, `failed`, each class and `refusals`, every key always. A row holds `line`, `lang` and `class`, then only what it
has, in this order: `exit`, `signal`, `no_run` (true), `file`, `reason` (an `ignore` reason, or what refused it) and `diff` (what failed).
A row fails exactly when it has a `diff`. Exit status: 0 when no row failed and there is no refusal, 1 when one did or there is one, 2
on bad usage, a file it cannot read, a work directory it cannot make or that holds what it makes, or a report it cannot write.

**Tests.** `sandbox_unit` drives the contract through a fake kernel: the child's every step in order and each one failing, both ways (Landlock and namespaces), the filter's answers, the mounts,
the environment, and each class. `run_unit` drives a page through a fake spawner, `compare_unit` and `results_unit` the compare and the
report. `mojo_unit` holds the programs of 20 Mojo blocks of README pages (`src/testdata/mojo_corpus/`) to hand-written programs byte for
byte, and `hidden_unit` the reading of hidden comments. `run_integration` (`src/os_test.zig`) runs real blocks with the kernel, a
hand-written fixture runner (`testdata/fixture_runner.zig`) and a fake Mojo compiler (`testdata/fake_mojo.zig`, never the real one),
among them `error_on_line_41_reports_page_line_41`, `class_for_each_of_six_results`, `hang_is_not_exit_124`,
`environment_is_exactly_the_contract` and `run_cannot_write_outside_dir`, and holds the report of `testdata/run/page.md` to the
hand-written `testdata/run/expect.json` byte for byte.

`langs_unit` holds the rows of the language runners and their flags word for word and the tool names, `program_unit` the file of a
Rust, Zig or TypeScript block byte for byte, `cli_langs_unit` the flags of rust, zig and typescript, their refusals, the rows of docs.toml over theirs (a `[code] skip` and a
bound runner replace them) and `language_without_runner_or_reason_fails` (a block of each language of the table, with no runner bound and no skip reason, is
`fence-unknown-lang`), and
`every_language_has_pass_syntax_error_and_run_error_fixtures` fails when a language of the table has no `pass`, `syntax_error` or
`run_error` fixture in `testdata/langs/<lang>/`, or a directory there is no language. `langs_integration` (`src/langs_os_test.zig`) runs
each fixture page through `docblocks run` with the pinned toolchains (the busybox as `--sh`, the CPython as `--python`, the rustc of
`rules/rust` through its launcher as `--rustc`, zig 0.15.2 as `--zig`, the node of `rules/node` and the typescript the browser scripts pin as
`--node` and `--tsc`; rustc's launcher and node, which needs its C++ runtime on LD_LIBRARY_PATH, through copies of the stand-in
`testdata/launch.zig`) and the tool `testdata/keycheck.zig` bound, and holds its report to the hand-written `expect.txt` beside it (for
each block: line, class, exit status, passed or failed, and a text the failure holds): `sh_pass`, `sh_syntax_error`, `sh_run_error`,
`sh_no_run_syntax_only`, `sh_tools_on_path_only_bound_names`, `py_pass`, `py_syntax_error`, `py_run_error`,
`py_no_run_compiles_only`, `py_isolated_mode_ignores_cwd_module`, `rust_pass`, `rust_syntax_error`, `rust_run_error`,
`rust_no_run_compiles_only`, `zig_pass`, `zig_syntax_error`, `zig_run_error`, `zig_no_run_ast_check_only`, `ts_pass`,
`ts_syntax_error`, `ts_type_error`, `ts_run_error`, `ts_no_run_type_checks_only`, and `block_goes_red_when_tool_refuses`: a page that says keycheck refuses the key `bad` passes
with keycheck and goes red with `testdata/keycheck_accepts_all.zig`, the same tool with that refusal taken out.

## docsite

    buck2 build //tools/docs/docsite:docsite

    docsite render --docs docs.toml --out dist [--api DIR] [--cli FILE] [--skill bundle]
    docsite llms-lint --dist dist
    docsite publish-script --dist dist --name NAME --out bundle
    docsite mcp-on --docs docs.toml
    docsite mcp-flags --docs docs.toml --out FILE [--descriptors FILE]

Writes the site `docs.toml` describes into `--out` (made when it is not there), and prints nothing. `--docs` is the `docs.toml` of the
tree; its directory is where the pages are named from. `docs.toml` is read through docblocks' schema (`src/site.zig`): one that is not TOML
or that the schema refuses is exit 2, with its first fault (`docblocks manifest` names every one).

The pages are the `home` page, then every page of each `[[section]]`, in the order of `docs.toml`, each once, less every page
`[pages] exclude` names (the page, or a directory it is under): the site does not publish an excluded page, so it has no HTML, no raw
twin and no line in `llms.txt`, a section of excluded pages alone is left out, and a link to one leaves the site. Each page is written as
an HTML document at its URL:

| page | URL | file under `--out` |
|---|---|---|
| `home` | `/` | `index.html` |
| `<dir>/index.md` or `<dir>/README.md` | `/<dir>/` | `<dir>/index.html` |
| `<path>.md` | `/<path>/` | `<path>/index.html` |

The reference pages are pages the build writes, no file of the tree (`src/site.zig`, `withReference`): `--api DIR` is the directory
`protodoc pages` wrote, and each file under it, `<p>`, is the page at the path `reference/api/<p>` (`<Service>/<Method>.md` at
`/reference/api/<Service>/<Method>/`, `<Service>.md` at `/reference/api/<Service>/`, `<package>/<Type>.md` at
`/reference/api/<package>/<Type>/`, `<package>.md` at `/reference/api/<package>/`);
`--cli FILE` is the page cli_reference wrote, at the path `reference/cli.md` and the URL `/reference/cli/`. Each is rendered as any page,
with its raw twin, and its links resolve as in protodoc's output directory (`../acme.v1/Req.md` of a method page is the type's page,
`/reference/api/acme.v1/Req/`). Every file under `--api` is read, at any depth. `--api` is given exactly when `docs.toml` names
`[api] protos`, and `--cli` exactly when it names `[api] cli`; either given otherwise, or left out, is exit 2, as is a file under
`--api` that is not a `.md` page and one that cannot be read. A page of `docs.toml` at the path or the URL of a reference page is
refused, `page-url-twice`. The navigation ends with a section `Reference` of the command reference and the API pages directly under
`reference/api/` (the services and packages; a service page links to its methods and a package page to its types), and `llms.txt`
lists every reference page under `## Reference`, in that order: the command reference, then the API pages in the order of their paths.

Each document (`src/layout.zig`) holds:

- its title, the text of the page's H1 (`src/render.zig`);
- the navigation: each section of `docs.toml` by its name and its pages by their titles, in the order of `docs.toml`, the page's own link
  marked `aria-current="page"`;
- `<link rel="alternate" type="text/markdown">` to its raw twin: its URL without the trailing `/` and with `.md` (`/index.md` for the home
  page), below;
- the style sheets `assets/theme.css` and `assets/site.css` (`docsite/assets/`, written by hand) at `/assets/<hash>/`, `<hash>` the first
  16 hex digits of one sha256 over the sheets in the order of their names (`assets/assets.zig`), so a changed byte moves them all;
- no script, no inline style and no event attribute, and a Content-Security-Policy that allows only `'self'`;
- the page's body, below.

The body is cmark-gfm's HTML of the page (`//third_party/cmark-gfm`, github/cmark-gfm 0.29.0.gfm.14, built as a static archive by the
pinned zig and nothing else):

- every GFM extension is on (tables, task lists, strikethrough, autolinks, the tag filter) and so are footnotes;
- raw HTML is passed through, so a comment, `<details>` or `<kbd>` reaches the page; the tag filter writes `<script>`, `<style>`,
  `<iframe>` and the other tags GitHub never passes as text;
- a GitHub alert (`> [!NOTE]`) is the block quote cmark-gfm makes of it, neither refused nor restyled;
- each heading gets an `id` by GitHub's rule: its text in lower case, every character but letters, digits, `_`, `-` and spaces taken
  out, each space made a `-`, and a repeat suffixed `-1`, `-2`, ... (counted per id before the suffix, as GitHub counts). Letters and
  punctuation outside ASCII are kept as they are (`src/slug.zig`);
- a code block is `<pre><code class="language-<word>">`, the first word of its info string: the hook the highlighter (`highlight/`) is to
  use. A block whose info string holds `ignore (reason)` has `<p class="not-run">Not run by the build: <reason></p>` before it;
- a fenced block whose language is `diagram` is drawn as an inline SVG in a `<figure>`, with its caption (`src/diagram.zig`, below);
- each link and image is resolved as GitHub resolves it, from the page (`src/links.zig`), and written as its URL on the site:

| destination | on the site | code |
|---|---|---|
| `#anchor`; `https:`, `http:`, `mailto:` | as written | |
| a page of the site | its URL, then the `#anchor` | |
| a file under an `[examples]` root | `/examples/<its path from the tree's root>`, then the `#anchor`; the file is copied there | |
| any other scheme, `//host`, a path from `/`, a path that climbs above the tree, any other path | refused: it leaves the site | `link-escape` |

  A path is cut at `?` and percent-decoded before it is resolved; an empty path is the page itself. A link written as raw HTML
  (`<a href>`) is left as written: `docblocks manifest` refuses such tags in a page (`page-raw-html`).
- under a link (not an image) to an example file of 80 lines or fewer that is text (UTF-8, no NUL byte, at most 1 MiB), the file itself,
  folded: `<details class="example-file"><summary>` its path and count of lines, then the file in `<pre><code>`, escaped; a click opens
  it, with no script. It goes after the block the link is in (the paragraph, the heading, or the whole table), inside the list item, quote
  or footnote that holds that block, each file once per block in the order linked. 80 lines is `max_view_lines` (`src/render.zig`).

Besides the pages, `--out` gets (`src/dist.zig`):

- `404.html`, the page of an address the site does not have: laid out as a page, with the navigation, its body and title from
  `docsite/assets/404.html` (written by hand), no raw twin and `<meta name="robots" content="noindex">`;
- each example file a page links to, once, at `examples/<its path from the tree's root>`, byte for byte as it is in the tree;
- the skill of `[skill]`: `--skill` is the directory `skillbundle assemble` wrote it into (its `--out`), and render copies its tree
  `<name>/` to `skills/<name>/` and its tarball `<name>.tar.gz` to `skills/<name>.tar.gz`, each file byte for byte, so the `SKILL.md`
  an agent reads on the site is the one the assembler wrote. `--skill` is given exactly when `docs.toml` has `[skill]`: either alone is
  exit 2, so a skill is never left off its site unseen, and a tree or tarball that cannot be read is exit 2, each before anything is
  written. A file of the tree is written without its mode; the tarball keeps the modes. A page that tells an agent how to install the
  skill writes its own install block, `sh ignore (downloads from the live site)`: render adds no text to a page;
- `robots.txt`: every crawler allowed everything, the sitemap named by its full URL, and `llms.txt` named in a comment;
- `sitemap.xml`: the URL of each page once, `https://<domain><url>`, in the order of `docs.toml`, and no date (no `<lastmod>`), so a
  build on another day writes the same bytes (`src/sitemap.zig`). `domain` is the one key `docs.toml` may leave out that docsite needs.

A site is refused, exit 1, nothing written, and one line printed for each refusal: `domain-missing` (a `docs.toml` with no `domain`, which
the raw twins, the llms files, `robots.txt` and `sitemap.xml` name the site by), `home-excluded` (a home page `[pages] exclude` names: the
site would have no `/`), `link-escape` (with the page and line of the link), a diagram that cannot be drawn, `page-h1` (a page with no H1,
which is the title the navigation lists it by), `page-url-twice` (two pages at one URL), `page-url-reserved` (a page at `/404.html/`,
`/robots.txt/` or `/sitemap.xml/`, where a file of that name is written), and `csp-inline` (a page holding a `<script>` or `<style>` element, a `style` or `on...` attribute, or a `javascript:` URL, which
the Content-Security-Policy would block; `src/csp.zig`). A page or example file that cannot be read (a directory under an example root,
and a file over 16 MiB, among them; each is read before anything is written), and an `--out` that cannot be written, is exit 2; bad usage is exit 2 with the usage. Everything printed goes to stdout, and no environment variable is read.

What is written depends on the bytes of the tree alone: not on where the tree or `--out` is, the order of the flags, the clock or the user;
`site_of_12_pages_identical_in_two_runs_and_at_two_paths` renders the fixture site of twelve pages (`docsite/src/testdata/site/`) twice
and at two paths. The expected HTML of the twelve pages of cmark-gfm's own output is written by hand (`docsite/src/testdata/pages/README.md`
says how each was checked), as is the document of `docsite/src/testdata/layout/`, and `fences_equal_cmark_gfm_code_blocks` holds
docblocks' fence reader to the code blocks cmark-gfm finds on those pages and on docblocks' corpus.

### Raw twins, llms.txt and llms-full.txt

The raw twin of a page (`src/twin.zig`) is the Markdown an agent reads, at the page's URL without the trailing `/` and with `.md`
(`dist/docs/configure.md` beside `dist/docs/configure/index.html`; `dist/index.md` for the home page). It is the page's own text, byte
for byte, except the destination of each link to a page or an example file, which is made absolute: `https://<domain>` and the raw twin
of the page linked, or the copy of the example file, then the link's `#anchor` as written. Fence lines keep their attributes, so
`ignore (reason)` stays, and a `diagram` block stays its text. The links are the ones docblocks' reader of a page finds
(`docblocks/src/scan.zig`, outside code and comments); a byte of a URL's path that is not a letter, a digit or one of `-._~/!$&'*+,;=:@`
is written `%XX`.

`llms.txt` (`src/llms.zig`), by the rules of the llms.txt proposal and of the docs design:

    # <name>

    > <summary>

    Base URL: https://<domain>/

    ## <section>

    - [<title>](https://<domain>/<raw path>): <note>

Line 1 is the H1, line 3 the blockquote, line 5 the Base URL. Then the sections in the order of `docs.toml`, then `## Reference`,
`## Skills`, and one `## Optional` that merges the pages of every `optional = true` section; a section with no page is not written.
`## Reference` lists the reference pages, each with no note (the first sentence of a page protodoc writes is its header line, not a
summary). The line of the skill under `## Skills` is `- [<name>](https://<domain>/skills/<name>/SKILL.md): <use_when>`, its `use_when`
whole, white space collapsed. A line of a page is a page's title (its H1, `\`, `[` and `]` escaped), the URL of its raw twin, and its
note: the section's `note` when it has one, else the first sentence of the page's first paragraph (the first paragraph not inside a quote,
list or table; its text and code spans, each line break a space, no image or HTML), up to and with the first `.`, `!` or `?` followed by a
space or the end, cut at 160 characters; white space collapses to one space, and a page with no note has no `: `. A home page no section
lists is the first line of the first section that is not optional, or of a section `Docs` written first when there is none.

`llms-full.txt` is `# <name>: the docs in one file`, the blockquote, and each page of `llms.txt` in the same order, the skill left out
(an agent installs a skill's tree or tarball, and its `SKILL.md` starts with front matter, which `llms-template` refuses there): a line
`<!-- <its URL> -->`, its raw twin whole, then each example file the page links to that is text (UTF-8 without a NUL byte), once, in the
order first linked, under a line `<!-- file: <its path> -->` in a fence of backticks longer than any run in the file, its info string the
file's extension. Pages are apart by a blank line, `---` and a blank line.

`writer_matches_hand_written_sample` renders the tierstore site of the docs design (`docsite/src/testdata/llms/tierstore/`), with a
bundle of its skill, and holds its `llms.txt` to the one written by hand beside it; `llms_skills_section_lists_skill_md` holds its
`## Skills` line, the `SKILL.md` it names in `dist`, and `llms-full.txt` without it.

### docsite llms-lint

    docsite llms-lint --dist DIR

Holds the `llms.txt` and `llms-full.txt` of the site in `DIR` to their rules. It is a parser of its own (`src/llms_lint.zig`), written
from the rules above and not from their writer, so a bug the two shared would still be found; `lint_has_no_dependency_on_writer` holds,
in the build graph, that its tests compile nothing of the writer (`docsite/sources.bzl`). A raw page is a `.md` file of `DIR` that is not
under `examples/` or `skills/`; a site URL is a URL that starts with the Base URL.

| code | refused |
|---|---|
| `llms-h1` | a first line of `llms.txt` that is not one H1, or an H1 anywhere else |
| `llms-summary` | no blockquote after the H1, before the first section and the Base URL |
| `llms-base-url` | no `Base URL: https://<host>/` line, one more, one after the first section, or one of another form |
| `llms-item` | a line under a section that is not blank, an H2 or `- [title](https://...)` with an optional `: note` |
| `llms-dead-url` | a site URL that names no file of `DIR` |
| `llms-unlisted` | a raw page of `DIR` that no line of `llms.txt` lists |
| `llms-full-order` | a page of `llms.txt` that `llms-full.txt` does not hold, whole, after its URL, in the order of `llms.txt` |
| `llms-template` | a `.source.md`, front matter, or a template directive (`{{`, `{%`, `:::`, `<!-- include`) outside code, in either file |

Each code has a fixture under `docsite/src/testdata/llms_lint/`, a dist written by hand that breaks that rule alone, and one fixture
breaks none. Each refusal is printed as `docsite: <code>: <file>:<line>: <message>`. Exit status: 0 and nothing printed when there is
no refusal; 1 with one; 2 on bad usage, or a `DIR`, a file of it, or its `llms.txt` or `llms-full.txt` that cannot be read.

### docsite check-dist

    docsite check-dist --dist DIR

Holds the built site in `DIR` to the rules of a published site, before anything publishes it: what a reader's browser and the site's
server would make of each file, and llms-lint's rules of `llms.txt` and `llms-full.txt` (above) on the same files. It is the port of the
checks of the TypeScript site generators (`check-dist.ts`, `csp.ts` and `links.ts` of the tierstore site), written from the rules and not
from the writer: `check_dist_has_no_dependency_on_writer` holds, in the build graph, that its tests compile nothing of the writer
(`docsite/sources.bzl`). A page is an `.html` file outside `examples/` and `skills/`; a raw page, as for llms-lint, a `.md` file outside
`examples/` and `skills/`. A skill is a tree `skills/<name>/` and its tarball `skills/<name>.tar.gz`; the tarball and the links of the
tree are read with `skillbundle validate`'s readers (`skillbundle/src/tarball.zig` and `links.zig`), not its writer.

Each page is read by a scanner that reads tags as a browser's tokenizer does and fails closed (`src/check_html.zig`): a comment runs to
`-->` or `--!>`, the text of `script`, `style`, `title`, `textarea`, `xmp`, `iframe`, `noembed` and `noframes` runs to its own end tag, an
attribute value is decoded as a browser decodes it, and a URL is read as its URL parser reads it (tabs and line feeds taken out, leading
control characters too).

| code | refused |
|---|---|
| `html-scan` | a `<` the scanner does not read as a browser would: one that starts no tag, comment or doctype; one inside a tag; a tag, comment or element the page ends inside; `<noscript>`, `<plaintext>`; inside `<svg>` or `<math>`, an element whose text is not markup; a script whose text holds `<!--` |
| `script-inline` | a `<script>` with text, or without one `src` under `/assets/` |
| `style-inline` | a `<style>` element or a `style` attribute |
| `handler-attr` | an attribute named `on...` |
| `url-scheme` | an `href` (or any attribute ending in `href`), `src`, `action`, `formaction` or `data` whose URL is `javascript:`, `data:` or `vbscript:`, or holds a character reference the scanner does not know |
| `origin` | such an attribute, on any tag but `<a>`, that names another origin (a scheme, or two of `/` and `\` first); a `url()` of a style sheet that does, or that holds a `\` escape |
| `csp` | a tag that loads what the policy does not allow from the site itself: a frame, a form, a `<base>`, a plug-in, audio or video, a `<link>` of a kind the policy names no directive for |
| `css-import` | an `@import` in a style sheet |
| `script-api` | a script that uses `fetch`, `XMLHttpRequest`, `WebSocket`, `EventSource`, `sendBeacon`, `eval`, `Function`, `innerHTML`, `outerHTML`, `insertAdjacentHTML`, `document.write`, `importScripts` or a dynamic `import(` |
| `link-dead` | an `href` or `src` of a page that climbs above `DIR` or names no file of it (a path ending in `/`, `.` or `..` names its `index.html`; one without its `/` names no directory); a module a script imports that `DIR` does not hold |
| `anchor-dead` | a link with a `#fragment` to a page with no `id`, nor `<a name>`, equal to it as written or percent-decoded |
| `orphan` | a page no chain of links from `index.html` reaches, but `404.html` |
| `twin` | a page other than `404.html` without its raw twin (`x/index.html`'s is `x.md`), or without one `<link rel="alternate" type="text/markdown">` that names it; a raw page without its page |
| `title` | a page without exactly one `<title>`, or with one that holds only white space |
| `contrast` | text below 4.5:1 on its background in the light or the dark colour scheme, or a `var()` colour of a property no `:root` declares |
| `file-kind` | outside `examples/` and `skills/`, a file that is not `.html`, `.md`, `.css` or `.js`, nor `llms.txt`, `llms-full.txt`, `robots.txt` or `sitemap.xml` at the root; a style sheet or a script outside `assets/`; an `.html` file under `examples/` or `skills/` |
| `required` | no `index.html`, `llms.txt` or `llms-full.txt` |
| `budget` | a page over 512 KiB, a script over 64 KiB, a style sheet over 24 KiB, the scripts one page loads (with every module they import) over 128 KiB, or the style sheets it links over 40 KiB |
| `skill-tree` | a file directly in `skills/` that is no `<name>.tar.gz`; a tree `skills/<name>/` without `SKILL.md`; a file of a tree no chain of links from its `SKILL.md` reaches (through the `.md` files of the tree) |
| `skill-tarball` | a tree without its tarball, a tarball without its tree, a tarball that is not one (gzip and tar as `skillbundle validate` reads them), or one that does not unpack to its tree byte for byte |
| `llms-h1` ... `llms-template` | llms-lint's refusals, when `DIR` holds both llms files |

The policy (`src/check_csp.zig`) is the one of the docs design: `default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self';
base-uri 'none'; form-action 'none'; frame-ancestors 'none'; object-src 'none'`, which `csp_default_self_only` holds directive by
directive. The colours (`src/check_css.zig`) are read from the rules of every style sheet: the custom properties of the `:root` rules, the
dark scheme being the light one with the `:root` rules of a `prefers-color-scheme: dark` block over it; each rule that gives `color` is
judged on its own background or, without one, on the last `body` rule's; a block for print is not read, and a colour that is not `#rgb`,
`#rrggbb` or a `var()` of one is not judged.

Each code has a fixture site under `docsite/src/testdata/check_dist/`, the files that make the site `pass` break that rule alone with the
refusals it must give written by hand beside them, and a code with no fixture fails the build. Each refusal is printed as `docsite: <code>:
<file>:<line>: <message>` (no `:<line>` for a whole file), in the order of file, line and code. Exit status: 0 and nothing printed when there
is no refusal; 1 with one; 2 on bad usage, or a `DIR` or a file of it that cannot be read.

### docsite publish-script

    docsite publish-script --dist DIR --name NAME --out BUNDLE

Writes into `BUNDLE` (made when it is not there) what publishes the site in `DIR`, and prints nothing (`src/publish.zig`):

| file | what |
|---|---|
| `site/<path>` | each file of `DIR`, byte for byte (a link is read as the file it names) |
| `manifest.tsv` | a line `<path>\t<size>\t<sha256>` for each, in the order of the paths' bytes |
| `publish_<NAME>.sh` | the held script (`src/publish_script.zig`), mode 0755 |

`NAME` is lowercase letters, digits, `_` and `-`. The bundle depends on the bytes of the site alone, not on where it or `BUNDLE` is.
It holds no bucket, distribution, endpoint or key: the script reads the bucket and the distribution from a target file the owner gives
it by flag and keeps outside every repository. A site is refused, and nothing written, for each of:

| code | refused |
|---|---|
| `publish-path` | a path with a byte other than a letter, a digit or `._~-/`, which a URL, an S3 key and the script would not read alike |
| `publish-reserved` | a path under `_publish/`, where the script keeps the live manifest |
| `publish-empty` | a `DIR` that holds no file (publishing it would delete the whole site) |

Each refusal is printed as `docsite: <code>: <path>: <message>`. Exit status: 0 when the bundle was written; 1 with a refusal; 2 on bad
usage, or a `DIR` or a file of it that cannot be read, or a `BUNDLE` that cannot be written.

The script is held: the owner runs it, after review, with the AWS credentials of the account (the AWS command line finds them as it
always does; the script reads no environment variable), and nothing in this repository runs it against an account. It runs nothing but
bash's builtins (bash 4.4 or later) and the AWS command line:

    publish_NAME.sh --target FILE [--aws PROGRAM] [--manifest FILE] [--first] [--go]

| flag | what |
|---|---|
| `--target FILE` | the lines `bucket=NAME` and `distribution=ID` (a line that starts with `#` is a comment), each once |
| `--aws PROGRAM` | the AWS command line to run (default `aws`, found on `PATH`); the tests give a fake |
| `--manifest FILE` | publish the tree this manifest lists, from `site/` beside it, in place of the bundle's own: the manifest of an earlier bundle puts its site back (a rollback) |
| `--first` | the bucket has no live manifest yet: every file is added, none is deleted, and `/*` is invalidated |
| `--go` | act; without it the run is a dry run, which reads the live manifest, prints the plan and changes nothing |

The plan holds the manifest against the live one, `s3://BUCKET/_publish/manifest.tsv`, which the last run that finished recorded: a
path only the manifest lists is added, one whose size or sha256 differs is replaced, and one only the live manifest lists is deleted.
The dry run prints each line of it, `add <path>`, `replace <path>`, `delete <path>` and `invalidate <URL path>`. With `--go` the steps
run in this order, each only when every one before it succeeded:

1. upload the assets: `assets/`, `examples/`, and each file of no group below;
2. upload the HTML pages, `*.html`;
3. upload the raw pages, `*.md`;
4. upload the llms files and the skills: `llms.txt`, `llms-full.txt`, `robots.txt`, `sitemap.xml` and `skills/`;
5. delete the files only the live manifest lists;
6. invalidate each path replaced or deleted and the URL of its page (`/` for `index.html`, `/docs/x/` for `docs/x/index.html`), or
   `/*` past 3000 paths;
7. record the manifest as the live one.

A step that fails stops the run with exit 1 and nothing after it runs: no file is deleted and no path invalidated before every upload
has succeeded, so a page served is the old one or a new one whose assets are all there, and the live manifest is still the old one. The
same command run again finishes the publish. No command is given a flag that forces, deletes in bulk or skips a check. Exit status: 0
published, or the plan printed; 1 a step failed, or the live manifest cannot be read (without `--first`); 2 bad usage, or a target file
or manifest that cannot be read or is malformed.

`publish_unit` holds the bundle and scans the script's text (`never_uses_force_flag`, `no_secret_or_endpoint_in_script`);
`publish_integration` runs the script with the pinned bash (docs/pins.md) and a fake `aws` (`src/fake_aws.zig`), with a `PATH` that
holds nothing: `bash_n_clean`, `refuses_without_go`, `order_assets_html_raw_llms_invalidate`, `failed_upload_leaves_old_pages`,
`rollback_with_older_manifest` and the refusals.

### docsite mcp-on

    docsite mcp-on --docs FILE

Holds a `docs.toml` to declaring the MCP server of its site, `[api.mcp]` (`src/site.zig`, `mcpOn`), and prints nothing when it does. When it
does not, it prints one line, ``docsite: mcp-off: FILE has no `[api.mcp]`: the site declares no MCP server``; `skill.mcp = true`
alone is `mcp-off` too, as it says the skill points to a server and `[api.mcp]` is what declares one. The docs_site rule
(rules/docs/README.md, "docs_site") runs `mcp-flags` (below) for `:<name>_mcp`, which gives the same `mcp-off` line, so a build of
`:<name>_mcp` for a site that declares no server is red with `mcp-off`; no rule runs `mcp-on`. Exit status: 0 when `[api.mcp]` is there; 1 `mcp-off`; 2 on bad usage, or a `FILE` that cannot be read, is
not TOML or fails its schema (`docblocks manifest` names why).

### docsite mcp-flags

    docsite mcp-flags --docs FILE --out FILE [--descriptors FILE]

Writes the flags of `protodoc catalog` for the MCP server a `docs.toml` declares (`src/site.zig`, `mcpFlags`) into `--out`, one
`--name=value` a line, each line ending in a newline, in this order: `--descriptors=` the `--descriptors` value as given; `--server=`
`[api.mcp] server_name`, else the `name` of the site; `--instructions=` the directory of `--docs` joined to `[api.mcp] instructions`
(the path alone when `--docs` has no directory part), only when instructions are declared; then one `--exclude=<Service/Method>` for each
key of `[api.excluded]`, in byte order. The directory of `--out` is made when it is not there, an existing `--out` is replaced, and
nothing is printed. `--descriptors` may be left out of the command line but is non-empty when given (`--descriptors needs a value`), and a
`[api.mcp]` site needs it. The docs_site rule (rules/docs/README.md, "docs_site") runs it as the first step of `:<name>_mcp`, and passes
the flags file to `protodoc catalog --flags-file`.

Refusals, exit 1, each a line `docsite: <code>: ...` with nothing written, in this order:

| Code | Line |
|---|---|
| `mcp-off` | ``docsite: mcp-off: FILE has no `[api.mcp]`: the site declares no MCP server`` (the line `mcp-on` prints) |
| `mcp-needs-api` | ``docsite: mcp-needs-api: FILE: an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both`` |
| `mcp-descriptors-missing` | ``docsite: mcp-descriptors-missing: FILE declares `[api.mcp]` and the build gives no --descriptors (the FileDescriptorSet of `[api] protos`)`` |

Exit status: 0 when the flags file is written; 1 for the refusals above; 2 on bad usage, a `FILE` that cannot be read, is not TOML or
fails its schema (`docblocks manifest` names why), a value that holds a newline (`docsite: --descriptors holds a newline: the flags file
holds one flag on each line`, and the same for `--instructions` and `--exclude`), or an `--out` that cannot be made or written.

### Diagrams

A ```` ```diagram ```` block is a small description of boxes on a grid and arrows between them:

    alt: <one sentence that says what the picture shows; the caption under the picture, which a screen reader reads>
    node <id> <column 0-2> <row, in halves> "<label>" "<second line>" [plain|main|hot|remote|ghost]
    edge <from> <to> "<label>" [both] [dashed]

`src/diagram.zig` is the port of the TypeScript that draws the diagrams of the tierstore site (`crates/tierstore/site/tools/diagram.ts`):
the same description, the same refusals with the same messages, and the same bytes out, an SVG with no script, style attribute or id whose
look is CSS classes (`diagram`, `diagram-icon`, `diagram-scroll`, `diagram-hint`, `diagram-svg`, `dg-node`, `dg-<kind>`, `dg-edge`,
`dg-edge-dashed`, `dg-line`, `dg-dashed`, `dg-head`, `dg-name`, `dg-sub`, `dg-edge-label`) of a style sheet docsite does not write yet. A box off the grid (three columns, rows from 0 to 100 in halves), a name used twice, two boxes on one place, an
arrow to nothing or to its own box, or words too long for their place (11 characters for a label, 15 for a second line, 10 for an arrow's
label, counted in UTF-16 units as the TypeScript counts them) refuses the page. The colour pairs those classes are to be drawn with, a table copied
by hand from the tierstore site's style sheet (`diagram.theme`), are held to 4.5:1 by `diagram.belowContrast`. The Markdown is not changed: a raw copy of the page, and GitHub, show the block as its text. The expected HTML of
the tierstore site's three diagrams is the TypeScript's output, copied by hand (`docsite/src/testdata/diagrams/README.md`).

### The highlighter

`docsite/highlight/highlight.zig` writes a code block as HTML: its text, with `&`, `<`, `>` and `"` escaped as cmark-gfm escapes them, and
each token in a `<span class="hl-KIND">`. The language is the first word of the block's info string:

| info string | language |
|---|---|
| `sh`, `bash`, `shell` | sh |
| `toml`, `json`, `python`, `rust`, `zig`, `mojo`, `sql`, `proto`, `typescript` | the language of that name |

Any other info string, or none, gives the escaped text with no span. Each language has a tokenizer of its own, a file of plain Zig with no
regular expression (`highlight/<language>.zig`, sh's being `shell.zig`; mojo.zig reads with python.zig's rules and Mojo's words), written with the scanner of
`highlight/scan.zig`. The kinds of span:

| class | what |
|---|---|
| `hl-keyword` | a keyword (in SQL, in any case) |
| `hl-type` | a built-in type, and a capitalised name in the languages that write types so (`HashMap`, not `MAX`) |
| `hl-string` | a string or a character, its quotes and prefix included |
| `hl-number` | a number; in TOML a date or time too |
| `hl-comment` | a comment |
| `hl-literal` | `true`, `false`, `null`, `None` and the like |
| `hl-key` | a key of TOML or JSON, and a TOML table header |
| `hl-variable` | a parameter of sh (`$x`, `${x}`, `$?`) |
| `hl-meta` | a decorator, an attribute, a macro's name, a builtin, a lifetime |

With the tags taken out and the four entities read back, the HTML is the block byte for byte: a string or comment never closed runs to the
end of its line or of the block, and a NUL, a CR LF or bytes that are not UTF-8 are kept as they are (`strip_spans_equals_input` holds this
over every sample and a 100-line text made to break each tokenizer). The output depends on the block and its info string alone.

The colours of the kinds are written by hand in `highlight/theme/light.css` and `highlight/theme/dark.css`, each with the background and
text colour of a code block of the site (`--code-bg` and `--text` of `docsite/assets/theme.css`). `highlight/contrast.zig` reads such a file, refusing any rule, property or
colour form it does not expect, and `contrast_ratio_at_least_4_5` holds every colour of both files to a contrast ratio of at least 4.5:1 on
its background, by WCAG 2's definitions.

## protodoc

    buck2 build //tools/docs/protodoc:protodoc_cli

    protodoc check --descriptors FILE [--out DIR] [--service pkg.Service]... [--require-comments]
                   [--allow-undocumented FILE] [--max-page-lines 1200] [--cli-style hk|call|none]
    protodoc pages --descriptors FILE --out DIR [the flags of check]
    protodoc catalog --descriptors FILE --server NAME --out FILE [--service pkg.Service]... [--exclude Service/Method]...
                     [--secret-option N] [--cli-style hk|call] [--instructions FILE] [--flags-file FILE]

The program reads a descriptor set with the library below (the Zig module `protodoc`, `buck2 build //tools/docs/protodoc:protodoc`, whose
root is `src/pool.zig`). The set is the `FileDescriptorSet` a Rust proto crate's descriptor dump writes,
which the `proto_descriptors` rule (`rules/docs/README.md`) runs and keeps; protodoc has no `.proto` parser.

- `src/wire.zig` reads the protobuf wire format with every bound checked: a varint of more than 10 bytes, a length or fixed value past the
  end of its message, a field number of 0 or above 2^29 - 1, a group wire type, and a message nested more than 32 deep are refused, each
  by its own error. Each field comes with the raw bytes it was read from.
- `src/descriptor.zig` decodes the part of `descriptor.proto` the pages need: files, messages, fields, enums, services, methods and the
  source code info. Every field it does not read is kept as its raw bytes, and every options message is kept whole, so a custom option
  (an extension of `MethodOptions`, say number 50300) is found by its number. A field it reads with the wrong wire type is refused.
- `src/pool.zig` indexes every full name (protobuf's scoping: an enum value is a sibling of its enum) and resolves the type of every field,
  the extendee of every extension and the input and output of every method. A name defined twice, a name without its leading dot, a name
  that resolves to nothing and a name of the wrong kind are refused with a message that names the element and the field, for example
  `acme.v1.Greeter.Hi: input_type ".acme.v1.Missing" resolves to nothing`.
- `src/schema.zig` writes the JSON Schema of a message, for a request or a reply, by protobuf's canonical proto3 JSON mapping (below).
- `src/comments.zig` gives an element's documentation: its leading comment, else its trailing one, never a detached one; one space after
  `//` and the `\r` of a CRLF line taken off, the lines not rewrapped. The package conventions text is the block right above `syntax`, else
  right above `package`, else the detached block nearest `package`, then `syntax` (so a lone licence header is taken only when nothing
  else is there). In a table cell a `|` is written `\|`. A package page lists a type with the first sentence of its comment: its first
  paragraph as one line, cut after the first `.`, `!` or `?` that a space follows.

`src/render_md.zig` writes the pages, at these paths under `--out`, for the services `--service` names (every service of the set when
none is):

| page | what it holds |
|---|---|
| `<Service>/<Method>.md` | the method's name; one line with its full name, access, CLI path and gateway route; its comment; a table of the request's fields and one of the response's |
| `<Service>.md` | the service's full name and package, its comment, a table of its methods with their access and comment |
| `<package>/<Type>.md` | a message or enum a method page reaches: its name, its full name and what it is, its comment, the table of its fields or of its values. `<Type>` is its name in its package, `<Outer>.<Inner>` for a nested type, as its links and headings name it (`_no_package/<Type>.md` for a file with no package) |
| `<package>.md` | the conventions text of each file of the package; its services; a line for each message and enum of the package a method page reaches: a link to its page, message or enum, and the first sentence of its comment (`_no_package.md` for a file with no package) |

A page is as long as what it is about: a method page grows with the fields of its request and response, a type page with its own fields
or values, a package page by one line for each type. No page holds the tables of the types it reaches, so the 1,200-line cap holds a
type or method page to what reads in one go; a package page grows by one line a type, so it reaches the cap only past some 1,180
types in one package.

The header line of `hostkeeper.operator.v1.Releases/Converge`:

    `hostkeeper.operator.v1.Releases/Converge` · access: read-only · CLI: `hk releases converge` · gateway: `POST /hostkeeper.operator.v1.Releases/Converge`

The access is the method option 50300 (1 read-only, 2 write, 3 hidden; anything else, or none, unclassified). `--cli-style hk` writes the
path `hk <service> <method>` in kebab case, `call` writes `js call <package>.<Service>/<Method>`, and `none` leaves the CLI out. A table of
fields has the columns field, JSON name, type, number and comment. The JSON name is canonical proto3 JSON's (the descriptor's json_name, else
the name in lower camel case), and the type says where the JSON value is not the type's plain reading: a 64-bit integer is a decimal string,
bytes are base64, an enum is its value's name. A message or enum type is a link to its page (relative: `../acme.v1/Req.md` from a
method or type page); a type of the page's own package is written by its name in it, one from another package by its full name. A map
is `map<K, V>`, and its entry has no page. An element with no comment shows `_No comment in the proto._`. The JSON forms protobuf gives the
well-known types (a `google.protobuf.Timestamp` is an RFC 3339 string, a `Duration` `"1.5s"`) and the `"NaN"` of a float are not written
yet: such a field shows its link or type alone. Services and types are in the order of
their files' names, then of declaration; nothing depends on the machine or the run.

Refused, exit 1: a page over `--max-page-lines` lines (default 1,200), two types for one page (`_no_package/M.md: two types would be
written to this path: M and _no_package.M`, a type of a file with no package and one of a package named `_no_package`), two other pages
for one path (two services of one name, or a service named as a package), two headings of a page with one anchor (a package named
`Types`), a service, method, package, message or enum name that is not a protobuf identifier (a page path is made of it), and, with `--require-comments`, each element a page shows with no comment that the `--allow-undocumented` file does
not list (`undocumented-new`), and each name that file lists that is not such an element (`allowlist-stale`: the list only shrinks); these
two are each a line `protodoc: <code>: <full name>: <why>`. The docs_site rule (rules/docs/README.md) runs `pages` with
`--require-comments`. `check` writes nothing; `pages` writes nothing
when anything is refused. Exit 2: bad usage (a flag of one verb given to another, too), and a file that cannot be read or written. A page
that cannot be written ends the run with the pages before it written, and `pages` deletes nothing, so `--out` is a directory of its own,
fresh for each run.

The golden pages `src/testdata/releases_converge.md` and `src/testdata/hostkeeper.operator.v1.Convergence.md` are written by hand from
the reference design's example, and the pages of hostkeeper's `Releases.Converge` and of its type `Convergence`, from a set written in code
as a compiler describes the real `operator.proto` (`src/converge_test.zig`), must equal them byte for byte. `src/operator_test.zig` is a
set in the shape of the whole of `hostkeeper.operator.v1` (six services, 36 methods, 99 types a method page reaches): `check` passes it
with every flag at its default, and every relative link of the pages `pages` writes resolves to a page it wrote.

The tests write their descriptor sets in code with a small encoder (`src/encode_test.zig`, `src/set_test.zig`); no binary fixture and no
compiler output is checked in. The counts of the set in `src/set_test.zig` (2 files, 2 services, 5 methods, 12 fields, 3 enums) are written
by hand and compared with the decoded pool. Nothing in the output depends on the machine or the run: no time, no path, and the index is a
hash map used only for lookups, never walked.

### The access option and protodoc catalog

`proto/buildrules/mcp/options.proto` declares the method option `(buildrules.mcp.access)`, extension 50300 of `MethodOptions` (50300 to
50309 are kept for the options of `buildrules.mcp`), of the enum `Access`: `ACCESS_UNSPECIFIED` 0, `ACCESS_READ` 1, `ACCESS_WRITE` 2,
`ACCESS_HIDDEN` 3. A repository whose protos use it copies the file byte for byte to the same path and holds the copy to its sha256 with a
test of its own, as `//proto/buildrules/mcp:options_hash` holds this one:

    084d7ea26cf47a0107b481971c0493dadcc1904888b0311ee6fa0c1685732530  proto/buildrules/mcp/options.proto

`protodoc catalog` (`src/catalog.zig`) writes the MCP tool catalog of the services `--service` names (every service of the set when none
is) to `--out`, making its directory when there is none, and prints `protodoc: wrote FILE, tools: N`. The catalog is one JSON document, two
spaces to a level, and a newline:

    {
      "schema": 1,
      "server": "<--server>",
      "instructions": "<the text of --instructions; the key is left out without the flag>",
      "tools": [
        {
          "name": "releases_converge",
          "method": "hostkeeper.operator.v1.Releases/Converge",
          "access": "read",
          "argv": ["releases", "converge"],
          "description": "How far a service's hosts are from its desired version. Changes nothing. ...",
          "inputSchema": { "$schema": "https://json-schema.org/draft/2020-12/schema", ... },
          "outputSchema": { ... },
          "annotations": { "readOnlyHint": true }
        }
      ]
    }

(the arrays and objects of a real catalog are written one item to a line; `src/testdata/releases_converge.catalog.json` is the whole
catalog of `Releases.Converge`, written by hand). A tool's keys, in this order:

| key | what it holds |
|---|---|
| `name` | `<service>_<method>` in snake case (`SetDesired` is `set_desired`, `MDMStatus` is `mdm_status`) |
| `method` | `<package>.<Service>/<Method>` |
| `access` | `read` or `write` |
| `argv` | the words of the call after the program: `--cli-style hk` (the default) `["<service>", "<method>"]` in kebab case, `call` `["call", "<package>.<Service>/<Method>"]` |
| `description` | the method's comment, as `src/comments.zig` gives it |
| `inputSchema`, `outputSchema` | the JSON Schema of the request and the reply (`src/schema.zig`, below) |
| `annotations` | read: `readOnlyHint: true`. Write: `readOnlyHint: false`, `destructiveHint: true`, and `idempotentHint`, true only when protobuf's `idempotency_level` is `IDEMPOTENT` or `NO_SIDE_EFFECTS` |

Idempotent says a second call does nothing more, not that the first destroys nothing: it is `idempotentHint` and never makes
`destructiveHint` false. A method that is `ACCESS_WRITE` and says nothing more gets the hints MCP gives a tool that may destroy, and the
server serves write tools only when it is started with writes allowed. The tools are sorted by name; nothing in the catalog depends on the
machine or the run.

`--instructions FILE` puts the text of FILE in the catalog as `instructions`, the key after `server` and before `tools`: what an MCP server
tells a client when a session opens (`InitializeResult.instructions`). The file is 1 to 4096 bytes of UTF-8, read as it is (a final newline
stays); an empty file, one over 4096 bytes and one that is not UTF-8 are refused, exit 1, nothing written, one line each:

    protodoc: FILE: the instructions are empty
    protodoc: FILE: the instructions are N bytes; an MCP server's are at most 4096
    protodoc: FILE: the instructions are not UTF-8

A server with no instructions leaves the flag out, and its catalog has no `instructions` key. A file that cannot be read is exit 2.

`--flags-file FILE` holds more flags of `catalog`, one `--name=value` to a line (white space round a line is trimmed, blank lines skipped).
They are read as if written after the other arguments, so a flag in both is given twice and a flag of another verb is refused as usual. A line
that is not `--name=value` is exit 2, `protodoc: FILE:N: a line of a flags file is --name=value`; a line that is `--flags-file` is exit 2,
`protodoc: FILE:N: a flags file does not name another flags file`. It lets a build action pass a long flag list as one file.

Each method of the services listed is a tool (`ACCESS_READ`, `ACCESS_WRITE`), left out (`ACCESS_HIDDEN`), or excluded with
`--exclude <Service>/<Method>` (the keys of docs.toml's `[api.excluded]`; the service's own name, without its package). Refused, exit 1,
one line each, `protodoc: <element>: <why>`, sorted, and nothing written:

- a method with no access class, `ACCESS_UNSPECIFIED`, or a value of the option that the enum does not define;
- a stream, a method whose request or reply reaches a field marked secret (`--secret-option`, the number of the bool extension of
  `FieldOptions` that marks one; hostkeeper's `(hostkeeper.secret)` is 50000) and one whose request or reply is not a JSON object (a
  `google.protobuf.Timestamp`, a wrapper): each is `ACCESS_HIDDEN` or excluded, and the line names the reason (`secret_field`,
  `not_an_object`). A call held open and a method that acts on every host at once with no hook are classified `ACCESS_HIDDEN` by the
  repository that declares them: no descriptor says so;
- a method with no comment, a comment over 4,096 characters (Unicode code points) or not UTF-8, and a comment that names a secret field (its
  name or JSON name as a whole word, case ignored), holds a private key, or an address: a URL (`://`), an IPv4 address, `localhost`;
- a class the comment disagrees with: `ACCESS_READ` whose comment does not say `Changes nothing` (white space between the words read as
  one space), `ACCESS_WRITE` whose comment does. The check reports; a person decides whether the class or the comment is wrong;
- a tool name over 100 characters or holding a character other than `A-Z`, `a-z`, `0-9`, `_` and `-`, and two methods of one tool name;
- an `--exclude` that is no method of the services listed (the list only shrinks);
- an `idempotency_level` that protobuf does not define.

A request or reply whose schema cannot be written (two fields of one JSON name, say) is exit 1 with the error's name. `--server` is 1 to 64
of `a-z`, `0-9` and `-`, with no `-` at either end or twice, as docs.toml's names; `--secret-option` is a field number, 1 to 536,870,911;
`--cli-style none` is refused, as a tool needs a command line.

### JSON Schema of a message

`schema.messageSchema(alloc, pool, message, direction, options)` gives one JSON Schema document (a `std.json.Value`) for a message: what
a request (`.input`) must hold, or what a reply (`.output`) may hold, written as protobuf's canonical proto3 JSON. The dialect is
`https://json-schema.org/draft/2020-12/schema`. `schema.methodSchemas` gives the two documents of a method, or why it has none;
`schema.toJson` writes a document with two spaces to a level.

A document is `$schema`, the keys of the message's own schema, then `$defs`: every other message a `$ref` reaches, sorted by full name, each
written once. A message is `{"$ref": "#/$defs/<full name>"}`, or `{"$ref": "#"}` for the message the document is about, so a recursive
message ends the walk instead of repeating it. A message's own schema is `"type": "object"`, its `properties` (each field under its
`json_name`, or the lowerCamelCase protobuf computes from the field name when the descriptor has none, in declaration order), the `not` of
its oneofs, and, for a request only, `"additionalProperties": false`. A reply's schema never closes an object, so a field a newer server
adds still matches.

| proto | JSON Schema |
|---|---|
| `double`, `float` | `{"anyOf": [{"type": "number"}, {"enum": ["NaN", "Infinity", "-Infinity"]}]}` |
| `int32`, `sint32`, `sfixed32` | `{"type": "integer", "minimum": -2147483648, "maximum": 2147483647}` |
| `uint32`, `fixed32` | `{"type": "integer", "minimum": 0, "maximum": 4294967295}` |
| `int64`, `sint64`, `sfixed64` | `{"type": "string", "pattern": "^-?[0-9]{1,19}$"}`: a 64-bit integer is a string of digits |
| `uint64`, `fixed64` | `{"type": "string", "pattern": "^[0-9]{1,20}$"}` |
| `bool` | `{"type": "boolean"}` |
| `string` | `{"type": "string"}` |
| `bytes` | `{"type": "string", "contentEncoding": "base64", "pattern": "^[A-Za-z0-9+/_-]*={0,2}$"}` (standard or URL-safe, padded or not) |
| an enum | `{"type": "string", "enum": [...]}`: its value names in order, without a name ending in `_UNSPECIFIED` |
| `google.protobuf.NullValue` | `{"type": "null"}` |
| a message | `{"$ref": "#/$defs/<full name>"}`, or `{"$ref": "#"}` for the document's own message |
| `repeated T` | `{"type": "array", "items": <T>}` |
| `map<K, V>` | `{"type": "object", "propertyNames": <K>, "additionalProperties": <V>}`; a string key has no `propertyNames` |
| map key `bool` | `{"enum": ["true", "false"]}` |
| map key `int32`, `sint32`, `sfixed32` | `{"pattern": "^-?[0-9]{1,10}$"}` |
| map key `uint32`, `fixed32` | `{"pattern": "^[0-9]{1,10}$"}` |
| map key `int64`, `sint64`, `sfixed64` | `{"pattern": "^-?[0-9]{1,19}$"}` |
| map key `uint64`, `fixed64` | `{"pattern": "^[0-9]{1,20}$"}` |
| `oneof` | each member an optional property, and one `"not": {"anyOf": [{"required": [a, b]}, ...]}` over every pair of members of each oneof; a proto3 `optional` field adds no pair |
| `google.protobuf.Timestamp` | `{"type": "string", "format": "date-time", "pattern": ...}`: RFC 3339 with `Z` or an offset and 0 to 9 fraction digits |
| `google.protobuf.Duration` | `{"type": "string", "pattern": "^-?[0-9]{1,12}(\\.[0-9]{1,9})?s$"}` |
| the wrappers (`DoubleValue`, `FloatValue`, `Int64Value`, `UInt64Value`, `Int32Value`, `UInt32Value`, `BoolValue`, `StringValue`, `BytesValue`) | the row of the scalar each wraps |
| `google.protobuf.FieldMask` | `{"type": "string"}` |
| `google.protobuf.Struct` | `{"type": "object"}` |
| `google.protobuf.Value` | `{}` |
| `google.protobuf.ListValue` | `{"type": "array"}` |
| `google.protobuf.Any` | `{"type": "object", "properties": {"@type": {"type": "string"}}, "required": ["@type"]}` |
| `google.protobuf.Empty` | an ordinary message: an object with no properties |
| a field with the secret option | left out: no property, no pair, its type not reached |

Timestamp, Duration, the wrappers, FieldMask, Struct, Value, ListValue and Any are written in place, never in `$defs`; Empty is an
ordinary message and is. A map's entry message is never in `$defs`. A map, `Struct` and `Any` are never
closed: their property names are data.

The secret option is a bool extension of `FieldOptions` whose number the caller gives (`options.secret_option`; hostkeeper's
`(hostkeeper.secret)` is 50000). A field set to true is left out of every schema, and `methodSchemas` excludes a method whose input or
output reaches one with the reason `secret_field` and the field's full name: a tool must neither take a secret as an argument nor hand one to
a model. A method whose input or output is a well-known type whose JSON is not an object (`Timestamp`, a wrapper, `Value`) is excluded with
`not_an_object`. Refused with an error, never guessed at: a field type number protobuf does not define, a map entry without its key or value
field or with a key type a map cannot have, two fields of a message with one JSON name, and a json_name, oneof_index, map_entry or secret
option of the wrong wire type.

The tests build one fixture set in code (`src/fixture_test.zig`, whose header holds the `.proto` it stands for): a message `Rows` with one
field for each row above, recursive messages, two oneofs and a proto3 `optional`, and a service of methods with and without secrets. The
schemas of `Rows`, `Tree` and `Choice` are compared with golden files written by hand (`src/testdata/schema`), and every schema of the
fixture is validated against the pinned meta-schema of `https://json-schema.org/draft/2020-12/schema` (`src/testdata/metaschema`, the eight
documents as that address serves them, each held to its sha256 by a test; `LICENSE-json-schema-spec` beside them is their licence) by the
validator of `src/validator_test.zig`. That validator is part of the tests, not of the library: it implements the keywords the meta-schema
and these schemas use, and refuses any other keyword, so a schema it cannot judge never passes.

## protomcp

    buck2 build //tools/docs/protomcp:protomcp_cli

    protomcp serve [--catalog FILE] --call EXE [--call-arg ARG]... [--allow-writes] [--timeout-secs N] [--max-output-bytes N]
                   [--max-concurrent N]

An MCP server over stdio (the client starts it as a subprocess): it reads the catalog FILE that `protodoc catalog` wrote (above; with no `--catalog`, the file beside the executable, below), checks it
whole, and then answers each line of its stdin with at most one line on its stdout until stdin ends. Nothing but MCP messages is written to
stdout; what it logs goes to stderr: one line at the start (the server's name, how many tools it lists, whether write tools are served) and
one line for each line it passes over (an empty line, a response, a notification it does not take, a line too long to read).

`--allow-writes` lists and calls the catalog's write tools (`"access": "write"`); without it they are neither listed nor called. `--call`
is the repository's command line a call runs (below), `--call-arg` a word put before the tool's own `argv` (repeatable, in order),
`--timeout-secs` how long a call may take (1 to 3600, default 30), `--max-output-bytes` the most a call may print on stdout (1 to 49152,
default 49152, under the 50,000 characters past which Claude Code saves a tool's output to a file), and `--max-concurrent` how many calls
may run at once (1 to 64, default 8). A flag is `--name value` or `--name=value`; every flag but `--call-arg` is given at most once; no
value is empty. No setting is read from the environment: every setting is a flag. Two variables of protomcp's environment are read, neither
a setting: HOME, which a call's command gets, and PATH, where a `--call` without a `/` is looked up (with no PATH, only a `--call` with a
`/` is found). Exit status: 0 when stdin ends (after
the calls already read are answered); 1 when the catalog is refused; 2 on bad usage (a `--call` left out, or neither `--catalog` nor the path of the executable), a catalog that cannot be read, a `--call` that is no
executable file (`protomcp: --call hk: no executable file of that name in PATH`), or stdin or stdout failing. Each refusal is one line on
stderr.

**The catalog beside the executable.** Without `--catalog`, protomcp reads `<its own path>.catalog.json`: the path the system gives for the running executable (`std.fs.selfExePathAlloc`, with symbolic links resolved; not an environment variable) with `.catalog.json` appended exactly, so `site-mcp` reads `site-mcp.catalog.json` in its own directory, and a symbolic link to the executable finds the catalog beside the file it points to, not beside the link. That is how the `:<name>_mcp` target of `docs_site` ships a server: the executable and its catalog are two files side by side, and nothing is appended to the executable (appended bytes could break the ad-hoc signature of a macOS binary). `--catalog` wins when it is given. When the system does not give the path of the executable either, `serve` is refused, exit 2, `protomcp: --catalog is required: the path of this executable is not known`. A default catalog that cannot be read is refused as any other, exit 2, naming the path tried (`protomcp: cannot read the catalog <path>.catalog.json (FileNotFound)`); a refused one, exit 1, `protomcp: <path>.catalog.json: <why>`. `//tools/docs/protomcp:protomcp_macos_arm64` is the same program for `aarch64-macos`, cross-compiled on linux.

**How a call runs** (`src/exec.zig`, `src/calls.zig`). The server never holds a credential: each call whose arguments fit starts the
repository's own command line, which reads its credentials as it does in a terminal.

1. The command line is `EXE ARG... <argv> --request -`, where EXE is `--call`, each ARG a `--call-arg`, and `<argv>` the tool's `argv` from
   the catalog (`releases converge` for hostkeeper's command line); for a tool whose `argv` is the `call` form (`call
   <package>.<Service>/<Method>`, `--cli-style call`, the job scheduler's `js`), `--json` follows.
2. Its environment is `HOME` alone (protomcp's own HOME; an empty environment when protomcp has none): no PATH, no token, no other
   variable of protomcp's. The arguments are written to its stdin as one JSON object and a newline, and stdin is closed. Its stderr is
   protomcp's (the client's log); its stdout is read. It runs in a process group of its own.
3. Over `--max-output-bytes` on stdout it is killed at once (SIGKILL) and the answer is `isError: true`, with none of its output: a reply
   never holds cut JSON. Past `--timeout-secs` it gets SIGTERM, and SIGKILL 2 seconds later if it is still running. After it ends, the
   rest of its process group gets SIGKILL.
4. Exit 0 with one JSON object on stdout is a success: `content` holds that object as printed (the white space around it taken off) and
   `structuredContent` the object; `isError: false`. Anything else is `isError: true` with a fixed text, never the command's output:

| how it ended | the text |
|---|---|
| exit 0, and stdout is not one JSON object | `protomcp: the command exited 0 and did not print one JSON object` |
| exit 1 | `protomcp: the call failed (exit status 1): the server could not be reached, failed, or answered with an error the command gives no status of its own` |
| exit 2 | `protomcp: the request was refused (exit status 2): the command or the server found the request wrong; check the arguments against the tool's input schema` |
| exit 3 | `protomcp: the call was refused (exit status 3): the caller may not make it, or the server refused it` |
| exit 4 | `protomcp: the request was refused (exit status 4): the server found the request itself invalid` |
| exit 9, and the result also holds `"unconfirmed": true` | `protomcp: the call is unconfirmed (exit status 9): the request was sent and no answer was read, so it may have taken effect; read the state before calling again` |
| any other exit status N | `protomcp: the call failed (exit status N)` |
| a signal N | `protomcp: the command was ended by signal N; the call may have taken effect` |
| past `--timeout-secs` | `protomcp: the call ran past its time limit (--timeout-secs) and was stopped; it may have taken effect` |
| over `--max-output-bytes` (N) | `protomcp: the call printed more than N bytes (--max-output-bytes) and was stopped; none of its output is returned, and it may have taken effect` |
| it could not be run | `protomcp: the command could not be run (<error>)`, such as `FileNotFound` |

Exit statuses 1 to 3 are those of hostkeeper's `hkctl`; 1 to 4 and 9 those of `js`, whose 9 means the request was sent and no answer read.
At most `--max-concurrent` calls run at once; a call over the cap waits its turn in the order calls came, and is never refused; its
time limit starts when its command starts. Replies are written as calls end, so they may come in another order than their requests
(JSON-RPC matches them by `id`). `notifications/cancelled` with the `requestId` of a call stops it: a waiting call is taken off the queue,
and a running one's command gets SIGTERM, then SIGKILL 2 seconds later; no reply is written for that id. A cancel that matches no call
(already answered, or never sent) changes nothing. When stdin ends, the calls already read are answered before protomcp exits; when
reading stdin fails, they are stopped and not answered. protomcp itself ended by a signal does not stop the commands it started (each is
in a process group of its own): a client closes stdin and waits for the exit, which comes once the calls already read have ended.

**The catalog** (`src/catalog.zig`) is refused, exit 1, `protomcp: FILE: <why>`, when it is not a JSON object; when its `schema` is not the
number 1 (refused by that number before anything else is read: `schema 2: this protomcp reads schema 1 only`); when `server` is not a
non-empty string or `tools` not an array; and when a tool has no `name` of 1 to 128 of `A-Z`, `a-z`, `0-9`, `_`, `-` and `.` (MCP's
tool names), no `method`, an `access` other than `read` or `write`, no `argv` of one or more non-empty words, no `description`, or an
`inputSchema` that is not an object of `"type": "object"`; when `outputSchema` or `annotations` is there and not an object; when two
tools have one name; and when an input schema holds a keyword the argument check does not know (below). The top-level `instructions` is optional: when it is there it must be a string of 1 to 4096 bytes (the `[api.mcp]` instructions page of docs.toml), else the catalog is refused, `protomcp: FILE: instructions: not a string of 1 to 4096 bytes`. A key the reader does not name is
passed over, so a later protodoc may add one. A method that is `ACCESS_HIDDEN` is not in a catalog at all, so it is no tool here either.

**Two protocol eras, chosen for each line** (`src/server.zig`). The MCP revision 2026-07-28 (modern) has no handshake: a request whose
`params._meta` holds `io.modelcontextprotocol/protocolVersion` is served by that revision, whatever came before on the connection. The MCP
revisions 2025-11-25 and 2025-06-18 (legacy) start with `initialize`; its reply names the client's revision when it is one of the two,
else the newer, and the process then serves requests without that `_meta` key by the revision agreed (`notifications/initialized` is taken
and changes nothing; a second `initialize` negotiates again). One process serves both eras at once, as the MCP 2026-07-28 versioning page allows
a dual-era server to. Each answer, by its JSON-RPC error code or result:

| request | answer |
|---|---|
| a line that is not JSON | -32700 `Parse error`, with no `id` |
| JSON that is no request, notification or response (not an object, a batch, `jsonrpc` other than "2.0", an `id` that is neither a string nor an integer, no `method`, a `method` that is not a string) | -32600 `Invalid Request: <why>`, with the `id` when it was one; a line over 4 MiB, the same, `a line over N bytes` |
| `params` that are not an object | -32602 |
| modern: a protocol version other than 2026-07-28 | -32022 `Unsupported protocol version`, `data: {"supported": ["2026-07-28", "2025-11-25", "2025-06-18"], "requested": <it>}`: MCP's UnsupportedProtocolVersionError (the code and message of the 2026-07-28 versioning page, "Protocol Version Negotiation", and of the schema's `UNSUPPORTED_PROTOCOL_VERSION`). A legacy revision named in `_meta` gets it too: it is served after `initialize` only |
| modern: a protocol version that is not a string; no `io.modelcontextprotocol/clientCapabilities`, or one that is not an object | -32602 (the base protocol page, `_meta`: a request missing a required field is Invalid params) |
| modern `server/discover` | `resultType`, `supportedVersions` (the three, newest first), `capabilities: {"tools": {}}`, `_meta: {"io.modelcontextprotocol/serverInfo": {"name": <catalog server>, "version": <buildrules' version>}}`; no `instructions` (the result documented above has none) |
| legacy `initialize` | `protocolVersion`, `capabilities: {"tools": {}}`, `serverInfo` as above, and `instructions` (the catalog's, after `serverInfo`) when the catalog has them; no `protocolVersion` string is -32602 |
| legacy `ping` (also before `initialize`) | `{}` |
| a request with neither the modern `_meta` key nor an `initialize` before it | -32602 `Invalid params: no _meta io.modelcontextprotocol/protocolVersion, and no initialize before this request` |
| `tools/list` | the tools served, in the catalog's order: `name`, `description`, `inputSchema`, and `outputSchema` and `annotations` when the catalog has them; no `nextCursor`. A request with a `cursor` is -32602 `Invalid params: unknown cursor` (this server never hands one out) |
| `tools/call` of a name the catalog does not hold | -32602 `Unknown tool: <name>`, the tools pages' example |
| `tools/call` of a write tool without `--allow-writes` | -32602 `Tool <name> changes state, and this server was started without --allow-writes` |
| `tools/call` whose `name` is not a string, or whose `arguments` are there and not an object | -32602 |
| `tools/call` whose arguments do not fit the input schema | a result: `content` of one text item, the reason (below), and `isError: true` |
| `tools/call` whose arguments fit | a result when its command ends (how a call runs, above): `content` of one text item, `structuredContent` when the call gave one, `isError`, and `unconfirmed` on exit 9 |
| any other method | -32601 `Method not found: <method>` |

A modern result starts with `"resultType": "complete"`; a legacy one has no `resultType`. The server writes no request and no notification
of its own: no `ping`, no sampling, elicitation, roots, logging or progress, no `input_required` result, and it declares only the `tools`
capability (no resources, prompts, tasks or list-changed notifications). A notification is never answered; `notifications/cancelled` stops
the call of its `requestId` (above), and one without a `requestId` that is a string or an integer changes nothing. A response from the
client is passed over: the server asked for none.

**The argument check** (`src/args.zig`) holds `arguments` to the tool's `inputSchema` with the keywords `protodoc catalog` writes for a
request: `type`, `properties`, `additionalProperties`, `required`, `enum`, `minimum`, `maximum`, `items`, `propertyNames`, `anyOf`, `not`,
`$ref` (to `#` or `#/$defs/<name>`) and `$defs`, as the dialect https://json-schema.org/draft/2020-12/schema reads them. `$schema`, `description`, `title`, `format`,
`contentEncoding` and `pattern` are passed over: the first four are annotations, and what a `pattern` or a `contentEncoding` describes (a
64-bit integer as a string, base64, a timestamp) is parsed by the command line the call runs. Any other keyword refuses the catalog at start.
The first failure is reported, one line naming the argument by its path (`filter.hostGroup`, `hosts[2]`, `labels["a"]`, `labels key "a"`):

    argument hostGroup: expected string, got number
    argument bogus: not a field of the request
    argument @type: required
    argument state: expected one of "CONVERGED", "BLOCKED", got "GONE"
    argument n: 2147483648 is above the maximum 2147483647
    argument d: expected number or one of "NaN", "Infinity", "-Infinity", got "x"
    arguments: a and b may not both be set

A quoted value is cut at 64 bytes, at a character, and ends in `...`.

**Tests.** The three session files of `src/testdata/sessions` (one per MCP revision: `legacy_june.session`, `legacy_november.session`,
`modern.session`) are written by hand from the examples of the specification: each client line is the example's, on one line, and each
reply the example's with what this server does not have taken out, named in the comment above it with the page it comes from.
`src/session_test.zig` writes the client lines to the stdio loop and holds what it writes to the reply lines byte for byte. The pages:

- https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle and https://modelcontextprotocol.io/specification/2025-06-18/server/tools
- https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle, https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/ping and https://modelcontextprotocol.io/specification/2025-11-25/server/tools
- https://modelcontextprotocol.io/specification/2026-07-28/server/discover, https://modelcontextprotocol.io/specification/2026-07-28/server/tools and https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning (with the MCP schema's examples of that revision for the `_meta` of each request)

The catalogs of the tests (`src/testdata/weather.catalog.json`, the examples' `get_weather` and a write tool; `src/testdata/hostkeeper.catalog.json`,
`releases_converge` and `releases_set_desired`; `src/testdata/jobs.catalog.json`, one tool in the `call` form) are written by hand. The
command the tests' calls run is `:fake_child` (`src/fake_child.zig`, not shipped): its first word says what it does (print what it was
given, exit with a status, print without end, never end, close its stdout and never end, ignore SIGTERM, leave a process behind), and it reports its progress on a pipe the
test reads. No test waits on time: a run that reaches its time limit reads a test clock, moved past the deadline once the command has said
it started. `:protomcp_driver` runs the built program with a session on its stdin, fake_child in its PATH and a
token variable in its environment that must reach no command and no output.

## skillbundle

    buck2 build //tools/docs/skillbundle:skillbundle
    skillbundle assemble --docs FILE --out DIR --report FILE [--page FILE...] [--example-root DIR...] [--cli FILE] [--api DIR]
    skillbundle validate DIR --tarball FILE --tarball-again FILE --report FILE

Two verbs: `assemble` writes a skill's bundle and its tarball, and `validate` holds a bundle to the rules. Both write docblocks' report
and exit 0, 1 or 2 the same way; a usage error of either prints the usage of both.

### assemble

The skill of a repository is written by hand as a normal page, the `text` of `[skill]` in `docs.toml`; its blocks run and its links
resolve in the repository like any page's. `assemble` makes from it the bundle an agent installs, an output only (`src/assemble.zig`):

- `--out DIR/<name>/SKILL.md`: front matter of `name`, `description` (the skill's `use_when`), `license`, `compatibility` (when set) and
  `metadata.source` (the repository's `repo`, when set), each plain YAML, or double-quoted (escapes `\"`, `\\`, `\n` and `\t`, the ones
  `validate` reads) when plain would read back otherwise; then the text page with each link to a page or an example file rewritten to its
  place in the bundle (`../../examples/x/tierstore.toml` becomes `examples/tierstore.toml`, `../../docs/configure.md` becomes
  `references/configure.md`, an anchor kept) and each link to the text page itself made its anchor (or `#`); then `## Reference`, a bullet for
  each file directly in `references/` and for `references/api/index.md`: the page's H1, linked, and the first sentence of its first paragraph,
  each link in it written as its text.
- `examples/<basename>`: each example file the text links, its mode kept (0755 when anyone may run it, else 0644).
- `references/<basename>`: each page (`--page`) the text links or `include` names; `references/cli.md`, the command reference (`--cli`),
  when `include` has `cli`; `references/api/<path>`, each API page (`--api`, protodoc's `pages` output), and `references/api/index.md`, a
  list of them, when `include` has `api`.
- `--out DIR/<name>.tar.gz`: the tree in one gzip'd ustar archive (`src/tar.zig`): entries in path order, owner and group 0 with no names, mode
  0755 or 0644, time 0, and a gzip header with no time or name, so equal inputs give equal bytes. The pinned Zig has no deflate compressor yet, so
  the gzip member holds stored blocks.

`--page` names the pages a link may reach, `--example-root` the `[examples] roots` (both ways, as `links`); `--cli` is given exactly when
the skill includes `cli`, `--api` exactly when it includes `api`. A docs.toml that does not pass its schema or has no `[skill]`, a flag that
disagrees with it, and a file given or an example file linked that is there and cannot be read are exit 2. Each refusal is a row
of the report (as docblocks writes it), and any refusal means no bundle, exit 1:

| code | the skill |
|---|---|
| `skill-link-outside` | links an absolute path, a path above the repository, or a file under neither a `[pages]` root nor an example root |
| `link-dead` | links a path under an example root that is not a file there (a directory too), or a Markdown path or a path under a `[pages]` root that is no page given |
| `skill-invalid` | would be a tree this tool cannot write or `validate` would refuse for it: two sources at one path in `references/`, a front matter value with a control character other than a tab and a newline (no escape writes it), a body of more lines than `validate` takes (400), a path too long for the tarball |
| `skill-include-bad` | includes `cli` with no `[api] cli`, `api` with no `[api] protos`, or something that is neither those nor a page given |
| `skill-example-twice` | links two example files of one basename |

What else `validate` refuses (a name or description it does not take, the description written in a page, a link the bundle cannot
hold) comes from the text page, not from assembling it, and is `validate`'s to report on what `assemble` wrote. The tests run
`validate` on every bundle they assemble, built twice, and it takes each with no refusal.

### validate

Holds a skill bundle to the Agent Skills specification and to the rules of the design: DIR is the bundle directory (`.../<name>`, holding
`SKILL.md`, `references/` and `examples/`), `--tarball` its tarball, and `--tarball-again` the tarball a second build of the same inputs
wrote, so that two builds giving equal bytes is checked on what the build made. The report is docblocks' (one line of JSON, sorted by file,
line, code and message); its files are named from the bundle's name (`pdf/SKILL.md`, `pdf/references/forms.md`) and the tarball by the
last part of its path. Exit status: 0 with no refusal, 1 with one, 2 on bad usage, an input that cannot be read (a directory that cannot be
listed or holds a symbolic link, a file that cannot be read) or a report that cannot be written. Every setting is a flag; no environment
variable is read.

`src/frontmatter.zig` reads the front matter: the YAML between a first line `---` and the next, as far as a skill needs it. The keys are
the specification's (`name`, `description`, `license`, `compatibility`, `allowed-tools`, `metadata`); a value is plain, `"double-quoted"`
or `'single-quoted'`, and `metadata` is one map of `key: value` lines two spaces in. A plain value a YAML reader would read as something
other than that text (one holding `: ` or ` #`, ending in `:`, starting with an indicator, or reading as a null, a boolean or a number,
such as `y`, `no`, `1.5` or `1:20`; a version such as `1.0.0` is text) is refused, so the validator and a YAML reader never see two different values. Lengths are counted in characters (code
points), not bytes.

`src/links.zig` finds the links of the body (lines ending `\n` or `\r\n`): inline links and images and link reference definitions, none inside fenced code or a code
span. A destination that is empty, an anchor, or has a scheme (`https:`, `mailto:`) is left alone. Any other is a path in the bundle,
percent-decoded, its `#` fragment and `?` query dropped, and it may only be `references/<file>`, `examples/<file>`, or
`references/<directory>/index.md`, the index of the API pages; the specification keeps references one level deep.

`src/tarball.zig` inflates the tarball (the gzip trailer compared with the bytes it gave) and reads it as ustar with every bound checked:
the checksum of each header, the magic, octal fields, a size past the end, the two zero blocks and nothing but zeros after them. It takes
files and directories only.

| code | refused |
|---|---|
| `body-long` | a body (the text after the front matter) of more than 400 lines |
| `compatibility-bad` | a `compatibility` that is empty or has more than 500 characters |
| `description-bad` | a `description` that is absent, empty or has more than 1,024 characters |
| `front-matter-bad` | a SKILL.md that does not start with its front matter, one never closed, a line not `key: value`, a key the specification does not have or one given twice, a `metadata` that is not a map of lines two spaces in, a value YAML would read as something else, a quote never closed or with text after it, an escape other than `\"`, `\\`, `\n` and `\t`, a control character, text that is not UTF-8 |
| `link-dead` | a link to `references/<file>`, `examples/<file>` or `references/<directory>/index.md` that is not a file of the bundle |
| `link-outside` | a link to any other path: one level further down, outside the bundle (`..`), absolute, not under `references/` or `examples/`, or with a `%` not followed by two hex digits |
| `name-bad` | a `name` that is absent, empty, longer than 64 characters, holds a character other than `a-z`, `0-9` and `-`, starts or ends with `-`, or holds `--` |
| `name-dir-mismatch` | a valid `name` that is not the name of the bundle's directory |
| `skill-md-missing` | a bundle without `SKILL.md` |
| `tarball-nondeterministic` | a second build's tarball whose bytes differ from the first's, and in the tarball each entry with a time, owner or group other than 0, a user or group name, a mode other than 0644 or 0755 (0755 for a directory), or a name not after the one before it in byte order |
| `tarball-tree` | a tarball that does not unpack to the directory byte for byte: not gzip, a broken stream or trailer, not ustar, an entry not below `<name>/`, of another type or there twice, a file whose bytes differ from the directory's, a file or directory the directory lacks, a file of the directory it lacks |
| `use-when-copy` | the body of SKILL.md, or any other `.md` file of the bundle, holding the `description` whole (white space compared as one space): the front matter is its one home |

Each code has its cases in `skillbundle/testdata/validate/refused/<code>/<case>/`: a bundle directory with one defect and `expect.json`,
the report it gives, written by hand; a test fails when a code has no directory or no case, or a directory is no code. The tests write each
case's two tarballs from the bundle directory as the assembler is to write them (`src/kit_test.zig`), or from `tar/<name>/` and
`again/<name>/` beside it when the case has them, with the time in `mtime` when it has one; no tarball is checked in. Among the cases are
the names `PDF-Processing`, `-pdf`, `pdf--x`, one of 65 characters and one that is not its directory's; a description absent, empty and of
1,025 characters; a compatibility of 501 characters; a body of 401 lines; a link to an absent file and one two levels down; two builds
that differ, and entries with a time; a text page holding the description. `skillbundle/testdata/validate/accepted/` holds bundles that
must give no refusal, among them the tierstore bundle of the design's worked example.

The reference validator of the specification, `skills-ref validate`, is not part of any check here: a person runs it once on the first real
bundle and records its result.

## The fixture gate

`fixture_gate` (`tools/docs/fixture_gate/`, README.md there) is not a docs tool: it is the check that holds docblocks to its fixtures, and
`//tools/docs/fixture_gate:docblocks_fixtures_gated` runs it in the pull request check. It fails when a refusal code or a run class of
docblocks has no fixture whose `expect.json`, written by hand, names it; when docblocks run on a fixture does not write its `expect.json`
byte for byte; when a language of the runner table lacks its pass, syntax error or run error fixture; and when the help of a program of
the first table of this file names a flag that holds `update`, `bless`, `accept` or `regenerate`: no docs tool writes the file it is checked against.

## In a release

Every release ships each docs tool that is a program as one static executable per release target, `buildrules-docs-<tool>-<version>-<target>`,
and a pins file, `buildrules-docs-<version>.pins.toml`, that states the sha256 and size of each (RELEASING.md, "The docs tools"). The tools a
release ships are listed in `release.bzl` (the executables `//cli:release_binaries` puts beside the command line) and in the release tool's set
(tools/release/docs.zig). A tool ships once it is a program: its row in the table above names its directory, without "(not added yet)"
(nothing there), "(no program yet)" (a library so far) or "(not in a release yet)" (a program not built for every release target yet:
docsite, whose cmark-gfm is built for one target). `//tools/docs:release_set_lists_every_docs_tool` is red when such a tool is missing
from either list, or from the directory of any release target, and when either holds a tool that is not one. tests/docs_consumer is a repository with such a pins file that builds its docs check with this commit's docblocks, the bytes its pins file states.

The browser modules of `tools/docs/browser` ship too, once each and the same for every target: `buildrules-docs-browser-<version>-<file>`
for each file of the release tool's `browser` (tools/release/docs.zig), with a table of their own in the pins file whose platform is `any`.
Their row in the table above says "(browser modules)" after its directory, since they are not a program. `release.bzl` names the target that
compiles them (`DOCS_BROWSER`), which `//cli:release_binaries` copies to `browser/`; the same test is red when that directory lacks a module of
the set, holds one empty, or holds a file the set does not name.
