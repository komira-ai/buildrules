# The event log and the build report

A request is one build a client asks for: one or more targets at one tree, under one request id. Each target is built by a target job
(engine/job/target_job.zig), which may run anywhere the client sends it. The jobs and the client write what happens to the store as
events, so a reader that holds nothing of the request, a client started again or `buildrules log`, reads it back by the request id.

## Where the events are

Every event is one object of the store, written create-only:

| object | what |
|---|---|
| `requests/<request>/<job>/<seq>` | event `seq` (0, 1, 2, ... in decimal) of the stream `job` |
| `requests/<request>/jobs/<n>` | slot `n` (0, 1, 2, ... in decimal): the id of the n-th stream of the request |

A stream is the events one writer writes. A target job writes under its job id (the hexadecimal of the target's key, for
`buildrules job-build --request`); the client writes under `client`. A request id and a job id are each 1 to 128 lowercase ASCII letters,
digits, `-`, `_` and `.`, not starting with `.`; no job is called `jobs`.

A store cannot list its objects, so a reader finds a request's streams by its slots. A writer takes the first free slot before its first
event, unless event 0 of its stream is already there: a job run again under the same id continues its stream after the events of the
first run and takes no second slot. Nothing is written past the first free number of either kind, so a reader reads 0, 1, 2, ... up to the
first number the store does not hold. A writer that meets a number another writer took looks for the next free one (create-only tells
it), so two writers never lose an event. The next free number is found by doubling the step from the last number known taken and then
halving the gap: joining a stream of n events, or a request of n streams, reads about 2 log2(n) objects, each its first byte only.

## The record

An event is the `EVT` record, version 1 (engine/events/record.zig):

    "EVT"  version u8 (1)  time_us uvarint  kind u8  body str

`time_us` is the writer's clock, in microseconds since the Unix epoch. The body holds the kind's fields in this order:

