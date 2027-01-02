# rules/coverage: kcov and the coverage path tools

Line coverage of Mojo tests (docs/contract.md, section 12),: the test is a debug build, linked through a `zig` that keeps
the line tables and rewrites the action's directories out of them, run under kcov, its Cobertura report mapped to repository paths. **linux x86_64 only.**

| target | what | origin |
|---|---|---|
| `:kcov` | kcov v42 built from source with the pinned zig 0.12: `bin/kcov`, `lib/libgcc_s.so.1` | `kcov_build`, `conda_payload`, `elf_rpath`, the curl shim |
| `:debug_relocate`, `:cov_zig` | the `real/zig`-fronting link directory of a coverage build (`cov_link`, one per Mojo version, in `toolchains//:mojo_<v>_cov_link`) | `cov_link` tools |
| `:cov_normalize` | a kcov report in repository paths, with bytes that do not depend on the run | same |
| `:cov_run` | runs one test binary under kcov in a tree of copies of its sources, then `cov_normalize` | new: the part a mopm unit needs; `--env NAME=VALUE` and `--data-env NAME` give the test its variables and the tree it runs in as its staged-data directory (docs/contract.md section 12.9) |
| `:cov_summary` | the package's lines hit and recorded, from the reports and (Mojo) the sources of the functions no test compiled; fails when a source of the library is in none | new; `tools/mojo_src.zig` reads the sources |

Every tool is built behind its unit tests; the process cases of `cov_zig`, `debug_relocate` and `cov_normalize` are `zig_test`s that run the executable
and are validations of the public target.

Not included: kcov's own check suite (`kcov_check`, `loader_closure_check`, the identity and reproducibility checks), `covcheck` (policy, holds, the census, the PR check run). The branch coverage of
Mojo, whose tools are in [`branch/`](branch/README.md), is below. The floors of the Zig, Node and Mojo packages are below.

## Mojo coverage

`mojo_package` (`rules/mojo/defs.bzl`, docs/contract.md section 12.4) builds each test again as a debug build and runs it under kcov (`:cov_run`, `:cov_normalize`); `cov_summary` folds the reports into `:coverage`.
kcov records lines only for a Mojo executable, so the branch figure comes from the compiler's own IR: the same test is also compiled to LLVM bitcode, instrumented with profile counters, run, and the
branches of the library's sources in the annotated IR are classified (`branch/README.md`); `cov_summary --branch-lcov` folds those records into the `branches` rows of `:coverage`.

| output | what |
|---|---|
| `:coverage` | `coverage.txt`: `<path> <hit>/<total> <n>%` per file, then `total`; a source with no executable line is `0/0`; red if a source of the library is in no report. Then, in the same form with `branches ` in front of each row, the arms of the decisions of each source that some test took, and `branches total` (also for a package whose tests link native libraries: the instrumented link is given them) |
| `:coverage[reports]` | the per-line records the file was counted from: one Cobertura XML per test, `<line number hits>` per recorded line under a `<class filename>` in repository paths, branch attributes as kcov wrote them (none for Mojo); and `uncompiled.cobertura.xml`, the lines no test compiled (below) with hits 0. `[reports_of_tests]` and `[reports_uncompiled]` are the two parts |
| `:coverage[branches]` | the branch records the `branches` rows were counted from: one lcov file per test, `SF:` repository path, `BRDA:<line>,<col>:<kind>:<n>/<N>,<arm>,<count or ->` per arm of each decision (format and rules: `branch/README.md`); and `uncompiled.branches.info`, the arms of the decision words of the code no test compiled, all `-`. `[branches_of_tests]` and `[branches_uncompiled]` are the two parts |
| `:coverage[excluded_uncompiled]` | `uncompiled.excluded.txt`: the lines and branch arms of the code no test compiled that call evidence left out of the figures, per source, and the platform-gated functions (all their lines), with totals |
| `:coverage[missed_branches]` | `missed_branches.txt`: the arms `branches total` counts and no test took, one per line, `<path>:<line>:<col>: <kind> <n>/<N> arm <arm>` (kinds and arms: `branch/README.md`, "Records"), sorted by place; empty when every arm was taken |
| `:coverage_floor` | present only with a `coverage_floor.txt` beside the BUCK file; the check below |

`covcheck` takes the files of `:coverage[reports]` as `--cobertura` inputs and those of `:coverage[branches]` as `--branch-lcov` inputs, one per test and the one of the code no test compiled: `buck2 build //pkg:coverage[reports] //pkg:coverage[branches] --show-full-output` prints their paths.

