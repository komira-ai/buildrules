/* The C program of //graphstore:c_program_commit_moves_head: built against graphstore.h and libgraphstore.so, it opens the graph of the
 * golden fixture tables (capi_testkit.zig) in the directory store at argv[1], whose head is trunk 2, writes a delta of table multi (a
 * tombstone for key00030 and a new key00300), and commits it from the head with one builder while a second builder from the same head is
 * refused; a first manifest of the space is refused too. It reads the new head back through the reader functions and prints what it gets.
 * capi_c_commit_test.zig compares the output and reads the head and the manifest with the Zig API.
 */
#include "graphstore.h"

#include <stdio.h>
#include <string.h>

#define BYTES(s) (const uint8_t *)(s), strlen(s)

static int failed(const char *what, int32_t code) {
    printf("%s failed: %d %s\n", what, code, gs_last_error());
    return 1;
}

static void get(gs_reader reader, const char *key) {
    const uint8_t *v;
    size_t n;
    int32_t c = gs_get(reader, BYTES("multi"), BYTES(key), &v, &n);
    if (c == GS_OK) {
        printf("%s %d %.*s\n", key, c, (int)(n - 1), (const char *)v + 1);
    } else {
        printf("%s %d\n", key, c);
    }
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    gs_store store;
    int32_t c = gs_store_open_dir(GRAPHSTORE_ABI_VERSION, BYTES(argv[1]), &store);
    if (c != GS_OK) return failed("gs_store_open_dir", c);

    /* The parent: the manifest the head names now. */
    gs_reader reader;
    if ((c = gs_open_head(store, BYTES("main"), &reader)) != GS_OK) return failed("gs_open_head", c);
    uint8_t parent[GS_DIGEST_LEN];
    if ((c = gs_reader_digest(reader, parent)) != GS_OK) return failed("gs_reader_digest", c);
    gs_close(reader);

    gs_table_builder table;
    if ((c = gs_table_begin(store, &table)) != GS_OK) return failed("gs_table_begin", c);
    const uint8_t tombstone = 0xFF;
    if ((c = gs_table_put(table, BYTES("key00030"), &tombstone, 1)) != GS_OK) return failed("gs_table_put", c);
    if ((c = gs_table_put(table, BYTES("key00300"), (const uint8_t *)"\0new", 4)) != GS_OK) return failed("gs_table_put", c);
    uint8_t delta[GS_DIGEST_LEN];
    if ((c = gs_table_finish(table, delta)) != GS_OK) return failed("gs_table_finish", c);

    gs_manifest_builder a, b;
    if ((c = gs_manifest_begin_from(store, BYTES("main"), parent, &a)) != GS_OK) return failed("gs_manifest_begin_from", c);
    if ((c = gs_manifest_begin_from(store, BYTES("main"), parent, &b)) != GS_OK) return failed("gs_manifest_begin_from", c);
    printf("store with builders %d\n", gs_close(store));
    if ((c = gs_manifest_push_layer(a, BYTES("multi"), delta, 0, GS_LAYER_DELTA)) != GS_OK) return failed("gs_manifest_push_layer", c);
    if ((c = gs_manifest_set_table(b, BYTES("t1"), 2)) != GS_OK) return failed("gs_manifest_set_table", c);

    uint8_t committed[GS_DIGEST_LEN];
    if ((c = gs_manifest_commit(a, committed)) != GS_OK) return failed("gs_manifest_commit", c);
    printf("commit a %d ", c);
    for (size_t i = 0; i < GS_DIGEST_LEN; i++) printf("%02x", committed[i]);
    printf("\n");
    uint8_t other[GS_DIGEST_LEN];
    c = gs_manifest_commit(b, other);
    printf("commit b %d %s\n", c, gs_last_error());
    printf("close b %d\n", gs_close(b));
    gs_manifest_builder first;
    if ((c = gs_manifest_begin(store, BYTES("main"), 1, &first)) != GS_OK) return failed("gs_manifest_begin", c);
    printf("first manifest over a head %d\n", gs_manifest_commit(first, other));
    gs_close(first);

    if ((c = gs_open_head(store, BYTES("main"), &reader)) != GS_OK) return failed("gs_open_head", c);
    uint8_t head[GS_DIGEST_LEN];
    if ((c = gs_reader_digest(reader, head)) != GS_OK) return failed("gs_reader_digest", c);
    printf("head is a %s\n", memcmp(head, committed, GS_DIGEST_LEN) == 0 ? "yes" : "no");
    get(reader, "key00030");
    get(reader, "key00300");
    get(reader, "key00031");
    get(reader, "key00020");
    gs_close(reader);
    printf("close store %d\n", gs_close(store));
    return 0;
}
