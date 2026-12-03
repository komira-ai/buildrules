/* The C program of //graphstore:c_program_writes_table_read_back_by_zig_api: built against graphstore.h and libgraphstore.so, it writes a
 * table of four rows into the empty directory store at argv[1] (refused puts among them), commits the first manifest of space main at
 * trunk 7 with that table as the base of deps, and prints the codes and the digests it gets. capi_c_writes_test.zig compares the output with
 * the digests the Zig writer gives the same rows and manifest, and reads the graph back with the Zig reader.
 */
#include "graphstore.h"

#include <stdio.h>
#include <string.h>

#define BYTES(s) (const uint8_t *)(s), strlen(s)

static int failed(const char *what, int32_t code) {
    printf("%s failed: %d %s\n", what, code, gs_last_error());
    return 1;
}

static void digest_line(const char *what, const uint8_t d[GS_DIGEST_LEN]) {
    printf("%s ", what);
    for (size_t i = 0; i < GS_DIGEST_LEN; i++) printf("%02x", d[i]);
    printf("\n");
}

/* The rows, keys ascending; each value starts with its version byte, 0 for a live row. */
struct row {
    const char *key;
    const char *value;
    size_t value_len;
};

static const struct row rows[] = {
    {"lib/a", "\0alpha", 6},
    {"lib/b", "\0beta", 5},
    {"lib/b/c", "\0gamma", 6},
    {"tools/x", "\0delta", 6},
};

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    if (gs_abi_version() != GRAPHSTORE_ABI_VERSION) return failed("gs_abi_version", 0);
    gs_store store;
    int32_t c = gs_store_open_dir(GRAPHSTORE_ABI_VERSION, BYTES(argv[1]), &store);
    if (c != GS_OK) return failed("gs_store_open_dir", c);

    gs_table_builder table;
    if ((c = gs_table_begin(store, &table)) != GS_OK) return failed("gs_table_begin", c);
    for (size_t i = 0; i < sizeof rows / sizeof rows[0]; i++) {
        /* The library copies the key and the value: a buffer reused for the next row is the caller's to change. */
        uint8_t key[16];
        size_t key_len = strlen(rows[i].key);
        memcpy(key, rows[i].key, key_len);
        c = gs_table_put(table, key, key_len, (const uint8_t *)rows[i].value, rows[i].value_len);
        memset(key, 'z', sizeof key);
        if (c != GS_OK) return failed("gs_table_put", c);
        if (i == 1) {
            c = gs_table_put(table, BYTES("lib/a"), (const uint8_t *)"\0late", 5);
            printf("out of order %d %s\n", c, gs_last_error());
            c = gs_table_put(table, BYTES("lib/b"), (const uint8_t *)"\0again", 6);
            printf("duplicate %d %s\n", c, gs_last_error());
        }
    }
    uint8_t layer[GS_DIGEST_LEN];
    if ((c = gs_table_finish(table, layer)) != GS_OK) return failed("gs_table_finish", c);
    digest_line("layer", layer);
    /* The finish closed the builder. */
    printf("put after finish %d\n", gs_table_put(table, BYTES("z"), NULL, 0));

    gs_manifest_builder m;
    if ((c = gs_manifest_begin(store, BYTES("main"), 7, &m)) != GS_OK) return failed("gs_manifest_begin", c);
    if ((c = gs_manifest_set_table(m, BYTES("deps"), 1)) != GS_OK) return failed("gs_manifest_set_table", c);
    if ((c = gs_manifest_push_layer(m, BYTES("deps"), layer, 1, GS_LAYER_BASE)) != GS_OK) return failed("gs_manifest_push_layer", c);
    uint8_t manifest[GS_DIGEST_LEN];
    if ((c = gs_manifest_commit(m, manifest)) != GS_OK) return failed("gs_manifest_commit", c);
    digest_line("manifest", manifest);
    printf("commit after commit %d\n", gs_manifest_commit(m, manifest));
    printf("close store %d\n", gs_close(store));
    return 0;
}
