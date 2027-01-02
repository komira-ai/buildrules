# starlark

A Zig port of the Starlark interpreter Buck2 runs, built a layer at a time against starlark-rust's own tests. The first three layers are the lexer, the parser and the evaluator of the core language.

| Package | What it is |
|---|---|
| `syntax/` | The lexer (`lexer.zig`), its tokens (`token.zig`), the token listing of upstream's goldens (`listing.zig`), the parser (`parser.zig`), its tree (`ast.zig`) and its checks (`validate.zig`), the error renderer (`diagnostic.zig`) and the dialects (`dialect.zig`), as the module `starlark_syntax`. |
| `conformance/` | Conformance data and its counters: the runner of starlark-rust's evaluation scripts (`data/eval_go`, `conformance/README.md`), held to `expected_pass.txt`; the golden driver (`golden.zig`) of its lexer, grammar, def and f-string goldens (`data/syntax`, `data/grammar`, `data/def`, `data/fstring`), held to `expected_goldens.txt`; and the runner's `--mode syntax`, which parses its corpus of real-world files (`data/parse`). All are pinned in `data/PINS.tsv`. |
| `eval/` | The evaluator (`interp.zig` and the files of "The evaluator"), as the module `starlark_eval`. |
| `cmd/` | The `starlark` program: `starlark lex --dialect D FILE`, `starlark parse --dialect D FILE` and `starlark run --dialect D FILE`. |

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
source data: never regenerated, never edited. A golden the code cannot pass yet is left out of `expected_goldens.txt`, never changed to pass.
The one golden that is not the parser's (`fstring/undeclared_variable`, a name not found) is the resolver's: the driver resolves an
f-string program that parses against the evaluator's universe (`eval/`).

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
- `enable_load_reexport` is read by no code of the parser: the evaluator's loader reads it (`eval/module.zig`).
- Comments are dropped; upstream keeps their spans for its lint suppressions, which this port does not have.

### The corpus

`conformance/data/parse` holds starlark-rust's corpus of real-world Starlark (`starlark_syntax/testcases/parse`), the files its
`testcases.rs` parses. `starlark_conformance --mode syntax` gives each to an interpreter as `PROGRAM parse --dialect bzl FILE` and reports
one line per file and `parse N/M`; `buck2 build //starlark/conformance:run_syntax --out -` prints it for `//starlark/cmd:starlark`, and the PR
check prints it in its log. The build fails unless every file parses.

## The evaluator

`eval/` is the module `starlark_eval`. It runs the core of the language: values, assignment, functions and calls, control flow,
comprehensions, freezing, `load` and type annotations checked at run time. `starlark run --dialect D [--module-dir DIR] [--max-steps N]
[--max-memory BYTES] FILE` evaluates a file with it. The conformance runner gives starlark-rust's evaluation scripts to that command
(`//starlark/conformance:run_starlark`). `conformance/expected_pass.txt` lists the scripts that pass.

