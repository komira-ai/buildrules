# The build graph tables

A repository's build graph as five graph tables ([table-format.md](table-format.md)) in a space of an object store
([manifest-and-head.md](manifest-and-head.md)): `attrs`, `targets`, `edges`, `edges_rev` and `files`. There are two producers. `buildrules graph
from-buck2` reads Buck2's graph of one commit (`build` in `from_buck2.zig`); `buildrules graph build` evaluates the packages of a checkout with the
engine (`engine/graph_use`). Both give their targets, packages and path states to one builder of the rows, `rows` of `from_buck2.zig`, and write
what it makes with `writeBase` and `writeDelta`; `buildrules graph check` checks the tables against Buck2 (`graph_cmd.zig`). The layouts are in
`graph_tables.zig`, `attrs_table.zig`, `configured_table.zig` and `validity_table.zig`, the verifier in `verify.zig`. Three more tables are
optional, each listed in the manifest's schema only by a producer that records it: `loads`, which files load which rule files (see `loads`
below), `configured`, what each configured target's predicted key is made from (see `configured` below) and `validity`, what the evaluation of
each package depended on (see `validity` below). `graph from-buck2` writes none of the three.

## Where the rows come from

The producer reads the output of one query, run in the root of the checkout:

```
buck2 uquery --output-all-attributes --json '//...'
```

with the buck2 release `tools/buck2` pins (2026-11-15; `buck2 --version` prints `buck2 2026-11-14-5b3b13d3eacefe325bf971369197e33c5f4b3968`).
`//...` is every target of the root cell; `--output-all-attributes` gives every attribute of each, after the configuration-free resolution
of `uquery` (a `select` keeps all its branches), and `--json` makes it one JSON object: label -> attributes. Buck2 adds its own attributes,
named `buck.*`; the producer reads these of them:

| attribute | what it is | read as |
|---|---|---|
| the key | the target's label, `cell//package:name` | `targets.label`; a target of a cell other than `--cell` is left out |
| `buck.type` | the rule type, as `rule_name` | `targets.kind` |
| `buck.deps` | every dependency of the target that `deps()` and `rdeps()` follow (declared deps, exec deps, toolchain deps, transition and plugin deps) | `targets.deps`, one `edges` and one `edges_rev` row each |
| `buck.package`, `buck.oncall`, `buck.tree_modifiers`, `buck.configuration_deps` | the build file's path, the oncall, the tree modifiers and the configuration dependencies | the `attrs` row of the target |
| any other attribute | the rule's own attributes (`srcs`, `test_srcs`, `src`, `data`, `imports`, ...) | each string that is a source file of the target, at any depth (lists, dicts, dict keys): `targets.srcs` and a `files` row |

A string is a source file of a target in package `pkg` of cell `cell` when it is `cell//pkg/relative` (`cell///relative` in the root
package), the way Buck2 prints a source path; its path in the repository is `pkg/relative`. A label (`:` in it), a pattern (`...`), a path of
another package or cell, and the strings of `visibility` and `within_view` are not source files. This is the same set `buck2 uquery
'owner(path)'` reads: every attribute of the target that holds a source path. A source path that is a directory stands for the files in it,
as it does for `owner()`: the `files` row of a file of the checkout below it lists the target too, and the directory's own row lists no
target (below). A `files` row is written only for a path some target names, so a file below a source directory that no target names has
no row, and reads as no owner, where `owner()` answers the directory's target.

An attribute that holds no source path of the target changes nothing in the tables, whatever its name or type: a later Buck2 that adds
one of its own (`buck.*`) or a rule attribute of any other kind leaves every byte as it was. A new rule attribute that does hold a source path
of the target adds that path, as `owner()` would. A target whose attributes are
not an object, that has no `buck.type` string or no `buck.deps` list, or whose `buck.deps` holds something that is not a label, is refused by
name (`BadUquery`, `MissingAttribute`, `BadLabel`), with the label in the message.

## Keys and values

