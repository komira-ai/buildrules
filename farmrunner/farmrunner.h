/* farmrunner.h: the C ABI of buildrules' build engine library: the farm runner, its input tree encoder, the targets an edit affects and
 * the predicted key of a target (farmrunner/capi.zig, built as //farmrunner:libfarmrunner).
 *
 * A program opens a run, sets its options, begins it (which captures the repository into the store), builds the targets of patterns on the
 * farm and reads how many jobs were found in the store, ran and failed (fr_run_*). It makes the input tree of a job: the bytes of the
 * list of the paths of a captured tree and of files beside them (fr_tree_*). And it opens a stored build graph and reads which targets an
 * edit of a set of paths affects, in the order a build takes them (fr_graph_*, fr_affected, fr_plan_*), and the predicted key of each of its
 * targets (fr_graph_predicted_key); and it writes the graph of a checkout as a delta on a stored graph (fr_graph_overlay).
 * farmrunner/README.md is the guide; farmrunner/docs/engine-api.md gives the version and the meaning of
 * every symbol, and farmrunner/symbols.txt lists them.
 *
 * The rules every function keeps:
 *  - Objects are handles, 64-bit numbers. A handle that is closed, was never opened, or is of another kind is FR_E_INVALID_HANDLE: a use
 *    after close is a code, not a crash. fr_close closes any handle; 0 is never a handle.
 *  - Every function but fr_abi_version and fr_last_error returns a code: FR_OK (0), an answer below 10, or a failure from 10 up.
 *  - Bytes the caller passes are a pointer and a length, read during the call only. A pointer may be NULL only when its length is 0.
 *  - Bytes the library returns are views into memory a handle owns, valid until the next call on that handle or its close. The caller
 *    frees nothing the library returns; it closes handles.
 *  - Out pointers are written only when the function returns FR_OK.
 *  - One thread at a time uses a handle. fr_run_build returns once every job of the pattern ended.
 *
 * Hand-written, kept beside the library: //farmrunner:unit fails when the version or a number here differs from the library, or a function
 * is declared here that the library does not export (or the other way round); the C programs of //farmrunner:c_program_builds_and_encodes
 * and //farmrunner:c_program_plans call every function through these declarations.
 */
#ifndef FARMRUNNER_H
#define FARMRUNNER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The ABI version this header describes. Every open (fr_run_open, fr_tree_open, fr_graph_open_head, fr_graph_open_trunk,
   fr_graph_open_digest) takes it and refuses another with FR_E_ABI_VERSION. */
#define FARMRUNNER_ABI_VERSION 1

/* Answers. */
#define FR_OK 0
#define FR_TARGETS_FAILED 1

/* Failures of the call itself. */
#define FR_E_INVALID_HANDLE 10
#define FR_E_ABI_VERSION 11
#define FR_E_BAD_ARGUMENT 12
#define FR_E_WRONG_STATE 13
#define FR_E_TOO_MANY_HANDLES 14
#define FR_E_OUT_OF_MEMORY 15
/* A wave, a target, a test or a note past the last of a plan. */
#define FR_E_INDEX_OUT_OF_RANGE 16

/* What a run refuses: an option, the repository, a pattern. fr_message says why. */
#define FR_E_BAD_OPTION 20
#define FR_E_BAD_TREE 21
#define FR_E_BAD_PATTERN 22

/* The farm: no answer, a refusal, an answer that is not a job's result. fr_message says why. */
#define FR_E_FARM_UNAVAILABLE 30
#define FR_E_FARM_REFUSED 31
#define FR_E_FARM_BAD_ANSWER 32

/* What fr_tree_encode refuses: a path the tree does not have; an added file whose path is not one or is taken; a folder record the store
   lacks or holds damaged; a name or a list over what a list holds. fr_message names it. */
#define FR_E_PATH_MISSING 40
#define FR_E_BAD_FILE 41
#define FR_E_BAD_RECORD 42
#define FR_E_TOO_LARGE 43

/* What a graph refuses. A graph open: the space has no head (no graph was written to it); fr_graph_open_trunk: no manifest of that trunk
   is on the chain of parents from the head. The graph cannot answer: its manifest lacks a table the reader reads or has one at a version it
   does not read, a read of a table failed, a row does not decode, or the affected targets (or, for fr_graph_predicted_key, the configured
   nodes) hold a dependency cycle (fr_message of the graph says which; an open that fails makes no handle, and fr_last_error() names its
   error). fr_affected, fr_graph_predicted_key: the target is not one of the graph (fr_message of the graph names it).
   fr_graph_predicted_key: the graph holds no configured node of the target, or of one it depends on, or records no configured target at
   all, as a graph written before configured targets were recorded (fr_message of the graph names the target). */
