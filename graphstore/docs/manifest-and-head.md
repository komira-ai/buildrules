# The graph manifest and the head pointer

The graph of a space is a set of tables in the KGTBL001 format ([table-format.md](table-format.md)) kept in an object store. A space is the
trunk of one repository. Two kinds of object say which tables make up the graph at a trunk:

- the **manifest** of each trunk: immutable and content addressed. It lists the tables a reader at that trunk reads, newest first;
- the **head pointer** of the space: the only object that changes. It names the newest trunk and that trunk's manifest.

A reader needs nothing but the store. It reads the head (or is given a manifest digest), then the manifest, then ranges of the tables the
manifest lists. It never lists a bucket and calls no other service. The code is `graph.zig` (the module `//graphstore:graph`), with
`manifest.zig`, `head.zig`, `reader.zig`, `object_store.zig` and `http_store.zig`.

## Objects and keys

| key | object | written by | changes |
|---|---|---|---|
| `graph/<space>/m/<sha256>` | the manifest whose bytes have that SHA-256 (64 lowercase hex digits) | the landing worker, once per trunk commit; the compaction job | never (create-only) |
| `graph/<space>/head` | the head pointer | the landing worker | forward, one trunk at a time |
| the `key` of each table of a manifest (for example `cas/l/<sha256>`) | a `.tbl` file | the landing worker and the compaction job | never (create-only) |
| `graph/<space>/compacted/<job id>` | the result of a compaction job ([compaction.md](compaction.md)) | the compaction job | never (create-only) |

Every CLI reads; only the landing worker moves the head. A manifest is written by the landing worker, once per trunk commit, and by the
compaction job, which writes a replacement manifest for the trunk it compacted ([compaction.md](compaction.md)). `<space>` is a name: 1 to 64 ASCII letters, digits, `-`, `_` and
`.`, not starting with `.`. A key is at most 512 bytes of `/`-separated segments; a segment is not empty, does not start with `.`, and is made
of ASCII letters, digits, `-`, `_` and `.`, so a key is never absolute, never has `..`, and needs no escaping in a URL.

The manifest's digest is also what the trunk record of trunk N will carry. The trunk record is not written here. Until it is, a caller that
wants trunk N exactly passes N's manifest digest. `at_trunk(N)` comes with the trunk record.

## The manifest

Canonical JSON: keys sorted bytewise, no whitespace, integers in decimal, byte keys and digests as lowercase hex, `v` = 1. One example, the
manifest of trunk 42 of a space with two tables, `deps` (a base and a delta on it) and `targets` (a base):

```json
{"parent_manifest":"0c9ccc654409ef53c3948878a55fb30bc5777ad7424124d472a3f953bfc85961","parent_trunk":41,"schema":{"deps":1,"targets":2},"tables":[{"first_key":"0000000000000007","key":"cas/l/58d589bdae2c1490eed36cd70ecdc4c34bdc86639af1fa56a663d89fa1a75763","kind":"delta","last_key":"00000000000003e8","level":0,"name":"deps","sha256":"58d589bdae2c1490eed36cd70ecdc4c34bdc86639af1fa56a663d89fa1a75763","size":4211},{"first_key":"0000000000000001","key":"cas/l/b0e0b3118fb1cbc84cad49f277962e4a445696204611f643a1505d193bc40ca9","kind":"base","last_key":"0000000000002710","level":1,"name":"deps","sha256":"b0e0b3118fb1cbc84cad49f277962e4a445696204611f643a1505d193bc40ca9","size":1048977},{"first_key":"0000000000000001","key":"cas/l/9dd743fb44fa46ea0538b5fbd7a977a13033608e57b35c2e24d9d0fadf3b7a0b","kind":"base","last_key":"0000000000002710","level":1,"name":"targets","sha256":"9dd743fb44fa46ea0538b5fbd7a977a13033608e57b35c2e24d9d0fadf3b7a0b","size":524411}],"trunk":42,"v":1}
```

Its digest, and so its key in space `main`, is `graph/main/m/e3603bde79dbe872590a8fe7b25f48af1223db33f5eedc21fea5cbec1e8eb847`. The test
`:manifest_doc_example` decodes this block, checks the fields, and encodes it back to the same bytes.

| field | type | meaning |
|---|---|---|
| `v` | integer | the layout version: 1 |
| `trunk` | u64 | the trunk this manifest is the graph of |
| `parent_trunk` | u64 or null | the trunk of the manifest this one was made from; below `trunk` |
| `parent_manifest` | digest or null | that manifest's digest; null exactly when `parent_trunk` is |
| `schema` | object: table name to u32 | the schema version of each table name; every table's `name` is listed |
| `tables` | array, newest first | the tables a reader at this trunk reads |
| `tables[].name` | name | the table it is a layer of |
| `tables[].level` | u32 | its level (carried for compaction; a reader does not use it) |
| `tables[].key` | key | the object key of the `.tbl` |
| `tables[].sha256`, `tables[].size` | digest, u64 | of the `.tbl` bytes; a reader uses `size` as the object's size and reads no HEAD |
| `tables[].first_key`, `tables[].last_key` | hex | the smallest and largest row keys; `first_key <= last_key` |
| `tables[].kind` | `base` or `delta` | a base holds every row of its name; a delta the rows changed since the next older table, tombstones included |

