# starlark

A Zig port of the Starlark interpreter Buck2 runs, built a layer at a time against starlark-rust's own tests. The first two layers are the lexer and the parser.

| Package | What it is |
|---|---|
| `syntax/` | The lexer (`lexer.zig`), its tokens (`token.zig`), the token listing of upstream's goldens (`listing.zig`), the parser (`parser.zig`), its tree (`ast.zig`) and its checks (`validate.zig`), the error renderer (`diagnostic.zig`) and the dialects (`dialect.zig`), as the module `starlark_syntax`. |
| `conformance/` | Conformance data and its counters: the runner of starlark-rust's evaluation scripts (`data/eval_go`, `conformance/README.md`), held to `expected_pass.txt`; the golden driver (`golden.zig`) of its lexer, grammar, def and f-string goldens (`data/syntax`, `data/grammar`, `data/def`, `data/fstring`), held to `expected_goldens.txt`; and the runner's `--mode syntax`, which parses its corpus of real-world files (`data/parse`). All are pinned in `data/PINS.tsv`. |
| `cmd/` | The `starlark` program: `starlark lex --dialect D FILE` and `starlark parse --dialect D FILE`. |

## Conformance data

`conformance/data/eval_go/` is a byte-for-byte copy of starlark-rust's `starlark/testcases/eval/go/`: ten evaluation scripts from starlark-go
(`assign`, `bool`, `builtin`, `control`, `dict`, `float`, `function`, `misc`, `set`, `tuple`), split into 75 chunks, and the README beside them.
Nothing in it is edited or generated here. starlark-rust's own harness for them, `starlark/src/tests/go.rs`, is not copied: its lists are
`conformance/data/exclusions.tsv` and `conformance/data/tolerated.tsv`, and the file itself is pinned by its sha256.

### The pin

| upstream | commit |
|---|---|
| github.com/facebook/starlark-rust | `e275d8a166e664018e99ac8a1adaa2e7b2c51794` |
| github.com/google/starlark-go (its `LICENSE` only) | `e81fc95f7bd5bb1495fe69f27c1a99fcc77caa48` |

`conformance/data/PINS.tsv` has one row per file: the local file, its upstream repository and path, the commit, its sha256 and its size.
`//starlark/conformance:pins_unit` recomputes each sha256 and size and fails on a difference, or on a file of `data/` with no row; the runner
checks every script against its row before it runs anything.

### Licence notices

The scripts are starlark-go's, as starlark-rust carries them. starlark-rust is under the Apache License 2.0, in
`conformance/data/LICENSE-starlark-rust`; starlark-go is under a BSD 3-clause licence, whose notice is `conformance/data/LICENSE-starlark-go`.
`conformance/asserts.star` is written here, under Apache-2.0 (its SPDX header).

### Running an interpreter

An interpreter that keeps the contract of `conformance/README.md` ("The interpreter contract") is run with one target beside `:run_stub` in
`conformance/BUCK`, naming its binary (any target with `RunInfo`):

```
conformance_run(name = "run_<interp>", interp = "<target of the interpreter>", data = "data", asserts = "asserts.star", expected_pass = "expected_pass.txt")
```

and `./buck2 build //starlark/conformance:run_<interp> --out -` prints its report. The target fails when the ratchet (`expected_pass.txt`)
does not hold.

### Re-pinning

1. Pick the new starlark-rust commit, and copy the ten scripts, their README, the LICENSE, the lexer goldens
   (`starlark_syntax/src/lexer_tests/*.golden`, to `data/syntax/`), the grammar goldens (`starlark_syntax/src/syntax/grammar_tests/*.golden`, to
   `data/grammar/`), the def goldens (`starlark_syntax/src/syntax/def_tests/*.golden`, to `data/def/`), the f-string goldens
   (`starlark/src/tests/fstring/golden/*.err.golden.md`, to `data/fstring/`) and the corpus with its README
   (`starlark_syntax/testcases/parse/`, to `data/parse/`) from it, byte for byte, over the files in `conformance/data/`.
