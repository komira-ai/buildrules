/* graphstore.h: the C ABI of the graph reader and writer of buildrules' graphstore (graphstore/capi.zig, built as
 * //graphstore:libgraphstore).
 *
 * A program opens a store (a directory, or an S3 front over HTTP), opens a reader of a space at its head or at a manifest digest, and reads
 * the graph's layered tables: point reads (gs_get) and range scans (gs_scan, gs_scan_next). It writes the graph with builders: a table
 * builder takes rows in key order and writes them as one layer (gs_table_begin, gs_table_put, gs_table_finish); a manifest builder starts
 * from a parent manifest, sets tables' layer lists and commits, moving the head only while it still names the parent (gs_manifest_begin,
 * gs_manifest_begin_from, gs_manifest_set_table, gs_manifest_push_layer, gs_manifest_commit). graphstore/docs/capi.md is the reference: the
 * ownership rule of every function, the threads, and how a Mojo program calls the library.
 *
 * The rules every function keeps:
 *  - Objects are handles, 64-bit numbers. A handle that is closed, was never opened, or is of another kind is GS_E_INVALID_HANDLE: a use
 *    after close is a code, not a crash. gs_close closes any handle; 0 is never a handle.
 *  - Every function but gs_abi_version and gs_last_error returns a code: GS_OK (0), an answer below 10, or a failure from 10 up.
 *  - Bytes the caller passes are a pointer and a length, read during the call only. A pointer may be NULL only when its length is 0.
 *  - Bytes the library returns are views into memory a handle owns, valid until the next call on that handle or its close. The caller
 *    frees nothing the library returns; it closes handles.
 *  - Out pointers are written only when the function returns GS_OK, GS_NO_ROW or GS_END.
 *  - gs_table_finish and gs_manifest_commit close their builder when they return GS_OK. Any refused call leaves the builder and the head as
 *    they were, and writes nothing, except that a commit that fails after writing its manifest leaves that object, which no head names; a
 *    builder closed before its last step writes nothing.
 *
 * Hand-written, kept beside the library: //graphstore:abi_version_symbol_changes_refused_by_reader fails when the version or a code's number
 * here differs from the library, or a function is declared here that the library does not export (or the other way round); the C programs
 * of //graphstore:c_program_reads_golden_tables, :c_program_writes_table_read_back_by_zig_api, :c_program_commit_moves_head and
 * :ownership_doc_example_runs call every function through these declarations.
 */
#ifndef GRAPHSTORE_H
#define GRAPHSTORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The ABI version this header describes. Both store opens take it and refuse another with GS_E_ABI_VERSION. */
#define GRAPHSTORE_ABI_VERSION 1

/* Answers. */
#define GS_OK 0
#define GS_NO_ROW 1
#define GS_END 2

/* Failures of the call itself. */
#define GS_E_INVALID_HANDLE 10
#define GS_E_ABI_VERSION 11
#define GS_E_BAD_ARGUMENT 12
#define GS_E_IN_USE 13
#define GS_E_TOO_MANY_HANDLES 14
#define GS_E_OUT_OF_MEMORY 15

/* The store's refusals. */
#define GS_E_NOT_FOUND 20
#define GS_E_BAD_KEY 21
#define GS_E_SHORT_READ 22
#define GS_E_UNSUPPORTED 23

/* The manifest's and the reader's refusals. */
#define GS_E_UNKNOWN_TABLE 30
#define GS_E_MANIFEST_DIGEST 31
#define GS_E_UNKNOWN_VERSION 32
#define GS_E_UNKNOWN_TABLE_KIND 33
#define GS_E_BAD_MANIFEST 34

/* The table format's refusals. */
#define GS_E_SHORT_FILE 40
#define GS_E_BAD_MAGIC 41
#define GS_E_BLOCK_CRC 42
#define GS_E_UNKNOWN_COMPRESSION 43
#define GS_E_BAD_BLOCK_HANDLE 44
#define GS_E_BAD_BLOCK 45

/* The HTTP store's refusals. */
#define GS_E_BAD_ENDPOINT 50
#define GS_E_BAD_CREDENTIALS 51
#define GS_E_RANGE_IGNORED 52
#define GS_E_UNEXPECTED_STATUS 53
#define GS_E_TRUNCATED_BODY 54

/* The writer's refusals. Each leaves the builder and the head as they were; all but a stale parent found after the manifest was written
   (a lost race) write nothing. */
#define GS_E_KEY_ORDER 60
#define GS_E_DUPLICATE_KEY 61
#define GS_E_EMPTY_TABLE 62
#define GS_E_STALE_PARENT 63
#define GS_E_LAYER_DIGEST 64

/* Any other error (file system, network): gs_last_error() names it. */
#define GS_E_OTHER 99

/* The length of a manifest digest and of a layer digest (SHA-256). */
#define GS_DIGEST_LEN 32

/* The kinds of layer gs_manifest_push_layer takes: a base holds every row of its table and is the oldest layer of it; a delta holds the rows
   changed since the layers below it, tombstones (the one byte 0xFF) included. */
#define GS_LAYER_BASE 1
#define GS_LAYER_DELTA 2

typedef uint64_t gs_store;
typedef uint64_t gs_reader;
typedef uint64_t gs_scan_rows;
typedef uint64_t gs_table_builder;
typedef uint64_t gs_manifest_builder;

/* The library's ABI version: compare it with GRAPHSTORE_ABI_VERSION after loading the library. */
uint32_t gs_abi_version(void);

/* The name of the error behind the last failing call on this thread ("" before any). A string of the library, valid while it is loaded;
   never freed. */
