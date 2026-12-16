# What the rules cost on a build farm: cold, no-op, one-file and lockfile builds (2026-12-15)

This page measures what building with the shipped rules costs on a remote-execution farm and what the cache saves. Every number here
comes from a run listed below, with that run's command, its start and end time (UTC, 2026-12-15) and the `Commands:` line Buck2 printed.
Every run executed on the farm: each `Commands:` line says `local: 0`. Wall times are measured; anything said about why a number is what
it is is marked as inferred.

## Setup

**Buck2.** The pinned release (`buck2 --version` of 2026-11-15) runs on a workstation; the farm is the only executor. No remote-cache flag is
turned off.

**Targets.** One target list, built by every run; the same 14 targets each time:

```sh no_run
crates//:ci
crates//:debug
//tools/docs/browser:typecheck
//tools/docs/browser:test
//tools/docs/browser:scripts
//examples/zig:hello_zig
//examples/zig:hello_unit
//examples/cxx:runs_c
//examples/cxx:runs_cxx
//examples/cxx:hermetic_c
//examples/cxx:hermetic_cxx
//examples/mojo/sibfake/chain/a:ci
//examples/mojo/sibfake/chain/b:ci
//examples/mojo/sibfake/chain/c:ci
```

Why this set is representative of what the rules build today:

- **Rust**: `examples/crates` is a Cargo workspace of 10 members whose `Cargo.lock` has 106 packages (`grep -c '^name = '
  examples/crates/Cargo.lock`): tokio, tonic, prost, clap and serde with their proc-macros, crates with build scripts, a crate that builds a
  C library (zstd-sys) and a `links` pair (`linkuser` reads the metadata of `linked`). `crates//:ci` is the lint and test of every member.
- **Node**: `tools/docs/browser` is the TypeScript of the docs site, type-checked with tsc and tested with jest, over a `package-lock.json`
  of 344 packages (`grep -c '"node_modules/' tools/docs/browser/package-lock.json`).
- **Zig**: the hello program and its unit test of `examples/zig`.
- **C and C++**: the hello programs of `examples/cxx`, each built, run and checked for host leaks (`runs_*`, `hermetic_*`).
- **Mojo**: `examples/mojo/sibfake/chain`, three packages where `a` is used by `b` and `b` by `c`, each with its gate, unit and test.
- Every toolchain these need (rustc, clippy, the Zig compiler, Node, the C/C++ toolchain, Mojo) is itself fetched and unpacked by actions,
  so a cold build includes them.

What the set leaves out: the repository's own Zig tools beyond those the targets above need, the Postgres fixture tests, coverage runs, and
every platform other than linux-x86_64.

**A cold cache without turning the cache off.** Each cold run adds one worker property that no worker uses, `buildrules-measure=<salt>`, to
the execution platform's property set, and uses a new salt each time. The platform's properties are part of every action's key, so no action
of that run can hit the action cache of an earlier one; the farm schedules the actions as before (every run below ran on it, `local: 0`).
The property set itself is the farm's configuration (`.buckconfig.local`) and is not written here:

```sh no_run
buck2 clean
buck2 build --console simple \
  -c "buildrules_re.linux_x86_64_properties=<the farm's property set>,buildrules-measure=<salt>" \
  @targets.txt
```

A running daemon does not take a changed `-c` value of that property into the keys of actions it has already built: a build with a new salt
and the old daemon ran no action. Each cold run therefore starts after `buck2 clean`, which stops the daemon.

**The edit runs** use the salt of the last cold run (`cold4`), so their baseline is the cache that run filled. Each edit run is: make one
change, run the sync step the change needs (if any), build the same target list, then restore the file and build again (the "back" build).

## Results

Medians and ranges are over three runs of each case. Wall time is the time of the `buck2 build` command alone; a sync step, where a case has
one, is listed beside it. The execute column sums, over the actions that ran, the time the farm reports executing them (the `Re.Execute`
stage of `buck2 log show`); the remainder of the wall time is the farm's queue and the client's own work.