2. Replace each row of `conformance/data/PINS.tsv` with the new commit, the file's sha256 (`sha256sum`) and size in bytes, the rows of files
   pinned and not copied (`-`) included. Build `//starlark/conformance:scrub_files`: a corpus file it refuses is deleted again, pinned with `-`,
   and given a row in `conformance/excluded_syntax.tsv` (the corpus is copied byte for byte or not at all).
3. Read the new `starlark/src/tests/go.rs` and bring `exclusions.tsv` and `tolerated.tsv` to its lists, in its order, with its reasons.
4. Read the new `starlark/src/tests/fstring.rs` and bring `fstring_cases` (`conformance/golden.zig`) to its programs and dialects. Build
   `//starlark/conformance:tests`, `//starlark/conformance:run_goldens`, `//starlark/conformance:run_syntax` and the runs on the farm. A golden the lexer no longer passes
   leaves `expected_goldens.txt` in the same pull request, with the reason. A change of the chunk counts, the expected errors or the tolerated chunks moves
   the tests that hold them (`:chunks_unit`, `:expect_unit`, `:exclusions_unit`, `:stub_unit`) in the same pull request, which says which
   scripts changed.

## The dialects

Buck2 reads three dialects of Starlark. `dialect.zig` writes the three as values of one struct with starlark-rust's field names, as Buck2 sets
them in facebook/buck2 `app/buck2_interpreter/src/file_type.rs` at commit 1eceadf9783cbcce2b2e08f6a5e878e3f0cc30a1. Fields that file does not set
keep starlark-rust's `Dialect::Standard` value. `--dialect` takes the names in the first column.

| `--dialect` | Files | def | lambda | load | keyword-only args | positional-only args | types | load re-export | top-level stmt | f-strings |
|---|---|---|---|---|---|---|---|---|---|---|
| `bzl` | `.bzl`, `.bxl` | yes | yes | yes | yes | no | enable | no | yes | yes |
| `buck` | `BUCK`, `PACKAGE` | no | yes | yes | no | no | disable | no | no | yes |
| `standard` | JSON, TOML | yes | yes | yes | no | no | disable | yes | no | no |

The lexer reads no field: like starlark-rust's, it lexes every dialect alike. An f-string in a dialect without f-strings is lexed to f-string
tokens, and the parser refuses it, as upstream's does ("Your Starlark dialect must enable f-strings to use them").

## The lexer

`syntax/lexer.zig` ports starlark-rust's lexer (starlark_syntax/src/lexer.rs at the commit `data/PINS.tsv` pins). It covers:

- spans: each token's byte range in the source;
- indentation: INDENT and DEDENT tokens, a dedent to no enclosing level refused, tabs (refused where they would make indentation ambiguous),
  blank and comment-only lines, and no indentation inside brackets;
- comments, with a final `\r` dropped;
- integers in every base (`0x`, `0o`, `0b` and decimal), values past 32 bits kept as their digits, and a leading zero refused;
- floats, with or without a fraction or exponent, and a number followed by a keyword or name (`1if`);
- strings: single, double and triple quotes, raw strings, escapes (`\n`, octal, `\x`, `\u`, `\U`, a line continuation), and bytes literals;
- f-strings: their text, expressions, conversions (`!r`), `{{` and `}}`, and f-strings nested in an expression;
- keywords, the reserved words (refused), and every operator and symbol;
- errors with upstream's messages, rendered as starlark-rust renders a diagnostic (annotate-snippets' plain renderer): the file, line and column,
  the source lines and carets under the span.

## The goldens

