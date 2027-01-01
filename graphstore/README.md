# graphstore

The graph table library: one Zig implementation of the KGTBL001 table format, writer and reader both. A graph table is an immutable sorted
map from byte keys to byte values in one `.tbl` file (data blocks, one index block, a 48-byte footer), after LevelDB's table layout. The
format, byte by byte, with a worked example and every difference from LevelDB: [docs/table-format.md](docs/table-format.md).

The graph of a space in an object store is built on it: an immutable manifest per trunk that lists the tables a reader at that trunk reads,
newest first, a head pointer that names the newest trunk, and a reader that answers point reads and scans from the store alone
([docs/manifest-and-head.md](docs/manifest-and-head.md)). Leveled compaction merges the tables of one level into the next and writes a
manifest for the same trunk that names them, deleting nothing ([docs/compaction.md](docs/compaction.md)).

A repository's build graph is kept in it as five tables, `attrs`, `targets`, `edges`, `edges_rev` and `files`, made by one builder of rows that two
producers use, one that reads Buck2's graph of one commit and one that evaluates a checkout with the engine, and whose verifier compares them with
Buck2's own answers ([docs/build-graph-tables.md](docs/build-graph-tables.md)). Three more are optional: `loads`, which files load which rule
files, `configured`, what each configured target's predicted key is made from, and `validity`, what the evaluation of each package depended on,
written by a producer that records them.