| File | What it is |
|---|---|
| `value.zig` | The values (None, bool, int, float, string, tuple, list, dict, set, struct, record, enum, partial, function, builtin), with equality, hashing, ordering, `repr` and `str`, and freezing |
| `int.zig` | Integers of any size: an i64, else a `std.math.big.int` |
| `float.zig` | Floats written (`str`, `repr`, `%e`, `%f`, `%g`) and read (`float(x)`), as starlark-rust's `float.rs` |
| `heap.zig` | The memory budget, and the allocators that count against it |
| `resolve.zig` | Name resolution: module, function and comprehension scopes, as starlark-rust's `scope.rs` resolves them |
| `interp.zig` | Statements and expressions, the step counter and the limits |
| `call.zig` | Arguments bound to parameters: positional-only, ordinary, `*args`, keyword-only and `**kwargs` |
| `args.zig` | The arguments of a builtin bound to its parameters (by position, by name, or either), and the errors they share |
| `ops.zig` | Operators, `in`, indexes and slices, fields and methods, iteration and unpacking |
| `format.zig` | `%` and the format of f-strings and `str.format` |
| `types.zig` | Type annotations, compiled and checked at run time |
| `loader.zig` | The host's interface: the `Loader` that reads a file by its path, the dialect and injected globals of each type of file, and the module string of a `load` resolved to a path |
| `module.zig` | The session: modules, `load`, freezing at the end of a module, and errors rendered as starlark-rust renders them |
| `builtins.zig` | The universe: the constants, the types and starlark-rust's global functions |
| `extra.zig` | The library extensions of starlark-rust that Buck2 turns on beyond those above: `filter`, `map` and `namespace` |
| `methods.zig` | The methods of a value's type, found by name (`x.name`) and listed (`dir(x)`) |
| `record.zig` | `record()`, `field()`, a record type called, and the fields of a record; the naming of a record or enum type by the global it is first assigned to |
| `enums.zig` | `enum()`, an enum type called, indexed and iterated, `values()`, and the `index` and `value` of an enum value |
| `partial.zig` | `partial()`, and a partial called |
| `json.zig` | `json.encode`, `json.decode` and `json.encode_indent` |
| `str_methods.zig`, `list_methods.zig`, `dict_methods.zig`, `set_methods.zig` | The methods of strings, lists, dicts and sets, and the operators of dicts and sets |

### Values, as starlark-rust has them

- `1 == 1.0`, and equal numbers hash alike, so `1` and `1.0` are one dict key. `True` is not a number: `True != 1`, and they are two keys.
  Upstream's `Value::equals` and `get_hash` behave the same way; the spec does not say. An int compares exactly with a float, even past
  2^53.
- A NaN is equal to every NaN and greater than every other number, `+inf` included, and every NaN is one dict key (upstream's
  `StarlarkFloat::compare_impl` and `get_hash_64`); `0.0 == -0.0`.
- Floats are written as upstream's `write_compact` writes them: the shortest digits that read back the same, `1e+06` past five digits of
  exponent either way, a whole number with `.0`, `+inf`, `-inf` and `nan`.
- Dicts and sets keep insertion order. A dict literal that repeats a key fails (`duplicate key: "a"`); a comprehension overwrites.
  Functions are equal only to themselves.
- Equality compares a list or a dict with itself element by element, so a list that holds itself fails `comparison exceeded maximum
  recursion depth` (misc.star); `repr` writes it `[...]`.
- A range is unhashable; a slice of a range is a range; a float that is a whole number is `in` a range as that int.
- Strings are indexed and sliced by code point. `len` counts code points. Strings are not iterable; `.elems()` gives the characters.
- An error text is starlark-go's where a conformance script checks it, else starlark-rust's. Both are quoted in the tests.

### Freezing and limits

A module is frozen when its evaluation ends. The values another module loads from it never change. A frozen list or dict refuses every
change. So does a list or dict while a `for` loop or a comprehension iterates over it.

`Limits` has three bounds. `max_steps` counts each statement, each loop or comprehension iteration, and each call. `max_bytes` counts the
bytes each allocation from a module's arena, the session's own arena (its modules and its table of loaded ones) or a frame asks for; a free gives the bytes back. Past either one, the evaluation stops with
`evaluation stopped: the step limit (N) was exceeded` or `... the memory limit (N bytes) was exceeded`. `catch` and the other Starlark
code cannot intercept these. `max_depth` (500) bounds nested calls. The calls being run are a stack a host reads (`Eval.calls`), innermost
first: what each call called, the module whose code made it and the call expression there, or none for a call a builtin or the host made
(Buck2's `call_stack_frame` is made from it, engine/config, and Buck2's `call_stack`, engine/rule).

### Modules and load

The evaluator reads no file, no clock and no network, and starts no process. The host gives a session two things (`eval/loader.zig`):