`conformance/data` holds four kinds of starlark-rust golden, copied byte for byte at the commit `data/PINS.tsv` pins: the lexer's (`syntax/`,
from `starlark_syntax/src/lexer_tests`), the grammar's (`grammar/`, from `starlark_syntax/src/syntax/grammar_tests`), the parameters'
(`def/`, from `starlark_syntax/src/syntax/def_tests`) and the f-strings' (`fstring/`, from `starlark/src/tests/fstring/golden`). They are
source data: never regenerated, never edited. A golden the code cannot pass yet is left out of `expected_goldens.txt`, never changed to pass;
a golden that is not the parser's to pass (`fstring/undeclared_variable`, a resolver error) is listed in `conformance/excluded_syntax.tsv`
and not run.

The golden driver tells the kinds apart by their directory. A lexer golden is split into its programs; each is lexed, and the golden written
again from the lexer's output (the token listing, or the rendered error). A grammar golden's programs are parsed in the dialect of their
upstream test (all options on, but the one a gate test turns off) and each error rendered for a file named as the golden; a def golden's one
program the same, for `test.star`; an f-string golden holds only the error, so its program and dialect are in `golden.zig`
(`fstring_cases`, from upstream's `fstring.rs`), rendered for `assert.bzl`. The driver compares the bytes, and prints a line diff on a
difference. A program of a `Tokens:` section also has to lex to the
same tokens with `\r\n` newlines, as upstream's test checks; upstream's other check, token spans in order, is a unit test over every golden
program (`golden_unit`). The report is one `PASS` or `FAIL` line per golden and `goldens N/M`;
`buck2 build //starlark/conformance:run_goldens --out -` prints it, and the PR check prints it in its log. The build fails when the ratchet does
not hold: a listed golden that fails, a passing golden that is not listed, or a listed name with no golden.

## The parser

`syntax/parser.zig` ports starlark-rust's recursive-descent parser (`starlark_syntax/src/syntax/parser_rd.rs`, with the checks of
`grammar_util.rs`, `call.rs`, `def.rs`, `type_expr.rs` and `validate.rs`, at the commit `data/PINS.tsv` pins); `ast.zig` is its tree and
writes it as upstream's `Display` does. It reports one error, the one upstream reports: the first error that stops the parse, else the
first error noted on the way, else the first error of the module's checks.

### Grammar coverage

- statements: expressions, assignments (to a name, a field, an index, a tuple or list of them), augmented assignments, type-annotated
  assignments, `pass`, `break`, `continue`, `return`, `if` / `elif` / `else`, `for`, `def`, `load`, several small statements on a line
  joined by `;`, and a suite on the line of its header;
- `def` and `lambda` parameters: positional, with defaults, `*args`, `**kwargs`, a bare `*` (keyword-only) and `/` (positional-only), each
  with an optional type, and upstream's checks of their order and names;
- call arguments: positional, named, `*args` and `**kwargs`, with upstream's checks of their order and of a repeated name;
- `load`: a module, plain and renamed symbols, and a trailing comma;
- expressions: `or`, `and`, `not`, comparisons, `in` and `not in`, `|`, `^`, `&`, shifts, `+ -`, `* / // %` and the unary `- + ~`, each at
  upstream's binding power; a chained comparison refused; conditional expressions; lambdas; tuples (a trailing comma refused where upstream
  refuses it), lists, dicts, list and dict comprehensions with any `for` and `if` clauses; calls, fields, indexes (one or two), slices; the
  literals, `...` and f-strings (with `!r` and `!s`);
- type expressions: a path, a path indexed by types, a union, a tuple or list of types, `...`, refused by kind otherwise;
- the dialect gates: `def`, `lambda`, `load`, keyword-only and positional-only parameters, types (`disable` refuses an annotation and `...`),
  top-level `if` and `for`, f-strings.

### Deliberate differences from upstream

- The lexer runs to the end of the source, or its first error, before the parse; upstream lexes as it parses. The parser reads the same
  tokens, and an error of the lexer is reported where the parser reaches it, as upstream reports it.