| case | actions that ran (`Commands:`) | wall, median (range) | execute summed, median (range) |
|---|---|---|---|
| cold build | 413 | 2689 s (1828 – 3847) | 3384 s (3324 – 3450) |
| no-op rebuild | 0 | 0.11 s (0.10 – 0.11) | 0 |
| Rust: one-line edit of `crates/linked/src/lib.rs` | 12 | 49.5 s (39.8 – 123.8) | 41 s (36 – 46) |
| Zig: one-line edit of `hello.zig` | 2 | 46.3 s (38.9 – 88.9) | 27 s (27 – 42) |
| C: one-line edit of `hello.c` | 4 | 1143 s (69 – 1328) | 39 s (35 – 43) |
| C++: one-line edit of `hello.cpp` | 4 | 56.2 s (52.5 – 92.3) | 41 s (36 – 42) |
| Node: one-line edit of `src/copy.ts` | 3 | 13.5 s (11.5 – 19.9) | 18 s (17 – 20) |
| Mojo: one-function edit of package `a` | 3 | 176.3 s (83.1 – 793.8) | 31 s (29 – 35) |
| Cargo.lock: bump `serde_json` | 13 | 456.8 s (436.2 – 1169.6) | 58 s (57 – 69) |
| package-lock.json: add `left-pad` | 4 | 412.0 s (164.3 – 1700.4) | 34 s (24 – 65) |
| any "back" build (edit undone) | all cached | 0.2 – 0.6 s | 0 |

### Every run

Times are UTC on 2026-12-15. "Execute" and "queue" are the summed `Re.Execute` and `Re.Queue` stages of the run's event log; actions run in
parallel, so either sum can exceed the wall time.

