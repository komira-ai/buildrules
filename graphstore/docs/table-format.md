# The KGTBL001 graph table format

A graph table is an immutable, sorted map from byte keys to byte values, stored as one `.tbl` file. A table is written once, in key order, and
never changed; a newer table shadows an older one key by key (see "Merging tables"). The layout follows LevelDB's table layout; every
difference from it is listed under "Differences from LevelDB". The one implementation, writer and reader, is `graphstore/table.zig` (Zig).

## Layout

    <start of file>
    [data block 0]
    [data block 1]
    ...
    [data block N-1]
    [index block]
    [footer]          48 bytes, the last 48 bytes of the file
    <end of file>

A **block handle** names a block: its `offset` from the start of the file and the `size` of its contents (the trailer not counted), each a
varint. A **varint** is LevelDB's (and protobuf's) unsigned integer: 7 bits per byte, the lowest group first, the high bit set on every byte
but the last; at most 10 bytes for a u64.

Every **block** is its contents followed by a 5-byte trailer:

    contents:     entries, then restarts: u32 LE[num_restarts], then num_restarts: u32 LE
    trailer:      compression type: 1 byte (0 = none; the only type of v1)
                  crc: u32 LE, the CRC-32C (Castagnoli) of the contents and the compression type byte

An **entry** is

    shared:       varint   bytes of the key shared with the previous entry's key
    unshared:     varint   bytes of the key that follow
    value_len:    varint
    key suffix:   unshared bytes
    value:        value_len bytes

Every 16th entry of a data block (entries 0, 16, 32, ...) is a **restart**: it has `shared = 0`, so its key is stored whole, and its offset in
the block is in the restart array. A reader finds a key with a binary search over the restart keys and a scan of at most 16 entries from
there. An empty block (the index block of an empty table) has one restart, at offset 0.

A **data block** holds entries in strictly ascending bytewise key order, and every key of a data block is above every key of the block before
it. The writer closes a data block once its contents reach 64 KiB (`Options.block_size`; a smaller size is used by tests and one fixture, the
reader accepts any). Values are bytes; see "Values" for the rule callers follow.

The **index block** has one entry per data block, in file order. Its key is the last key of that data block; its value is the data block's
handle. Every index entry is a restart (`shared = 0`, a restart offset for each entry), so the reader binary-searches the index without
rebuilding keys.

The **footer** is the index block's handle, zero-padded to 40 bytes, then the 8 ASCII bytes `KGTBL001`: 48 bytes in all.

## Reading

`Table.open` reads the footer (one range read of 48 bytes), then the index block (one range read of its size plus 5): two reads. A point
lookup (`get`) binary-searches the in-memory index for the first index key at or above the key and reads that one data block: one read, none
when the key is above every key. A range scan `[start, end)` reads the data blocks it crosses, one read each. The reader reads through a
callback, `read(offset, out)`, over a source of known size: a file, a memory slice and an object-store range GET all fit it.

A reader never allocates per entry: keys and values it returns are slices of its block buffer, valid until the next call on the same iterator
(for `get`, the next `get` on the same table).

## What a reader refuses and what it ignores

Refused, by name:

| error | when |
|---|---|
| `ShortFile` | the file is shorter than the 48-byte footer |
| `BadMagic` | the last 8 bytes are not `KGTBL001` |
| `BlockCrc` | a block's CRC-32C does not match its contents and type byte |
| `UnknownCompression` | a block whose CRC matches has a compression type other than 0 |
| `BadHandle` | a handle (footer or index value) does not decode, or its block and trailer do not end before the footer |
| `BadBlock` | under a matching CRC: a block shorter than its restart count, with no restart or more restarts than it holds, an entry whose varints or lengths run past the entries, a shared prefix longer than the previous key, or an index entry that is not a whole-key restart |

The CRC is checked before anything else in a block is read, so corruption of a block never reads as data. The footer has no CRC: a corrupted
magic is `BadMagic`, and a corrupted handle points at bytes whose CRC does not match (or outside the data area, `BadHandle`).