A base is the oldest table of its name: no table of the same name follows it. A name may have deltas and no base (a table that started
empty). A reader does not hash a whole table: the key names it and each block has its CRC-32C (table-format.md).

**What a reader refuses, by name.** Bytes that do not hash to the digest they were read under: `error.ManifestDigest`. A `v` that is a
number other than 1: `error.UnknownVersion`. A `kind` other than `base` or `delta`: `error.UnknownTableKind`. Anything else that breaks the
layout or the rules above (not JSON, a repeated field, a missing or mistyped field, a bad name, key or hex string, a parent trunk not below
the trunk, a schema not in order, a table whose name the schema lacks, a base followed by an older table of its name):
`error.BadManifest`. `parent_trunk` and `parent_manifest` may be missing, which reads as null.

**What a reader ignores.** Any field it does not know, at the top and in a table. A later writer adds a field without changing `v`; a change
that an old reader would misread (a new meaning of a field, a new kind of table, a new key layout) takes `v` = 2, which an old reader refuses
rather than misreads.

## The head

```json
{"manifest":"e3603bde79dbe872590a8fe7b25f48af1223db33f5eedc21fea5cbec1e8eb847","trunk":42,"v":1}
```

Canonical as the manifest is. A reader ignores unknown fields and refuses a `v` other than 1 (`error.UnknownVersion`), as above.

**Moving it** (`head.advance`, the landing worker). The writer reads the head and its bytes' SHA-256 (the tag), then:

| head now | the writer's trunk | result |
|---|---|---|
| none | any | the head is created, create-only |
| N | N, the same manifest | `unchanged`, nothing written |
| N | N, another manifest | `error.HeadConflict` |
| N | N + 1 | replaced with `put_replace` over the tag it read |
| N | below N | `error.HeadBehind` |
| N | above N + 1 | `error.HeadGap` |

When the create or the replace loses a race (`Exists`, `Conflict`: the head changed after it was read), the writer reads the head once more.
If the head is now exactly what it meant to write, that is `unchanged`; anything else is `error.HeadConflict`. It never writes over a head it
did not read, so two landing workers for one trunk cannot both win and the head never goes back.

**Caching it.** A reader that reads the head for each query may keep it for a cache life: `HeadCache`, 2 seconds unless the caller sets
`life_ns`, on a clock the caller can give. Within that time a query sees the same head; a query that must see a given trunk opens the reader
at that trunk's manifest digest (`At.manifest`), and gets the same answers a reader at the head gets while the head names that manifest.

## Reading

`GraphReader.open(gpa, store, space, at)` with `at` = `.head` (read the head now), `.cached_head` (a `HeadCache`) or `.manifest` (a digest).

| step | store calls |
|---|---|
| resolve `at` | one `get` of the head; none with a digest or a fresh cached head |
| the manifest | one `get` |
| each table a read needs, once | two `get_range`s: the footer, then the index block |
| `get(name, key)` | one `get_range` (a data block) for each table of `name`, newest first, whose `[first_key, last_key]` holds `key`, until one has the key |
| `scan(name, start, end)` | one `get_range` per table of `name` whose key range meets `[start, end)` to start, then one per data block read |

`get` returns the value of the newest table that has the key, with its version byte, or null when that value is a tombstone (the single byte
`0xFF`) or no table has the key. `scan` merges the tables with the newest winning and leaves tombstones out. A table name the schema does not
list is `error.UnknownTable`.

## The object store

```zig
pub const ObjectStore = struct {
    pub fn get(s, gpa, key) ![]u8;                                 // NotFound
    pub fn get_range(s, key, offset, out: []u8) !void;             // NotFound, ShortRead
    pub fn put_create_only(s, key, bytes) !void;                   // Exists
    pub fn put_replace(s, key, bytes, if_match: Tag) !void;        // NotFound, Conflict
};
```

`Tag` is the SHA-256 of the bytes the writer read: a replace succeeds only while the key still holds those bytes. A store compares it in one
step with the write.

| store | `get` | `get_range` | `put_create_only` | `put_replace` |
|---|---|---|---|---|
| `DirStore` (files under a directory) | yes | yes | yes: a temporary file linked to the name, which fails if the name exists | yes: under an exclusive lock on the key's lock file, compare, then rename a temporary file over the name |
| `HttpStore` (an S3 front, path-style, SigV4 or anonymous) | `GET` | `GET` with `Range: bytes=a-b`, answered 206 | `PUT` with `If-None-Match: *`; 412 is `Exists` | no: `error.Unsupported`, nothing sent |

The HTTP store does no conditional replace because tierstore's S3 front does not take one: its scoped keys never replace, and a put with
`If-Match` is not a replace there. So a head kept behind that front cannot move. Until the front or the design changes, the head of a space
lives in a store that replaces (a `DirStore`, or another implementation of `put_replace`).

## Compatibility

The manifest and the head are new formats with `v` = 1; nothing older reads them. The rules for later changes are the ones above: add a
field and an old reader ignores it; change a meaning and raise `v`, which an old reader refuses by name. The tests that hold this are
`:unknown_field_ignored_unknown_version_refused` and `:manifest_doc_example`.