**Unmeasured sources (Mojo).** kcov records no line of a source whose functions are all `@always_inline("nodebug")` (the compiler gives inlined code of that kind no line table), although the tests run it, and a source in no report is
refused: counting it `0/0` would say nothing was there. A package names such a source in `coverage_unmeasured.txt` next to its BUCK file (`mojo_package` passes the file to `:coverage` as an input, `cov_summary --unmeasured <package directory>=<file>`;
`tools/cov_unmeasured.zig`): one entry per line, `<source path relative to the package>`, a TAB or two spaces, a reason that is not empty; blank lines and `#` comments are skipped. A listed source that no report names is accepted and printed
as `unmeasured: <path>: <reason>` after the totals (then `unmeasured total N files: ...`); it is in no line total, no branch total and no floor, and it is never `0/0`, never silent. It is for code kcov cannot record, not for code that is hard to test: a
listed source a report names ("listed as unmeasured but measured: remove the entry"), a path that is no library source of the package, a duplicate, an entry without a reason, a source with no statement, a path starting with `/`, and a source kcov can record (every function and method it defines must be `@always_inline("nodebug")` and it must define one, and outside the bodies of those functions it may hold nothing but declarations. The rule is strict and fails closed: no `;` and no backslash outside a string or comment anywhere in the source; each statement outside a body is exactly one of an import (`import NAME(.NAME)*( as NAME)?` items, or `from NAME(.NAME)* import` such items, optionally in one pair of parentheses: plain names, a byte of 128 or more counting as part of a name), an `alias` or `comptime` constant (`NAME = expr` or `NAME: Type = expr`) whose text has no `(` (no call; `[ ]` is fine), a `struct` or `trait` header whose first colon outside brackets ends it, a field `var NAME: Type` with no initializer and no call, a decorator (`@always_inline("nodebug")` in double quotes, `@fieldwise_init`, `@value`, `@register_passable` or `@deprecated`, the last two with at most one string argument; `@parameter` is refused outside a body), a docstring (a string literal and nothing else), a `def` or `fn` whose whole body is `...` and whose signature has no `=` (no default value), or `pass`; anything else is refused, naming its line. In a nodebug function (its lines after the header, and the header after the signature) the words `fn`, `def` and `lambda` are refused (also in the signature, so a parameter of a function type such as `f: fn(Int) -> Int` is refused, and inside a format string whose literal has a `{`) unless the `def` starts a nested `@always_inline("nodebug")` function the lister also found, and so is a `def` or `fn` the lister could not name. A source indented with tabs in one place and spaces in another, and a line in a body that dedents to a level no enclosing block has, are refused. A struct with `@fieldwise_init` or `@value` is accepted by decision: the methods the compiler writes for it are assumed to have no source line for kcov to record, and that is not checked by a build. Source that merely looks like one of these (a one-line `struct S: pass`, `"x".format(f())`, `var g = f()`, a field with an initializer) is refused, so listing a source cannot hide code that runs) fail the action, so an entry cannot outlive its reason or excuse code that can be tested. The line splits at the first TAB or two spaces, so a TAB inside the reason stays in it. A package with the file and no library or no test fails analysis of `:coverage`, naming the file.
A source in no report and not listed fails exactly as before. `examples/mojo/unmeasured` has one, end to end. The strict rule is held by `tools/cov_unmeasured_test.zig`: `source_cases` and `joined_cases` (each case a source and whether it is accepted or refused: `;` after each accepted kind of statement, backslash continuations, function values in a signature or a body, a line that starts inside a string, quote-led calls, initialized variables and fields, one-line `struct` forms, and the declarations that stay accepted, `@fieldwise_init` and `@value` structs among them), the reviewed cases (`reviewed_cases`: names and blanks of other scripts after `import`, format strings, a default value in a bodiless def, mixed indentation, a stray dedent), and the test that pins each refusal sentence.