| run | start – end | wall | `Commands:` | queue | execute |
|---|---|---|---|---|---|
| cold2 | 07:13:36 – 07:58:25 | 2689.2 s | 413 (cached: 0, remote: 413, local: 0) | 85059 s | 3450 s |
| cold3 | 07:58:26 – 09:02:33 | 3847.5 s | 413 (cached: 0, remote: 413, local: 0) | 39282 s | 3384 s |
| cold4 | 09:02:34 – 09:33:02 | 1828.1 s | 413 (cached: 0, remote: 413, local: 0) | 21790 s | 3324 s |
| noop2 | 07:58:25 – 07:58:26 | 0.108 s | none printed; no action in the event log | 0 | 0 |
| noop3 | 09:02:34 – 09:02:34 | 0.111 s | none printed; no action in the event log | 0 | 0 |
| noop4 | 09:33:02 – 09:33:02 | 0.104 s | none printed; no action in the event log | 0 | 0 |
| edit_rust1 | 09:34:39 – 09:36:43 | 123.8 s | 12 (cached: 0, remote: 12, local: 0) | 137 s | 41 s |
| edit_rust2 | 09:36:44 – 09:37:33 | 49.5 s | 12 (cached: 0, remote: 12, local: 0) | 44 s | 46 s |
| edit_rust3 | 09:37:34 – 09:38:14 | 39.8 s | 12 (cached: 0, remote: 12, local: 0) | 68 s | 36 s |
| edit_zig1 | 09:38:15 – 09:38:53 | 38.9 s | 2 (cached: 0, remote: 2, local: 0) | 11 s | 27 s |
| edit_zig2 | 09:38:54 – 09:39:40 | 46.3 s | 2 (cached: 0, remote: 2, local: 0) | 4 s | 42 s |
| edit_zig3 | 09:39:41 – 09:41:10 | 88.9 s | 2 (cached: 0, remote: 2, local: 0) | 61 s | 27 s |
| edit_c1 | 09:41:10 – 10:03:18 | 1328.2 s | 4 (cached: 0, remote: 4, local: 0) | 1262 s | 43 s |
| edit_c2 | 10:03:19 – 10:22:22 | 1142.8 s | 4 (cached: 0, remote: 4, local: 0) | 1115 s | 35 s |
| edit_c3 | 10:22:22 – 10:23:31 | 69.3 s | 4 (cached: 0, remote: 4, local: 0) | 33 s | 39 s |
| edit_cxx1 | 10:23:32 – 10:25:04 | 92.3 s | 4 (cached: 0, remote: 4, local: 0) | 52 s | 41 s |
| edit_cxx2 | 10:25:05 – 10:26:01 | 56.2 s | 4 (cached: 0, remote: 4, local: 0) | 18 s | 42 s |
| edit_cxx3 | 10:26:02 – 10:26:54 | 52.5 s | 4 (cached: 0, remote: 4, local: 0) | 19 s | 36 s |
| edit_node1 | 10:26:55 – 10:27:06 | 11.5 s | 3 (cached: 0, remote: 3, local: 0) | 7 s | 17 s |
| edit_node2 | 10:27:07 – 10:27:27 | 19.9 s | 3 (cached: 0, remote: 3, local: 0) | 15 s | 20 s |
| edit_node3 | 10:27:27 – 10:27:41 | 13.5 s | 3 (cached: 0, remote: 3, local: 0) | 8 s | 18 s |
| sync_mojo1 | 10:27:41 – 11:02:46 | 2104.3 s | 76 (cached: 0, remote: 76, local: 0) | 4580 s | 6996 s |
| edit_mojo1 | 11:02:46 – 11:04:09 | 83.1 s | 3 (cached: 0, remote: 3, local: 0) | 48 s | 35 s |
| sync_mojo2 | 11:04:10 – 11:04:16 | 5.6 s | 1 (cached: 0, remote: 1, local: 0) | 2 s | 3 s |
| edit_mojo2 | 11:04:16 – 11:07:12 | 176.3 s | 3 (cached: 0, remote: 3, local: 0) | 145 s | 31 s |
| sync_mojo3 | 11:07:13 – 11:07:17 | 4.7 s | 1 (cached: 0, remote: 1, local: 0) | 3 s | 1 s |
| edit_mojo3 | 11:07:17 – 11:20:31 | 793.8 s | 3 (cached: 0, remote: 3, local: 0) | 764 s | 29 s |
| sync_rustlock1 | 11:20:33 – 11:22:10 | 97.3 s | 4 (cached: 0, remote: 4, local: 0) | 56 s | 43 s |
| edit_rustlock1 | 11:22:10 – 11:29:47 | 456.8 s | 13 (cached: 0, remote: 13, local: 0) | 515 s | 57 s |
| sync_rustlock2 | 11:29:49 – 11:32:30 | 160.3 s | 2 (cached: 0, remote: 2, local: 0) | 140 s | 19 s |
| edit_rustlock2 | 11:32:30 – 11:51:59 | 1169.6 s | 13 (cached: 0, remote: 13, local: 0) | 2669 s | 58 s |
| sync_rustlock3 | 11:52:01 – 11:52:41 | 39.8 s | 2 (cached: 0, remote: 2, local: 0) | 8 s | 31 s |
| edit_rustlock3 | 11:52:41 – 11:59:58 | 436.2 s | 13 (cached: 0, remote: 13, local: 0) | 666 s | 69 s |
| sync_nodelock1 | 11:59:59 – 12:03:39 | 219.7 s | 12 (cached: 0, remote: 12, local: 0) | 648 s | 257 s |
| edit_nodelock1 | 12:03:39 – 12:10:31 | 412.0 s | 4 (cached: 0, remote: 4, local: 0) | 703 s | 34 s |
| edit_nodelock4 | 13:23:38 – 13:51:59 | 1700.4 s | 4 (cached: 0, remote: 4, local: 0) | 3918 s | 65 s |
| edit_nodelock7 | 14:54:33 – 14:57:17 | 164.3 s | 4 (cached: 0, remote: 4, local: 0) | 384 s | 24 s |

Every "back" build (`back_<case><n>`, run right after each edit run above) printed a `Commands:` line with every action cached
(`cached: N, remote: 0, local: 0`, N as in the edit run; 1 for the Cargo.lock case). The back builds of the counted runs took 0.2 – 0.6 s.

