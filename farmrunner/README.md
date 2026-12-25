# farmrunner

The farm runner of the build engine (`engine/client`, `farm.zig`) and its input tree encoder (`engine/store`, `input_tree.zig`) behind a C
ABI: a program in another language loads `//farmrunner:libfarmrunner` and sends the targets of a repository to the farm, each as one job.
[`farmrunner.h`](farmrunner.h) declares every function with its ownership rule, every code and every option.

## Use

```c
#include <string.h>
#include "farmrunner.h"

static int32_t set(fr_run run, uint32_t option, const char *text) {
    return fr_run_set(run, option, (const uint8_t *)text, strlen(text));
}

/* Builds the targets of pattern in the repository at root for principal: FR_OK, FR_TARGETS_FAILED, or a failure from 10 up. */
int32_t build(const char *root, const char *principal, const char *pattern, uint64_t *jobs, uint64_t *cached, uint64_t *ran, uint64_t *failed) {
    fr_run run;
    int32_t code;
    if (fr_abi_version() != FARMRUNNER_ABI_VERSION) return FR_E_ABI_VERSION;
    if ((code = fr_run_open(FARMRUNNER_ABI_VERSION, &run)) != FR_OK) return code;
    code = set(run, FR_OPT_ROOT, root);
    if (code == FR_OK) code = set(run, FR_OPT_PRINCIPAL, principal);
    /* and each other option the header says a run needs */
    if (code == FR_OK) code = fr_run_begin(run);
    if (code == FR_OK) {
        code = fr_run_build(run, (const uint8_t *)pattern, strlen(pattern));
        fr_run_summary(run, jobs, cached, ran, failed);
    }
    fr_close(run);
    return code;
}
```

- **A run.** `fr_run_begin` reads `RULES.toml`, captures the repository's directory into the store (only what the store lacks is written)
  and opens the request. `fr_run_build` builds the targets of one pattern and everything they depend on: a target whose result the store
  holds is not sent; any other is one job, mounted the files its key read and its dependencies' outputs, and no other target's inputs. It
  returns once each job ended. `fr_run_summary` counts the jobs of every pattern so far.
- **The principal.** With `FR_OPT_CLASS` `untrusted`, the default, results go to the private namespace of `FR_OPT_PRINCIPAL`, and that
  namespace is a part of each job's id, so two principals never share a job. `trusted` writes the shared namespace.
- **An input tree.** `fr_tree_open` takes the digest of a captured tree (`fr_run_tree`), `fr_tree_add_path` and `fr_tree_add_file` its
  contents, and `fr_tree_encode` gives the bytes and the digest of the list. The caller stores them under `cas/l/<digest>`.
- **Handles and codes.** A run and a tree are opaque 64-bit handles; every call returns a code; a closed or wrong handle is a code, not a
  crash. `fr_message` says what a failed call was about, and which targets were not built.
- **The version.** `fr_abi_version()` is the library's; both opens refuse a caller built for another. It changes only when an existing caller
  would misread the library: new functions, codes and options leave it as it is.

## Limits

- A target with a dependency fails, naming the dependency: neither the library nor the `job-build` command a job runs reads the stored
  providers of a dependency back yet. Targets with no dependency build.
- The store is a directory both this machine and the job's host see.
- A file changed after `fr_run_begin` and before its target is keyed makes a job that refuses its key: the target fails.
- One thread at a time uses a handle, and a build cannot be cancelled from another.

## Files

| file | what it holds |
|---|---|
| `farmrunner.h` | the C declarations, written by hand and held to the library by `:unit` |
| `capi.zig` | the exported functions, the codes and the handles (`//graphstore:handles`) |
| `run.zig` | a run and an input tree list, over the engine's modules |
| `testkit.zig`, `c_kit.zig` | what the tests share: a repository, a store and a gateway on the loopback interface; the C compiler |

`:unit` runs the tests and `:coverage_floor` holds their coverage; `:c_program_builds_and_encodes` compiles a C program against the header,
links it with the built library and calls every function. `:libfarmrunner` is Linux x86_64 with a glibc 2.34 floor;
`:libfarmrunner_macos_arm64` is cross-built after a merge.
