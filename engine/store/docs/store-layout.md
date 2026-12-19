# The store's layout

A build keeps what it made in an object store (graphstore's `ObjectStore`: whole objects by key, a create-only write, no listing and no
delete). A local directory is one store (graphstore's `DirStore`, a key's segments its path); the farm's is another. `records.zig` reads and
writes the records of a build through that interface. This page says where each object is, who can read it, and the bytes of the target
result record.

## Keys

| key | what | written by |
|---|---|---|
| `cas/l/<sha256>` | a blob: bytes named by their SHA-256, in lowercase hexadecimal | `put_blob`, and the capture of a working tree (engine/client/capture.zig) |
| `trees/<sha256>` | a folder record of a tree (`tstr.zig`), named by the SHA-256 of its bytes | the capture of a working tree, and the action executor for a directory output (engine/job/executor.zig) |
| `ns/shared/tr/<target key>` | the target result record of a final target key, in the shared namespace | `put_target_result` |
| `ns/shared/ac/<action key>` | the action cache record of an action key (engine/key/docs/action-cache.md), in the shared namespace | `put_ac` |
| `ns/private/<principal>/tr/<target key>` | the target result record of a final target key, in a principal's private namespace | `put_target_result` |
| `ns/private/<principal>/ac/<action key>` | the action cache record of an action key, in a principal's private namespace | `put_ac` |

A key's digest is 64 lowercase hexadecimal digits. Every write is create-only.

## Namespaces

A record is kept in a namespace: the shared one, or the private one of a principal. A principal is a name that is one segment of a key: 1
to 128 lowercase ASCII letters, digits, `-`, `_` and `.`, not starting with `.` (`Principal.init`; every read and write checks it again, so
a name that would reach another namespace's keys is refused, `BadPrincipal`). Lowercase only, so that on a store whose names ignore case (a
directory on such a file system) two principals never share one namespace.

- A write goes to the namespace its caller names. Which one a job names is the cache write rules' choice, made by the job, not here.
- A lookup in the shared namespace reads the shared namespace only. A shared lookup never reads a private namespace.
- A lookup in a principal's private namespace reads that namespace, then the shared one. A principal never reads another principal's
  namespace.

So a private record is seen by its own principal alone. A lookup says which namespace its record was read from.

Blobs and folder records are not in a namespace. Each is named by the SHA-256 of its bytes, so it answers for no other bytes whoever wrote
it, and a record of any namespace can name it. So whoever reads the store can tell whether it holds the blob of a digest they already know,
whichever namespace's record named it; what a private namespace keeps apart is its records.

## Hits and misses

A record is a hit only when the store holds every blob it names; one whose blob is gone is a miss, and the lookup goes on to the next
namespace it reads. For a target result record those blobs are its providers' blob, each file output's blob, each directory output's folder
records and the blobs of the files below them; for an action cache record, ac_record.zig's `blobs_missing` (its outputs', its stdout's and
its stderr's). A blob is held when its object is at least as long as its size; the blob of size 0 has no object and is always held.

What is not a miss, and is refused by name: bytes that are not a record (as each format's `decode` refuses them), a record whose own key
is not the key it was read under (`KeyMismatch`), and any error of the store, which is given unchanged. A lookup of a predicted target key
is refused (`PredictedKey`): a predicted key is never stored.

## Writes

- `put_blob` computes the SHA-256 of the bytes and writes them as `cas/l/<sha256>`. A blob already there holds the same bytes, so a second
  write of it does nothing. The blob of size 0 is not written.
- `put_target_result` writes the record of a final key. A predicted key is refused (`PredictedKey`), as is a record of another key
  (`KeyMismatch`) or one out of its form (`NotCanonical`); nothing is written for them.
- `put_ac` writes an action cache record under its own key; one out of its form is refused (`NotCanonical`).

A record already under its key stays: the write answers `existed` and writes nothing, so the first of two jobs that build one key gives
the result.

`get_blob` reads a blob's bytes, or nothing when the store does not hold it; bytes whose SHA-256 is not the blob's are refused
(`BlobWrongDigest`).

## The target result record

`tr_record.zig` writes and reads the record (`TRR`, version 1): what building one configured target gave. An anon target's result is the
same record under the key of an anon target (engine/key/docs/target-key.md, "The key of an anon target"), written by engine/job's
`anon_results.zig`: no test result keys, and a validity set of no calls.

```
"TRR" version(1)
key (32 bytes: the final target key it answers)
providers (blob: the provider collection, in the provider format, docs/provider-format.md)
outputs (count, then each: name string, kind byte and what it says, as an action cache record's outputs)
    1 file:       mode u16 big endian, blob
    2 directory:  the digest of its root's folder record (32 bytes)
    3 symlink:    its target (string)
actions (count, then each action key: 32 bytes)
tests (count, then each test result key: 32 bytes)
calls (count, then each: op byte, path string, what it saw)        the validity set's calls of the package
    op:   1 read, 2 list, 3 stat, 4 digest
    saw:  1 and a digest (32 bytes), 2 (the digest was unknown), 3 and a class (string)
reads (count, then each: path string, what it saw)                 the validity set's reads of the key
    saw:  1 file, 2 directory or 3 other, and a digest (32 bytes); or 4 and a class (string)
engine (string: the version of the engine that built it)
blob: size (varint), sha256 (32 bytes)
```

A count, a size and a string's length are unsigned LEB128 varints in their shortest form. A class is the name of engine/tree's `Class`
(`not_found`, `symlink`, ...), so a reader keeps it whatever its place in the enum.

The bytes are canonical: one record has one encoding. The outputs are sorted by name, bytewise, each name once, each a path below the
project's root; a mode has no bit above 07777; a blob of size 0 has the SHA-256 of nothing; the action keys and the test result keys are
each sorted bytewise, each once. The calls and the reads keep the order the validity set has them in, the order the evaluation made them.
`decode` refuses what is not that form, each by name (`BadMagic`, `UnsupportedVersion`, `Truncated`, `TrailingBytes`, `NonMinimalVarint`,
`VarintOverflow`, `UnknownValue`, `ModeTooLarge`, `Unsorted`, `BadPath`, `NotEmptyDigest`); `encode` refuses a record that breaks those
rules (`NotCanonical`), so every record it writes reads back.

The SHA-256 of a record's bytes (`digestOf`, and the `digest` of a lookup's hit) is what a dependent's target key takes as this target's
result (engine/key/docs/target-key.md): a dependency built again to the same record leaves its dependents' keys the same.

### Golden files

`testdata/trr1_file.hex`, `trr1_directory.hex` and `trr1_validity.hex` hold three records: one file output and one action; a symlink, a
directory and an empty executable file with two actions, a test result and one call; and no output with two test results and a validity
set of each kind of call and read. Each line is a few bytes in hex and, after a `#`, what they are. They are written by hand, never made by a
script, and `tr_record_golden_test.zig` checks them both ways: a change that changes the bytes of version 1 turns them red.

### Versions

The record is version 1, the first. The reader refuses every other version by name (`UnsupportedVersion`). A later version is a new version
byte; version 1's bytes keep their meaning.