**Code no test compiled (Mojo).** Mojo compiles only the functions a test reaches, so a function no test calls has no line in kcov's report and no branch in the IR. Counted from the reports alone, deleting
the last test of a function took its lines out of the denominator and the figure rose. `cov_summary --src` reads the library's sources (`tools/mojo_src.zig`, with the rules of covcheck, the full-source checker this replaced: its lexer's executable
lines, its declaration reader's functions) and counts, for every function none of whose own lines is in a line report or on a branch record, its executable lines as found and not hit, and two branch arms
per decision word (`if`, `elif`, `while`, `for`, `and`, `or`) on them, plus two for the right operand of an `and`/`or` that an `if`, `elif` or `while` tests (the compiler's `rhs` records); `comptime` and `alias` lines and the line after
`@parameter` decide nothing at run time. A function with a record on any one of its own lines keeps the compiler's lines and arms. Not every such line is counted: a function inlined into every caller, or whose code or every use is in a `comptime if` arm dropped for this target, looks the same, and
is told from an uncalled function only by evidence. An `@always_inline` function's lines, and the lines in a function's compile-time arms, are left out when a hit line outside it calls it (`tools/mojo_calls.zig`;
the package's tests are given to `cov_summary --src` for their calls); a function with a use, all of whose uses are in arms no report records, is platform-gated and all its lines are left out (`tools/mojo_gate.zig`). A function nobody
calls, inlined or not, counts. What was left out is listed in `:coverage[excluded_uncompiled]` (`--uncompiled-report`; docs/contract.md, "What no test compiled"). This is a heuristic where the compiler's records are exact: a compiled
function can have fewer lines than its source (a folded `return`); the raising calls and subscripts the compiler counts as branches have no word in the source. A source whose first line starts with `# @generated` (then the end of the line, a space or a tab) is not asked for in a report
and not counted. The lines and arms are written as `uncompiled.cobertura.xml` and `uncompiled.branches.info` (`--uncompiled-lines`, `--uncompiled-branches`) and are part of `:coverage[reports]` and `:coverage[branches]`, so a consumer that takes those counts what the summary did.

The floor is the file every package here uses (`coverage_floor.txt` next to the BUCK file, checked by `cov_floor`; a package with Zig tests names it in `zig_coverage`, a Node package in `jest_coverage_floor`),
so a Mojo package follows the Zig and Node ones and not an attribute: the figure sits in a file a reviewer sees change, the check is the one `cov_floor` already has, and no file means no check. A Mojo
floor file holds `lines NN.NN` and, when the package's tests are instrumented for branches, `branches NN.NN`: a package whose `coverage.txt` has branch rows needs the figure ("the floor file has no `branches` figure"), and a package
without branch rows is refused one ("the coverage has no branches to hold"), as is a package whose branch total is 0/0 (its code has no decision: a table; its floor is `lines NN.NN` alone). Each figure is a minimum (`coverage fell` below it; at or above it passes, and above it the check says the floor may be raised). kcov is GPL-2.0 and build-only: it runs in actions and is never packaged.

**No ASLR patch.** kcov disables address randomization with `personality(ADDR_NO_RANDOMIZE)` and stops when it fails. buildrules once let the run go on after a refusal (a farm sandbox answered ENOSYS); every farm node now allows the call, so kcov's own handling is kept. `kcov_build_test` fails if any patch touches that code.

## Zig coverage

Every package with Zig unit tests has a `zig_coverage(test_targets = [...], expect = [...])` and a `coverage_floor.txt` beside its BUCK file
(`zig_cover.bzl`). For each `zig_test` named (each file of its `split`: rules/zig/zig.bzl, in the actions of its `shards` (**Shares**, below); the whole test once with `whole = True`) it runs the same compile and the same environment again (the test's root, target, data and tools), but
built with LLVM's code generator and block counters, run under kcov, each part or share in its own action (`zig_cover`, under `zig_launch run`); `:coverage` is the text of
`cov_summary` over all of them: lines hit and recorded per file, then the same for branches, then the totals over `expect`, the package's own sources.
`:coverage_floor` holds that text to the floor file (`cov_floor`), and `//ci:floors` groups every package's, so `//ci:all` builds them.

| target | what |
|---|---|
| `:zig_cover` | builds one test with `-fllvm -ffuzz` and `zig_cov_runner.zig` as its test runner, runs it under kcov with a time limit, writes the Cobertura report (cov_normalize) and the block report, or a share's counters (`--shard`, `--sweep-share`, `--out-counters`); `zig_cover merge` adds up the counters of a part's shares into its block report |
| `zig_cov_runner.zig` | zig's own runner (every test, a fresh allocator each, a leak, a logged error or a failure fails the run), then writes one row per instrumented block; with `--shard=<k>/<n>`, the runner of a `zig_test` with `shards` too, which runs every n-th case; with `--sweep-share=<k>/<n>`, every case and the k-th of n shares of each sweep's runs (`sweepShare`) |
| `:cov_summary` | with `--blocks`, the branch listing after the line listing; a block counts as hit when any test hit it |
| `:cov_floor` | the floor check; a Mojo package whose branch figure is below its floor has each arm of `:coverage[missed_branches]` printed after the message (`<package>: branch not taken: ...`); also `--jest-summary` for a jest `coverage-summary.json` (`jest_cover.bzl`) |

**The time limit.** Each run under kcov has one: `zig_coverage(timeout_seconds = N)`, default `TIMEOUT_SECONDS` in `zig_cover.bzl` (the 1800 s hang limit of every welded test, `rules/core/hang_limit.bzl`), more than the longest run
a package takes. A test never waits on time, so a run that has not ended by its limit hung. zig_cover runs kcov under the supervisor of the gate
runner (`rules/gate/supervise.zig`), in a process group of its own, and when the limit passes it first prints what the run was doing, read from
/proc before anything is killed (`tools/hang_report.zig`): the hang line every hang limit of these rules prints, naming the target and the part,
the test the runner last announced and did not end, every process below kcov with its state, its `TracerPid` and its wchan, indented by
generation, and the last output of the run. Then it kills the group and exits 125. A hang under kcov ends in minutes and says where it was,
where the executor's own limit would end it after an hour with no output. Never lower the limit to make a run pass.

**Shares.** A part whose cases together take long under coverage is run in shares, in parallel, each in its own action under its own time limit,
and the figures are those of one run of the whole part. Where the time of a run goes, measured on the build farm: kcov's breakpoints cost
nothing that matters (each is hit once and taken away), and neither do the block counters or LLVM's code generator. A Debug test run under
kcov takes as long as the ordinary test (`engine/aquery`'s android_test.zig: 544 s built as the ordinary test, 367 s built for coverage, 326 s under kcov;
project_test.zig 106, 74 and 72 s). What is long is a part whose cases the ordinary test spreads over actions and the coverage ran in one:
- The cases: the test's own `shards` for the file (`zig_test`) give the part n actions, each with the runner's `--shard=<k>/<n>` (every n-th
  case), as they give the ordinary test. `engine/aquery`'s langs_test.zig, 12 cases and 2623 s under kcov on the farm in one action, runs in its
  6, the longest of them two cases of 215 and 375 s.
- The runs of a sweep (`sweep_shares`). A test kit that runs one program again for each of its allocations (`starlark/eval/testkit.zig`) makes
  thousands of runs in one case (the sweep of `fib(15)` in `recursion_test.zig`: 5555 runs, 2232 s on the farm, longer than the limit by itself).
  `zig_coverage(sweep_shares = {"<part>": n})` gives the part n actions, each running every case with the runner's `--sweep-share=<k>/<n>`: the kit
  asks the runner for its share (`sweepShare`, through `@import("root")` behind `@hasDecl`, as `saturateCounters`) and makes the runs k - 1,
  k - 1 + n, ... of each sweep, and the run that ends it.

The shares of a part build one executable (the same root, filters and zig), so each block is the same row of the runner's report in each. A
share writes, in place of the block report, the counter of every block in repository paths (`zig_cover --out-counters`, `# counters v1`), and
`zig_cover merge` adds the shares up block by block (a block ran when it ran in any share; a share whose rows are not the first share's is
refused: they did not build one executable) into the block report one run of the whole part writes. Merged as block reports instead (cov_summary,
the most any report ran at a position), two shares that each ran another instantiation of a generic function at one position would count one of
two. The line reports go to cov_summary as they are: a line is hit when any report hit it, which is what one run says. `zig_cover_exe_test` holds both
kinds of share against one run of the same fixture, in lines and in blocks.

**Cases that cannot run under kcov.** kcov traces the test and every process it starts, and a child starts with the breakpoints of the test's
memory that no process has hit yet. A child that makes itself not dumpable (the init of the sandbox does: `prctl(PR_SET_DUMPABLE, 0)` in
`engine/sandbox/linux.zig`) can no longer have its memory written by its tracer, so kcov cannot take away a breakpoint it hits: it puts the
program counter back on the breakpoint and lets it go on, and the child traps on the same one for ever. On the build farm that held
`//cli:coverage` until the executor's limit. Such a case is listed in the package's `zig_coverage(not_under_kcov = {"<test target>": {"<case
name>": "<reason>"}})`, the one place that says which cases are left out and why: the runner does not run it in the coverage run (it prints
`NOT UNDER KCOV` and counts it), the run fails when a listed name is no case of the program, and the case still runs in the ordinary test action
of its target. A name is the runner's, `<file>.test.<the test's string>`; a part of a `split` is given only the cases its filter builds.
`zig_cover_exe_test` holds it with a test whose forked child does what the sandbox's init does.

**Lines** are kcov's. They need `-fllvm`: with zig's own x86_64 backend kcov finds no line of the sources. The executable's debug information names the sources by
absolute path, so the build and the run are one action. kcov is told the top-level directory of each included file, once each (`engine`, not every `engine/*`;
`cov_run.zig` `topDirs`): it reads every argument before the test binary into a 2048-byte buffer and ends with "Too long string!" at 2048 bytes or more, and the
directories of cli's sources under a hosted runner's long working directory are longer. The report lists the files below those directories that the executable holds
code of; the summary counts only `expect`.

**Branches.** kcov records none for a Zig executable: its report has no `branch` attribute (a farm run of `cov_summary_test.zig` gave `grep -c 'branch="true"'`
= 0), the line table has no branch information. The figure comes from the compiler instead: `-ffuzz` has LLVM insert a counter in every basic block (sanitizer
coverage's inline 8-bit counters) and list the address of each; the runner resolves each block to a source position with the debug information of its own
executable, and zig_cover writes `<file> <line> <column> <k> <blocks that ran> <blocks>` per position and `k` (`# blocks v3`; `k` is below). A branch
figure is blocks that ran over blocks there are.
A block's position is that of the first instruction after the increment of its counter, not that of the block's address: the increment opens the block, ahead
of the block's first statement, and it (with a register reloaded before it) carries the position of the code compiled just before the block. Read at the
address, the error arm of `try f()` that no test takes was placed on the `return g()` of the next line, which the tests do run, and an arm that ran looked
missed. The runner finds the increment by the counter's address in the block's first 160 bytes, read no further than the end of the executable segment that holds
the block (`afterCounter`, `windowAt`); a block whose bytes do not name it keeps its address. An arm with no statement of its own still has the position of the
code before it: in a farm build of `if (x == 7) return null;`, the arm that skips the `return` (an increment and a jump) is placed at `return null`.
What a block is: the entry of a function, each arm of an `if` or `switch`, the join after them, and the error return of every call made with `try` (that arm
is a block, as the `Err` arm of a Rust `?` is a branch in llvm-cov). Several blocks can share a position (both arms of a condition, or one block per
instantiation of a generic function); each is counted, so an arm that never ran is not hidden behind the arm that did. `k` tells apart the blocks of one
function at one position, in the order the runner lists them, which is the same in every test executable built from the same source; the package's figure
merges the reports of its tests by position and `k`, so two blocks at one position that two tests each ran one of are both run (merged by position alone, each
report said one of two, and the figure said one of two: in a farm build of `if (names.len < 2) return;` the arm that returns and the arm that goes on share
the column of `return`). Blocks of the `test` blocks themselves are left out (a passing test never runs the error exit of its assertions). zig 0.12 has no `-ffuzz`: the packages whose tests it builds (`ci`, and
`crate_patch` in `rules/rust`) have lines only, and their floor files have no `branches` line.

What both figures leave out:

- **Code the compiler emitted none for.** Zig analyses what is referenced, so a function no test reaches has no lines and no blocks, and the percentage is an
  upper bound (for Mojo the sources are read for the functions no test compiled, above; for Zig they are not). `expect` names a package's own sources (a Mojo
  library that is wholly a generator's output has none: `mojo_package` gives `cov_summary --expect-none`, and every row is then not counted, the totals 0/0); a file in it that no test compiled fails the summary (`... is in no report`), and the files a package
  leaves out of `expect` (an entry point no test imports, a file of constants) say why in its BUCK file. One exception, for Mojo: its report omits a source
  with no executable line, so `mojo_package` also gives `cov_summary` the text of each source (`--src <expected path>=<file>`), and an expected source that no
  report names but that holds nothing beyond comments, docstrings, `import` / `from ... import` statements (a re-export `__init__.mojo`) and top-level alias
  declarations (`alias` or `comptime NAME = ...`, with an annotation or a parameter list, the value over several lines inside brackets or after a backslash;
  they emit no code) and `trait` blocks that only declare (methods, decorators, aliases and docstrings, where a method's body is only `pass`, `...` or a docstring;
  the header may be parametric, inherit, and span lines) is listed as `0/0` instead of refused. A trait method with any other statement in its default body is
  code. Any other statement (a function, a struct, a `var`, `comptime if` / `for` / `assert`, an assignment,
  a `;`, an indented line outside a continuation) leaves the source refused: a file the report merely
  missed is told from a file with nothing to run by reading it (`hasNoStatements` in `tools/mojo_decl.zig`, strict by construction).
- **A block that one test runs exactly 255 more times (after an earlier test left its counter at 1).** The counters are one byte and wrap. The runner sets every non-zero counter to one between the tests, so a block that ran in
  one test is still a block that ran after the next tests run it (a counter that wrapped to zero used to read as a block that did not run); a single test that runs one block
  exactly 255 more times (the counter is 1 when the test starts, and 1 + 255 wraps to 0; 511 more, and so on) still reads it as unrun. A test that runs
  the same code over and over (a sweep) calls the runner's `saturateCounters` between the runs, through `@import("root")` behind `@hasDecl` (`starlark/eval/testkit.zig`).
- **Code that runs in another process.** The counters are the test executable's own: a child it forks or executes keeps its own copy, written nowhere. kcov follows
  a fork, so the line figure has it; the branch figure does not. `rules/gate`'s tests run the code under test in forked children, so its branch figure is a floor far below the truth.
- **The process tests.** A test that runs a built executable (`*_exe_test`, `env_tools`) measures the executable's behaviour, not the sources it was built from; they are not in
  `test_targets`.
- The runner defines the callbacks instrumented code calls for a comparison, a switch and an indirect call as functions that do nothing: zig's own belong to its fuzzer,
  and a test that starts a thread crashed in them.

**The floor.** `coverage_floor.txt` holds `lines NN.NN` and `branches NN.NN` (hit over recorded, rounded down to a hundredth). A figure below its floor fails, naming the
fall; a figure at its floor passes; a figure above it passes too and the check prints `you may raise the floor to NN.NN` (to stderr and in the success output), which is optional. A figure the file has and the measurement lacks, or the other way,
fails. A figure that the tests do not reproduce (`rules/gate`'s tests race a clock and signals: the lines they reach differ by a few between machines) may be written
`lines 95.51 slack 1.00`: the hint to raise the floor is then given only above the floor plus the slack, and a fall below the floor fails. A pin bump of zig or kcov can move the numbers: raise or lower the floor in the same change and say why. The success output of `:coverage_floor` says how many more
hits the 99% target needs.

To add a package: `zig_coverage(test_targets = [":a_unit", ...], expect = ["pkg/a.zig", ...])` after its `zig_test` targets, a `coverage_floor.txt` with today's figures
(build `:coverage` and read its totals), and the package's `:coverage_floor` in `//ci:floors` (`ci/BUCK`; `ci/completeness.bxl` fails until it is).
A package whose figure needs its test files in one program (the merge of several programs keeps, for a generic function, the most copies that
ran in any one of them: `docs/design/zig-coverage-merge.md`) gives `zig_coverage` that program alone and lists it in `COVERAGE_ONLY` (`ci/all.bzl`): no library
names it in `unit_tests` (`ci/coverage_only.bzl` fails when anything but a `zig_coverage` depends on it), and a pull request builds it only as the coverage.

## Rust coverage

A cargo member's `:coverage` (`rules/rust/coverage.bzl`, docs/contract.md section 5) is not kcov's: each of its tests is built again with LLVM's
coverage counters (`-C instrument-coverage -Z coverage-options=branch`), run, and read with the `llvm-profdata` and `llvm-cov` of the same Rust release
(`rules/rust/rust_cov.zig`). Its `coverage.txt` is the text above, so its floor is the same file, `coverage_floor.txt` beside the member's BUCK file,
held by the same `cov_floor` as `:coverage_floor` (`zig_coverage_floor_rule`); a member whose code has no decision has a `branches total 0/0` and a
floor of `lines NN.NN` alone. `examples/crates/crates/covdemo` is the fixture: its tests do not run all its code, so its `:coverage_floor` is
held red at the 99% floor (ci/negative.bzl, `COVERAGE_REDS`).

## Jest coverage

`jest_test(coverage = True)` runs `jest --coverage` and its target is the `coverage` directory (the `coverage-summary.json` of the run, a text table on the log), which
exists only if the tests passed. The package's `jest.config.js` names its own code in `collectCoverageFrom`. `jest_coverage_floor()` (`jest_cover.bzl`) holds the `total`
lines and branches (istanbul's) to `coverage_floor.txt`, with the same check as above.