- a `Loader`: a function from a path (a cell and a path in it) to the file's bytes, or nothing. The build engine reads its tree, `starlark
  run` a directory (`--module-dir`), the tests a table that records every path it is asked for;
- `Kinds`: for each type of file (`bzl`, `buck`, `package`), its dialect and the globals the host injects into it, as Buck2 gives a
  `.bzl` file, a `BUCK` file and a `PACKAGE` file different names. A file a `load` reads is a `.bzl` file. A file may define, or load, a
  name the host injects: its own binding shadows the injected one, silently, as starlark-rust resolves a module's names before the
  globals.

The module string of a `load` is resolved against the loading file as Buck2's `parse_import` resolves it (facebook/buck2
`app/buck2_interpreter/src/parse_import.rs`, at the commit of the dialects above):

| Module string | The file |
|---|---|
| `@cell//pkg:file.bzl`, `@cell//pkg/file.bzl` | `pkg/file.bzl` in `cell` |
| `//pkg:file.bzl`, `//pkg/file.bzl`, `@//pkg:file.bzl` | `pkg/file.bzl` in the loading file's cell |
| `:file.bzl` | `file.bzl` in the loading file's directory |
| `file.bzl`, `sub/file.bzl` | that path from the loading file's directory |

Anything else is refused with Buck2's message: `cell//pkg:file.bzl` (a `load` needs the `@`), an empty file name, a file name with a
`/`, a path with `.`, `..`, an empty component, a backslash or a leading `/`. A cell is named as it is written; the host maps it to its
files.

Then, as starlark-rust and Buck2 have it:

- each file is evaluated once per session, and frozen: every later `load` of it gets the same values, and none can change them (a
  file whose evaluation failed is not kept: a later `load` evaluates it again);
- a `load` nested deeper than the limit on nested calls (500) is refused (`load: more than 500 nested loads`), so that a long chain of
  loads cannot exhaust the machine's stack;
- a `load` of a file whose evaluation has not ended is a cycle, refused at that `load` with the files in the order of their loads:
  `load cycle: a.bzl -> b.bzl -> a.bzl`;
- a name starting with `_` cannot be loaded (``Cannot import private symbol `_x` ``); a name a module binds only by `load` is not
  exported, as the Buck2 dialects do not re-export loads (``Module symbol `x` is not exported``), but one it also assigns is; a name the
  module does not define is `load: name x not found in module m.bzl`, with the closest name it exports when one is near;
- `load` is a statement of the top level only (`` `load` must only occur at the top of a module ``); a name it binds is unbound until it
  runs; a name loaded twice, or loaded and assigned, is bound by the later statement, as upstream lets it be;
- the limits of the session count every module: a step limit set before a `load` stops the loaded module's top level too.
- the session writes down each `load` that named a module (`Session.loads`): the place of the module that holds the statement and of
  the module it names, in the order the statements ran, a module loaded before included; a `load` that fails before it has a module, or
  whose module fails to evaluate, writes none.

`starlark run --module-dir DIR FILE` puts FILE at the top of the tree of DIR: `load("x.bzl")`, `load(":x.bzl")` and `load("//:x.bzl")`
all read `DIR/x.bzl`, and there is no other cell. A path out of the tree (`load("../x.bzl")`) is refused as Buck2 refuses it. An error in a
loaded file names it by its path in the tree (`lib/x.bzl:3:1`), not by `DIR`. A `BUCK` file (`--dialect buck`) loads its `.bzl` files in
the `bzl` dialect.

### Types

In a dialect whose types are enabled (`bzl`), annotations are checked when the program runs:

- a parameter's annotation when the function is called, and against its default when the `def` runs;
- a return annotation when the function returns;
- an annotated assignment's annotation when the value is assigned.

