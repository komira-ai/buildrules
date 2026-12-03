/* graphstore.h: the C ABI of the graph reader of buildrules' graphstore (graphstore/capi.zig, built as //graphstore:libgraphstore).
 *
 * A program opens a store (a directory, or an S3 front over HTTP), opens a reader of a space at its head or at a manifest digest, and reads
 * the graph's layered tables: point reads (gs_get) and range scans (gs_scan, gs_scan_next). graphstore/docs/capi.md is the reference: the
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
 *
 * Hand-written, kept beside the library: //graphstore:abi_version_symbol_changes_refused_by_reader fails when the version or a code's number
 * here differs from the library, or a function is declared here that the library does not export (or the other way round); the C programs
 * of //graphstore:c_program_reads_golden_tables and :ownership_doc_example_runs call every function through these declarations.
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

/* Any other error (file system, network): gs_last_error() names it. */
#define GS_E_OTHER 99

/* The length of a manifest digest (SHA-256). */
#define GS_DIGEST_LEN 32

typedef uint64_t gs_store;
typedef uint64_t gs_reader;
typedef uint64_t gs_scan_rows;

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

/* Closes a store, a reader or a scan. GS_E_IN_USE (and nothing closed) for a store with open readers or a reader with open scans. */
int32_t gs_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif /* GRAPHSTORE_H */
