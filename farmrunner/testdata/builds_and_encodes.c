/* Builds targets of a repository on a farm, then makes an input tree, through every function of farmrunner.h.
 * Arguments: the repository, the store, the gateway's endpoint. */
#include "farmrunner.h"

#include <inttypes.h>
#include <stdio.h>
#include <string.h>

static const uint8_t *text(const char *s) { return (const uint8_t *)s; }

static int set(fr_run run, uint32_t option, const char *value) {
    return fr_run_set(run, option, text(value), strlen(value)) == FR_OK;
}

static void say(const char *what, uint64_t handle) {
    const uint8_t *m = NULL;
    size_t n = 0;
    if (fr_message(handle, &m, &n) == FR_OK) printf("%s: %.*s\n", what, (int)n, (const char *)m);
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    printf("abi %" PRIu32 "\n", fr_abi_version());
    fr_run run = 0;
    int32_t code = fr_run_open(FARMRUNNER_ABI_VERSION + 1, &run);
    printf("open with another abi: %d %s run %" PRIu64 "\n", (int)code, fr_last_error(), run);
    if (fr_run_open(FARMRUNNER_ABI_VERSION, &run) != FR_OK) return 1;
    if (!set(run, FR_OPT_ROOT, argv[1]) || !set(run, FR_OPT_STORE, argv[2]) || !set(run, FR_OPT_ENDPOINT, argv[3]) ||
        !set(run, FR_OPT_TOKEN, "secret") || !set(run, FR_OPT_PRINCIPAL, "ann") || !set(run, FR_OPT_PLATFORM, "//cfg:linux") ||
        !set(run, FR_OPT_IMAGE, "registry/buildrules@sha256:00") || !set(run, FR_OPT_PROGRAM, "/usr/bin/buildrules") ||
        !set(run, FR_OPT_PROVIDER, "tree") || !set(run, FR_OPT_STORE_PATH, "/store") || !set(run, FR_OPT_POLL_MS, "0"))
        return 1;
    code = fr_run_begin(run);
    printf("begin without an engine: %d\n", (int)code);
    say("message", run);
    if (!set(run, FR_OPT_ENGINE, "engine 1")) return 1;
    code = fr_run_begin(run);
    if (code != FR_OK) {
        say(fr_last_error(), run);
        return 1;
    }
    code = fr_run_build(run, text("//p:"), 4);
    printf("build //p:: %d\n", (int)code);
    code = fr_run_build(run, text("//q:none"), 8);
    printf("build //q:none: %d\n", (int)code);
    say("message", run);
    uint64_t jobs = 0, cached = 0, ran = 0, failed = 0;
    if (fr_run_summary(run, &jobs, &cached, &ran, &failed) != FR_OK) return 1;
    printf("jobs %" PRIu64 " cached %" PRIu64 " ran %" PRIu64 " failed %" PRIu64 "\n", jobs, cached, ran, failed);

    uint8_t root[FR_DIGEST_LEN];
    if (fr_run_tree(run, root) != FR_OK) return 1;
    fr_tree tree = 0;
    if (fr_tree_open(FARMRUNNER_ABI_VERSION, text(argv[2]), strlen(argv[2]), root, &tree) != FR_OK) return 1;
    uint8_t digest[FR_DIGEST_LEN];
    memset(digest, 0xab, sizeof digest);
    if (fr_tree_add_path(tree, text("p"), 1) != FR_OK) return 1;
    if (fr_tree_add_file(tree, text("out/o.txt"), 9, digest, 3, 0644) != FR_OK) return 1;
    const uint8_t *list = NULL;
    size_t list_len = 0;
    if (fr_tree_encode(tree, &list, &list_len, digest) != FR_OK) return 1;
    printf("list ");
    for (size_t i = 0; i < sizeof digest; i++) printf("%02x", digest[i]);
    printf(" %zu %.6s\n", list_len, (const char *)list);

    code = fr_close(tree);
    printf("close tree %d, again %d\n", (int)code, (int)fr_close(tree));
    code = fr_close(run);
    printf("close run %d, build after close %d\n", (int)code, (int)fr_run_build(run, text("//p:"), 4));
    return 0;
}