Runs taken but not counted, each with its reason, are under [Runs not counted](#runs-not-counted).

### The commands

Each edit run:

```sh no_run
# 1. the change (one of):
#    Rust:  a `pub const` added before the test module of examples/crates/crates/linked/src/lib.rs
#    Zig:   a `pub const` appended to examples/zig/hello.zig
#    C/C++: a declared and defined `const char` array appended to examples/cxx/hello.c or hello.cpp
#    Node:  an `export const` appended to tools/docs/browser/src/copy.ts
#    Mojo:  a `def` appended to examples/mojo/sibfake/chain/a/src/chain_a/__init__.mojo
# 2. the sync step, where the change needs one:
buck2 run //examples/mojo/sibfake/chain/a:sync                      # Mojo
(cd examples/crates && cargo update -p serde_json --precise 1.0.152) # Cargo.lock (1.0.153, 1.0.154 in runs 2 and 3)
buck2 build crates//:sync --out examples/crates
(cd tools/docs/browser && npm install --package-lock-only --ignore-scripts --save-dev --save-exact left-pad@1.3.0) # 1.1.2, 1.1.0 in the other counted runs
(cd tools/docs/browser && buck2 run buildrules//rules/kpin -- update --pins pins.toml --lock pins.lock.bzl --npm package-lock.json)
# 3. the measured build, with the salt of the last cold run:
buck2 build --console simple \
  -c "buildrules_re.linux_x86_64_properties=<the farm's property set>,buildrules-measure=<salt>" \
  @targets.txt
# 4. restore the files and build again (the "back" build), with the same command
```

Each sync step and each build ran with the same `-c` value. A no-op rebuild is the build command again, right after a cold run, with nothing
changed.

## What each number shows

- **Cold build: 413 actions, 2689 s median.** Everything from an empty action cache: the toolchains unpacked, 191 rustc actions and
  92 crate unpacks (the event log of each cold run), the Zig tools the rules use built and tested, and every check of the 14 targets.
  The work the farm did was steady
  (3324 – 3450 s of execution summed); the wall time was not, because the actions waited in the farm's queue for 21790 – 85059 s summed.
  The spread of the cold wall time is the farm's load, not the build.
- **No-op rebuild: no action, about 0.1 s.** With nothing changed, Buck2 runs nothing and does not ask the farm; the whole graph is the
  daemon's state.
- **A one-file edit re-runs only the actions downstream of that file.** Rust: the edited crate `linked` (two rustc library actions, its build
  script, two clippy lints, its test binary and the test run) and its dependent `linkuser` (build script, library, two lints, test binary),
  12 actions of 413. Zig: the program and its unit test, 2. C and C++: compile, link, the run check and the hermetic check, 4 each. Node:
  tsc for `:typecheck` and `:scripts` and jest for `:test`, 3. Mojo: package `a`'s unit, test binary and gate, 3; `b` and `c` ran no action
  (measured; why their inputs did not change was not established).
- **A lockfile bump re-runs one dependency and what uses it.** Bumping `serde_json` re-ran its unpack, its build script and its two rustc
  actions, the one member that uses it (`macros`: a library build, three lints, two test binaries, two test runs) and the lock-table
  check: 13 actions. Adding `left-pad` to the Node lockfile re-ran the `node_modules` tree and the three tsc and jest actions: 4.
- **The sync steps are farm actions too.** The Mojo `:sync` built its tool the first time (76 actions, 2104 s) and then ran one action
  (about 5 s). The Cargo sync ran 2 – 4 actions (40 – 160 s); the Node `kpin` update built and tested its tool the first time (12 actions)
  and was cached after.
- **The Mojo `:sync` wrote more than the package's lock.** Its first run rewrote `toolchains/mojo_pins.bzl` for linux-x86_64 alone
  ([#310](https://github.com/komira-ai/buildrules/issues/310)). The rewritten file stayed in place for the Mojo and lockfile runs
  that followed it, and was restored before the later Node lockfile runs. It changed no measured action's key: the "back" builds made with it in place hit the cache for every action.
- **Undoing an edit costs nothing.** Every "back" build was all cache hits in under a second: the action cache keeps the earlier outputs, so
  going back to a state already built is a lookup.
- **Queue against execution.** In every incremental case the execution summed is under 70 s; where the wall time is much longer (C runs 1
  and 2, Mojo run 3, the lockfile runs), the event log shows the time spent in the farm's queue (for example 1262 s of 1328 s in `edit_c1`).
  Inferred: on an idle farm an incremental build here takes about its execute time.

## What the numbers do not show

- **Downloads from the internet.** The salt changes the action keys, not the content store: sources and toolchains fetched by earlier
  builds were already in the farm's store, so no cold run here downloaded them. A first build on a new farm adds those downloads.
- **An idle farm.** The farm served other builds during these runs; queue time varied by a factor of four between cold runs. The wall
  times are what this farm gave on this day, not a property of the rules.
- **Local builds or other machines.** Nothing ran locally (`local: 0` throughout), and nothing here compares against `cargo`, `npm`, `zig
  build` or a local Buck2 build.
- **Other platforms.** Only linux-x86_64 execution was measured.
- **A Mojo lockfile change, or a Zig or C dependency bump.** The Mojo chain's packages depend on each other by path, so it has no external
  dependency to bump; the Zig and C examples have no dependency lockfile. Only Cargo.lock and package-lock.json were measured.
- **Coverage.** The coverage targets (`crates//:coverage` and the coverage of the Zig tools) are not in the target set.
- **Larger edits.** Each edit is one line or one function in one file; an edit to a crate many others use re-runs more.

## Runs not counted

Three farm windows are left out of every number above, each as the console log of the run it fell in shows it: 05:11:02 – 05:56:58,
when the farm answered actions `Unavailable` and its content store answered `503` to uploads (first at 05:16:40); 13:08:11, one action
answered `Unavailable`; and 14:15:50 – 14:21:52, three writes answered `503`. Every counted run started and ended outside them. The runs they touched, and the others not counted:

- **A first cold run, 03:12:42 – 05:56:58.** Its upload to the farm's content store was answered `503` from 05:16:40; it failed on
  `//examples/mojo/sibfake/chain/b:test_chain_b__bin` with `remote_upload_error ... 503 ServiceUnavailable` after 407 actions. Discarded;
  the three counted cold runs started at 07:13:36 and later, with no such line in their logs.
- **A first Rust edit, 09:33:13 – 09:34:13.** The edit appended the new item after the file's test module, and the lint action failed with
  clippy's `items-after-test-module` (the rules hold `-D warnings`). That is the lint working, not a build-time sample; the edit was moved
  before the test module and the case re-run (`edit_rust1` – `3` above).
- **edit_nodelock2, 12:10:33 – 13:18:07, 4053.9 s.** During the run the farm answered one action with `Unavailable: the task tool exited
  nonzero (exit code Some(13)); the action's deadline (3000s from when it was asked for) left no time for another attempt` (13:08:11) and
  the client retried it; that action's execute time was 828 s against about 10 s in the other runs. Its `Commands:` line was the same 4
  (cached: 0, remote: 4, local: 0). Not counted because the farm fault is in its time; `edit_nodelock4` replaces it.
- **edit_nodelock3, 13:18:10 – 13:22:36.** `left-pad@1.1.3`: the `:scripts` tsc action failed (`error TS2318: Cannot find global type
  'Object'` and the like) after 179 s of execution, against about 2 s in the other runs. Building the same change again (13:52:01 – 14:03:43)
  passed: the failure did not follow the input. That second build hit the cache for the three actions that had succeeded (`Commands: 4
  (cached: 3, remote: 1, local: 0)`), so it is not a sample either.
- **edit_nodelock6, 14:03:55 – 14:34:03, 1808.6 s.** `left-pad@1.1.1`, taken to replace `edit_nodelock3`. The build finished
  (`Commands: 4 (cached: 0, remote: 4, local: 0)`) only after the client retried one action three times: the farm answered `Unavailable:
  ... the write of cas/... failed: store answered 503 ServiceUnavailable: The store did not answer` at 14:15:50, 14:18:49 and 14:21:52.
  Not counted; `edit_nodelock7` (`left-pad@1.1.0`, with no such line in its log) replaces it.
