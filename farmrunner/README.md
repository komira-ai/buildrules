# farmrunner

The build engine's one C library: the farm runner (`engine/client`, `farm.zig`), its input tree encoder (`engine/store`, `input_tree.zig`)
and the targets an edit affects in a stored build graph (`engine/query`, `affected.zig`) and their predicted keys (`keys.zig`), behind a C
ABI. A program in another language loads `//farmrunner:libfarmrunner`, sends the targets of a repository to the farm, each as one job, and
asks which targets an edit reaches, in the order a build takes them, and the predicted key of each. [`farmrunner.h`](farmrunner.h) declares every function with its ownership rule, every code and every
option; [`docs/engine-api.md`](docs/engine-api.md) gives the library's version, the rule that moves it, and the meaning of each symbol of
[`symbols.txt`](symbols.txt).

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
- **The affected targets.** `fr_graph_open_head`, `fr_graph_open_trunk` or `fr_graph_open_digest` opens a reader of the build graph of a
  space in a directory store; `fr_affected` takes the edited paths (each there or deleted) and, optionally, a target to build, and gives a
  plan: the trunk read, the waves (wave 0 depends on no affected target, wave k only on the waves before it), each target with its rule
  type and tests, and the notes, read with the `fr_plan_` accessors and closed with `fr_close`. A plan owns copies of what it says and
  outlives its graph. An edited rule file marks what table `loads` records and is not evaluated; `fr_plan_rule_files` says whether the graph
  records loads, the same for every plan of that graph.
- **A predicted key.** `fr_graph_predicted_key` gives the predicted key of a target of a graph (engine/key/docs/target-key.md), made from
  the graph's table `configured` and nothing else; a graph that holds no configured node of the target, as one written before configured
  targets were recorded, is `FR_E_NO_CONFIGURED_NODE`, naming it, and no key. No producer in this repository writes table `configured`
  yet, so every graph it writes gives that code. A plan holds no key: ask its graph for each target's.
- **An overlay.** `fr_graph_overlay` takes a directory holding a checkout and the paths edited since a graph's tree, evaluates again only
  the packages those edits touch, and writes the graph of the checkout as a delta on the graph (docs/graph-delta.md), giving the digest
  of its manifest: `fr_graph_open_digest` opens it, and `fr_affected` of it gives the waves of the checkout. The head does not move.
- **Handles and codes.** A run, a tree, a graph and a plan are opaque 64-bit handles; every call returns a code; a closed or wrong handle is a code, not a
  crash. `fr_message` says what a failed call was about, and which targets were not built.
- **The version.** `fr_abi_version()` is the library's; every open refuses a caller built for another. It changes only when an existing
  caller would misread the library: new functions, codes and options leave it as it is. It is the major part of the library's semantic
  version (docs/engine-api.md).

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
| `keys.zig` | the predicted key of a target, made from a graph's table `configured` with engine/key's encoding |
| `plan.zig` | a graph and a plan, over engine/query's stored graph and `affected` |
| `run.zig` | a run and an input tree list, over the engine's modules |
| `symbols.txt` | every symbol the library exports, kept by hand (`docs/engine-api.md`) |
| `testkit.zig`, `c_kit.zig`, `plan_kit.zig`, `key_kit.zig`, `symbols_kit.zig` | what the tests share: a repository, a store and a gateway on the loopback interface; the C compiler; a stored graph and the two ways of reading its answer; rows of table `configured` written by hand and the keys engine/key's encoding makes of them; the symbol list's check |

`:unit` runs the tests and `:coverage_floor` holds their coverage; `:c_program_builds_and_encodes` and `:c_program_plans` compile C programs
against the header, link them with the built library and call every function between them, the second under an allocator that counts what
a program leaves live; `:symbol_list_matches_exports` holds `symbols.txt` to the built library's dynamic symbol table. `:libfarmrunner` is Linux x86_64 with a glibc 2.34 floor;
`:libfarmrunner_macos_arm64` is cross-built after a merge.
