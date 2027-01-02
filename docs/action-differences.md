# Differences between Buck2's actions and the build engine's

The program `audit-actions` compares the actions the build engine gives each target of a checkout with the actions Buck2's analysis gives
the same target: for each action its category, its identifier, its command line (or the contents a `write` action writes), the outputs of
other actions it reads, and the outputs it makes. It is a program for the developers of the engine, not a command of `buildrules`: the
module engine/audit_actions, built by `buck2 build //engine/audit_actions:audit-actions` (engine/README.md).

## The canonical form

Each side is printed in one form, a JSON line per action, sorted:

```text
audit-actions [--repo DIR] [--platform LABEL] TARGET...
```

```text
{"target":"root//pkg:t","category":"cc","identifier":"t.o","argv":"[cc, -c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]","contents":null,"inputs":["$OUT(root//pkg:h)/h.h"],"outputs":["$OUT(root//pkg:t)/t.o"]}
```

- `argv` is the command line as Buck2's aquery prints the attribute `cmd`, word for word and in order: two lines with the same words in
  another order differ.
- An output path is spelled `$OUT(cell//pkg:name)/path`: the target that owns the output, then its path below that target's output
  directory. Buck2 writes an output below `buck-out/v2/art/<cell>/<configuration hash>/<package>/__<name>__/`, and the engine below its own
  layout; both are normalised to this spelling, in `argv` too, and never compared as they were written.
- `inputs` are the outputs of other actions the action reads: of its inputs, hidden inputs among them, those some action makes. A source
  file is not in the set (Buck2 lists none), and shows in `argv` when the command line names it.
- `inputs` and `outputs` are sets: sorted, each member once.
- A target whose analysis fails has no line; its error is the first line of the failure.

## Buck2's side

Buck2's `aquery` command prints an action's attributes, its command line among them, but neither its outputs nor its inputs. The BXL script
that `audit-actions --bxl` prints reads all of them through `ctx.aquery()` and prints them as a listing:

```text
audit-actions --bxl [--sample FILE] > ci/audit_actions.bxl
buck2 bxl //ci:audit_actions.bxl:main > listing.txt
```

The script configures each target of the sample FILE (else every target of the root cell, `//...`) for the platform its line names, or
for its default target platform, and leaves out a target incompatible with it.

## The comparison

```text
audit-actions --against listing.txt --listed docs/action-differences.md [--sample FILE [--kinds FILE]]
              [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... [--summary FILE [--name NAME]]
```

For each target of the listing the engine analyses the target for the platform of Buck2's configured label, and the two sides are paired
by each action's first output. It prints one line per difference, then the counts:

```text
unlisted: | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | Buck2 "[cc, -c, -O2, ...]" | the engine "[cc, -O2, -c, ...]" |
targets 2 (failed in both 0), actions 1/2 equal, differences 1 (listed 0, unlisted 1, stale 0)
```

`actions E/A equal` counts Buck2's actions (A) and those of them whose pair is equal in every field (E). A difference is of one field:

- `analysis`: the analysis of a target failed on one side only. The other side's text is `analysed`. A target both sides fail is counted
  as `failed in both` and compares nothing.
- `action`: an action only one side has; the text of the other side is `none`.
- `category`, `identifier`, `argv`, `contents`: the values of a pair differ; a value one side does not have is `none`.
- `inputs`, `outputs`: the sets of a pair differ; each text is the members only that side has.
- `kind`: with `--kinds` (Buck2's `uquery //... --output-all-attributes --json` of the checkout), a rule kind of the checkout that no target
  of the sample has. Its target is the kind.

With `--sample FILE`, Buck2's listing must hold exactly the sample's targets, each once: the targets of the sample that Buck2 left out, all named in one
message, or one that is not in the sample, fail the run. With `--summary FILE` the report is appended to FILE as Markdown, for the page of a CI check.

A difference this page lists is `listed`, and does not fail the run. One it does not list is `unlisted`, and a row of the page that no
difference matches is `stale`; either fails the run. A row of a target the run did not compare (the sample's run compares the sample's
targets, and the daily run every target) is passed over, and so is a row of the field `kind` in a run without `--kinds`.

## What runs it

On each pull request, the `cli_checks` job of ci.yml builds the program and runs the comparison over engine/audit_actions/action_sample.txt, one target (at least) of each rule kind
of the cell `buildrules`, with `--kinds` over Buck2's targets of the checkout. A line of the sample is a label, then, for a target that is
not for its default target platform, the platform to configure it for (a kind whose every target needs a level of the x86-64 ISA above
the default one). Every day, and when it is started by hand, the job `nodes` of compare-nodes.yml runs it over every target of the
checkout, after it compares the target nodes (docs/side-by-side.md).

## The table

A row lists one difference: its field, its target and its action (the action's first output; empty for the fields `analysis` and
`kind`), and the reason the difference is kept. The texts of the two sides are not in the row. A path spelled differently is never a
row: the comparison normalises it.

| field | target | action | reason |
|---|---|---|---|
