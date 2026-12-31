# cquery expressions, `attrs.query` and the `$(query_*)` macros

Status: design, built by the pull request that adds this page.

The engine evaluates Buck2's query language over the configured graph, as `buck2 cquery` does, and resolves the queries a target's
attributes hold at analysis time, as Buck2's analysis does. Upstream is facebook/buck2 at the commit of
`engine/testdata/buck2/PINS.tsv` (the release `tools/buck2` pins); every behaviour and message below is Buck2's at that commit unless
this page names it a limit.

## 1. What a user sees

**cquery with an expression.** `cquery EXPR [--target-platforms P] [--target-universe U[,U...]] [--json]` prints the configured
targets of the expression, one `cell//pkg:name (cfg)` line each (a toolchain with its execution configuration after it), in the order
of the query's result, or with `--json` a JSON array of those labels. A plain pattern list (`cquery //pkg:a //pkg:b`) is the command
engine/config's `cquery` already is, unchanged.

- No `--target-universe`: every target literal of the expression is loaded and configured for the platform (incompatible ones skipped,
  `Skipped N incompatible targets:` on the error stream), the universe is the transitive closure of those targets, and each literal is
  then every configured target of the universe whose package and name it matches (so `//:a` is each configuration of `:a` the closure
  holds). A query with no target literal prints Buck2's notice and an empty result.
- `--target-universe`: the universe is the closure of those patterns, configured the same way; the literals only select from it, and a
  literal the universe lacks is the empty set.
- The functions are those of uquery (engine/query). `deps()` follows a node's dependencies in Buck2's order: its `dep`s (and
  transition deps) as first met, then its toolchain deps, then its exec deps. Inside a traversal's filter, `target_deps()`,
  `toolchain_deps()` and `configuration_deps()` are the dependencies whose rule is a normal, toolchain or configuration rule, and
  `exec_deps()` the exec deps. `filter()` matches the unconfigured label; `attrfilter` matches configured values (a select resolved, a
  dependency as its configured label). `targets_in_buildfile` is refused, ``function `targets_in_buildfile` is not implemented yet``.
  `owner()` answers over the universe; `testsof()` configures each test in its target's configuration.
- `-a`/`--output-attribute` with an expression, and `%s` multi-queries, are refused by name (later work).

**`attrs.query()`** values and **`$(query_targets q)`, `$(query_outputs q)`, `$(query_targets_and_outputs [sep] q)`** in an
`attrs.arg`:

- At coercion the query is parsed, and each target literal (an argument of a target-set type, a word of `set()`, an operand of `+`,
  `-`, `^`) is read as a label relative to the package, as Buck2's `coerce_providers_label` reads one; a pattern that is not a label is
  refused with Buck2's message. The literals are the attribute's dependencies: plain `dep`s, configured with the target's
  configuration.
- At analysis the query is evaluated over the configured graph the literals reach. `ctx.attrs.<query attr>` is a list of
  `Dependency`, one per result target in result order, each the result target's providers. `query_targets` expands to the unconfigured
  labels joined by a space; `query_outputs` to the default outputs of each result's `DefaultInfo`, joined by a space;
  `query_targets_and_outputs` to `label sep output` for each output of each result (a separator between items, a space when none is
  given).
- `$(query_paths ...)` is refused as Buck2 refuses it: it is one of Buck2's unimplemented macros.
- Buck2 has no `ctx.resolve_query` at this commit (its `resolve_query` is internal to the analysis): the engine has none either.

**The limit (the engine's, not Buck2's).** A target's analysis reads the records of its dependencies, not a graph. A query is evaluated
only over the configured graph its literals reach; a query that needs a target outside it (`testsof()`, whose tests are not
dependencies) is refused with the message ``Query `<q>` of `<target>` needs `<id>`, which is not in the configured graph its literals
reach: a target's analysis reads only its dependencies. `cquery` evaluates the query over the whole configured graph.`` The functions
Buck2 refuses in an analysis query are refused with Buck2's words (`owner`, `targets_in_buildfile`, `labels`, `buildfile`,
`allbuildfiles`, `rbuildfiles`; ``file literals aren't supported in query attributes (got `<literal>`)``).

## 2. Where each part lives

The order of the engine's modules (engine/README.md) decides it: the grammar is needed at coercion (attrs) and configuration (config),
before the evaluator (query), and the evaluator needs the configured graph (config) and the analysis (analysis) only where they meet.

| module | change |
|---|---|
| `query_syntax` (new, after `labels`) | the grammar (moved from engine/query's syntax.zig with `Span`, `Class` and `Failure`); the signature of each function (its arguments' names and types), which engine/query's function table reads; `literals`, Buck2's `visit_query_function_literals`: the target literals of a parsed query with their byte ranges |
| `attrs` | `attrs.query()` and the query macros coerced: the query parsed, its literals read as labels and kept with their ranges (`NodeValue.query` and `macros.Query` gain `literals`); the value is the reprint of the parsed query (`reprint.zig`), as Buck2 at commit 5b3b13d3 shows and evaluates it, so both texts, the query an analysis evaluates, and the literals' ranges are those of the reprint; equality and hash read the reprint and the literals |
| `config` | the literals of a query value and of a query macro configured as `dep`s (configured.zig's `rewrite` and `collect`); `configured.Node.dep_kinds`, the kind each dependency was first met as, beside `deps` |
| `analysis` | `Inputs.queries`, the interface an analysis evaluates its queries through (`Queries.resolve`: the configured labels of a query's result, or the refusal); `ctx.attrs` of a query attribute; the query macros resolved and rendered (`Resolution` gains a query value) |
| `query` | a node's identity is `graph.Id` (a label, and the configuration and execution configuration of a configured node), which `GraphView`, the dependency lists, the sets and the output read; `Options.environment` (`uquery`, `cquery`, `analysis`) for the functions whose answer differs; `Options.context` for the package a relative literal is read in |
| `cquery` (new, after `query`) | the `GraphView` over a configured universe and the `cquery` command with an expression; the `GraphView` over the closure of one configured node and the implementation of `analysis.Queries` on it |
| engine/testdata | the group `cquery` (Buck2's `tests/core/query/cquery`), `\s` (a space) in the command of a case, and `cquery` with an expression routed to the new command |

## 3. Decisions

- Buck2's order of a configured node's dependencies, not the engine's first-met order, is what `deps()` follows: its outputs are then
  Buck2's.
- The literals of a query are read once, at coercion, and kept with their byte ranges in the reprint, each occurrence, as Buck2 keeps them; the analysis looks each
  literal up by its text among the target's configured dependencies, as Buck2 does (``Literal `<x>` not found in `deps` ``).
- `testsof()` in an analysis query is refused by the limit rather than configuring the tests: their records are not the job's to read.
- The two cquery paths stay apart: a plain pattern list keeps engine/config's command (its `-a` output is engine/select's JSON), and an
  expression goes through the query evaluator.
- The visibility of each dependency edge is checked when a target is configured (engine/rule's `checkEdge`), as Buck2 checks it:
  Buck2's cquery tests of visibility need it, and it applies to every `cquery` and `ctargets`. A dependency that does not make itself
  visible to the target is refused with Buck2's message.
- A query text whose literals are not labels (`q`, `deps(x)` where `x` is no label) is refused at coercion, as Buck2 refuses it; such
  a query was kept unparsed before.
