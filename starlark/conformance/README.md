# The Starlark conformance runner

`starlark_conformance` (`//starlark/conformance:runner`) runs the vendored evaluation scripts of starlark-rust (`data/eval_go/`, the starlark-go
scripts as starlark-rust runs them; `../README.md` says where they come from) against an interpreter, chunk by chunk, and reports pass or fail
for every chunk and every script. It is one static Zig program; nothing of it is Rust, Python or shell.

```
starlark_conformance --interp PROGRAM --data DIR --asserts FILE --expected-pass FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]
```

`--data` is `data/` (the scripts, `PINS.tsv`, `exclusions.tsv`, `tolerated.tsv`), `--asserts` is `asserts.star`, `--expected-pass` is
`expected_pass.txt`, and `--work` a directory the runner writes the chunks into. `--dialect` is passed to the interpreter as it is; it is `bzl`
when not given.

```
starlark_conformance --mode syntax --interp PROGRAM --data DIR [--out FILE] [--dialect standard|bzl|buck]
```

is the second mode, and `--mode ours` (below, "The second suite") the third (`--mode chunks`, the default, is the rest of this page). It checks every corpus file `PINS.tsv` pins under `parse/` against
its pin and runs `PROGRAM parse --dialect D DIR/parse/<file>.star` for each: exit 0 is a pass. It reports a line per file, `parse N/M` and the
number of corpus files pinned and not copied (`excluded_syntax.tsv`), and exits 1, writing no `--out`, unless every file passes.
`:run_syntax` runs it on `//starlark/cmd:starlark` (`../README.md`, "The corpus").

## The interpreter contract

For each chunk the runner writes the chunk's code to `WORK/<script>/<n>.star` (`n` counts from 1) and runs

```
PROGRAM run --dialect <standard|bzl|buck> --module-dir WORK/modules WORK/<script>/<n>.star
```

with an empty stdin. `WORK/modules` holds `asserts.star`, a copy of `--asserts`; a chunk loads it with `load("asserts.star", ...)`. The
interpreter evaluates the file and exits 0 when it succeeds; when evaluation fails it exits with any other status and says why on stderr.

For `asserts.star`, and for it only, the interpreter predeclares what starlark-go's test harness predeclares for its own `assert.star`:

- `catch(f)`: calls `f()`, and gives the message of the error it failed with, or `None` when it did not fail;
- `matches(pattern, s)`: whether the regular expression `pattern` matches somewhere in `s`;
- `_freeze(x)`: the built-in freeze.

For every file it evaluates, the interpreter also predeclares `fibonacci`, the list starlark-rust's harness defines (`test_functions` in
`starlark/src/assert/assert.rs`), which control.star iterates.

`asserts.star` exports `asserts` and `freeze`, and nothing else: misc.star expects `load("asserts.star", "matches")` to fail. misc.star also
loads `assert`, which `asserts.star` cannot define: `assert` is a reserved word of starlark-rust's lexer, so no Starlark file can assign it.

## Expected errors

A chunk whose code has a line holding `###` must fail: the interpreter exits with a status other than 0, and some line of its stderr matches
the pattern written after the `###`, as `"text"` (only the escapes `\\` and `\"`) or `` `text` ``. A chunk without one must exit 0. A chunk with
two is an error of the data.

The pattern is matched against each line of stderr (a carriage return before the newline is not part of the line), and may match anywhere in
it, as Go's `regexp.MatchString` does. One difference from Go, which matches the whole message: `^` and `$` hold at the start and end of each
line, not only of the whole of stderr. The runner matches this subset of Go's syntax, which is all the pinned scripts use:

| pattern | matches |
|---|---|
| `x` | any other character: itself |
| `\x` | a backslash before ASCII punctuation: that character, as itself (`\.`, `\$`, `\\`, `\*`) |
| `.` | any one character (a UTF-8 sequence, or one byte that starts none) |
| `.*` | any run of characters, the empty one included |
| `^` | first in a branch: the branch's match starts at the start of the line |
| `$` | last in a branch: the branch's match ends at the end of the line |
| `a\|b` | branches: the pattern matches where any one of them does (set.star's `set \| list` is `set ` or ` list`, as in Go) |

Any other pattern (`*` after anything but `.`, `+`, `?`, `(`, `)`, `[`, `]`, `{`, `}`, a `^` that is not first in its branch, a `$` that is
not last in its branch, a backslash before a letter, a digit, a space or nothing) is refused with the script's line and the offset, before
anything runs. A script that needs more is a change to `regex.zig` and its tests.

## What is left out, and what may fail

`data/exclusions.tsv` holds the `ignore_bad_lines` lists of starlark-rust's `starlark/src/tests/go.rs` (pinned in `PINS.tsv`, row `-`): a line
of the script holding a listed substring is dropped before the script is split into chunks. Upstream's reason is kept with each row.

### Tolerated chunks

`data/tolerated.tsv` holds go.rs's `conformance_except` entries: the chunks starlark-rust lets fail, with the error texts it accepts there.
The entries of a script are taken in order, as upstream does: each names the first chunk, after the chunk of the entry before it, whose code
holds its substring; an entry that names no chunk is an error of the data. The runner still runs a tolerated chunk. When it fails its line
says `FAIL (tolerated)`; it does not fail its script, and it is not counted as passed.

Neither file is ever answered by editing a vendored script or an expected error: a chunk that cannot pass for a reason of the interpreter's
design is listed in `exclusions.tsv` with the reason.

## The report

One line per chunk, one per script, and the totals:

```
assign.star chunk 1 (line 1) FAIL: exited 1, want 0: not implemented
...
assign.star 0/42 FAIL
...
scripts 0/10 chunks 0/75
```

A chunk line ends in `PASS`, or in `FAIL` and why: `exited 0, want an error matching "<pattern>"`, `exited <c>, and the error does not match
"<pattern>": <message>`, `exited <c>, want 0: <message>` or `killed by a signal: <message>`; the message is the first line of stderr that is
not blank, cut at 200 bytes. A script passes when every chunk that is not tolerated passes.

## The ratchet

`expected_pass.txt` lists the scripts that pass, one name per line. The run fails (exit 1, on stderr) when a listed script fails, and when a
script passes that is not listed: the change that makes a script pass adds its line. Otherwise it exits 0 and writes the report to `--out`.
An error of the command line, the data, a file or the interpreter's start is exit 2. So is an interpreter that writes more than 16 MiB on
stdout or stderr for one chunk. The runner sets no time limit on a chunk: an interpreter that never ends one holds the run until the build
action's own limit stops it.

## Running it

`conformance_run` (`defs.bzl`) runs the runner as a build action on the farm, with the report as its output. `:run_stub` runs it on the stub
interpreter, which fails every chunk, held to its own empty list `stub_expected_pass.txt`; the PR check builds it, and

```
./buck2 build //starlark/conformance:run_stub --out -
```

prints the report, which ends in `scripts 0/10 chunks 0/75`. `:run_starlark` runs it on the `starlark` program (`//starlark/cmd:starlark`, its
`run` command), held to `expected_pass.txt`; the PR check builds it and prints its report the same way.

## The second suite

```
starlark_conformance --mode ours --interp PROGRAM --tests DIR --asserts FILE --work DIR [--out FILE] [--dialect standard|bzl|buck]
```

runs the scripts of `../tests/ours` (`../tests/README.md`): Starlark written here, each following one `#[test]` function of starlark-rust's
Rust tests. `DIR/PORTED.tsv` has a row per upstream test: its file, its function, the script that follows it (`-`: not ported) and why it is
not ported (`-` for a ported test). A test listed twice, a script named twice, a reason and a script both `-` or neither, or a script that is
not a file name ending in `.star` is refused (exit 2), as is a table with no ported test. Each script must start with the three lines
`# Catches: <defect>`, `# SPDX-License-Identifier: Apache-2.0` and `# Follows starlark-rust <file>, <function>.`, the row's file and
function. It is split as a vendored script is ("Expected errors"), with no lines dropped and no chunk tolerated. A chunk whose first line is
`# module NAME` is not run: it is written to `WORK/ours/<stem>/modules/NAME` (a name with no `/`, written once, with no expected error),
beside a copy of `--asserts` as `asserts.star`, for the other chunks to load. Every other chunk is written to `WORK/ours/<stem>/<n>.star`,
`n` its number in the script (a module chunk keeps its own, so a gap), and run as

```
PROGRAM run --dialect <standard|bzl|buck> --module-dir WORK/ours/<stem>/modules WORK/ours/<stem>/<n>.star
```

judged as a chunk of a vendored script. The report is a line per chunk run and per script, `<file> ported P of T` per upstream file (in the
order of the table), `ours N/M` (scripts that pass, of those ported) and `not ported K (PORTED.tsv)`. Every ported script must pass: else
the run exits 1, naming each failed script on stderr, and writes no `--out`. `:run_ours` runs it on `//starlark/cmd:starlark`; the PR check
builds it and prints its report.

## Tests

One test target per part; `:tests` is all of them, and `:all_unit` the one program of them the coverage (`:coverage_floor`) is measured on,
with `:golden_unit`, the test of the package's second counter, the golden driver of the goldens (`../README.md`, "The goldens"). The
fixture interpreters are `:stub_interp` (says `not implemented`, exits 1) and `:fake_interp` (ends each chunk as its table, keyed by chunk id,
says).

| target | what it holds |
|---|---|
| `:asserts_unit` | `asserts.star` exports exactly `asserts` and `freeze`, and `asserts` has exactly the functions the scripts call |
| `:chunks_unit` | where chunks start and end; the pinned scripts split into 75 |
| `:errors_unit` | the command line, unreadable and unwritable files, an interpreter that cannot start, cut messages, memory that runs out |
| `:exclusions_unit` | dropped lines, rows naming no script, the order of tolerated entries, the pinned data's tolerated chunks |
| `:expect_unit` | the quote forms, the pattern subset and its refusals, the pinned scripts' 34 expected errors |
| `:fake_unit` | the exact report lines for each way a chunk fails, through `:fake_interp` |
| `:ours_unit` | `--mode ours`: the report and the interpreter contract, module chunks, a failing script, each refusal of PORTED.tsv, of a header and of a module chunk, its command line, and `../tests/ours` against its table |
| `:pins_unit` | every vendored file has its pinned sha256 and size; a one-byte change is refused; an unpinned file is found |
| `:ratchet_unit` | the ratchet both ways, and a malformed `expected_pass.txt` |
| `:stub_unit` | the stub run: `scripts 0/10 chunks 0/75`, exit 0 |
| `:syntax_unit` | `--mode syntax`: the report and the interpreter contract, a file that does not parse, its command line and data errors, and `excluded_syntax.tsv` against the pins |
