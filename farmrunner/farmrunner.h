/* farmrunner.h: the C ABI of buildrules' farm runner and of its input tree encoder (farmrunner/capi.zig, built as
 * //farmrunner:libfarmrunner).
 *
 * A program opens a run, sets its options, begins it (which captures the repository into the store), builds the targets of patterns on the
 * farm and reads how many jobs were found in the store, ran and failed (fr_run_*). And it makes the input tree of a job: the bytes of the
 * list of the paths of a captured tree and of files beside them (fr_tree_*). farmrunner/README.md is the guide.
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
 * is declared here that the library does not export (or the other way round); the C program of //farmrunner:c_program_builds_and_encodes
 * calls every function through these declarations.
 */
#ifndef FARMRUNNER_H
#define FARMRUNNER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The ABI version this header describes. fr_run_open and fr_tree_open take it and refuse another with FR_E_ABI_VERSION. */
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

typedef uint64_t fr_run;
typedef uint64_t fr_tree;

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

/* What the last fr_run_begin or fr_run_build of a run, or fr_tree_encode of a tree, has to say (a view the handle owns): why it failed, or a
   line for each target that was not built; empty when there is nothing. */
int32_t fr_message(uint64_t handle, const uint8_t **text, size_t *text_len);

/* Closes any handle and frees what it holds. Closing a run ends its request's log: a failure from 10 up other than FR_E_INVALID_HANDLE is
   the store's, and the handle is closed all the same. */
int32_t fr_close(uint64_t handle);

#ifdef __cplusplus
}
#endif

#endif