Every key component is an h64 (`keys.zig`: the first 8 bytes of SHA-256) of a label or a path, or one byte. Every value starts with the
version byte `0x00` (a tombstone is the one byte `0xFF`, [table-format.md](table-format.md)), then its fields in order:

- a string is a varint (LEB128, as the table format's) length, then that many bytes;
- a list is a varint count, then that many strings;
- a digest is 32 bytes;
- a count is a varint.

A reader reads the fields it knows and ignores any bytes after them; a value whose first byte is not `0x00` is refused
(`error.UnknownRowVersion`), and one that ends inside a field is `error.BadRow`.

### attrs

What a query reads of a target beyond its kind and its edges: the attributes of the rule for `attrfilter` and the output attributes, the
name of the build file, the dependencies in their order, the oncall, and the targets of each package in their order
(`engine/query/stored_graph.zig` reads it). It holds two kinds of row, told apart by the first byte of the key.

| | node row | package row |
|---|---|---|
| key | `0x01` ‖ `h64(label)` (9) | `0x02` ‖ `h64("cell//dir")` (9) |

`cell//dir` is the package of the label up to its `:` (`buildrules//cli`; `buildrules//` for the root package).

A node row's value, in order:

| | bytes | from |
|---|---|---|
| | `0x00` | |
| | label (string) | the label |
| | buildfile (string) | the last component of `buck.package` (`cell//dir/TARGETS` is `TARGETS`); `BUCK` when there is no such string |
| | deps (list) | `buck.deps`, in their order, repeats kept |
| | kinds flag (1 byte) | `0x00`: the producer does not tell the kinds of the dependencies apart; `0x01`: three lists follow, the `target`, `exec` and `toolchain` dependencies |
| | configuration_deps (list) | the labels among the strings of `buck.configuration_deps`, in their order; empty when it is not a list |
| | tests (list) | the labels among the strings of the `tests` attribute, in their order; empty when it is not a list |
| | inputs (list) | `cell//path` of each source file of the target, sorted, each once |
| | oncall flag (1 byte) | `0x01` and a string when `buck.oncall` is a string, else `0x00` |
| | tree_modifiers (optional value) | `0x00`, or `0x01` and a value, from `buck.tree_modifiers` (`0x00` when null or absent) |
| | attrs (count) | the number of attributes that follow |
| | each attribute | name (string), value |

The attributes are every attribute of the rule except Buck2's own (`buck.*`), sorted by name.

A package row's value: `0x00`, the cell (string), the directory (string, empty for the root package) and the names of its targets
(list), sorted by name. A target of a cell other than `--cell` has neither a node row nor a place in a package row.

A value is a tag byte and the fields of its shape. Strings and lists are as above; a count is a varint.

| tag | shape | fields |
|---|---|---|
| `0x00` | none | |
| `0x01` | bool | one byte, `0x00` or `0x01` (another is `error.BadRow`) |
| `0x02` | int | the zigzag of the integer as a varint: `(n << 1) ^ (n >> 63)`, so `0` is 0, `-1` is 1, `1` is 2 |
| `0x03` | string | a string: a string literal |
| `0x04` | text | a string: a label, a source path, a command argument or a query |
| `0x05` | list | a count, then that many values |
| `0x06` | tuple | a count, then that many values |
| `0x07` | dict | a count, then that many pairs of a key value and a value |
| `0x08` | select | a count, then that many pairs of a condition (string) and a value; then a flag byte and, when it is `0x01`, the default value |
| `0x09` | concat | a count, then that many values |
| `0x0A` | select_fail | a string, the message |
| `0x0B` | select_incompatible | a string, the message |

A tag above `0x0B`, a flag byte other than `0x00` and `0x01`, a count above the bytes left and a value nested deeper than 64 (a list in a
list counts two; `max_depth` in `attrs_table.zig`) are `error.BadRow`.

What the producer cannot know from the uquery JSON, and so writes as follows:

- the attributes are sorted by name, and the keys of a dict and the conditions of a select by key (the JSON object has no order the producer
  can trust); a list keeps its order;
- the targets of a package are sorted by name, not in the order of the build file;
- the kinds flag is `0x00`: `buck.deps` does not tell a target dependency from an exec or toolchain one;
- a number that is not an integer is kept as its text (a string), and so is an integer beyond 64 bits;
- an object that is not a select, a concatenation or a select failure (`__type` of `selector`, `concat`, `select_fail` or
  `select_incompatible`, and nothing else but `entries`, `items` or `message` of the right JSON type) is a dict, with string keys;
- the build file is `BUCK` when there is no `buck.package` string.

### targets

| | bytes | from |
|---|---|---|
| key | `h64(label)` (8) | the label |
| value | `0x00` | |
| | label (string) | the label |
| | kind (string) | `buck.type` |
| | deps (list) | `buck.deps`, sorted, each once |
| | srcs (list) | the target's source files (paths from the repository root), sorted, each once |

### edges and edges_rev

| | `edges` | `edges_rev` |
|---|---|---|
| key | `kind` (1) ‖ `h64(src)` (8) ‖ `h64(dst)` (8) | `kind` (1) ‖ `h64(dst)` (8) ‖ `h64(src)` (8) |
| value | `0x00`, then the label of `dst` (string) | `0x00`, then the label of `src` (string) |

`src` is the target, `dst` an entry of its `buck.deps`. `kind` is `0x01`, an entry of `buck.deps`, the only kind today. The deps of a target
are one scan of `edges` over the prefix `0x01 ‖ h64(src)`; its rdeps one scan of `edges_rev` over `0x01 ‖ h64(dst)`. The value names the
other end, so the scan needs no second read, and a dependency in another cell (which has no `targets` row) is still named.

### files

| | bytes | from |
|---|---|---|
| key | `h64(path)` (8) | the path from the repository root |
| value | `0x00` | |
| | path (string) | |
| | owners (list) | Buck2's `owner(path)`, sorted: for a file, every target with the path or a directory above it among its sources; for a directory, none; for a path absent from the checkout, every target with the path among its sources |
| | language (string) | the extension, by the table below; empty when the table does not have it |
| | state (1 byte) | `0x00` a file, `0x01` a directory, `0x02` absent from the checkout |
| | sha256 (32) | the file's SHA-256 in the checkout; 32 zero bytes for a directory or an absent path |
| | symbols (count) | `0`: no symbol indexer fills it yet |

A path can be owned by several targets (Buck2's `owner()` answers all of them), so the row holds the list. The language comes from the
extension, case included:

| extension | language |
|---|---|
| `bxl`, `bzl`, `star` | `starlark` |
| `c`, `h` | `c` |
| `cc`, `cpp`, `cxx`, `hpp` | `cpp` |
| `cjs`, `js`, `mjs` | `javascript` |
| `go` | `go` |
| `java` | `java` |
| `json` | `json` |
| `md` | `markdown` |
| `mojo`, `🔥` | `mojo` |
| `proto` | `protobuf` |
| `py` | `python` |
| `rs` | `rust` |
| `toml` | `toml` |
| `ts`, `tsx` | `typescript` |
| `txt` | `text` |
| `yaml`, `yml` | `yaml` |
| `zig` | `zig` |

Two different labels, or two different paths, with one h64 are refused (`error.HashCollision`, naming both and the h64): a key names one
thing, and no table is written.

### loads

The loads of the build files and rule files: one row for each file and each rule file its `load()` statements name. Buck2's uquery output
does not record loads, so `graph from-buck2` writes no `loads` table and does not list it in the schema. `graph build` records them: each
`load()` edge an evaluation followed, and an edge from each build file to the file RULES.toml's `globals` names.
A producer that records loads gives them to `rows` (`Input.loads`: the loader and the loaded file of each, each once in the table whatever
the repeats), and `writeBase` and `writeDelta` list `loads` at version 1 in the manifest's schema, with or without rows. A reader tells the
two apart by the schema: a manifest that does not list `loads` says nothing about which files load which.

| | bytes | from |
|---|---|---|
| key | `0x02` (1) ‖ `h64(loaded)` (8) ‖ `h64(loader)` (8) | `0x02` is `edge_load` (`graph_tables.zig`); `loaded` is the rule file the `load()` names, `loader` the file the `load()` is in, each as `cell//path` |
| value | `0x00`, then `loader` (string) | |

A loader is a build file (`cell//dir/BUCK`, whose package is `cell//dir`) or another rule file. The files that load a rule file are one scan
over the prefix `0x02 ‖ h64(loaded)`; the value names the loader, so the scan needs no second read. `buildrules affected` reads it
(`engine/query/affected.zig`): a rule file marks every target of each package whose build file loads it, directly or through other rule
files.

### configured

What engine/key makes a target's predicted key of (engine/key/docs/target-key.md), for each configured target: a reader of the graph makes
that key again from the store alone, with no repository and no evaluation. Buck2's uquery output holds no configured target, so the producer
of `graph from-buck2` writes no `configured` table and does not list it in the schema. A producer that configures its targets gives the rows
to `rows` (`Input.configured`, which sorts them) or sets `Graph.configured`, and `writeBase` and `writeDelta` list `configured` at version 1,
with or without rows; `graph build --configure` is that producer. The layout is in `configured_table.zig`; the farm runner's
`fr_graph_predicted_key` reads it (`farmrunner/keys.zig`).

Two kinds of row, told apart by the first byte of the key:

| | bytes | from |
|---|---|---|
| key | `0x01` (1) ‖ `h64(configured)` (8) | a node row: `configured` is the configured label, `cell//package:name (cfg)` |
| value | `0x00` | |
| | configured (string) | the configured label, the text the key hashes |
| | label (string) | the label, `cell//package:name` |
| | rule (string) | the rule's file and name, `cell//path.bzl:name` |
| | attributes (count, then name and canonical text, two strings, each) | each attribute's configured value in engine/attrs's canonical text, by name |
| | sources (count, then each read) | the reads of the target's sources, by path |
| | modules (count, then each read) | the reads of the `.bzl` modules its package loaded, by path |
| | config keys (32) | the digest of RULES.toml's `[config]` keys |
| | configuration name, configuration hash (two strings) | the target's configuration |
| | engine (string) | the engine's version |
| | execution (1 byte, then name, configuration name and hash, three strings, when `0x01`) | `0x00`: no execution platform; `0x01`: the execution platform the target resolved |
| | deps (list) | the configured label of each dependency, sorted |
| key | `0x02` (1) ‖ `h64(label)` (8) | a target row: `label` is the label, `cell//package:name` |
| value | `0x00`, then label (string), then configured (string) | the configured node a build of the target builds |

A read is its path (string) and what it saw: `f` and a file's SHA-256 (32), `d` and a directory's listing digest (32), `o` and another
kind's stat digest (32), or `x` and the name of the class of the failure (string, engine/tree's `Class`). Any other byte there, or an
execution byte other than `0x00` and `0x01`, is `error.BadRow`.

A node row holds every part of its key but what its dependencies contribute: a reader makes each dependency's key first, from its own row,
and each contributes its key (a stored graph holds no result). So an edit of one target changes the row of that target alone, and the keys
of it and of the targets that depend on it. A target has no target row when its producer could not configure it (it is incompatible with
the platform, or its configuration does not resolve) or could not make its key's parts; a reader answers that the graph holds no configured
node of it.

A reader that does not know `configured` ignores it: it reads the tables it knows, and a manifest lists each table by name. A reader that
knows `configured` and opens a manifest that does not list it (one written before configured targets were recorded, or by a producer that
records none) answers that the graph records no configured target, and makes no key; one that lists it at another version than 1 is
refused by name.

### validity

What the evaluation of each package depended on, so that a producer that reads the graph of an earlier trunk tells which packages an edit left
as they were: it evaluates again only the packages whose dependencies no longer hold at the new tree. One row for each package the producer
evaluated, written by `graph build`; `graph from-buck2` writes no `validity` table and does not list
it. A producer that records it gives the rows to `rows` (`Input.validity`) or sets `Graph.validity`, and `writeBase` and `writeDelta` list
`validity` at version 1, with or without rows. The layout is in `validity_table.zig`.

| | bytes | from |
|---|---|---|
| key | `0x01` (1) ‖ `h64("cell//dir")` (8) | the package, `cell//dir` (`cell//` for the root package) |
| value | `0x00` | |
| | package (string) | `cell//dir` |
| | build file (string) | `cell//dir/BUCK`, the build file the package was evaluated from |
| | outcome (1 byte) | `0x00` the evaluation finished, `0x01` it failed |

A failed package's value goes on with the message the evaluation failed with (string). An evaluated package's goes on with:

| bytes | from |
|---|---|
| configuration (1 byte) | `0x01` when the package holds a target of a rule of kind configuration (a platform, a constraint, a config_setting), else `0x00` |
| calls (count, then each call) | every call the evaluation made of the tree, in the order it made them |
| loads (count, then each load) | every `load()` edge the evaluation followed, in the order it followed them |

A call is its operation (1 byte: `0x01` a read of a file, `0x02` a listing of a directory, `0x03` a stat of a path, `0x04` a digest of a path), its
path from the root of the repository (string) and what it saw: `0x01` and a digest (32), the digest of the file, of the listing or of the stat the
call answered; `0x02`, nothing was recorded of the answer; or `0x03` and the name of the class of the failure (string, engine/tree's `Class`). The
operation and the kinds of what was seen are those of a call record of engine/store (`engine/store/docs/store-layout.md`, "calls"). A load is the
file whose `load()` it is and the file it names, two strings, each `cell//path`.

A row is the package's dependencies and nothing else: a producer asks whether each call, made again at the new tree, sees what it saw. Any other
byte in an operation, a kind of what was seen, an outcome or the configuration flag, a count above the bytes left, and a value that ends inside a
field are `error.BadRow`; another version byte is `error.UnknownRowVersion`. Bytes after the fields are ignored.

Two packages with one h64, whether in `validity`, `attrs` or both, are refused (`error.HashCollision`), and so is a package given two `validity`
rows (`error.DuplicateRow`, naming it). The two loaded files, or the loader and the loaded file, of `loads` with one h64 are refused likewise.

## The manifest

The five tables of a trunk are written as one manifest ([manifest-and-head.md](manifest-and-head.md)) with the schema

```json
{"attrs":1,"edges":1,"edges_rev":1,"files":1,"targets":1}
```

A producer that writes `configured` adds `"configured":1` to the schema, one that records loads adds `"loads":1`, and one that records validity
adds `"validity":1`; the schema stays sorted by name (`attrs`, `configured`, `edges`, `edges_rev`, `files`, `loads`, `targets`, `validity`).

A table is stored under `cas/l/<sha256 of its bytes>`, written create-only (a table already there has these bytes). A table that would have
no row is not written, and the manifest's list of tables does not name it; the schema still lists it.

- **Base** (a graph written with no base manifest): each table at level 1, kind `base`; the manifest has no parent.
- **Delta** (a graph written on a base manifest, `--base DIGEST`): the graph the base manifest reads (its own deltas included) is compared with the new one, table by table, in
  key order. A row whose key is new or whose value changed is written; a key that is gone gets a tombstone. Each table with a change gets one
  delta at level 0; the manifest lists the deltas, then every table of the base, and names the base and its trunk as its parent. The delta's
  trunk must be the one after the base's (`error.TrunkOrder`: the head moves one trunk at a time, so the base is the head) and the base must list the four tables other than `attrs` at version 1, and `attrs` at version 1 when it lists it (`error.BaseSchema`). A base written before `attrs` was added does not list it: the delta then holds every `attrs` row as new, and the later manifest lists `attrs` with that delta alone. `configured`, `loads` and `validity` are the same: each is listed in the new manifest when the base or the new graph lists it, at version 1 in a base that lists it (`error.BaseSchema` otherwise); a new graph with no rows of one over a base with some gets a tombstone for each.

Then the head of the space moves to the manifest (`head.advance`: one trunk forward, or the same manifest again).

The same uquery output and checkout give the same bytes: rows are sorted by key, values hold sorted lists, and nothing depends on time, on the
order of the JSON object, or on the order of a hash map. A base read at trunk N and a base plus a delta read at trunk N hold the same rows.

## Verifying

`buildrules graph check` runs the query, writes the base set, and compares three reads of the tables with Buck2's own answers, for a fixed
sample: the first `--sample` targets of `targets` and the first `--sample` paths of `files`, in key order (by h64, so spread over the graph).

| read of the tables | Buck2's answer | equal when |
|---|---|---|
| the labels of the `edges` of X | `buck2 uquery --json 'deps(%s, 1)' X...` | the same set, X itself left out |
| the labels of the `edges_rev` of X | `buck2 uquery --json 'rdeps(//..., %s, 1)' X...` | the same set, X itself and Buck2's targets of other cells left out (the universe's dependencies reach them; the tables hold the cell's targets alone) |
| the owners in the `files` row of P | `buck2 uquery --json 'owner(%s)' P...` | the same set |

Each is one multi-query over the whole sample; its output is an object from each argument to its labels. An argument Buck2 answered with an
error (`{"$error": ...}`) fails the check. Every difference is one line on standard error, `deps X: missing a b; extra c`, and the command
exits 1 when there is any. Buck2's outputs are written beside the tables, to `DIR/buck2/` (`uquery.json`, `deps.json`, `rdeps.json`,
`owner.json`).

## Comparing two producers

`buildrules graph from-buck2` and `buildrules graph build` write the tables of one checkout to two spaces of one store. `buildrules graph diff`
reads the head of each space and compares the tables `targets`, `edges` and `files` row by row, in key order (`graph_diff.zig`):

```
buildrules graph diff --store DIR --space SPACE --against SPACE [--listed FILE]
```

`--space` is the engine's graph and `--against` Buck2's. A key only one graph has is a difference of the field `row`. A key both have is
compared field by field: `kind`, `deps` and `srcs` of a target, `owners`, `language`, `state` and `sha256` of a file. An edge's key names both
ends and its value is the label of one, so two edges of one key are one edge; its source is named by its `targets` row in either graph, or
by the hex digits of its h64 when neither has one. The symbol count of a `files` row is not compared. Each difference is one line, a row of
the table of the page of listed differences (`docs/graph-differences.md`, which says how the values are
written), `listed` when the page (`--listed`) has the row and `unlisted` when it does not; a row of the page that matches no difference is
`stale`; then the counts of the rows of `--space`. Exit 0 when every difference is listed and no row is stale, 1 otherwise and when a space, a
table or a row cannot be read or a row of the page is malformed (named on standard error), 2 on a usage error. The CI of this repository
writes both graphs of its own checkout and runs it.

## The command

```
buildrules graph from-buck2 --uquery FILE --cell CELL --trunk N --out DIR [--base DIGEST] [--repo DIR] [--space SPACE]
buildrules graph check --buck2 BUCK2 --cell CELL --out DIR [--repo DIR] [--space SPACE] [--trunk N] [--sample N] [--buck2-config KEY=VALUE]...
buildrules graph diff --store DIR --space SPACE --against SPACE [--listed FILE]
```

`DIR` is a directory store (`DirStore`); `--repo` is the checkout the digests are read from (default `.`); `--space` the graph's name
(default `main`; `diff` names both of its spaces). `from-buck2` prints the manifest's digest, the trunk, the size of the graph and the rows and tombstones of each table
written. Exit codes: 0 ok, 1 failed, 2 usage.

The same command's `compact` merges one level of the tables into the next; it is described in [compaction.md](compaction.md#the-command).