The modules are `//graphstore:table` (`table.zig`), `//graphstore:graph` (`graph.zig`, which re-exports `table`) and
`//graphstore:buck2_graph` (`buck2_graph.zig`, the build graph tables and the `buildrules graph` command, which re-exports `graph`); they
depend on the Zig standard library only.
A program in another language, such as Mojo, reads and writes a graph through the C ABI: `graphstore.h` and the shared library
`//graphstore:libgraphstore` (`capi.zig`, `writer.zig`, `handles.zig`; [docs/capi.md](docs/capi.md) gives each function's ownership rule).

| file | what |
|---|---|
| `table.zig` | the format constants and encodings; `TableWriter` (keys strictly ascending, `error.KeyOrder` otherwise; blocks go to a `std.Io.Writer` sink as they fill); `Table` (`open` = two range reads, `get` = at most one more) and `Iterator` (`seek`, `range [start, end)`, `next`); the range sources `MemorySource` and `FileSource` |
| `merge.zig` | `MergeIterator`: N tables as one stream, newest table first; the newest entry of a key wins; a tombstone (the value `0xFF`) is returned as a tombstone |
| `keys.zig` | key helpers: `h64` (first 8 bytes of SHA-256), `be16`, `be32`, `be64` |
| `object_store.zig` | `ObjectStore`: `get`, `get_range`, `put_create_only`, `put_replace` (compare-and-set on the SHA-256 of the bytes read); `DirStore`, objects as files under a directory |
| `http_store.zig` | `HttpStore`: an S3 front, path-style, SigV4-signed or anonymous; `get`, `get_range`, `put_create_only`; no `put_replace`; `unexpected_status`, the status of the last answer that was `error.UnexpectedStatus` |
| `manifest.zig` | the manifest: canonical JSON (`encode`, `decode`), its rules (`check`), its key `graph/<space>/m/<sha256>` (`put`, `read`, which refuses bytes that do not hash to the key) |
| `head.zig` | the head pointer `graph/<space>/head`: `read`, `advance` (one trunk forward, compare-and-set), `HeadCache` (2 seconds unless set) |
| `reader.zig` | `GraphReader`: `open` at the head, a cached head or a manifest digest; `get` and `scan` over a table name's layers, newest first, tombstones hiding older rows |
| `compact.zig` | leveled compaction ([docs/compaction.md](docs/compaction.md)): `plan` (pure: the trigger and the tables that go in), `jobText` and `jobId`, `run` (the merge, output tables written create-only), `replacementTables`, the result object, `compact` (all of it for one manifest) and `jobSpec` (the job, as a value) |
| `graph_tables.zig` | the build graph tables' keys and value bytes: `edgeKey`, `encodeTarget`/`decodeTarget`, `encodeEdge`/`decodeEdge`, `encodeFile`/`decodeFile`, the extension-to-language table, `dump` |
| `attrs_table.zig` | the `attrs` table's rows: `key`, `encodeNode`/`decodeNode` (a target's build file, dependencies, tests, inputs, oncall, tree modifiers and attributes) and `encodePackage`/`decodePackage` (a package's target names), the tagged `Value` tree, `max_depth` |
| `configured_table.zig` | the `configured` table's rows: `key`, `encodeNode`/`decodeNode` (the parts of a configured target's predicted key and the configured labels of its dependencies) and `encodeTarget`/`decodeTarget` (the configured node a target's build builds) |
| `validity_table.zig` | the `validity` table's rows: `key`, and `encodePackage`/`decodePackage` (a package's build file and the calls and `load()` edges its evaluation made, or the message of its failure) |
| `from_buck2.zig` | the producers: `rows` (the one builder of the rows of every table, from targets, packages, path states, loads, validity and configured rows; `HashCollision` on two names with one h64, `DuplicateRow` on a package with two validity rows), `build` (a uquery output and a checkout to `rows`), `writeBase`, `writeDelta` (changed rows and tombstones on a base manifest, for the optional tables too) |
| `verify.zig` | the verifier: Buck2's multi-query answers (`parseAnswers`) against deps, rdeps and owner read from the tables (`verify`), on a fixed `sample` |
| `graph_cmd.zig` | `buildrules graph from-buck2` and `graph check`, with Buck2 run through a seam, `graph diff` (`graph_diff.zig`) and `graph compact` (`compact.zig` over a directory store) |
| `graph_diff.zig` | the comparison of two spaces' tables `targets`, `edges` and `files` (`compare`), the page of listed differences (`parse`, `row`, `find`: docs/graph-differences.md) and the report (`run`) |
| `bulk.zig` | `Bulk`: an arena that hands every allocation to its child (so a test that fails the child's n-th allocation fails the code's n-th) |
| `capi.zig` | the C ABI (`graphstore.h`): store opens, `gs_open_head`, `gs_open_at_digest`, `gs_get`, `gs_scan`, `gs_scan_next`; the table and manifest builders (`gs_table_*`, `gs_manifest_*`); `gs_close`; codes with fixed numbers; views owned by handles |
| `fake_s3_front.zig` | the S3 front the HTTP store's tests talk to, on loopback; the module `fake_s3_front`, for the tests of a program that opens an HTTP store (`cli/`) |
| `writer.zig` | the writer behind the C ABI: `TableBuilder` (rows in key order, `KeyOrder` and `DuplicateKey` refused, written as one layer `cas/l/<sha256>` by `TableWriter`), `readLayer`, `ManifestBuilder` (`first`, `from` a parent, `setTable`, `pushLayer`, `commit` with a compare-and-set on the parent, `StaleParent`) |
| `handles.zig` | the handle table of the C ABI: a handle names a slot, its generation and the kind of object, so a closed handle is refused and never followed |

A reader reads through a callback, `read(offset, out)`, over a source of known size, so a file, a memory slice and an object-store range read
all serve it. It allocates when a table is opened (the index block) and when an iterator loads a block larger than any before (its buffer),
never per entry: keys and values are borrowed slices, valid until the next call on the same iterator (`get`: the next `get` on the table).

```zig
const table = @import("table");

var out: std.Io.Writer.Allocating = .init(gpa);
defer out.deinit();
var w = table.TableWriter.init(gpa, &out.writer, .{});
defer w.deinit();
try w.add(&table.keys.be64(1), "\x00one");
try w.add(&table.keys.be64(2), "\x00two");
try w.finish();

const src = table.MemorySource{ .bytes = out.written() };
var t = try table.Table.open(gpa, src.reader());
defer t.deinit();
const v = try t.get(&table.keys.be64(2)); // "\x00two"
```

Reading the graph of a space:

```zig
const graph = @import("graph");

var ds = graph.DirStore.init(gpa, dir);
var r = try graph.GraphReader.open(gpa, ds.store(), "main", .head); // or .{ .manifest = digest }
defer r.deinit();
const v = try r.get("deps", &graph.table.keys.be64(7)); // null: no row, or a tombstone
```

## Tests

Each scenario is a test target of its own; building `//graphstore:table` runs the format's, `//graphstore:graph` the graph's, `//graphstore:buck2_graph` the build graph tables'. `:all_unit` is every file in one program, the one the
coverage (`:coverage`, held to `coverage_floor.txt` by `:coverage_floor`) is measured on; nothing else builds it, so no library waits for it and a pull request
builds it only as the coverage (`COVERAGE_ONLY` in `ci/all.bzl`, held by `ci/coverage_only.bzl`). Why the coverage needs one program: `docs/design/zig-coverage-merge.md`.

| target | what it proves |
|---|---|
| `:T22_block_crc` | a flipped byte anywhere in a block fails with `BlockCrc`, in the magic with `BadMagic`; a matching CRC over an unknown compression byte is `UnknownCompression` |
| `:T22_sizes_and_seeks` | seeks, gets and ranges on tables of 1, 16, 17 and 10,000 entries land on the right entry at every restart and block boundary |
| `:point_read_costs_two_reads` | open reads 2 ranges, a get 1 more, another get in the same block at most 1 (counted, not timed) |
| `:key_order_refused` | an equal or smaller key is refused with `KeyOrder` and not written; the empty key, prefix keys, the empty table, one entry per block |
| `:merge_newest_wins_and_tombstone` | the newest table wins a key, a tombstone hides the older value, keys stay in order |
| `:reader_ignores_unreferenced_block` | `testdata/tbl_newer.tbl` (an extra block no handle points at) reads as `tbl_1.tbl` |
| `:fixture_roundtrip` | each golden fixture reads to its entry list and is rewritten byte for byte |
| `:table_format_doc_example` | the worked example of the format document is `testdata/tbl_1.tbl` |
| `:h64_vectors` | h64 against three SHA-256 digests; big-endian order; varint, handle and CRC-32C vectors |
| `:malformed_tables_refused` | tables with matching CRCs but a wrong structure are refused by name (`ShortFile`, `BadHandle`, `BadBlock`) |
| `:errors_propagate` | every read failure, allocation failure and short sink reaches the caller as that error, with nothing leaked |
| `:range_sources` | `MemorySource` and `FileSource` serve ranges, refuse a range past the end, pass a read error through |
| `:resolve_manifest_layers_newest_first` | at manifest N the newest delta's value wins; at N-1 a later delta is not seen; get and scan agree |
| `:tombstone_hides_older_row` | a tombstone hides the older row from get and scan; a newer write shows it again |
| `:manifest_digest_is_content` | one changed table entry is another key; a reader refuses bytes that do not hash to their key (`ManifestDigest`) |
| `:unknown_field_ignored_unknown_version_refused` | unknown fields of the manifest and the head are ignored; another `v` is `UnknownVersion`, another kind `UnknownTableKind` |
| `:malformed_manifests_refused` | each rule of the manifest, broken one at a time, is refused by name on read and on write |
| `:manifest_doc_example` | the example manifest and head of docs/manifest-and-head.md decode and encode back to their bytes |
| `:head_advances_only_forward` | the head moves one trunk at a time; of two racing writers one wins and the other stops with `HeadConflict` |
| `:reader_makes_no_other_calls` | open, get and scan make exactly the store calls the document lists, and nothing else |
| `:same_answer_from_cached_head_and_at_digest` | a cached head and its digest give the same answers; the cache lives its life and no longer |
| `:manifest_builder_sets_tables_and_layers` | a manifest builder starts as its parent at the next trunk; the schema stays sorted; layers go on top, newest first, with the size and keys of their bytes; a base only on an empty list |
| `:writer_errors_propagate` | a store failure at each call of a table's or a manifest's write is that call's error and leaves the head; a repeated commit writes nothing |
| `:dir_store_operations` | the directory store's four operations, its key refusals, and its file system failures |
| `:http_store_against_fake_front` | the HTTP store against an S3 front on loopback: signed requests, ranges, create-only puts, refusals by name |
| `:graph_errors_propagate` | a write, allocation or store failure at each point reaches the caller as that error |
| `:producer_is_deterministic` | the same uquery output and checkout give the same tables and manifest bytes, whatever the order of the JSON object |
| `:deps_rdeps_owner_match_uquery` | deps, rdeps and owner read from the tables equal Buck2's answers for the pinned input, at a base and through a delta; a missing reverse edge, a swapped edge and a wrong owner are each found; a dependent of another cell in Buck2's rdeps is not compared |
| `:delta_layered_equals_scratch` | a base plus a delta reads as a base built from scratch at the later trunk; a delta with no change writes no table; from and to the empty graph |
| `:removed_target_has_tombstone_and_reads_missing` | a target gone at the later trunk has tombstones in all five tables and reads as missing there, and as present at the base |
| `:unknown_uquery_attribute_ignored` | attributes that hold no source path of the target change no byte of `targets`, `edges`, `edges_rev` and `files`, and the node rows of `attrs` hold the rule's new ones; a new one that does hold a source path adds the path |
| `:h64_collision_fails_the_write` | two labels, or two paths, with one h64 fail with `HashCollision`, naming both |
| `:owner_of_file_in_source_directory` | the `files` row of a named file below a target's source directory lists that target, and a directory's row lists none, as Buck2's `owner()` answers |
| `:uquery_refusals` | uquery output the producer cannot read is refused by name, with what it refused |
| `:graph_table_rows` | the exact bytes of each row, the refusal of an unknown version or a cut row, labels, source paths and the state of a path in the checkout |
| `:attrs_table_rows` | the exact bytes of a node row and a package row, every tag of a value, zigzag integers; every cut, tag, flag, count, version and depth refusal by name; an allocation failure at each allocation of a decode |
| `:configured_table_rows` | the exact bytes of a node row and a target row; every cut, read kind, flag, count and version refusal by name; an allocation failure at each allocation of a decode and an encode |
| `:configured_listed_in_base_and_delta` | a graph with table `configured` lists it at version 1 and reads its other tables as one without; a delta writes its changed rows and tombstones, and a tombstone for each row when the new graph lists none; a base with another version is `BaseSchema` |
| `:validity_table_rows` | the exact bytes of an evaluated row and a failed row; every cut, operation, kind of what was seen, outcome, flag, count and version refusal by name; an allocation failure at each allocation of a decode and an encode |
| `:loads_and_validity_listed_in_base_and_delta` | a graph with table `loads` or `validity` lists it at version 1 in its sorted place and reads its other tables as one without; a delta writes its changed rows and tombstones, and a tombstone for each row when the new graph lists none; a base with another version is `BaseSchema`; an edge given twice is one row, a package given twice is `DuplicateRow`, and two loaded files, loaders or packages with one h64 are `HashCollision` |
| `:rows_from_nodes` | `rows` over the nodes of a uquery output gives the bytes `build` gives, whatever the order and the repeats of a target's deps and sources; with no checkout every path is a file with no digest; a failed read of a path's state is that error; the loads, validity and configured rows come out sorted and copied; an allocation failure at each allocation |
| `:attrs_from_uquery` | the `attrs` rows built from uquery JSON: selects, concatenations and select failures, objects that only look like them, numbers, labels of `tests`, oncall, tree modifiers, build file, dependencies in order, inputs, package rows |
| `:graph_command` | the command's output, usage errors and failures, a fake Buck2 for `check`, and the real runner against busybox |
| `:graph_compact_command` | `graph compact`'s output for a compaction that runs, one reused and one with no trigger; the head as the default manifest; every usage error by name; a library failure by its name |
| `:graph_diff_command` | `graph diff` over a directory store: its output with no page, with a page that lists the difference and with one that lists another; every usage error by name; a store, a page and a space that cannot be read by name; the same exit code when no stream can be written; an allocation refused in turn is a failure that names it |
| `:graph_diff_page` | the rows of a page of listed differences read with their lines, the table ending at the first line that is not a row; a row written by `row` read back as the difference it was made of, whatever the text; every refusal by name; a difference found by each of its five parts; an allocation failure at each allocation |
| `:graph_diff_report` | every kind of difference between two spaces, each in the order of the tables and their keys, with the counts; a page that lists some, all or none, and a stale row; a space with no head, a manifest with no table, a row that does not decode and an edge key of another length, by name; a store whose every call fails in turn; an allocation failure at each allocation |
| `:buck2_graph_errors_propagate` | an allocation, store or writer failure at each point of the producer and the verifier reaches the caller as that error |

The compaction's tests (building `//graphstore:graph` runs them too) are listed, with what each proves, in
[docs/compaction.md](docs/compaction.md#tests).

The C ABI's (`//graphstore:libgraphstore` is built behind those run in the test program; the `:c_program_*` ones and
`:ownership_doc_example_runs` compile a C program against `graphstore.h` and the built library with `zig cc` and run it, so they are
targets of their own that //ci:all builds):

| target | what it proves |
|---|---|
| `:abi_version_symbol_changes_refused_by_reader` | a caller of another ABI version is refused by both store opens before anything else; `graphstore.h` has the library's version, every code's number and one declaration per exported function (and the check reports each kind of drift) |
| `:capi_errors_propagate` | every failure reaches the caller as its code with `gs_last_error` naming it: bad arguments, store, manifest and format refusals, HTTP refusals, a full handle table, an allocation failure at every point, with nothing leaked |
| `:handle_use_after_close_returns_error_not_crash` | closed, never-given, zero and wrong-kind handles are refused by every function; a reused slot refuses its old handle; parents with open children are not closed |
| `:scan_matches_zig_api_on_fixture` | scans and gets through the C ABI return what `GraphReader` returns over the golden fixtures, at the head and at the older manifest, over every kind of range |
| `:layer_digest_equals_zig_writer_on_fixture` | the golden fixtures' rows put through the table builder give the fixtures' bytes and digests; a delta with a tombstone gives `TableWriter`'s bytes |
| `:out_of_order_put_refused` | a key below the last is `GS_E_KEY_ORDER`, and the builder and the store stay as they were |
| `:duplicate_key_refused` | the last key again is `GS_E_DUPLICATE_KEY`; the first value stays; nothing is written |
| `:stale_parent_commit_refused_head_unchanged` | of two builders from one head the second commit is `GS_E_STALE_PARENT` and writes nothing; so is an older parent, a first manifest over a head, and a head moved during the commit |
| `:abandoned_builder_leaves_no_head_change` | builders closed before their last step write nothing, the head stays, and their store is not closed under them |
| `:c_program_reads_golden_tables` | a C program reads every row of every golden fixture table through `libgraphstore.so` and gets codes, not crashes, for closed handles |
| `:c_program_writes_table_read_back_by_zig_api` | a C program writes a table and a first manifest through `libgraphstore.so`; the digests are the Zig writer's and `GraphReader` reads every row back |
| `:c_program_commit_moves_head` | a C program commits a delta from the head: the head moves to its manifest, a second builder from the same head is refused |
| `:ownership_doc_example_runs` | the C examples of docs/capi.md (reading and writing) compile with every warning an error and print what the document says |
