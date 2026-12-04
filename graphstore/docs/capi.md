# The C ABI of the graph reader and writer

`libgraphstore.so` exports the graph reader and writer of [manifest-and-head.md](manifest-and-head.md) as C functions, so a program in
another language, such as a Mojo program, reads and writes graph tables through the one Zig implementation of the format instead of a
second one. It opens a store, opens a reader of a space at its head or at a manifest digest, and makes point reads and range scans over the
layered tables, newest first, tombstones hiding older rows. It builds a table from rows in key order and writes it as a layer, and commits a
manifest that lists the layers of each table, moving the head with a compare-and-set on the manifest it started from ([Writing](#writing)).

| file | what |
|---|---|
| `graphstore.h` | the declarations, the codes and `GRAPHSTORE_ABI_VERSION`; hand-written |
| `capi.zig` | the exported functions, over `GraphReader`, the writer, `DirStore` and `HttpStore` |
| `writer.zig` | the writer: the table builder (over `table.TableWriter`, the one writer of the format) and the manifest builder with its commit |
| `handles.zig` | the handle table |
| `//graphstore:libgraphstore` | the shared library, linux x86_64 (glibc 2.34 floor), soname `libgraphstore.so` |
| `//graphstore:libgraphstore_macos_arm64` | the same for macOS arm64, `libgraphstore.dylib` (install name `@rpath/libgraphstore.dylib`); cross-built after the merge by the beta stage, not by a pull request |

The library links libc and allocates with libc's allocator. Building it runs the unit tests of `capi.zig` first.

## The rules every function keeps

**Handles.** A store, a reader, a scan, a table builder and a manifest builder are named by handles: `uint64_t` numbers (`gs_store`,
`gs_reader`, `gs_scan_rows`, `gs_table_builder`, `gs_manifest_builder`), never by pointers. A handle carries the slot it names, the slot's generation and the kind of object (`handles.zig`). Closing a handle moves its slot to
the next generation, so the closed handle no longer matches: any later use, and any use of a handle of another kind, is
`GS_E_INVALID_HANDLE`, never a read of freed memory. 0 is never a handle.

**Parents and children.** A reader or a builder keeps its store, and a scan its reader, until it is closed. `gs_close` of a store with open
readers or builders, or of a reader with open scans, is `GS_E_IN_USE` and closes nothing. Close children first.

**Builders.** A builder's last step closes it: `gs_table_finish` and `gs_manifest_commit` close their builder when they return `GS_OK`, and
its handle is refused afterwards like any closed handle. Every refused call, of any builder function, leaves the builder and the head as
they were, so the caller may go on (put the next row, finish or commit again) or close the builder; and it writes nothing, except a commit
that fails after it wrote its manifest (step 2 of [Writing](#writing)), which leaves that object in the store, named by no head. A builder closed with `gs_close` before
its last step writes nothing.

**Codes.** Every function but `gs_abi_version` and `gs_last_error` returns an `int32_t` code: `GS_OK` (0), another answer below 10
(`GS_NO_ROW`, `GS_END`), or a failure from 10 up. The numbers never change; a new code takes a new number. `gs_last_error()` names the error
behind the last failing call of the calling thread (for `GS_E_OTHER`, the file system's or the network's error, such as `FileNotFound` or
`ConnectionRefused`).

**Bytes in.** Every string or key the caller passes is a pointer and a length (no terminating NUL is read). The library reads it during the
call only, and keeps its own copy of what it needs later. A pointer may be NULL only with length 0, which is the empty string; NULL with a
length is `GS_E_BAD_ARGUMENT`. The one exception is the end of a scan, where NULL with length 0 is "no upper bound".

**Bytes out.** A value or a key the library returns is a view: a pointer and a length into memory a handle owns, valid until the next call
named in the table below or until that handle is closed. The caller frees nothing the library returns; it closes handles. A caller that
needs the bytes longer copies them.

**Out pointers.** Every out pointer must be non-NULL (`GS_E_BAD_ARGUMENT`), and so must a digest the caller passes. An out pointer is
written only when the function returns `GS_OK`, `GS_NO_ROW` or `GS_END`; after a failure it holds what it held before.

**Version.** Both store opens take the caller's `GRAPHSTORE_ABI_VERSION` and refuse another with `GS_E_ABI_VERSION` before reading any other
argument. A program that loads the library at run time also compares `gs_abi_version()` with the version it was built against. The version
changes only when a signature, a code's number or an ownership rule changes in a way an existing caller would misread; a new function or a
new code does not change it. The test `:abi_version_symbol_changes_refused_by_reader` holds `graphstore.h` to the library: the version,
every code's number, and one declaration for each exported function.

**Threads.** The handle table is locked, so handles may be opened and closed from several threads at once. An object is not: a store, the
readers and builders opened on it and their scans are used by one thread at a time (a call on a reader can open one of its tables). Different stores may
be used from different threads at once. Closing a handle while another thread uses it is the caller's error.

## Each function and what it owns

| function | takes | gives | the caller owns afterwards |
|---|---|---|---|
| `gs_abi_version()` | nothing | the library's ABI version | nothing |
| `gs_last_error()` | nothing | the name of the error behind the last failing call of this thread, `""` before any | nothing: a NUL-terminated string of the library, valid while it is loaded, never freed |
| `gs_store_open_dir(abi, path, path_len, &store)` | a directory path, relative to the working directory or absolute (read during the call) | a store handle; the library holds the directory open | the store handle: close it after its readers |
| `gs_store_open_http(abi, endpoint, …, region, &store)` | an S3 front, `http://host[:port]` or `https://host[:port]`, one bucket; an access key id and a secret (both or neither) and a region (empty: `us-east-1`; none without credentials) | a store handle; the library copies every string | the store handle |
| `gs_open_head(store, space, space_len, &reader)` | a store handle and a space name | a reader of the manifest the head names now (one read of the head, one of the manifest) | the reader handle: close it after its scans, before its store |
| `gs_open_at_digest(store, space, space_len, digest, &reader)` | the 32 bytes of a manifest digest (read during the call) | a reader of exactly that manifest | the reader handle |
| `gs_reader_digest(reader, digest)` | a reader handle and the caller's 32-byte buffer | the digest of the manifest the reader reads, copied into the buffer | the buffer, as before |
| `gs_get(reader, table, …, key, …, &value, &value_len)` | a table name and a key (read during the call) | `GS_OK` and a view of the value (its version byte first), or `GS_NO_ROW` and NULL | nothing: the view is the reader's, valid until the next `gs_get` on that reader or its close |
| `gs_scan(reader, table, …, start, …, end, end_len, &rows)` | a table name and the range `[start, end)`; `end` NULL with length 0 is no upper bound, an empty `end` an empty range (the library copies `end`) | a scan handle over the live rows in key order | the scan handle: close it before its reader |
| `gs_scan_next(rows, &key, &key_len, &value, &value_len)` | a scan handle | `GS_OK` and views of the next key and value, or `GS_END` and NULL views | nothing: the views are the scan's, valid until its next `gs_scan_next` or its close |
| `gs_table_begin(store, &builder)` | a store handle | an empty table builder | the builder handle: close it, or finish it, before its store |
| `gs_table_put(builder, key, key_len, value, value_len)` | a key above every key put before (`GS_E_KEY_ORDER` below the last, `GS_E_DUPLICATE_KEY` equal to it) and a value whose first byte is its version, or the tombstone `0xFF` (both read during the call; the library copies them) | the row, held in the builder | nothing new: the caller's bytes are free again when the call returns |
| `gs_table_finish(builder, digest)` | a table builder with at least one row (`GS_E_EMPTY_TABLE`), and the caller's 32-byte buffer | the layer object `cas/l/<sha256>` written to the store, create-only, and its digest copied into the buffer; the builder closed | the buffer; nothing else: the builder's handle is closed |
| `gs_manifest_begin(store, space, space_len, trunk, &builder)` | a store handle, a space name and the trunk of the space's first manifest | a manifest builder with no parent and no table | the builder handle: close it, or commit it, before its store |
| `gs_manifest_begin_from(store, space, space_len, parent, &builder)` | the 32 bytes of the parent manifest's digest (read during the call) | a manifest builder holding the parent's tables and schema, at the parent's trunk + 1 (one read of the manifest) | the builder handle |
| `gs_manifest_set_table(builder, name, name_len, version)` | a table name (read during the call) and its schema version | the name listed in the schema at that version, its layer list empty; the other tables keep theirs | nothing new |
| `gs_manifest_push_layer(builder, name, name_len, digest, level, kind)` | a table the schema lists, a layer digest (read during the call), a level, `GS_LAYER_BASE` (only on an empty list) or `GS_LAYER_DELTA` | the layer on top of the table's list, newest; its size and first and last keys read from the layer object, whose bytes must hash to the digest (one read of the whole object) | nothing new |
| `gs_manifest_commit(builder, digest)` | a manifest builder and the caller's 32-byte buffer | the manifest written and the head moved to it while the head still names the builder's parent (`GS_E_STALE_PARENT` otherwise); the digest copied into the buffer; the builder closed | the buffer; nothing else: the builder's handle is closed |
| `gs_close(handle)` | any handle | the handle is closed and what it owns freed (a builder's rows and tables, never written); `GS_E_IN_USE` (nothing closed) for a parent with open children | nothing |

A view from `gs_get` stays valid across `gs_scan` and `gs_scan_next` calls on the same reader's scans, and a scan's views across `gs_get`
calls on its reader: each view belongs to the one handle the table names.

## Codes

| code | number | meaning |
|---|---|---|
| `GS_OK` | 0 | done |
| `GS_NO_ROW` | 1 | `gs_get`: no table of the manifest holds the key, or the newest that holds it holds a tombstone |
| `GS_END` | 2 | `gs_scan_next`: no more rows |
| `GS_E_INVALID_HANDLE` | 10 | a handle that is not open, or of another kind than the function takes |
| `GS_E_ABI_VERSION` | 11 | the caller was built against another ABI version |
| `GS_E_BAD_ARGUMENT` | 12 | a NULL pointer with a length above 0, or a NULL out pointer |
| `GS_E_IN_USE` | 13 | a close of a store with open readers or builders, or of a reader with open scans |
| `GS_E_TOO_MANY_HANDLES` | 14 | every handle slot (16,777,216) is taken |
| `GS_E_OUT_OF_MEMORY` | 15 | an allocation failed; nothing was opened, and a builder is as it was |
| `GS_E_NOT_FOUND` | 20 | no head for the space, or no manifest or layer with the digest (`NotFound`) |
| `GS_E_BAD_KEY` | 21 | a space or table name outside the name rules of manifest-and-head.md (`BadKey`) |
| `GS_E_SHORT_READ` | 22 | a table object shorter than its manifest entry says (`ShortRead`) |
| `GS_E_UNSUPPORTED` | 23 | an operation the store does not do: an HTTP store does not replace a head (`Unsupported`) |
| `GS_E_UNKNOWN_TABLE` | 30 | a table name the manifest's schema does not list |
| `GS_E_MANIFEST_DIGEST` | 31 | manifest bytes that do not hash to their digest |
| `GS_E_UNKNOWN_VERSION` | 32 | a manifest or head of another format version |
| `GS_E_UNKNOWN_TABLE_KIND` | 33 | a manifest table of an unknown kind |
| `GS_E_BAD_MANIFEST` | 34 | a manifest or head that breaks its rules; a base layer pushed on top of other layers; a parent at the last trunk, which has no next one |
| `GS_E_SHORT_FILE`, `GS_E_BAD_MAGIC`, `GS_E_BLOCK_CRC`, `GS_E_UNKNOWN_COMPRESSION`, `GS_E_BAD_BLOCK_HANDLE`, `GS_E_BAD_BLOCK` | 40 to 45 | the table format's refusals (table-format.md: `ShortFile`, `BadMagic`, `BlockCrc`, `UnknownCompression`, `BadHandle`, `BadBlock`) |
| `GS_E_BAD_ENDPOINT`, `GS_E_BAD_CREDENTIALS`, `GS_E_RANGE_IGNORED`, `GS_E_UNEXPECTED_STATUS`, `GS_E_TRUNCATED_BODY` | 50 to 54 | the HTTP store's refusals (`http_store.zig`) |
| `GS_E_KEY_ORDER` | 60 | `gs_table_put`: a key below the key put before it, bytewise (`KeyOrder`) |
| `GS_E_DUPLICATE_KEY` | 61 | `gs_table_put`: the key put just before it again (`DuplicateKey`) |
| `GS_E_EMPTY_TABLE` | 62 | `gs_table_finish` with no row; a layer object that holds no row (`EmptyTable`) |
| `GS_E_STALE_PARENT` | 63 | `gs_manifest_commit`: the head no longer names the builder's parent, or a first manifest's space has a head (`StaleParent`) |
| `GS_E_LAYER_DIGEST` | 64 | `gs_manifest_push_layer`: the bytes under the layer's key do not hash to its digest (`LayerDigest`) |
| `GS_E_OTHER` | 99 | any other error; `gs_last_error()` names it |

## Example

The program below reads table `deps` of space `main` from the directory store at `argv[1]`. It copies the first value before the second
`gs_get` (the first view is gone after it), scans from `b`, and closes children before parents. The test `:ownership_doc_example_runs`
compiles this block against `graphstore.h` and the library with every warning an error, runs it over a store whose `deps` holds `a`, `b` and
`c`, and compares what it prints with the block after it.

```c
#include "graphstore.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BYTES(s) (const uint8_t *)(s), strlen(s)

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    /* The library loaded is the one this program was built against. */
    if (gs_abi_version() != GRAPHSTORE_ABI_VERSION) return 1;

    /* argv[1] is read during the call only; the store handle is the program's to close. */
    gs_store store;
    int32_t c = gs_store_open_dir(GRAPHSTORE_ABI_VERSION, BYTES(argv[1]), &store);
    if (c != GS_OK) {
        fprintf(stderr, "open: %d %s\n", c, gs_last_error());
        return 1;
    }
    gs_reader reader;
    if (gs_open_head(store, BYTES("main"), &reader) != GS_OK) return 1;

    /* A value is a view the reader owns, valid until its next gs_get: copy what must live longer. */
    const uint8_t *v;
    size_t n;
    if (gs_get(reader, BYTES("deps"), BYTES("a"), &v, &n) != GS_OK) return 1;
    char *a = malloc(n);
    if (a == NULL) return 1;
    memcpy(a, v, n);
    size_t a_len = n;
    if (gs_get(reader, BYTES("deps"), BYTES("b"), &v, &n) != GS_OK) return 1;
    /* A value's first byte is its version; the rest is the row. */
    printf("a=%.*s b=%.*s\n", (int)(a_len - 1), a + 1, (int)(n - 1), (const char *)v + 1);
    free(a);
    printf("z: %d\n", gs_get(reader, BYTES("deps"), BYTES("z"), &v, &n));

    /* A scan's key and value are views valid until its next gs_scan_next. A NULL end is no upper bound. */
    gs_scan_rows rows;
    if (gs_scan(reader, BYTES("deps"), BYTES("b"), NULL, 0, &rows) != GS_OK) return 1;
    const uint8_t *k;
    size_t kn;
    while ((c = gs_scan_next(rows, &k, &kn, &v, &n)) == GS_OK) {
        printf("%.*s=%.*s\n", (int)kn, (const char *)k, (int)(n - 1), (const char *)v + 1);
    }

    /* Children close before their parents. */
    printf("close the reader first: %d\n", gs_close(reader));
    gs_close(rows);
    gs_close(reader);
    gs_close(store);
    /* A closed handle is refused, never followed. */
    printf("after close: %d\n", gs_get(reader, BYTES("deps"), BYTES("a"), &v, &n));
    return c == GS_END ? 0 : 1;
}
```

It prints:

```text
a=alpha b=beta
z: 1
b=beta
c=gamma
close the reader first: 13
after close: 10
```

## Writing

A table builder holds the rows put into it, in the order they must be in: each key strictly above the one before, bytewise. A key below the
last is `GS_E_KEY_ORDER` and the last key again `GS_E_DUPLICATE_KEY`; neither changes the builder. A value's first byte is its version (0
for a live row); the one byte `0xFF` is a tombstone, which hides the rows of the same key in older layers. `gs_table_finish` writes the rows
with `table.TableWriter` and its default options, the same writer every Zig writer of the package uses, so the same rows give the same bytes
and the same digest whoever writes them. The layer is kept under `cas/l/<sha256 of its bytes>`, written create-only: a layer already there
holds these very bytes. The builder keeps the rows until the finish and the finished table until it is written, so a table takes about
twice its size in memory at the finish.

A manifest builder starts either from nothing, for the first manifest of a space (`gs_manifest_begin`, at the trunk the caller names), or
from a parent manifest (`gs_manifest_begin_from`, at the parent's trunk + 1, with the parent's tables and schema). `gs_manifest_set_table`
lists a table in the schema, or sets its version, and empties its layer list: what a new base needs. `gs_manifest_push_layer` puts a layer on
top of a table's list, as its newest: what a delta needs. A base is the oldest layer of its table, so it goes only on an empty list. The
layer is read from the store when it is pushed: its bytes must hash to its digest, every row is read (a damaged block is refused by the
format's code), and its size and first and last keys come from the object, not from the caller. A layer written by another program, or
another handle, is pushed the same way as one this builder's store just finished.

`gs_manifest_commit` does, in order:

1. reads the head. A head that does not name the builder's parent, or any head for a first manifest, is `GS_E_STALE_PARENT`, and nothing
   has been written; except that a head already naming this very manifest (a commit repeated after a failure that came after the head moved) is
   `GS_OK`.
2. writes the manifest under `graph/<space>/m/<sha256>`, create-only.
3. replaces the head over the bytes it read (`put_replace`), or creates it for a first manifest (`put_create_only`). When another writer
   moved the head between 1 and 3, the replace or the create fails, the head is read again, and the commit is `GS_E_STALE_PARENT` unless the
   head is now this very manifest. The manifest written in 2 stays, named by no head, as a compaction's unused output does; the head is the
   other writer's.

So of two builders from one head, the first to commit moves the head and the second is refused: the last writer never wins. An HTTP store
creates a first head but replaces none (`GS_E_UNSUPPORTED`); [manifest-and-head.md](manifest-and-head.md) says why.

The program below writes table `deps` of space `main` into the empty directory store at `argv[1]`: three rows, two puts refused on the way,
then the first manifest, then two builders from it of which only the first commits. (Two builders that make the same manifest both
succeed: the second finds the head already at what it meant to write.) The test `:ownership_doc_example_runs` compiles this
block too, runs it over an empty store, and compares what it prints with the block after it.

```c
#include "graphstore.h"

#include <stdio.h>
#include <string.h>

#define BYTES(s) (const uint8_t *)(s), strlen(s)

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    if (gs_abi_version() != GRAPHSTORE_ABI_VERSION) return 1;
    gs_store store;
    if (gs_store_open_dir(GRAPHSTORE_ABI_VERSION, BYTES(argv[1]), &store) != GS_OK) return 1;

    /* The builder copies each key and value: the caller's buffer is free again when gs_table_put returns. */
    gs_table_builder rows;
    if (gs_table_begin(store, &rows) != GS_OK) return 1;
    const char *keys[] = {"a", "b", "c"};
    const char *values[] = {"alpha", "beta", "gamma"};
    uint8_t v[16];
    for (int i = 0; i < 3; i++) {
        size_t n = strlen(values[i]);
        v[0] = 0; /* the version byte of a live row */
        memcpy(v + 1, values[i], n);
        if (gs_table_put(rows, BYTES(keys[i]), v, n + 1) != GS_OK) return 1;
    }
    /* Keys go in strictly ascending order; a refused put changes nothing. */
    printf("b after c: %d\n", gs_table_put(rows, BYTES("b"), v, 1));
    printf("c again: %d\n", gs_table_put(rows, BYTES("c"), v, 1));

    /* The finish writes the layer, copies its digest into the caller's buffer and closes the builder. */
    uint8_t layer[GS_DIGEST_LEN];
    if (gs_table_finish(rows, layer) != GS_OK) return 1;
    printf("put after finish: %d\n", gs_table_put(rows, BYTES("d"), v, 1));

    /* The first manifest of space main, at trunk 1: table deps, whose one layer is the base just written. */
    gs_manifest_builder m;
    if (gs_manifest_begin(store, BYTES("main"), 1, &m) != GS_OK) return 1;
    if (gs_manifest_set_table(m, BYTES("deps"), 1) != GS_OK) return 1;
    if (gs_manifest_push_layer(m, BYTES("deps"), layer, 1, GS_LAYER_BASE) != GS_OK) return 1;
    uint8_t first[GS_DIGEST_LEN];
    if (gs_manifest_commit(m, first) != GS_OK) return 1;

    /* Two builders from trunk 1 that make different manifests (y lists one more table): the first to commit moves the head; the other is
       refused and stays open, to be closed. */
    gs_manifest_builder x, y;
    if (gs_manifest_begin_from(store, BYTES("main"), first, &x) != GS_OK) return 1;
    if (gs_manifest_begin_from(store, BYTES("main"), first, &y) != GS_OK) return 1;
    if (gs_manifest_set_table(y, BYTES("files"), 1) != GS_OK) return 1;
    uint8_t second[GS_DIGEST_LEN];
    printf("x: %d\n", gs_manifest_commit(x, second));
    printf("y: %d\n", gs_manifest_commit(y, second));
    gs_close(y);

    /* The head names x's manifest, and a reader at it reads the rows. */
    gs_reader reader;
    if (gs_open_head(store, BYTES("main"), &reader) != GS_OK) return 1;
    uint8_t head[GS_DIGEST_LEN];
    if (gs_reader_digest(reader, head) != GS_OK) return 1;
    printf("head is x: %s\n", memcmp(head, second, GS_DIGEST_LEN) == 0 ? "yes" : "no");
    const uint8_t *got;
    size_t n;
    if (gs_get(reader, BYTES("deps"), BYTES("b"), &got, &n) != GS_OK) return 1;
    printf("b=%.*s\n", (int)(n - 1), (const char *)got + 1);
    gs_close(reader);
    return gs_close(store) == GS_OK ? 0 : 1;
}
```

It prints:

```text
b after c: 60
c again: 61
put after finish: 10
x: 0
y: 63
head is x: yes
b=beta
```

## From Mojo

A Mojo program calls the library through Mojo's foreign function interface, in one of two ways. Either way the binding is the only code
that touches a pointer: its public functions take and return values.

- **Linked.** The Mojo package declares the library as a native of its own that the build makes: in `mopm.toml` a `[native.graphstore]`
  with `kind = "shared"`, `mode = "link"` and `provided = true` (mopm names it `libgraphstore.so` on Linux, `libgraphstore.dylib` on macOS),
  and in the package's BUCK file `mojo_package(natives = {"libgraphstore.so": "@buildrules//graphstore:libgraphstore"})`
  (`examples/mojo/shared_native` is a package built this way). `mopm unit build` copies the library beside the test or program and links
  it, and the binding calls each function with `external_call["gs_get", Int32](...)` from `std.ffi`.
- **Loaded.** With `mode = "load"` the library is copied beside the program and not linked; the binding opens it by its bare name with
  `OwnedDLHandle("libgraphstore.so")` from `std.ffi` and calls the functions it gets from the handle. It calls `gs_abi_version()` first and
  stops when the answer is not the version it was written for.

The types: a handle is a `UInt64`, a code an `Int32`, a length (`size_t`) an `Int`, the ABI version a `UInt32`. Bytes in are the pointer
and the length of a `String` or a `List[UInt8]`, which must live until the call returns. Out arguments are the addresses of local
variables. A view the library returns is copied into a `List[UInt8]` or a `String` before the next call on its handle; a binding that
hands out spans instead ties their lifetime to the object that owns the handle. A binding wraps each handle in a struct whose destructor
calls `gs_close`, and keeps a reader's store alive while the reader is, so `GS_E_IN_USE` cannot happen. A code from 10 up becomes a raised
error whose message carries the code's name and `gs_last_error()`.

The writer the same way. A table builder struct holds its store and the builder handle; its `put` passes the pointers and lengths of the
caller's key and value (`Span[UInt8]` or `List[UInt8]`), which need live only for the call since the library copies them, and raises on
`GS_E_KEY_ORDER` and `GS_E_DUPLICATE_KEY` with the builder unchanged, so the caller may go on. Its `finish` consumes the struct (it takes
`self` by ownership and is called as `builder^.finish()`, returning the `Digest`): on `GS_OK` the library has closed the handle, so the struct
forgets it and its destructor does not call `gs_close`; on a failure the struct is destroyed, and its destructor closes the handle. A
manifest builder struct does the same with `commit`, and its `set_table` and `push_layer` take a name and, for a layer, the `Digest` a
`finish` returned. A digest is a value of 32 bytes (`InlineArray[UInt8, 32]`, or a struct around one), passed by the address of a local
copy and copied out of the caller's buffer, never a pointer kept by the binding. `GS_E_STALE_PARENT` becomes an error of its own, which a
caller handles by reading the head again (`gs_open_head`, `gs_reader_digest`) and building its manifest anew from the new parent.