Ignored, so that a later writer can add to the format without breaking this reader (additive change only; any other change needs a new magic):

- **Bytes no handle points at.** The reader reads only the footer, the index block and the data blocks the index names. A later writer may
  put new blocks anywhere before the footer, for example between the last data block and the index block (`testdata/tbl_newer.tbl` is such a
  table); this reader never sees them.
- **The footer after the index handle.** The bytes between the end of the index handle and the magic are written as zeros and not read: a
  later writer may put a second handle there (for a block of a new kind) and this reader still finds the index.
- **Bytes of an index value after the handle.** A later writer may add fields after the two varints.

## Keys

Keys order bytewise. Callers build them from parts so that bytewise order is the order they want:

- **Integers are big-endian**, fixed width (`keys.be16`, `keys.be32`, `keys.be64`): bytewise order is then numeric order.
- **A hashed part is h64**: the first 8 bytes of the SHA-256 of the bytes, which as a big-endian u64 is the h64 value (`keys.h64`). This is
  fixed here, because a different hash would rewrite every key that holds one. Vectors: h64("") = `e3b0c44298fc1c14`, h64("abc") =
  `ba7816bf8f01cfea`, h64("hello") = `2cf24dba5fb0a30e`.
- **Collisions.** Two different inputs with one h64 make one key. The table cannot tell them apart: equal keys are the same key to it. So the
  check is where the input is known: a caller that builds a key from an h64 stores the hashed input in the value, and the merge that lands new
  entries into existing tables compares the stored input on an equal key and fails with an error instead of overwriting.

Within one table keys are unique and strictly ascending: the writer refuses an equal or smaller key with `error.KeyOrder`.

## Values

The format has no flag for deletes, so callers follow one rule, fixed here:

- every **live** value starts with the version byte `0x00`;
- a **tombstone** (a deleted key) is a value of exactly the one byte `0xFF`.

The table stores either as bytes. `MergeIterator` reports a value of exactly `0xFF` as kind `tombstone` and every other value as `live`.

## Merging tables

`MergeIterator` reads N tables as one sorted stream. Its sources are given newest first. On a key that more than one table holds, the newest
table's entry is returned and the older ones are skipped; a tombstone is returned as a tombstone (so the older values under it stay hidden, and
a compaction can keep it).

## Compression

None in v1: the compression type is always 0 and any other value is refused. Whether a later version compresses blocks is decided by a later
measurement of table sizes; it would be a new compression type, which this reader refuses by name rather than misreads.

## Worked example: `testdata/tbl_1.tbl`

The table of one entry, key `key00000`, value `00 76 30 30 30 30 30` (the version byte, then `v00000`): 105 bytes. A test
(`//graphstore:table_format_doc_example`) reads the bytes of this block and compares them with the fixture.

```hex
00 08 07                            # data block at 0: entry 0: shared 0, unshared 8, value length 7
6b 65 79 30 30 30 30 30             # key suffix: "key00000"
00 76 30 30 30 30 30                # value: 00 (live version byte) "v00000"
00 00 00 00                         # restart offset 0 (u32 LE)
01 00 00 00                         # restart count 1 (u32 LE); the contents end here: 26 bytes
00                                  # trailer: compression type 0 (none)
a9 e4 9e 1c                         # trailer: CRC-32C of the 26 bytes and the type byte (u32 LE)
00 08 02                            # index block at 31: entry 0: shared 0, unshared 8, value length 2
6b 65 79 30 30 30 30 30             # key: "key00000", the last key of the data block
00 1a                               # value: the data block's handle: offset 0, size 26 (varints)
00 00 00 00                         # restart offset 0
01 00 00 00                         # restart count 1; the contents end here: 21 bytes
00                                  # trailer: compression type 0
23 02 dd 84                         # trailer: CRC-32C
1f 15                               # footer at 57: the index block's handle: offset 31, size 21 (varints)
00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 # zero padding to 40 bytes
00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 #
00 00 00 00 00 00                               #
4b 47 54 42 4c 30 30 31             # magic "KGTBL001"
```