#define FR_E_NO_GRAPH 50
#define FR_E_UNKNOWN_TRUNK 51
#define FR_E_GRAPH_REFUSED 52
#define FR_E_UNKNOWN_TARGET 53
#define FR_E_NO_CONFIGURED_NODE 54

/* Any other error (file system, store, network): fr_last_error() names it. */
#define FR_E_OTHER 99

/* The length of a digest (SHA-256). */
#define FR_DIGEST_LEN 32

/* The options of a run, each a text (fr_run_set). Required: all but those that say otherwise. */
/* The directory of the repository, RULES.toml at its root. */
#define FR_OPT_ROOT 1
/* The directory of the object store. */
#define FR_OPT_STORE 2
/* The farm's gateway, http://host[:port] or https://host[:port], and the bearer token of who runs the request. */
#define FR_OPT_ENDPOINT 3
#define FR_OPT_TOKEN 4
/* Who runs the request: 1 to 128 lowercase letters, digits, '-', '_' and '.', not first '.'. */
#define FR_OPT_PRINCIPAL 5
/* "untrusted" (when not set): results are written in the principal's private namespace, and its jobs are its own. "trusted": in the shared
   namespace. */
#define FR_OPT_CLASS 6
/* The label of the target platform. */
#define FR_OPT_PLATFORM 7
/* The image a job runs in, pinned by digest, and the absolute path of buildrules in it. */
#define FR_OPT_IMAGE 8
#define FR_OPT_PROGRAM 9
/* The node-local provider that mounts a job's input tree. */
#define FR_OPT_PROVIDER 10
/* The path of the store in a job; and the directory of the host mounted there (optional: the image has the store). */
#define FR_OPT_STORE_PATH 11
#define FR_OPT_STORE_HOST 12
/* The version of the engine, a part of every key: the version of the buildrules of FR_OPT_PROGRAM. */
#define FR_OPT_ENGINE 13
/* Optional: the lowest ISA level of a job's host. */
#define FR_OPT_ISA_LEVEL 14
/* Optional, "true" or "false": whether targets are still sent once one failed; "true" when not set. */
#define FR_OPT_KEEP_GOING 15
/* Optional: the milliseconds between two rounds of asking for results; "2000" when not set. */
#define FR_OPT_POLL_MS 16
/* Optional: the id of the request, to go on with one another client left. */
#define FR_OPT_REQUEST 17

/* How the edited rule files of a plan mark targets (fr_plan_rule_files). It is a property of the graph, not of the edits: the same for every
   plan of one graph, whether or not an edit was a rule file.
   LOADS: the graph's manifest lists table `loads`; a rule file (a .bzl file) marks every target of each package whose build file loads it,
   directly or through other rule files. UNRECORDED: it does not; the graph records no loads, and a rule file marks only the targets whose
   sources hold it, and a note says so. In both, a rule file is not evaluated, and a build file (RULES, BUCK, TARGETS) marks every target of
   its package. A plan does not say whether an edit was a rule file: a caller that must refuse such edits checks the paths it passes. */
#define FR_RULE_FILES_LOADS 1
#define FR_RULE_FILES_UNRECORDED 2

typedef uint64_t fr_run;
typedef uint64_t fr_tree;
typedef uint64_t fr_graph;
typedef uint64_t fr_plan;

/* The library's ABI version: compare it with FARMRUNNER_ABI_VERSION after loading the library. */
uint32_t fr_abi_version(void);

/* The name of the error behind the last failing call on this thread ("" before any). A string of the library, valid while it is loaded;
   never freed. */
const char *fr_last_error(void);

/* Opens a run with no option set. */
int32_t fr_run_open(uint32_t abi_version, fr_run *run);

/* Sets the option (an FR_OPT_ number) to the text value, in place of the one set before. FR_E_BAD_OPTION for a number that is none;
   FR_E_WRONG_STATE once the run began. */
int32_t fr_run_set(fr_run run, uint32_t option, const uint8_t *value, size_t value_len);

/* Begins the run: reads RULES.toml, captures the repository into the store and opens the request. A refused begin leaves the run open and
   not begun: set the option it names and begin again. */
int32_t fr_run_begin(fr_run run);

/* The digest of the root record of the captured tree, for fr_tree_open. FR_E_WRONG_STATE before the run began. */
int32_t fr_run_tree(fr_run run, uint8_t digest[FR_DIGEST_LEN]);

