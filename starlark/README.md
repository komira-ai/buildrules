# starlark

A Zig port of the Starlark interpreter Buck2 runs, built a layer at a time against starlark-rust's own tests. The first layer is the lexer.

| Package | What it is |
|---|---|
| `syntax/` | The lexer (`lexer.zig`), its tokens (`token.zig`), the token listing of upstream's goldens (`listing.zig`), the error renderer (`diagnostic.zig`) and the dialects (`dialect.zig`), as the module `starlark_syntax`. |
| `conformance/` | The vendored lexer goldens (`data/syntax`, pinned in `data/PINS.tsv`) and the golden driver (`golden.zig`), held to the ratchet `expected_goldens.txt`. |
| `cmd/` | The `starlark` program: `starlark lex --dialect D FILE`. |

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

## The lexer goldens

`conformance/data/syntax` holds the lexer goldens of starlark-rust (`starlark_syntax/src/lexer_tests/*.golden`), copied byte for byte at the
commit `data/PINS.tsv` pins. They are source data: never regenerated, never edited. A golden the lexer cannot pass yet is left out of
`expected_goldens.txt`, never changed to pass. The f-string goldens of the parser are not among them.

The golden driver splits a golden into its programs, lexes each, writes the golden again from the lexer's output (the token listing, or the
rendered error) and compares the bytes; it prints a line diff on a difference. A program of a `Tokens:` section also has to lex to the
same tokens with `\r\n` newlines, as upstream's test checks; upstream's other check, token spans in order, is a unit test over every golden
program (`golden_unit`). The report is one `PASS` or `FAIL` line per golden and `goldens N/M`;
`buck2 build //starlark/conformance:run_goldens --out -` prints it, and the PR check prints it in its log. The build fails when the ratchet does
not hold: a listed golden that fails, a passing golden that is not listed, or a listed name with no golden.

## Tests

One test program per scenario, each asserting exact bytes:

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
| `//starlark/conformance:golden_unit` | the driver: every golden passes, a golden edited by one character fails, the diff and the ratchet, the pins |
| `//starlark/cmd:cli_unit` | the `starlark lex` command |

`//starlark/syntax:all_unit` runs the lexer's tests as one program, for the coverage figure. Each package's `coverage_floor.txt` holds its
coverage.