- There is no binary `**` operator, as there is none upstream: `1 + 2 * 3 ** -2 // 4` is refused at the `**` (`display_unit`).
- The corpus is parsed in the `bzl` dialect, Buck2's for `.bzl` files; upstream parses it with every option on. Every copied file parses in
  both.
- Some of the corpus files are pinned and not copied: the repository's scrub check refuses a byte of each (a date, an address, a home
  path), and a vendored file is copied byte for byte or not at all. `conformance/excluded_syntax.tsv` names them and why; the corpus counter
  counts the files copied.
- Only the parser's errors are run: the evaluator's f-string golden (`undeclared_variable`) is not, and `enable_load_reexport` is read by
  no code here (it is the resolver's).
- Comments are dropped; upstream keeps their spans for its lint suppressions, which this port does not have.

### The corpus

`conformance/data/parse` holds starlark-rust's corpus of real-world Starlark (`starlark_syntax/testcases/parse`), the files its
`testcases.rs` parses. `starlark_conformance --mode syntax` gives each to an interpreter as `PROGRAM parse --dialect bzl FILE` and reports
one line per file and `parse N/M`; `buck2 build //starlark/conformance:run_syntax --out -` prints it for `//starlark/cmd:starlark`, and the PR
check prints it in its log. The build fails unless every file parses.

## Tests of the lexer and the parser

The runner's tests are in `conformance/README.md`. One test program per scenario, each asserting exact bytes:

| Target | What it holds |
|---|---|
| `//starlark/syntax:indentation_unit` | indentation, dedent and comments, with their goldens |
| `//starlark/syntax:strings_unit` | strings, raw and triple-quoted strings, escapes and bytes, with their goldens |
| `//starlark/syntax:numbers_unit` | integers, floats and `1if`, with their goldens |
| `//starlark/syntax:fstrings_unit` | f-strings, with their goldens |
| `//starlark/syntax:operators_unit` | operators, symbols, keywords and reserved words, with their goldens |
| `//starlark/syntax:dialect_unit` | the dialect values and names, and f-strings lexed in every dialect |
| `//starlark/syntax:failures_unit` | every golden program, and every token and error text, with each allocation failing and in a writer too short for it |
| `//starlark/syntax:diagnostic_unit` | the error renderer: one line, empty spans, several lines, `\r\n`, tabs and wide characters, long lines |
| `//starlark/syntax:corpus_unit` | every corpus file parses in `bzl`; each with its first `(`, `[`, `{` or `=` made a `)` fails at that byte |
| `//starlark/syntax:def_goldens_unit` | each def golden (`def f(a=1, b)`, `*` as the last parameter, ...), and the parameter lists upstream accepts |
| `//starlark/syntax:display_unit` | the tree as upstream displays it: upstream's grammar tests, the precedence of every operator, spans, escapes |
| `//starlark/syntax:fstring_goldens_unit` | each f-string golden the parser runs |
| `//starlark/syntax:gates_unit` | the dialect gates: the `lambda`, `ellipsis`, `top_level_def`, `top_level_statements` and four def goldens, and each gate's other side |
| `//starlark/syntax:grammar_goldens_unit` | each grammar golden but the gates |
| `//starlark/syntax:parse_failures_unit` | short programs that hold every construct, with each allocation failing and in a writer too short for them; every prefix of a program |
| `//starlark/syntax:types_unit` | type expressions: each form accepted, each refused form with upstream's message, annotations in each dialect |
| `//starlark/conformance:golden_unit` | the driver: every golden of each kind passes, a golden edited by one character fails, malformed goldens, the diff and the ratchet |
| `//starlark/conformance:syntax_unit` | `--mode syntax`: the report, a file that does not parse, the command line, data that is wrong, and `excluded_syntax.tsv` against the pins |
| `//starlark/cmd:cli_unit` | the `starlark lex` and `starlark parse` commands |

`//starlark/syntax:all_unit` runs the lexer's and the parser's tests as one program, for the coverage figure. Each package's `coverage_floor.txt` holds its
coverage.
