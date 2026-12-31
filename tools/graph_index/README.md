# graph_index: the graph sub-target of a library

Two static Zig programs, built by the pinned zig of `rules/pins` behind their unit tests:

| program | what it does |
|---|---|
| `graph_index` | the action every language rule runs to make the `[graph]` sub-target of a library: it hashes every input, runs an indexer, checks what the indexer did, and writes the key of the result |
| `syntactic` | the indexer `graph_index` runs when a rule names none: it finds the definitions of each source without parsing the language, writes one index per source and the library's public symbols |

    buck2 build //tools/graph_index:graph_index //tools/graph_index:syntactic

Each is built once per host (`graph_index_for_host` and `syntactic_for_host` pick the build for the execution platform of the rule that has
them as an `exec_dep`, as `rules/check` does for `check`). The two `*_main.zig` files only gather the process's arguments and streams and call
the library (`driver.zig`, `indexer.zig`).

What a library's `[graph]` holds, and which outputs a dependent reads, is in `rules/graph`. This page is about the programs.

## The command line of graph_index

    graph_index --language zig|rust|mojo|c --package NAME --indexer FILE
                [--src NAME=PATH]... [--src-tree NAME=DIR]... [--dep-syms FILE]... [--doc-json FILE]
                --files-out DIR --syms-out FILE --key-out FILE

Every input of the action is named by one of these flags, and the rule adds no hidden input. `NAME` is the logical path of a source (for
example `graphstore/table.zig`): it is what the key and the indexes call the file; `PATH` is where it is read from. `--src-tree NAME=DIR` is
every regular file under `DIR`, recursively, whose extension belongs to the language, named `NAME/<path under DIR>`; a symbolic link to a file
is one, a link to a directory is not followed. A `--src` is indexed whatever its extension.

| language | extensions of a tree's sources |
|---|---|
| `zig` | `.zig` |
| `rust` | `.rs` |
| `mojo` | `.mojo` |
| `c` | `.c .h .cc .cpp .cxx .hh .hpp .hxx` |

`--package` is the library's name in symbol ids (a label without its cell: `//graphstore:table`). The language and the package are fixed by the
rule for a target; they reach the indexer as arguments and are not part of the key.

The steps:

1. Read the command line. An option that is not known, has no value, or a single option given twice (`--doc-json` included), a missing required
   option, a `NAME=PATH` that is not one, a name that is not a relative path of plain segments (no empty, `.` or `..` segment), and a name given
   twice are refused.
2. Hash the indexer, every source, every `--dep-syms` file (each must parse as `public.syms`) and the `--doc-json` file.
3. Run the indexer (below) and check what it did.
4. Write the key file, last.

Every refusal is one line on stderr starting `graph_index: `, and the exit status is 1. The checks of step 3, in this order:

- the indexer exited with status 0 (its stderr is passed on to the driver's stderr);
- its stdout holds only lines `read PATH`, each PATH a declared input, that is a `--src` path, a file found under a `--src-tree`, a `--dep-syms`
  path or the `--doc-json` path, written as the flag gave it. Anything else is refused: a line that is not `read PATH`, and

        graph_index: the indexer read PATH, which is not a declared input of this action

- `--syms-out` parses as `public.syms`;
- `--files-out` holds exactly one file `NAME.kgfi` for each indexed source and nothing else (a directory only on the way to one), and each starts
  with the five bytes `KGFI\x01`.

The indexer is started through `spawn.Runner`, a small interface; `spawn.system` starts a real process, and the tests of the driver pass a runner that
runs the syntactic indexer in the test's own process, so no process is started in a unit test.

## The key file

`--key-out` holds exactly this text, every line ending with a newline:

    graph.key 1
    indexer <sha256 hex of the indexer file>
    src <sha256 hex> <name>
    dep <sha256 hex>
    doc <sha256 hex>
    key <sha256 hex of every byte above this line>

There is a `src` line for each source, sorted by name bytewise; a `dep` line for each `--dep-syms`, sorted by their hex, a repeated one kept; and
`doc none` in place of the `doc` line's digest when there is no `--doc-json`. The key has exactly four parts: the indexer, the sources, the
dependencies' `public.syms`, and the doc JSON. The order the sources and dependencies are given in, and the paths they are read from, change nothing;
a dependency contributes only the digest of its `public.syms`, so a change of its body that leaves its public symbols alone leaves the key alone.

## public.syms

The public symbols of a library, the one file a dependent reads of a dependency:

    public.syms 1
    buildrules . //graphstore:table . graphstore/table/open().
    buildrules . //graphstore:table . graphstore/table/Table#

The first line is exactly `public.syms 1`. Then come zero or more lines, each a SCIP global symbol id, strictly increasing bytewise (sorted, no id
twice), no empty line, and the file ends with a newline. A file that breaks a rule is refused with its path, the line and the rule: a missing or other
header, a missing final newline, an empty line, a line that is not a symbol id (the part that is wrong is named), a repeated id, and ids out of order.

A symbol id is accepted when it has the five parts of a SCIP global symbol (scheme, manager, package, version, descriptors; a space in the package
is written twice) and its descriptors are names, bare or in backticks with a backtick doubled, each followed by one of `/ # . ! :` or `(disambiguator).`

## The indexer protocol

    INDEXER --language L --package P --files-out DIR --syms-out FILE [--dep-syms FILE]... [--doc-json FILE] -- NAME=PATH...

An indexer is any program that, given these arguments, in the working directory of the driver:

- writes `DIR/NAME.kgfi` for each `NAME=PATH` after `--` (and nothing else under `DIR`), in the KGFI form below;
- writes `FILE`, the library's public symbols, in `public.syms` form;
- prints `read PATH` on stdout for each input it reads, and reads no other. It may leave `--dep-syms` and `--doc-json` unread (then it prints no line for them);
- exits 0.

The same arguments and files must give the same bytes. The driver hashes the indexer's own file, so a new build of an indexer is a new key.

## KGFI

One object per source file:

    "KGFI"  0x01  <varint: header length>  <header>  <document>

The header is a protobuf message: 1 the sha256 of the source's bytes (32 bytes), 2 the indexer's id, 3 its version, 4 the sha256 of the language
configuration (32 bytes), 5 the digest of the set of indexers that made the object (32 bytes). All five are always written. The document is SCIP's
`Document`: 1 `relative_path` (the source's name), 2 `occurrences`, 3 `symbols`, 4 `language` (the `--language` text), 6 `position_encoding`, always 1
(UTF-8 code units from the start of the line). An occurrence is 1 `range` (a packed int32 list `line, start column, end column`, 0-based, columns
in bytes), 2 `symbol`, 3 `symbol_roles`, always 1 (a definition). A symbol information is 1 `symbol` and 6 `display_name`, the name as written.

Fields are written in field-number order and an empty string is left out, as proto3 leaves out a default. Occurrences are in canonical order: the range
element by element, then the symbol id; symbols are in the order of their ids; a symbol defined twice has two of each.

The syntactic indexer's id is `buildrules-syntactic` and its version `1`; its language configuration is the text `language L` and a newline; the
digest of its indexer set is the sha256 of the message `{ 1: { 1: id, 2: version } }`.

## The syntactic indexer

It reads each source as text: comments and the inside of string and character literals are skipped, braces are counted, and a definition is a
declaration at the top level of the file (brace depth 0) that has the form below. Nothing inside a body is found, and no scanner understands more of
the language than that. A private definition is indexed (an occurrence and a symbol information) and not listed in `public.syms`.

The symbol of a definition is `buildrules . PACKAGE . DESCRIPTORS` (`.` for an empty package, a space in the package written twice). The descriptors are
a namespace `SEGMENT/` for each segment of the source's name without its extension (`graphstore/table.zig` is `graphstore/table/`), then the definition:

| kind | descriptor | |
|---|---|---|
| function, method | `name().` | |
| type | `name#` | struct, enum, union, trait, class, typedef, type alias |
| module | `name/` | |
| term | `name.` | const, var, static, alias, comptime |
| macro | `name!` | `#define`, `macro_rules!` |

A name is written bare when it is ASCII letters, digits and `_ + - $`, and otherwise between backticks with a backtick doubled.

| language | a definition is | public when |
|---|---|---|
| zig | a statement of the file's top level that starts with `[pub] [extern "abi"\|extern\|export\|inline\|noinline\|threadlocal]... fn NAME`, or `[pub] const\|var NAME`; a `const` or `var` whose value is a `struct`, `enum`, `union` or `opaque` (after `packed` or `extern`) is a type, any other a term | it starts with `pub` |
| rust | an item at depth 0 after a `;`, `}` or `]`: `fn`, `struct`, `enum`, `trait`, `union`, `type` (types), `const`, `static [mut]` (terms), `mod`, and `macro_rules! NAME`; `const`, `async`, `unsafe` and `extern "abi"` may come before `fn` | it starts with exactly `pub` (`pub(crate)` and the like are private); a `macro_rules!` is public when `#[macro_export]` is among the attributes before it |
| mojo | a declaration that starts in column 0: `fn` and `def` (functions), `struct` and `trait` (types), `alias` and `comptime` followed by a name and `=`, `:` or `[` (terms) | its name does not start with `_` |
| c | in a header or a source: `#define NAME` (macro); `typedef ... NAME;` (type; the name of a function type or a function pointer too); `struct`, `union`, `enum` or `class` `[class] NAME` followed by `{`, `;` or `:` (type); a statement with a `(` before any `=`, a name before it that is not a type keyword, and something before the name (function, definition or declaration); the braces of `extern "C" {` do not count, and a function body or a `namespace` ends its statement at its `}` | the source is a header (`.h .hh .hpp .hxx`) and the statement does not say `static`; a `#define` in a header is always public; nothing in a source file is public |

Variables of C and C++ are not found, and neither is anything inside a class, a namespace or a function.

## Tests

One test target per scenario (each file's header says what its tests prove), and `all_unit`, which holds every file in one program: the coverage is
measured on it, and only the coverage builds it (the executables wait for the scenario tests; `COVERAGE_ONLY` in `ci/all.bzl`). The cases use `std.testing.tmpDir` and no process, no network and no fixed path, except `spawn_test.zig`, which starts the toolbox
(`rules/toolbox`) the target passes as `TOOLBOX`. The cases that replay a run with the allocator failing at its first allocation, its second and so
on are the `*_oom_test.zig` files and the last case of most others. The floors are in `coverage_floor.txt`.

| file | scenario |
|---|---|
| `key_test.zig` | the key's exact text; each of the four parts changes it, order and path do not; a dependency's `public.syms` changes it |
| `syms_test.zig` | the file written for a set of ids; every refusal, with its line |
| `symbol_id_test.zig` | how an id is written, and which lines are accepted as one |
| `kgfi_test.zig` | the exact bytes of the object for small documents, derived by hand; order independence |
| `scan_test.zig`, `scan_zig_test.zig`, `scan_rust_test.zig`, `scan_mojo_test.zig`, `scan_c_test.zig` | the lexer and each language's scanner |
| `indexer_test.zig`, `indexer_args_test.zig`, `indexer_oom_test.zig` | the syntactic indexer end to end, its refusals, its failed allocations |
| `driver_test.zig`, `driver_args_test.zig`, `driver_refusals_test.zig`, `driver_oom_test.zig` | the driver with a runner that runs the indexer in process |
| `spawn_test.zig` | the real runner |
| `common_test.zig` | the shared helpers |
