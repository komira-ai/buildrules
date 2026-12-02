# Compaction

Every landing adds one level-0 table to the graph of a space ([manifest-and-head.md](manifest-and-head.md)), so the manifest of each new trunk
lists one more table, and a point read looks in one more table. Compaction merges the tables of one level of one table name into the next
level and writes a manifest for the same trunk that names the merged tables in their place. The code is `compact.zig` (the module
`//graphstore:graph` re-exports it as `compact`); the command is `buildrules graph compact`.

The levels follow LevelDB's leveled compaction. Level 0 holds the landings' tables, newest first, with key ranges that overlap freely. Each
level from 1 down holds tables whose key ranges do not overlap, in ascending key order, and holds about `level_ratio` times as many bytes as
the level above it. A manifest lists the tables of a name in level order: level 0 first (newest first), then level 1, level 2 and so on. A
reader does not use the levels (it reads the tables of a name newest first), so the order is what makes a deeper level older.

## The trigger

Compaction is asked for one level at a time (`--level L`), for one table name (`--table NAME`) or for the first name of the schema whose
level `L` meets its trigger.

| level | trigger | the tables that go in |
|---|---|---|
| 0 | `--l0-tables` tables or more (default 8) | every level-0 table of the name, and the level-1 tables whose key range meets theirs |
| L, 1 and up | more than `--level-bytes` × `--level-ratio`^L bytes of tables (defaults 64 MiB and 10: 640 MiB at level 1, 6.4 GiB at level 2) | the first table of level L (its smallest keys), and the level L+1 tables whose key range meets it |

The output goes to level L+1, in tables of about `--table-bytes` of keys and values each (default 64 MiB). Since the inputs include every
table of level L+1 that meets their key range, and the outputs cover no key outside the inputs' range, level L+1 stays free of overlaps.

These numbers are defaults taken as flags, not decisions of the design: the design says only "leveled compaction triggered by table counts".
A trigger of 0 is refused (`error.BadConfig`). A manifest whose tables of a name break the level order (a level after a deeper one, or two
tables of one level of 1 and up that meet or are out of key order) is refused (`error.LevelOrder`), and compacts nothing.

`plan` is pure: it reads the manifest and nothing else, and returns the tables that go in or null when the trigger is not met.

## What the merge keeps and drops

The inputs are merged with `MergeIterator` ([table-format.md](table-format.md), "Merging tables"), newest first, so each key comes out
once, with the newest table's value. What that drops:

- an older value of a key that a newer input holds;
- a tombstone (the value `0xFF`), and with it every older value of its key in the inputs, when no table of the name below the target level
  holds the key in its range. Only such a table could still hold an older row the tombstone must hide. Otherwise the tombstone is written to
  the output and goes on hiding the rows below it, until a compaction into the deepest level that holds the key drops it.

Every other row is written, so a reader of the new manifest gets the answers a reader of the old one gets.

The merge holds one data block per input table in memory, and one output table: an output table's bytes are hashed to name it before it is
written, at `cas/l/<sha256>`, create-only. A key that exists already holds the same bytes, so `Exists` is success.

## Nothing is deleted

The compaction writes new objects only: the output tables, the replacement manifest and the result object, each create-only. It does not
delete an input table, rewrite one, or move the head. So:

- a reader that holds the old manifest reads exactly what it read before, during the merge and after it. The test
  `:read_during_merge_equals_read_after_cut` reads 200 keys and 20 scans at nine trunks after every output table is written, and again after
  the replacement manifest is written;
- every retained manifest keeps resolving, and a row it sees stays in a table it lists. The caller passes the retained manifests
  (`--retain`; for example the head, the last 1,000 landings, the bases of open worktrees and the releases); the command checks that each one
  resolves before it writes anything, and that is all it does with them, because it deletes nothing.

Deleting the tables no retained manifest lists any more is a separate retention step. It needs the retained set, since a reader that holds
an old manifest still reads that manifest's tables.

## The cut

The replacement manifest has the trunk, parent trunk, parent manifest and schema of the manifest compacted, and its tables with the inputs
taken out and the outputs put in, in level order, where the name's first table was. Tables of other names keep their places. Only the last
table of a name can be a `base`: an output is the base when every table of the name went in and one table came out; a table that is no
longer the last of its name is listed as a `delta`.

The trunk record of trunk N names the manifest written when N landed, and trunk records do not change. So the replacement manifest of N is
read by a reader that is given its digest, and becomes the head's only when the landing worker moves the head forward through it: the next
landing builds its manifest on the replacement. The compaction does not write the head. Serving old trunks from a compacted manifest is a
retention decision, not this command's.

## The job

A compaction runs as a job. Its id is the SHA-256 of this text, `jobText`:

```
kgcompact 1
space <space>
table <table name>
level <target level>
table_bytes <output table size>
in <sha256 of input table>        one line per input, in manifest order
below <sha256 of deeper table>    one line per table below the target that meets the inputs' range, in manifest order
```

The first line carries the compactor version (`compactor_version`): a compactor that writes other bytes for the same inputs has another
version, and so other ids. Everything else that decides the output bytes is in the text too: the table name, the inputs and their order, the target level,
the output table size, and the deeper tables that decide which tombstones go. So two requests for the same compaction have the same id and
the same output, whichever manifest they came from, and a scheduler that keys jobs by the id runs one of them. The space is in the text
because the result object and the replacement manifest are kept under it. The trunk and the manifest's digest are not: a later trunk that
still lists the same tables asks for the same job.

A job scheduler takes ids of 1 to 63 bytes of letters, digits, `.`, `_` and `-` (the jobscheduler repository, `crates/js-types/src/job_id.rs`,
`MAX_JOB_ID_LEN`), and a hex SHA-256 is 64 digits. The id a job is submitted under (`schedulerId`) is `gc-` and the first 60 hex digits; the
result object is keyed by all 64.

The result object, `graph/<space>/compacted/<64 hex digits of the job id>`, is written last, create-only:

```json
{"from":"<manifest compacted>","job":"<job id>","manifest":"<replacement manifest>","v":1}
```

Canonical as the manifest is; a reader ignores unknown fields and refuses a `v` other than 1. A run that finds the result object of its job
with `from` equal to its own manifest returns its `manifest` and writes nothing. A run of the same job from another manifest (the same
tables, a later trunk) merges again: its output tables are there already, byte for byte, so it writes only its own replacement manifest and
leaves the result object as it is.

`jobSpec` builds what a submitter hands the scheduler, as a value: the id, the job id, the command with every flag written out (so the job
does what its id names whatever the defaults become), and the input tables (key, SHA-256, size). Submitting it is not part of this code.

## Determinism

The output is a function of what the job id names. The merge's order is the inputs' order; the table writer's bytes depend on the entries
only; an output table is closed at the first entry that brings its keys and values to `table_bytes`; the manifest's JSON is canonical. No
clock, no random number and no hash map order reaches the bytes. `:two_compactors_same_input_same_bytes` runs one job in two stores, compares
the bytes, and pins the job id and the replacement manifest's digest of a seeded input.

## The command

```
buildrules graph compact --store DIR --level L [--space NAME] [--at DIGEST] [--table NAME] [--retain DIGEST]...
                         [--l0-tables N] [--level-bytes N] [--level-ratio N] [--table-bytes N]
```

| flag | meaning |
|---|---|
| `--store DIR` | the object store: a directory store at `DIR` |
| `--space NAME` | the space; default `main` |
| `--level L` | the level to compact |
| `--at DIGEST` | the manifest to compact (64 hex digits); default: the manifest the head names |
| `--table NAME` | the table name; default: the first name of the schema whose trigger is met |
| `--retain DIGEST` | a manifest that must stay readable; repeat for each, as many as needed |
| `--l0-tables N` | the level-0 trigger, default 8 |
| `--level-bytes N`, `--level-ratio N` | the trigger of level L: more than N × ratio^L bytes; defaults 67108864 (64 MiB) and 10 |
| `--table-bytes N` | the size an output table is closed at, default 67108864 (64 MiB) |

It is the third subcommand of `buildrules graph`, beside `from-buck2` and `check` ([build-graph-tables.md](build-graph-tables.md)), in
`graph_cmd.zig`. It prints one line of JSON, `{"job":"<hex>","manifest":"<hex>","reused":false}`, or `{"job":null}` when the trigger is not
met. Exit codes: 0 ok; 1 refused or failed, with the error's name (`buildrules: graph: NotFound`); 2 usage, naming the flag.

## Tests

| target | what it proves |
|---|---|
| `:plan_triggers_by_count` | 7 level-0 tables are no plan and 8 are; the level-1 tables that meet level 0 go in and the others do not; the byte trigger of level 1 and up and its overlap rule; refusals by name |
| `:read_during_merge_equals_read_after_cut` | every retained trunk reads the same after each output table is written and after the cut; the replacement manifest reads as the manifest it replaces |
| `:compaction_keeps_row_visible_to_retained_trunk` | a row a retained trunk sees is still read there after the compaction dropped it from the output; a retained manifest that does not resolve stops the command before it writes |
| `:compaction_drops_shadowed_row_when_no_trunk_needs_it` | an older value under a newer one, and a tombstone with nothing below it, are not in the output |
| `:tombstone_survives_until_bottom_level` | a tombstone stays while a deeper table may hold its key, and goes at the deepest level |
| `:two_compactors_same_input_same_bytes` | one job in two stores writes the same bytes, pinned; a second run finds the result and writes nothing |
| `:job_id_is_digest_of_input_list` | the id is the SHA-256 of `jobText`; reordering or adding an input, or changing the table name, level, table size, space or tables below, changes it |
| `:leveled_levels_stay_non_overlapping` | 500 seeded landings with compaction after each keep every level of 1 and up free of overlaps and every read equal to a model |
| `:job_spec_has_id_argv_and_input_tables` | the job spec's id, command and input tables, as a value |
| `:compaction_errors_propagate` | a store or allocation failure at each step reaches the caller with nothing leaked; the result object's refusals; the replacement manifest's rules |
| `:graph_compact_command` | the command's JSON line for a compaction that runs, one reused and one with no trigger; `--at` and the head; each usage error and library failure by name; an allocation failure anywhere is exit 1 |