The types are `int`, `str`, `bool`, `float`, `None`, `list[T]`, `dict[K, V]`, `tuple` (also `tuple[A, B]` and `tuple[T, ...]`),
`set[T]`, `range`, `struct`, `A | B` (so `T | None` is an optional), `typing.Any`, `typing.Never`, `typing.Iterable[T]` and
`typing.Callable` (written `typing.Callable[[A, B], R]` too; the parameters and the result are not checked). `list[(A, B)]` is a list of
the tuple type `tuple[A, B]`, and a type indexed when the program runs (`S = set[str]`) is the type the annotation would be. A host type, such as a record, an enum or a
value whose host kind names a type (`HostKind.as_type`), is a `Custom` type: a name and a test of a value. The failure names the value, its type, the annotation and the parameter, in starlark-rust's words:
``Value `1` of type `int` does not match the type annotation `str` for argument `x` ``.

None of starlark-rust's static type checks is made:

- no type inference;
- no check of a call against the function's signature before the program runs;
- no check that an annotated variable is not later assigned another type;
- no check of the attributes of a value of a known type.

A wrong type is found only when the code that has it runs.

### Records, enums, partials and JSON

- A record type or an enum type is named by the first global it is assigned to, while its module is being evaluated; until then it is
  anonymous (`record[anon]`, `enum()("x")`) and is not a valid annotation, and an anonymous record type cannot be called. Its identity, for
  annotations and `isinstance`, is the place of the `record()` or `enum()` call that made it, as upstream's `TypeInstanceId`: two types made
  by one call in a function are one type. A record is equal only to a record of the same type with equal fields.
- A record type is an annotation of its records, an enum type of its values. A field's type is checked when the record is made, its default
  included: ``Value `"x"` of type `string` does not match the type annotation `int` for argument `a` `` names the field as the argument.
- An enum value hashes as its string, but equals only itself; `enum_type(x)` takes the string, and refuses another enum's value by its repr.
- A struct's fields have no order for equality and hashing; structs are ordered by their number of fields, then by their fields sorted by
  name.
- `partial(f, *args, **kwargs)` puts its arguments before the call's; a name given by both fails.
- `json.decode` reads an integer of any size exactly, as an int (`9007199254740993` is that int, not the float 2^53); a number written with
  `.`, `e` or `E` is a float, and one past a float's range fails `number out of range`. An object's keys come out sorted, the last of a
  repeated key kept, as upstream's `serde_json` map. `json.encode` keeps a dict's insertion order and writes floats as Rust's `ryu` does;
  NaN and the infinities are written `null`.

### Deliberate differences from upstream

- `assert` is a reserved word in starlark-rust, so `conformance/asserts.star` exports only `asserts` and `freeze`.
- A name a module does not define is `load: name x not found in module m` (starlark-go's words, which misc.star checks), not
  starlark-rust's ``Module has no symbol `x` ``. A missing file and a cycle have messages of their own: neither starlark-rust nor
  Buck2's interpreter has one (the host reports the first, Buck2's dependency graph the second).
- A cell is the name written in the module string; Buck2 resolves it through the cell aliases of the loading file's cell. A host that
  has aliases gives each file one name: two names of one file are two modules here.
- An annotated assignment that fails says `for return type`, as upstream does.
- A refused `T[...]` annotation is named by the text of its expression, not by the value it evaluates to.
- `len` of a range with more than 2^63 - 1 elements is a big int, not an overflow.
- `json.encode_indent(x, *, prefix="", indent="\t")` does not exist in starlark-rust at the pin; it is written as Bazel's and starlark-go's.
- `typing` is a namespace, as `json` is: a missing attribute of either says ``Object of type `namespace` has no attribute ...``.
- Every missing attribute names the closest one there is (`did you mean`), not only a struct's.
- The case methods (`lower`, `upper`, `title`, `capitalize`) and the class predicates (`isalpha`, `isupper`, ...) use the Unicode tables `eval/str_methods.zig` holds (the case mappings of the Latin, Greek, Cyrillic, Armenian and fullwidth Latin letters, and the letter and number ranges it lists), not the full Unicode database that Rust's `char` methods use; a character outside those tables keeps its case and is neither a letter nor a number.