/* Builds the targets the pattern names (a target, `//package:`, `//dir/...`) and every target they depend on: each found in the store, or
   sent to the farm as one job that is given that target's inputs alone. FR_OK when every named target was found or built;
   FR_TARGETS_FAILED when one was not, and fr_message has a line for each. A target with a dependency is not built yet: it fails, its line
   naming the dependency, because nothing reads a dependency's stored providers back. A failure from 10 up is the farm's or the store's own, or a
   pattern that is not one. Memory that runs out is FR_E_OUT_OF_MEMORY, but while a build file is evaluated it fails that target, its line
   ending in "out of memory", and while the farm is connected to it is FR_E_FARM_UNAVAILABLE. FR_E_WRONG_STATE before the run began. */
int32_t fr_run_build(fr_run run, const uint8_t *pattern, size_t pattern_len);

/* The jobs of every pattern the run built so far: how many targets were found in the store or sent, and of them how many were found
   (in the store, or by their job), built, and failed. A target that failed before it had a job, or was skipped, is in none of them:
   fr_run_build says so. FR_E_WRONG_STATE before the run began. */
int32_t fr_run_summary(fr_run run, uint64_t *jobs, uint64_t *cached, uint64_t *ran, uint64_t *failed);

/* Opens an empty input tree list over the captured tree whose root record has the digest root, in the directory store at path store. */
int32_t fr_tree_open(uint32_t abi_version, const uint8_t *store, size_t store_len, const uint8_t root[FR_DIGEST_LEN], fr_tree *tree);

/* Adds a path of the captured tree, relative to its root; a directory brings in everything below it. */
int32_t fr_tree_add_path(fr_tree tree, const uint8_t *path, size_t path_len);

/* Adds a file that is not in the captured tree (the output of a dependency) at path: the SHA-256 and the size of its bytes, which the store
   holds, and its permission bits, at most 07777. */
int32_t fr_tree_add_file(fr_tree tree, const uint8_t *path, size_t path_len, const uint8_t sha256[FR_DIGEST_LEN], uint64_t size, uint32_t mode);

/* The bytes of the list (a view the handle owns) and their SHA-256. The order in which paths and files were added changes nothing. Nothing is
   stored: the list's key in the store is `cas/l/<lowercase hex of digest>`. */
int32_t fr_tree_encode(fr_tree tree, const uint8_t **list, size_t *list_len, uint8_t digest[FR_DIGEST_LEN]);

/* Opens a reader of the build graph of space in the directory store at path store, at the manifest its head names now. cell is the name of
   the repository's root cell, the cell of the graph's labels: an edited path is read from the root of the repository, in that cell. The
   reader reads the store and nothing else; the graph handle owns it until fr_close. */
int32_t fr_graph_open_head(uint32_t abi_version, const uint8_t *store, size_t store_len, const uint8_t *space, size_t space_len,
                           const uint8_t *cell, size_t cell_len, fr_graph *graph);

/* As fr_graph_open_head, at the manifest of trunk trunk, on the chain of parents from the head: FR_E_UNKNOWN_TRUNK when there is none. */
int32_t fr_graph_open_trunk(uint32_t abi_version, const uint8_t *store, size_t store_len, const uint8_t *space, size_t space_len,
                            const uint8_t *cell, size_t cell_len, uint64_t trunk, fr_graph *graph);

/* As fr_graph_open_head, at the manifest with this digest (read during the call). */
int32_t fr_graph_open_digest(uint32_t abi_version, const uint8_t *store, size_t store_len, const uint8_t *space, size_t space_len,
                             const uint8_t *cell, size_t cell_len, const uint8_t digest[FR_DIGEST_LEN], fr_graph *graph);

/* The targets an edit of edit_count paths affects in graph, as a new plan handle in *plan, which the caller closes with fr_close. Edit i is
   the path paths[i] of path_lens[i] bytes, from the root of the repository; present[i] is 1 when the tree holds it and 0 when it was
   deleted; present NULL: every path is there. With needed_for_len above 0, needed_for names a target (`cell//package:name` or
   `//package:name`; a sub-target names its target) and the plan keeps only the affected targets it needs. Every array and text is read
   during the call only. A plan owns copies of everything it answers: it stays valid after its graph is closed. FR_E_BAD_PATTERN: needed_for
   is no target; FR_E_UNKNOWN_TARGET: the graph does not hold it; FR_E_GRAPH_REFUSED: the graph cannot answer. fr_message of the graph says
   why. */
int32_t fr_affected(fr_graph graph, size_t edit_count, const uint8_t *const *paths, const size_t *path_lens, const uint8_t *present,
                    const uint8_t *needed_for, size_t needed_for_len, fr_plan *plan);

/* The trunk of the graph the plan was read from. */
int32_t fr_plan_trunk(fr_plan plan, uint64_t *trunk);

/* How the plan's graph marks targets for an edited rule file: FR_RULE_FILES_LOADS or FR_RULE_FILES_UNRECORDED. */
int32_t fr_plan_rule_files(fr_plan plan, uint32_t *rule_files);

