/* Reads which targets an edit affects from a stored build graph, through every graph and plan function of farmrunner.h, under an allocator
 * that counts what is live: the program defines malloc and its kin, so the library's allocations (it allocates with libc's malloc) are
 * counted here too, each passed on to glibc's own allocator.
 * Argument: the directory store holding the graph of space main, cell root. */
#include "farmrunner.h"

#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* glibc's allocator, under the names it exports beside malloc. */
extern void *__libc_malloc(size_t size);
extern void *__libc_calloc(size_t n, size_t size);
extern void *__libc_realloc(void *p, size_t size);
extern void *__libc_memalign(size_t alignment, size_t size);
extern void __libc_free(void *p);

/* The number of blocks allocated and not freed. One thread uses the library here. */
static long live = 0;

void *malloc(size_t size) {
    void *p = __libc_malloc(size);
    if (p) live++;
    return p;
}

void *calloc(size_t n, size_t size) {
    void *p = __libc_calloc(n, size);
    if (p) live++;
    return p;
}

void *realloc(void *old, size_t size) {
    void *p = __libc_realloc(old, size);
    if (!old && p) live++;
    if (old && size == 0) live--;
    return p;
}

void free(void *p) {
    if (p) live--;
    __libc_free(p);
}

int posix_memalign(void **out, size_t alignment, size_t size);
int posix_memalign(void **out, size_t alignment, size_t size) {
    if (alignment == 0 || alignment % sizeof(void *) != 0 || (alignment & (alignment - 1)) != 0) return EINVAL;
    void *p = __libc_memalign(alignment, size);
    if (!p) return ENOMEM;
    live++;
    *out = p;
    return 0;
}

void *aligned_alloc(size_t alignment, size_t size) {
    void *p = __libc_memalign(alignment, size);
    if (p) live++;
    return p;
}

void *memalign(size_t alignment, size_t size);
void *memalign(size_t alignment, size_t size) { return aligned_alloc(alignment, size); }

static const uint8_t *text(const char *s) { return (const uint8_t *)s; }

static const char *store;

static int32_t open_head(fr_graph *g) {
    return fr_graph_open_head(FARMRUNNER_ABI_VERSION, text(store), strlen(store), text("main"), 4, text("root"), 4, g);
}

/* A plan of the edits of the n paths, all there, and the target to build when it is not NULL. */
static int32_t affect(fr_graph g, size_t n, const char *const *paths, const char *needed_for, fr_plan *plan) {
    const uint8_t *ps[8];
    size_t lens[8];
    for (size_t i = 0; i < n; i++) {
        ps[i] = text(paths[i]);
        lens[i] = strlen(paths[i]);
    }
    return fr_affected(g, n, ps, lens, NULL, needed_for ? text(needed_for) : NULL, needed_for ? strlen(needed_for) : 0, plan);
}

/* Reads every part of the plan, through every accessor; writes it when out is not NULL, as one line a target (the wave, the label, the
   rule type and the tests), after the trunk and the way rule files mark, before the notes. 0 when every call answered. */
static int read_plan(fr_plan plan, FILE *out) {
    uint64_t trunk = 0;
    uint32_t rule_files = 0;
    size_t waves = 0, notes = 0;
    if (fr_plan_trunk(plan, &trunk) != FR_OK || fr_plan_rule_files(plan, &rule_files) != FR_OK) return 1;
    if (out) fprintf(out, "trunk %" PRIu64 "\nrule files: %s\n", trunk, rule_files == FR_RULE_FILES_LOADS ? "loads" : "unrecorded");
    if (fr_plan_wave_count(plan, &waves) != FR_OK) return 1;
    for (size_t k = 0; k < waves; k++) {
        size_t size = 0;
        if (fr_plan_wave_size(plan, k, &size) != FR_OK) return 1;
        for (size_t i = 0; i < size; i++) {
            const uint8_t *label = NULL, *kind = NULL;
            size_t label_len = 0, kind_len = 0, tests = 0;
            if (fr_plan_target(plan, k, i, &label, &label_len, &kind, &kind_len, &tests) != FR_OK) return 1;
            if (out) fprintf(out, "%zu %.*s %.*s", k, (int)label_len, (const char *)label, (int)kind_len, (const char *)kind);
            for (size_t j = 0; j < tests; j++) {
                const uint8_t *test = NULL;
                size_t test_len = 0;
                if (fr_plan_test(plan, k, i, j, &test, &test_len) != FR_OK) return 1;
                if (out) fprintf(out, " %.*s", (int)test_len, (const char *)test);
            }
            if (out) fprintf(out, "\n");
        }
    }
    if (fr_plan_note_count(plan, &notes) != FR_OK) return 1;
    for (size_t i = 0; i < notes; i++) {
        const uint8_t *note = NULL;
        size_t note_len = 0;
        if (fr_plan_note(plan, i, &note, &note_len) != FR_OK) return 1;
        if (out) fprintf(out, "note: %.*s\n", (int)note_len, (const char *)note);
    }
    return 0;
}