const char *gs_last_error(void);

/* Opens the directory store at path (relative to the working directory, or absolute). */
int32_t gs_store_open_dir(uint32_t abi_version, const uint8_t *path, size_t path_len, gs_store *store);

/* Opens the HTTP store of one bucket of an S3 front, endpoint http://host[:port] or https://host[:port]. With an access key id and a secret
   every request is signed (region "us-east-1" when region_len is 0); with neither (and no region), requests go unsigned. The library copies
   every string. */
int32_t gs_store_open_http(uint32_t abi_version,
                           const uint8_t *endpoint, size_t endpoint_len,
                           const uint8_t *bucket, size_t bucket_len,
                           const uint8_t *access_key_id, size_t access_key_id_len,
                           const uint8_t *secret_access_key, size_t secret_access_key_len,
                           const uint8_t *region, size_t region_len,
                           gs_store *store);

/* Opens a reader of space at the manifest the head names now. */
int32_t gs_open_head(gs_store store, const uint8_t *space, size_t space_len, gs_reader *reader);

/* Opens a reader of space at the manifest with this digest. */
int32_t gs_open_at_digest(gs_store store, const uint8_t *space, size_t space_len, const uint8_t digest[GS_DIGEST_LEN], gs_reader *reader);

/* Copies the digest of the manifest the reader reads into the caller's digest. */
int32_t gs_reader_digest(gs_reader reader, uint8_t digest[GS_DIGEST_LEN]);

/* The value of key in table: GS_OK with *value a view of value_len bytes (its version byte first), valid until the next gs_get on this
   reader or its close; GS_NO_ROW (and *value NULL) when no table holds the key or the newest that holds it holds a tombstone. */
int32_t gs_get(gs_reader reader, const uint8_t *table, size_t table_len, const uint8_t *key, size_t key_len,
               const uint8_t **value, size_t *value_len);

/* Opens a scan of the live rows of table with keys in [start, end), in key order; end NULL (with end_len 0) is no upper bound, an empty
   end an empty range. start and end are read during the call (the library keeps its own copy of end). */
int32_t gs_scan(gs_reader reader, const uint8_t *table, size_t table_len, const uint8_t *start, size_t start_len,
                const uint8_t *end, size_t end_len, gs_scan_rows *rows);

/* The next row: GS_OK with views of the key and the value, valid until the next gs_scan_next on these rows or their close; GS_END (and
   NULL views) after the last. */
int32_t gs_scan_next(gs_scan_rows rows, const uint8_t **key, size_t *key_len, const uint8_t **value, size_t *value_len);

/* Starts a table on store: an empty builder that holds the rows put into it until gs_table_finish writes them. */
int32_t gs_table_begin(gs_store store, gs_table_builder *builder);

/* Adds a row. The key must be above every key put before it: a key below the last is GS_E_KEY_ORDER, the last key again
   GS_E_DUPLICATE_KEY, and either leaves the builder as it was. The library copies the key and the value; a value's first byte is its
   version (0 for a live row), and the one byte 0xFF is a tombstone. */
int32_t gs_table_put(gs_table_builder builder, const uint8_t *key, size_t key_len, const uint8_t *value, size_t value_len);

/* Writes the rows as one layer object in the store (cas/l/<sha256>, create-only) and copies its digest into the caller's buffer. On GS_OK
   the builder is closed. GS_E_EMPTY_TABLE with no row; on any failure the builder stays open with its rows, to finish again or close. */
int32_t gs_table_finish(gs_table_builder builder, uint8_t digest[GS_DIGEST_LEN]);

/* Starts the first manifest of space: trunk, no parent, no table. Its commit creates the head, and is GS_E_STALE_PARENT when the space has
   one (unless that head already names this very manifest: then GS_OK). */
int32_t gs_manifest_begin(gs_store store, const uint8_t *space, size_t space_len, uint64_t trunk, gs_manifest_builder *builder);

/* Starts the manifest after the one with digest parent (read now): trunk parent + 1, the parent's tables and schema. Its commit moves the
   head only while the head still names parent. */
int32_t gs_manifest_begin_from(gs_store store, const uint8_t *space, size_t space_len, const uint8_t parent[GS_DIGEST_LEN],
                               gs_manifest_builder *builder);

/* Lists table name in the manifest's schema at version (or sets its version) and empties its layer list. */
int32_t gs_manifest_set_table(gs_manifest_builder builder, const uint8_t *name, size_t name_len, uint32_t version);

/* Puts the layer with this digest (read from the store and checked) on top of table name's layer list, as its newest layer. kind is
   GS_LAYER_BASE, only on an empty list, or GS_LAYER_DELTA; level is the layer's compaction level. */
int32_t gs_manifest_push_layer(gs_manifest_builder builder, const uint8_t *name, size_t name_len, const uint8_t digest[GS_DIGEST_LEN],
                               uint32_t level, uint32_t kind);

/* Writes the manifest and moves the head to it, only while the head still names the builder's parent (none for a first manifest):
   GS_E_STALE_PARENT otherwise, with no head written. Copies the manifest's digest into the caller's buffer and closes the builder on GS_OK;
   on any failure the builder stays open. */
int32_t gs_manifest_commit(gs_manifest_builder builder, uint8_t digest[GS_DIGEST_LEN]);

/* Closes a store, a reader, a scan or a builder (a builder closed before its last step writes nothing). GS_E_IN_USE (and nothing closed)
   for a store with open readers or builders, or a reader with open scans. */
int32_t gs_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif /* GRAPHSTORE_H */