/* The number of waves. Wave 0 holds the affected targets that depend on no affected target; wave k those whose longest chain of affected
   dependencies has k edges, so a build takes the waves in order. 0 when the edits affect nothing. */
int32_t fr_plan_wave_count(fr_plan plan, size_t *waves);

/* The number of targets of a wave, at least 1. */
int32_t fr_plan_wave_size(fr_plan plan, size_t wave, size_t *targets);

/* Target index of wave wave (the targets of a wave sorted by label): its label (`cell//package:name`), its rule type, and the number of
   targets its `tests` attribute names. The texts are views the plan owns, valid until its close. */
int32_t fr_plan_target(fr_plan plan, size_t wave, size_t index, const uint8_t **label, size_t *label_len, const uint8_t **kind,
                       size_t *kind_len, size_t *tests);

/* Test test of that target, in the order of its `tests` attribute: its label, a view the plan owns. */
int32_t fr_plan_test(fr_plan plan, size_t wave, size_t index, size_t test, const uint8_t **label, size_t *label_len);

/* The number of notes: what an edit marked when it was not in the tree, why an edit marked no target, what a rule file could not be
   followed by, in the order of the edits sorted by path; then why needed_for keeps nothing. */
int32_t fr_plan_note_count(fr_plan plan, size_t *notes);

/* Note index, a view the plan owns. */
int32_t fr_plan_note(fr_plan plan, size_t index, const uint8_t **text, size_t *text_len);

/* The predicted key of the target target (`cell//package:name` or `//package:name`; a sub-target names its target) of graph, read during the
   call, into key: engine/key's encoding, before an analysis, of the parts the row of the target's configured node holds, each dependency
   contributing its own predicted key (engine/key/docs/target-key.md, "What a dependency contributes"), made from the graph's table
   `configured` and nothing else. A key is never the name of a stored result: it says which targets an edit reaches and in which order. The key of a target of a plan
   is asked of the graph the plan was read from, by the label fr_plan_target gives. FR_E_BAD_PATTERN: target is no target;
   FR_E_UNKNOWN_TARGET: the graph does not hold it; FR_E_NO_CONFIGURED_NODE: the graph holds no configured node of it or of one it depends on,
   or records no configured target; FR_E_GRAPH_REFUSED: the graph cannot answer. fr_message of the graph says why. */
int32_t fr_graph_predicted_key(fr_graph graph, const uint8_t *target, size_t target_len, uint8_t key[FR_DIGEST_LEN]);

/* The graph of the checkout in the directory repo (repo_len bytes, above 0; RULES.toml at its root) as a delta on graph, an overlay
   (docs/graph-delta.md): edit i of edit_count is the path paths[i] of path_lens[i] bytes, from the root of the repository, edited since the
   graph's tree (a directory made or removed lists the paths in it too). Only the packages the edits touch are evaluated, in the calling
   process; the delta's tables and the overlay manifest are written to the graph's store and space, and no head moves. *digest is the
   manifest's digest, which fr_graph_open_digest opens; fr_affected on that graph gives the affected targets at the checkout. When no row
   differs from graph's, *digest is graph's own manifest and nothing is written; any other overlay lists no table `configured`, and
   fr_graph_predicted_key of its graph gives FR_E_NO_CONFIGURED_NODE. Every array and text is read during the call only. FR_E_BAD_TREE:
   repo cannot be opened, or its RULES.toml cannot be read or is refused; FR_E_GRAPH_REFUSED: the overlay is refused (graph was not written
   by `buildrules graph build`, an edit of RULES.toml, an edited path that is no path, a read of the graph or of the checkout that failed,
   a row that does not decode, a write that failed). fr_message of graph says why. */
int32_t fr_graph_overlay(fr_graph graph, const uint8_t *repo, size_t repo_len, size_t edit_count, const uint8_t *const *paths,
                         const size_t *path_lens, uint8_t digest[FR_DIGEST_LEN]);

/* What the last fr_run_begin or fr_run_build of a run, or fr_tree_encode of a tree, or fr_affected, fr_graph_predicted_key or
   fr_graph_overlay of a graph, has to say (a view the handle owns): why it failed, or a line for each target that was not built; empty
   when there is nothing. */
int32_t fr_message(uint64_t handle, const uint8_t **text, size_t *text_len);

/* Closes any handle and frees what it holds: the one free function of the library. Closing a run ends its request's log: a failure from 10
   up other than FR_E_INVALID_HANDLE is the store's, and the handle is closed all the same. A graph and the plans read from it are closed
   in any order; a closed handle again is FR_E_INVALID_HANDLE. */
int32_t fr_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif
