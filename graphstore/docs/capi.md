# The C ABI of the graph reader

`libgraphstore.so` exports the graph reader of [manifest-and-head.md](manifest-and-head.md) as C functions, so a program in another
language, such as a Mojo program, reads graph tables through the one Zig implementation of the format instead of a second one. It opens a
store, opens a reader of a space at its head or at a manifest digest, and makes point reads and range scans over the layered tables, newest
first, tombstones hiding older rows. It reads; it writes nothing.

| file | what |
|---|---|
| `graphstore.h` | the declarations, the codes and `GRAPHSTORE_ABI_VERSION`; hand-written |
| `capi.zig` | the exported functions, over `GraphReader`, `DirStore` and `HttpStore` |
| `handles.zig` | the handle table |
| `//graphstore:libgraphstore` | the shared library, linux x86_64 (glibc 2.34 floor), soname `libgraphstore.so` |
| `//graphstore:libgraphstore_macos_arm64` | the same for macOS arm64, `libgraphstore.dylib` (install name `@rpath/libgraphstore.dylib`); cross-built after the merge by the beta stage, not by a pull request |

The library links libc and allocates with libc's allocator. Building it runs the unit tests of `capi.zig` first.

## The rules every function keeps

**Handles.** A store, a reader and a scan are named by handles: `uint64_t` numbers (`gs_store`, `gs_reader`, `gs_scan_rows`), never by
pointers. A handle carries the slot it names, the slot's generation and the kind of object (`handles.zig`). Closing a handle moves its slot to
the next generation, so the closed handle no longer matches: any later use, and any use of a handle of another kind, is
`GS_E_INVALID_HANDLE`, never a read of freed memory. 0 is never a handle.

**Parents and children.** A reader keeps its store, and a scan its reader, until it is closed. `gs_close` of a store with open readers, or
of a reader with open scans, is `GS_E_IN_USE` and closes nothing. Close children first.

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

**Out pointers.** Every out pointer must be non-NULL (`GS_E_BAD_ARGUMENT`). It is written only when the function returns `GS_OK`, `GS_NO_ROW`
or `GS_END`; after a failure it holds what it held before.

**Version.** Both store opens take the caller's `GRAPHSTORE_ABI_VERSION` and refuse another with `GS_E_ABI_VERSION` before reading any other
argument. A program that loads the library at run time also compares `gs_abi_version()` with the version it was built against. The version
changes only when a signature, a code's number or an ownership rule changes in a way an existing caller would misread; a new function or a
new code does not change it. The test `:abi_version_symbol_changes_refused_by_reader` holds `graphstore.h` to the library: the version,
every code's number, and one declaration for each exported function.

**Threads.** The handle table is locked, so handles may be opened and closed from several threads at once. An object is not: a store, the
readers opened on it and their scans are used by one thread at a time (a call on a reader can open one of its tables). Different stores may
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
| `gs_close(handle)` | any handle | the handle is closed and what it owns freed; `GS_E_IN_USE` (nothing closed) for a parent with open children | nothing |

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
| `GS_E_IN_USE` | 13 | a close of a store with open readers or of a reader with open scans |
| `GS_E_TOO_MANY_HANDLES` | 14 | every handle slot (16,777,216) is taken |
| `GS_E_OUT_OF_MEMORY` | 15 | an allocation failed; nothing was opened |
| `GS_E_NOT_FOUND` | 20 | no head for the space, or no manifest with the digest (`NotFound`) |
| `GS_E_BAD_KEY` | 21 | a space name outside the rules of manifest-and-head.md (`BadKey`) |
| `GS_E_SHORT_READ` | 22 | a table object shorter than its manifest entry says (`ShortRead`) |
| `GS_E_UNKNOWN_TABLE` | 30 | a table name the manifest's schema does not list |
| `GS_E_MANIFEST_DIGEST` | 31 | manifest bytes that do not hash to their digest |
| `GS_E_UNKNOWN_VERSION` | 32 | a manifest or head of another format version |
| `GS_E_UNKNOWN_TABLE_KIND` | 33 | a manifest table of an unknown kind |
| `GS_E_BAD_MANIFEST` | 34 | a manifest or head that breaks its rules |
| `GS_E_SHORT_FILE`, `GS_E_BAD_MAGIC`, `GS_E_BLOCK_CRC`, `GS_E_UNKNOWN_COMPRESSION`, `GS_E_BAD_BLOCK_HANDLE`, `GS_E_BAD_BLOCK` | 40 to 45 | the table format's refusals (table-format.md: `ShortFile`, `BadMagic`, `BlockCrc`, `UnknownCompression`, `BadHandle`, `BadBlock`) |
| `GS_E_BAD_ENDPOINT`, `GS_E_BAD_CREDENTIALS`, `GS_E_RANGE_IGNORED`, `GS_E_UNEXPECTED_STATUS`, `GS_E_TRUNCATED_BODY` | 50 to 54 | the HTTP store's refusals (`http_store.zig`) |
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
