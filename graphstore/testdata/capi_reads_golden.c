/* The C program of //graphstore:c_program_reads_golden_tables: built against graphstore.h and libgraphstore.so, it reads the graph of the
 * golden fixture tables (capi_testkit.zig) from the directory store at argv[1], whose trunk 1 manifest has the digest argv[2] (hex), and
 * prints what it reads. capi_c_program_test.zig compares the output with the rows the fixtures hold.
 */
#include "graphstore.h"

#include <stdio.h>
#include <string.h>

#define BYTES(s) (const uint8_t *)(s), strlen(s)

static int failed(const char *what, int32_t code) {
    printf("%s failed: %d %s\n", what, code, gs_last_error());
    return 1;
}

static void hex(const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++) printf("%02x", p[i]);
}

/* Every row of table, one line each: "<table> <key> <value in hex>". */
static int scan_all(gs_reader reader, const char *table) {
    gs_scan_rows rows;
    int32_t c = gs_scan(reader, BYTES(table), NULL, 0, NULL, 0, &rows);
    if (c != GS_OK) return failed("gs_scan", c);
    const uint8_t *k, *v;
    size_t kn, vn;
    while ((c = gs_scan_next(rows, &k, &kn, &v, &vn)) == GS_OK) {
        printf("%s %.*s ", table, (int)kn, (const char *)k);
        hex(v, vn);
        printf("\n");
    }
    if (c != GS_END) return failed("gs_scan_next", c);
    c = gs_close(rows);
    if (c != GS_OK) return failed("gs_close", c);
    /* A closed scan is a code, not a crash. */
    printf("scan_next after close %d\n", gs_scan_next(rows, &k, &kn, &v, &vn));
    return 0;
}

/* Every row of table, read and not printed. */
static int scan_all_quiet(gs_reader reader, const char *table) {
    gs_scan_rows rows;
    int32_t c = gs_scan(reader, BYTES(table), NULL, 0, NULL, 0, &rows);
    if (c != GS_OK) return failed("gs_scan", c);
    const uint8_t *k, *v;
    size_t kn, vn;
    while ((c = gs_scan_next(rows, &k, &kn, &v, &vn)) == GS_OK) {
    }
    if (c != GS_END) return failed("gs_scan_next", c);
    return gs_close(rows) == GS_OK ? 0 : 1;
}

static void get(gs_reader reader, const char *table, const char *key) {
    const uint8_t *v = (const uint8_t *)"unset";
    size_t vn = 0;
    int32_t c = gs_get(reader, BYTES(table), BYTES(key), &v, &vn);
    printf("get %s %s %d ", table, key, c);
    if (c == GS_OK) hex(v, vn);
    else if (c == GS_NO_ROW) printf("%s", v == NULL ? "null" : "set");
    else printf("%s", gs_last_error());
    printf("\n");
}

int main(int argc, char **argv) {
    if (argc != 3 || strlen(argv[2]) != 2 * GS_DIGEST_LEN) return 2;
    if (gs_abi_version() != GRAPHSTORE_ABI_VERSION) {
        printf("library abi %u, header abi %u\n", gs_abi_version(), (unsigned)GRAPHSTORE_ABI_VERSION);
        return 1;
    }
    printf("abi %u\n", gs_abi_version());

    gs_store store = 0;
    int32_t c = gs_store_open_dir(GRAPHSTORE_ABI_VERSION + 1, BYTES(argv[1]), &store);
    printf("open with abi %u: %d %s store %llu\n", (unsigned)GRAPHSTORE_ABI_VERSION + 1, c, gs_last_error(), (unsigned long long)store);
    gs_store http = 0;
    c = gs_store_open_http(GRAPHSTORE_ABI_VERSION, BYTES("ftp://h"), BYTES("b"), NULL, 0, NULL, 0, NULL, 0, &http);
    printf("http ftp %d %s\n", c, gs_last_error());
    c = gs_store_open_http(GRAPHSTORE_ABI_VERSION, BYTES("http://h"), BYTES("b"), BYTES("k"), NULL, 0, NULL, 0, &http);
    printf("http key without secret %d %s\n", c, gs_last_error());
    if (http != 0) return 1;
    c = gs_store_open_dir(GRAPHSTORE_ABI_VERSION, BYTES(argv[1]), &store);
    if (c != GS_OK) return failed("gs_store_open_dir", c);

    gs_reader head;
    c = gs_open_head(store, BYTES("main"), &head);
    if (c != GS_OK) return failed("gs_open_head", c);
    uint8_t digest[GS_DIGEST_LEN];
    c = gs_reader_digest(head, digest);
    if (c != GS_OK) return failed("gs_reader_digest", c);
    printf("head ");
    hex(digest, GS_DIGEST_LEN);
    printf("\n");

    const char *tables[] = {"t1", "t16", "t17", "multi"};
    for (size_t i = 0; i < sizeof tables / sizeof tables[0]; i++) {
        if (scan_all(head, tables[i]) != 0) return 1;
    }
    get(head, "multi", "key00020");
    get(head, "multi", "key00010");
    get(head, "multi", "key00150a");
    get(head, "t16", "key00016");
    get(head, "nosuch", "key00000");

    uint8_t trunk1[GS_DIGEST_LEN];
    for (size_t i = 0; i < GS_DIGEST_LEN; i++) {
        unsigned b;
        if (sscanf(argv[2] + 2 * i, "%2x", &b) != 1) return 2;
        trunk1[i] = (uint8_t)b;
    }
    gs_reader old;
    c = gs_open_at_digest(store, BYTES("main"), trunk1, &old);
    if (c != GS_OK) return failed("gs_open_at_digest", c);
    get(old, "multi", "key00010");
    get(old, "multi", "key00150a");

    /* A gs_get view stays valid across a scan of the same reader: it is moved only by the next gs_get. */
    const uint8_t *kept;
    size_t kept_n;
    if ((c = gs_get(head, BYTES("multi"), BYTES("key00020"), &kept, &kept_n)) != GS_OK) return failed("gs_get", c);
    if (scan_all_quiet(head, "multi") != 0) return 1;
    printf("view after a scan ");
    hex(kept, kept_n);
    printf("\n");

    printf("close store with readers %d\n", gs_close(store));
    if ((c = gs_close(old)) != GS_OK) return failed("gs_close", c);
    if ((c = gs_close(head)) != GS_OK) return failed("gs_close", c);
    get(head, "multi", "key00020");
    printf("close store %d\n", gs_close(store));
    printf("close store again %d\n", gs_close(store));
    return 0;
}