## Golden fixtures

`graphstore/testdata/` holds tables a test writes again from their entry lists and compares byte for byte (`//graphstore:fixture_roundtrip`).
Entry i of the lists has the key `key` followed by i in five zero-padded digits and the value `0x00` followed by `v` and the same five digits
(entry 0: `key00000` -> `00 v00000`).

| file | entries | block size | what it holds |
|---|---|---|---|
| `tbl_1.tbl` | 0 | 64 KiB | one data block of one entry (the worked example above) |
| `tbl_16.tbl` | 0..15 | 64 KiB | one data block, one restart |
| `tbl_17.tbl` | 0..16 | 64 KiB | one data block, two restarts (entry 16 is the second) |
| `tbl_multi_block.tbl` | 0..299 | 1 KiB | four data blocks |
| `tbl_newer.tbl` | 0 | 64 KiB | `tbl_1.tbl` with one more block, a block of the entry `meta` -> `x`, between the data block and the index block; no handle points at it |

## Differences from LevelDB

Compared with LevelDB's `doc/table_format.md` (quoted by section) and the block format of its `table/block_builder.cc`:

1. **No meta blocks and no metaindex block.** LevelDB, "File format", item 2: "After the data blocks we store a bunch of meta blocks." and
   item 3: "A \"metaindex\" block. It contains one entry for every other meta block". A KGTBL001 table has data blocks, the index block and the
   footer only; no filter block ("\"filter\" Meta Block") and no stats block ("\"stats\" Meta Block").
2. **The footer holds one handle and a text magic.** LevelDB, item 5: the footer is `metaindex_handle`, `index_handle`, "zeroed bytes to make
   fixed length (40==2*BlockHandle::kMaxEncodedLength)" and "magic: fixed64; // == 0xdb4775248b80fb57 (little-endian)". Here the 40 bytes
   hold the index handle alone, then zeros, and the magic is the ASCII `KGTBL001`. The footer is 48 bytes in both.
3. **An index key is the block's last key.** LevelDB, item 4: "the key is a string >= last key in that data block and before the first key in
   the successive data block" (the writer shortens it). Here it is exactly the last key, so a reader can tell from the index alone that a key
   is above every key of the table.
4. **The block CRC is stored as computed.** LevelDB's trailer holds the CRC-32C of the contents and type byte "masked" (rotated and offset,
   `crc32c::Mask` in `table/format.cc`); here the trailer holds the plain CRC-32C.
5. **No compression.** LevelDB's compression type 1 is Snappy (and later types follow); here only 0 exists and any other type is refused.
6. **Entry lengths are varint64.** LevelDB's `block_builder.cc` writes `shared`, `non_shared` and `value_length` as varint32; here they are
   varints of up to 10 bytes. For lengths below 2^32 the bytes are the same.
7. **One fixed order, unique keys.** LevelDB tables take a pluggable comparator, and a database stores internal keys (the user key, a sequence
   number and a type). Here the order is bytewise, keys are the caller's own and strictly ascending, and a key appears at most once per table.
8. **Deletes are values.** A LevelDB database marks a delete in the internal key's type (`kTypeDeletion`); here a delete is the value `0xFF`
   by the callers' contract ("Values").
9. **Unreferenced bytes are part of the contract.** LevelDB's reader also follows handles only; here that is a rule a later writer relies on
   ("What a reader refuses and what it ignores").

The same as LevelDB: the entry encoding and prefix compression, a restart every 16 entries in a data block and at every entry of the index
block, the restart array and count at the end of a block, an empty block's single restart at 0, the 5-byte block trailer (type byte and a
CRC-32C over the contents and the type byte), the block handle (varint offset, varint size without the trailer) and the 48-byte footer at the
end of the file.
