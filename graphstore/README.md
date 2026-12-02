# graphstore

The graph table library: one Zig implementation of the KGTBL001 table format, writer and reader both. A graph table is an immutable sorted
map from byte keys to byte values in one `.tbl` file (data blocks, one index block, a 48-byte footer), after LevelDB's table layout. The
format, byte by byte, with a worked example and every difference from LevelDB: [docs/table-format.md](docs/table-format.md).

The module is `//graphstore:table` (`table.zig`); it depends on the Zig standard library only.

| file | what |
|---|---|
| `table.zig` | the format constants and encodings; `TableWriter` (keys strictly ascending, `error.KeyOrder` otherwise; blocks go to a `std.Io.Writer` sink as they fill); `Table` (`open` = two range reads, `get` = at most one more) and `Iterator` (`seek`, `range [start, end)`, `next`); the range sources `MemorySource` and `FileSource` |
| `merge.zig` | `MergeIterator`: N tables as one stream, newest table first; the newest entry of a key wins; a tombstone (the value `0xFF`) is returned as a tombstone |
| `keys.zig` | key helpers: `h64` (first 8 bytes of SHA-256), `be16`, `be32`, `be64` |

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

## Tests

Each scenario is a test target of its own; building `//graphstore:table` runs them all. `:all_unit` is every file in one program, the one the
coverage (`:coverage`, held to `coverage_floor.txt` by `:coverage_floor`) is measured on.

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