## Tests

The runner's tests are in `conformance/README.md`; the scripts of its second suite, which follow starlark-rust's own Rust tests, and their
table are in `tests/README.md`. One test program per scenario, each asserting exact bytes:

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
| `//starlark/syntax:fstring_goldens_unit` | each f-string golden: the parser's errors, and the resolver's for `undeclared_variable` |
| `//starlark/syntax:gates_unit` | the dialect gates: the `lambda`, `ellipsis`, `top_level_def`, `top_level_statements` and four def goldens, and each gate's other side |
| `//starlark/syntax:grammar_goldens_unit` | each grammar golden but the gates |
| `//starlark/syntax:parse_failures_unit` | short programs that hold every construct, with each allocation failing and in a writer too short for them; every prefix of a program |
| `//starlark/syntax:types_unit` | type expressions: each form accepted, each refused form with upstream's message, annotations in each dialect |
| `//starlark/conformance:golden_unit` | the driver: every golden of each kind passes, a golden edited by one character fails, malformed goldens, the diff and the ratchet |
| `//starlark/conformance:syntax_unit` | `--mode syntax`: the report, a file that does not parse, the command line, data that is wrong, and `excluded_syntax.tsv` against the pins |
| `//starlark/cmd:cli_unit` | the `starlark lex` and `starlark parse` commands |
| `//starlark/cmd:run_unit` | `starlark run`: output, a rendered error, `--module-dir` (FILE at the top of its tree, a `BUCK` file loading `.bzl` files, a cycle), its loader and the harness's `catch`, `matches` and `_freeze`, the limit flags, usage errors, out of memory, an unwritable output |
| `//starlark/eval:annotations_unit` | each type an annotation names, on parameters, `*args`, `**kwargs`, returns and assignments; the exact failure message; each refused annotation |
| `//starlark/eval:args_unit` | arguments bound by position and by name, positional-only and named-only parameters, and each binding error |
| `//starlark/eval:bigint_unit` | integers past 2^64 in programs: arithmetic, bit operations, comparison with floats, formatting |
| `//starlark/eval:builtins_unit` | each builtin of the universe, what it accepts and what it refuses |
| `//starlark/eval:call_stack_unit` | the call stack a host reads (`Eval.calls`): each call being run, innermost first, named by what was called (a partial as Buck2 names it), at the module whose code made it and the call expression there, none for a call a builtin made; none left once a call returns |
| `//starlark/eval:calls_unit` | arguments bound to each kind of parameter, `*args` and `**kwargs` spread, and each call error |
| `//starlark/eval:collections_unit` | the methods of lists, dicts and sets, the operators of dicts and sets, and each refused on a frozen value or during iteration |
| `//starlark/eval:comprehension_unit` | comprehension scoping: no leak, no clobbering, the first iterable read outside |
| `//starlark/eval:control_unit` | `if`, `for` with `break` and `continue`, `return`, and loops over each iterable |
| `//starlark/eval:defaults_unit` | a default evaluated once, when the `def` runs, and shared by every call |
| `//starlark/eval:enums_unit` | enum types and values: calls, indexes, iteration, `values()`, attributes, naming and identity, annotations and `isinstance`, hashing and `repr`, and each refusal |
| `//starlark/eval:equality_unit` | the hash and equality of `1`, `1.0` and `True`, NaN, cycles, duplicate dict-literal keys, and the equality and ordering of every kind of value |
| `//starlark/eval:extensions_unit` | `filter`, `map` and `namespace`, and the types `set[T]`, `range`, `typing.Never`, `typing.Iterable[T]`, `typing.Callable[[A], R]` and `list[(A, B)]`, in annotations and indexed when the program runs, with each refusal |
| `//starlark/eval:float_unit` | floats written by `str`, `%e`, `%f` and `%g`, and read by `float(x)`, with each refused text |
| `//starlark/eval:frozen_unit` | a loaded module's values refuse mutation; a list or dict refuses it while iterated |
| `//starlark/eval:heap_unit` | the memory budget, the counting allocator, and the countdown that refuses one allocation |
| `//starlark/eval:host_unit` | a value of a type the host defines: its type name and `repr` (what it holds nested a level deeper), true, equal only to itself, not hashable, no attribute or ordering, frozen and loaded as any other; its kind's `+` on either side of a `+` and on the right of a list's `+=`, and what freezing it freezes; a kind's annotation type (`as_type`); a value the host makes after the evaluation (`Session.host`) passed to `Session.call` |
| `//starlark/eval:host_hooks_unit` | the hooks a host kind may have: its attributes (`v.name`, `getattr`, `hasattr`, `dir`), its index, its `in`, its equality with other values, its key (hashable) and its JSON; a kind with none keeps the evaluator's refusals; `Session.call`, a function of a frozen module called by the host |
| `//starlark/eval:int_unit` | the integer module: small and big arithmetic, division, bit operations, comparison, hashing, formatting |
| `//starlark/eval:json_unit` | `json.encode`, `json.decode` and `json.encode_indent`: each kind of value, numbers past 2^53, insertion and sorted order, cycles, depth, and each error with its line and column |
| `//starlark/eval:limits_unit` | the step limit stops a long `for` loop, the memory limit stops a growing list, the depth limit stops a runaway recursion |
| `//starlark/eval:loader_unit` | the module string of a `load` resolved as Buck2 resolves it: each form, and each refusal with Buck2's message |
| `//starlark/eval:loads_unit` | `load`: the files the loader is asked for, and no other; a diamond evaluated once; loaded values frozen; private names, cycles, missing names, aliases; the step limit across a load; injected globals per type of file, and shadowing them |
| `//starlark/eval:operators_unit` | arithmetic, sequences, `in`, indexes and slices, augmented assignment, and each operator's type error |
| `//starlark/eval:partial_unit` | `partial`: the order of its arguments and the call's, a repeated name, its type, `repr`, equality and freezing |
| `//starlark/eval:propagation_unit` | an error in each part of a statement or an expression stops it; a name that is nowhere refused wherever resolution reads one; an annotation with a part that is not a type |
| `//starlark/eval:records_unit` | `record` and `field`: making a record, each argument error, field types and defaults checked, naming and identity, annotations, equality, hashing and `repr` |
| `//starlark/eval:recursion_unit` | direct and mutual recursion |
| `//starlark/eval:render_unit` | errors rendered with the file, line, column, source line and carets |
| `//starlark/eval:scoping_unit` | globals, locals and builtins; `local variable referenced before assignment`; a name that is nowhere, with its suggestion |
| `//starlark/eval:str_methods_unit` | every method of strings, with its parameters, its bounds and its errors |
| `//starlark/eval:strings_unit` | `%` formatting, f-strings and `str.format`, with their errors |
| `//starlark/eval:structs_unit` | structs: equality and hashing whatever the order of fields, ordering, `repr` of a struct inside itself, a missing field with its suggestion |
| `//starlark/eval:sweep_unit` | the sweep of the test kit in shares (the coverage runner's `--sweep-share`): together they make every run of the whole sweep, each a bounded part |
| `//starlark/eval:unpack_unit` | `too few values to unpack`, `too many values to unpack`, `got int in sequence assignment` |
| `//starlark/eval:writers_unit` | `repr` and `str` of every kind of value, every kind of type, an error message and a rendered error, each in a writer too short for it |

`//starlark/syntax:all_unit` runs the lexer's and the parser's tests as one program, for the coverage figure, and `//starlark/eval:all_unit` runs the evaluator's. Every program an evaluator test runs is run again once for each allocation it makes, with that one refused (`eval/testkit.zig`). Each package's `coverage_floor.txt` holds its
coverage.