| kind | written by | fields |
|---|---|---|
| 1 `job_start` | the job, first | target str, platform str, key (32 bytes, the key the caller expects), principal str, trusted bool |
| 2 `target_hit` | the job, when the result record was found under the key | result (32 bytes, the record's digest), namespace str (`shared` or `private/<principal>`) |
| 3 `action_hit` | the job, for an action found in the action cache | action, key (32 bytes) |
| 4 `action_start` | the job, when it asks the sandbox to run an action's process | action |
| 5 `action_end` | the job, when an action ran (a process, or in-process) | action, key (32 bytes), duration_us uvarint (as the sandbox measured; 0 in-process), status |
| 6 `failure` | the job, when a command failed | action, status, stdout blob, stderr blob: the log's digests |
| 7 `dynamic_round` | the job, for a round of dynamic steps that has not run | round uvarint, steps uvarint, deferred uvarint (the actions that wait) |
| 8 `finish` | the job, last | outcome u8 (1 hit, 2 built, 3 failed, 4 refused, 5 pending), label str (the configured label; the target as named on a hit), result (0, or 1 and 32 bytes), ran uvarint, output_count uvarint, output*, message str |
| 9 `request_start` | the client | targets uvarint |
| 10 `skip` | the client, for a target whose job it did not run | target str, key (0, or 1 and 32 bytes), reason str |
| 11 `request_end` | the client, last | nothing |

An action is its category str and its identifier str (empty when it has none). A status is 1 and the exit code u8, 2 and the signal u8,
or 3 for a command that ran out of time. A bool is 0 or 1. Blobs, strings, varints and outputs are those of the action cache record
(engine/key/docs/action-cache.md): a blob is its size and SHA-256, the bytes the object `cas/l/<sha256>`.

A job that ends in an error (of its store, or of its sandbox) writes no finish. A store error while an event is written is the job's
store error, as any other: the job is run again, and its stream goes on.

**Additive.** The body is a length-prefixed string, so a reader steps over a body it does not know. A kind it does not know is read as
`unknown` (its number and its bytes), shown as such and otherwise left alone; bytes after the fields it knows are left unread. A new kind,
or a new field at the end of a kind, is added without a new version, and a reader of this version reads the records of a later writer.
`record_test.zig` reads a record of a kind this version does not know and a body longer than the fields it knows.

## The log

`buildrules log REQUEST --store DIR [--follow] [--build-report FILE]` reads the request's slots and then each stream's events, prints a
line for each event and then the summary line:

    [0.000s] //p:a: job started for //cfg:linux (trusted job of ci), key 0f1e...
    [0.004s] //p:a: action `cc a` started
    [0.011s] //p:a: action `cc a` exited 3 after 0.007000s
    [0.011s] //p:a: action `cc a` failed (exited 3); its log: stdout 9a0b... (8 bytes), stderr 3c4d... (5 bytes)
    [0.012s] //p:a: finished: failed
    Jobs: 1 (cached: 0, ran: 0, failed: 1)

Each line is the event's time since the first event of the request, the target of its stream (the job id until its `job_start` is read),
and what happened. Each stream keeps the order it was written in, whatever its times say; the streams are merged by time, the earliest
next event first, two of one time in the order of their slots.

**The summary line** `Jobs: N (cached: N, ran: N, failed: N)` counts the target jobs of the request (every stream but the client's) by
how each last finished: `cached` a hit of its result record, `ran` built, `failed` failed, refused or pending. A job with no finish yet
counts in `Jobs` alone. A job whose actions were all found in the action cache still ran: its target's result was not stored before.
The line replaces Buck2's `Commands: N (cached: N, remote: N, local: N)` as the evidence of a build.

With `--follow` the command reads again, about once a second, and prints what was written since, until the request has ended: the
client's stream has its `request_end`, or, with no client stream, every job has finished. A request with no stream yet has ended
by that rule, so follow a request once its client has started it (its `request_start` is written before any job is sent).

## The build report

`--build-report FILE` writes a JSON object, printed with two spaces of indent and a key per line, as Buck2 prints its `--build-report`:

```json
{
  "success": false,
  "results": {
    "//p:a": {
      "success": "FAIL",
      "status": "failed",
      "label": "root//p:a (root//cfg:linux#...)",
      "key": "<64 hex>",
      "result": null,
      "outputs": {},
      "errors": [
        {
          "message_content": "0",
          "action_error": {
            "key": { "owner": "root//p:a (root//cfg:linux#...)" },
            "name": { "category": "cc", "identifier": "a" },
            "stdout_content": "1",
            "stderr_content": "2",
            "stdout_digest": { "sha256": "<64 hex>", "size": 8 },
            "stderr_digest": { "sha256": "<64 hex>", "size": 5 }
          }
        }
      ],
      "failing_action": "cc a",
      "log": { "stdout": { "sha256": "<64 hex>", "size": 8 }, "stderr": { "sha256": "<64 hex>", "size": 5 } },
      "message": null,
      "configured": { "//cfg:linux": { "success": "FAIL", "outputs": { "DEFAULT": [] }, "errors": [ ... ] } }
    }
  },
  "strings": { "0": "action `cc a` exited 3", "1": "partial\n", "2": "boom\n" },
  "jobs": { "jobs": 1, "cached": 0, "ran": 0, "failed": 1 }
}
```

(The object above is shown with its arrays and short objects on one line; the file has a key per line.)

Per target, keyed by the target as its job was asked for (sorted bytewise):

| field | what |
|---|---|
| `status` | `hit` (its result record was found), `ran` (built), `failed` (failed, refused, pending, or no finish), `skipped` (the client skipped it) |
| `label` | the configured label, from the finish |
| `key` | the key the job was given, hexadecimal; for a skipped target the key the client had, or null |
| `result` | the digest of the result record, or null |
| `outputs` | each output of the result record by its path: `kind` (`file`, `directory`, `symlink`), and a file's `digest`, `size` and `mode`, a directory's `digest` (of its folder record), a link's `target` |
| `failing_action` | the failed action's category and identifier, or null |
| `log` | the digests (`sha256`, `size`) of the failed action's stdout and stderr, or null |
| `message` | why the job was refused, what a pending one waits for, why the target was skipped, or that the job has not finished; else null |
| `success`, `configured`, `errors` | as Buck2 has them (below) |

The top level has `success` (true when every target was a hit or ran), `results`, `strings` and `jobs` (the summary line's counts).

**Buck2's names.** The scripts that read Buck2's `--build-report` read these names, and the report keeps them with Buck2's meaning:
`results`; per target `success` (`SUCCESS` or `FAIL`), `configured` (one entry, the platform the job was given, with its `success`,
`outputs` (`DEFAULT`, the output paths) and `errors`), and `errors`, each with `message_content` and, for a failed action,
`action_error` with `key.owner` (the configured label), `name.category`, `name.identifier`, `stdout_content` and `stderr_content`; and
`strings`, the texts those `_content` fields name by id. An action's stdout and stderr are in `strings` when the store holds their blobs
and they are UTF-8; their digests are in `stdout_digest` and `stderr_digest` either way. One name those scripts read is not kept:
`project_root`, the directory Buck2's output paths are below. An output here is in the store, named by its digest, not a file under a
project's root. Every other string of the report is made UTF-8, a byte that does not begin a valid sequence replaced by `?`.