/* One whole use of the library: a graph opened, a plan made and read, both closed. 0 when every call answered. */
static int one_use(void) {
    static const char *const paths[] = {"lib/util.c", "nowhere.txt"};
    fr_graph g = 0;
    fr_plan plan = 0;
    if (open_head(&g) != FR_OK) return 1;
    if (affect(g, 2, paths, "//app:bin_test", &plan) != FR_OK) return 1;
    if (read_plan(plan, NULL) != 0) return 1;
    if (fr_close(plan) != FR_OK) return 1;
    uint8_t key[FR_DIGEST_LEN];
    if (fr_graph_predicted_key(g, text("//lib:base"), 10, key) != FR_E_NO_CONFIGURED_NODE) return 1;
    return fr_close(g) != FR_OK;
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    store = argv[1];
    /* stdout's buffer is allocated now, before anything is counted. */
    printf("abi %" PRIu32 "\n", fr_abi_version());

    fr_graph g = 0;
    int32_t code = fr_graph_open_trunk(FARMRUNNER_ABI_VERSION, text(store), strlen(store), text("main"), 4, text("root"), 4, 7, &g);
    printf("trunk 7: %d %s graph %" PRIu64 "\n", (int)code, fr_last_error(), g);
    code = fr_graph_open_head(FARMRUNNER_ABI_VERSION + 1, text(store), strlen(store), text("main"), 4, text("root"), 4, &g);
    printf("another abi: %d %s graph %" PRIu64 "\n", (int)code, fr_last_error(), g);

    static const char *const one[] = {"lib/base.c"};
    fr_plan plan = 0;
    uint64_t trunk = 0;
    printf("null graph: %d, null plan: %d, close 0: %d\n", (int)affect(0, 1, one, NULL, &plan), (int)fr_plan_trunk(0, &trunk), (int)fr_close(0));
    printf("null edits: %d\n", (int)fr_affected(0, 1, NULL, NULL, NULL, NULL, 0, &plan));

    if (open_head(&g) != FR_OK) return 1;
    uint8_t digest[FR_DIGEST_LEN] = {0};
    code = fr_graph_open_digest(FARMRUNNER_ABI_VERSION, text(store), strlen(store), text("main"), 4, text("root"), 4, digest, &plan);
    printf("digest of no manifest: %d\n", (int)code);
    if (affect(g, 1, one, NULL, &plan) != FR_OK) return 1;
    if (read_plan(plan, stdout) != 0) return 1;
    size_t n = 0;
    printf("wave 9: %d\n", (int)fr_plan_wave_size(plan, 9, &n));
    if (fr_close(plan) != FR_OK) return 1;
    static const char *const cycle[] = {"cyc/x.txt"};
    code = affect(g, 1, cycle, NULL, &plan);
    const uint8_t *m = NULL;
    size_t m_len = 0;
    if (fr_message(g, &m, &m_len) != FR_OK) return 1;
    printf("cycle: %d %.*s\n", (int)code, (int)m_len, (const char *)m);
    /* The graph records no configured target: the named code, its message, and the key left as it was. */
    uint8_t key[FR_DIGEST_LEN] = {0};
    code = fr_graph_predicted_key(g, text("//lib:base"), 10, key);
    if (fr_message(g, &m, &m_len) != FR_OK) return 1;
    printf("predicted key: %d %s %.*s, key[0] %d\n", (int)code, fr_last_error(), (int)m_len, (const char *)m, (int)key[0]);
    printf("null key: %d\n", (int)fr_graph_predicted_key(g, text("//lib:base"), 10, NULL));
    fflush(stdout);

    /* The handle table and the library's other memory that lives as long as it is loaded reach their size in a first use: what is live
       after a second is what that use left. */
    if (one_use() != 0) return 1;
    long before = live;
    if (one_use() != 0) return 1;
    printf("left by a use that closes every handle: %ld\n", live - before);

    /* A consumer that forgets to close its plan: the blocks the plan holds stay live, and closing it frees them. */
    before = live;
    if (affect(g, 1, one, NULL, &plan) != FR_OK) return 1;
    if (read_plan(plan, NULL) != 0) return 1;
    long left = live - before;
    printf("left by a plan not closed: %s\n", left > 0 ? "some" : "none");
    code = fr_close(plan);
    printf("close it: %d, left: %ld, close it again: %d\n", (int)code, live - before, (int)fr_close(plan));
    if (fr_close(g) != FR_OK) return 1;
    return 0;
}
