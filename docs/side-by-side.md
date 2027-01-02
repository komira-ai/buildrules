# The two build systems side by side: the target nodes and their actions

Until the build engine replaces Buck2 in a repository, both run on it. The first comparison is of the target nodes: every `BUCK` file of the
checkout evaluated by the engine, against what Buck2's query prints for the same checkout. `buildrules check-corpus` makes it
(docs/corpus-differences.md). It is not the gate of the change of build system. It finds a rule or a native that the engine reads otherwise
than Buck2 does, before anything is built. The second is of the actions that analysis gives each target: their command lines, inputs,
outputs and categories, which the program `audit-actions` compares (engine/audit_actions, a program for the developers of the engine, not
a command of `buildrules`; docs/action-differences.md).

## What runs it

The workflow `.github/workflows/compare-nodes.yml` of this repository has one job, `nodes`. It runs on a hosted linux runner and builds no
target of the checkout. Its steps:

1. install the buck2 release that tools/buck2 pins, over any `./buck2` of the job's checkout;
2. get the `buildrules` command line: in this repository, built from the checkout under test; in a repository that calls the workflow,
   downloaded from the release of buildrules that the caller names, and refused unless its sha256 is the one the caller gives;
3. download Buck2's source at the commit of that buck2 release, checked by the sha256 that engine/rules_toml/BUCK pins. Its `prelude/`
   is the prelude Buck2 bundles, and the engine gets it as the external cell `prelude` of RULES.toml;
4. `buck2 uquery //... --output-all-attributes --json`;
5. `buildrules check-corpus` against that output, with the repository's own docs/corpus-differences.md.
6. in this repository only, whatever step 5 ended with: the actions of every target of the checkout, the engine's against Buck2's
   (the program `audit-actions`, built from this checkout's engine/audit_actions, docs/action-differences.md).

The log has a line for each difference. It ends with the counts:

```text
packages N, nodes N, differences D (listed L, unlisted U, stale S)
```

The job's summary is the page of its check. It shows the same counts, and a table with a row for each difference: the repository, the
package, the target, the kind, the attribute, the two texts, and whether the page of listed differences lists the difference. A difference
the page does not list fails the job. So does a row of the page that no difference matches, and a query that names no target (nothing
was compared; the summary says so after the counts).

The workflow runs every day on main in this repository, and when it is started by hand. The pull request check of this repository runs the
same comparison, in the `cli_checks` job of ci.yml, with the command line that job builds, and the comparison of the actions of
engine/audit_actions/action_sample.txt, a target of each rule kind, with the program that job builds.

## Adding a repository

A repository that runs both build systems calls the workflow from one of its own workflows. In the call, OWNER is the owner of
https://github.com/komira-ai/buildrules and `<full commit>` a commit of it.

```text
jobs:
  nodes:
    uses: OWNER/buildrules/.github/workflows/compare-nodes.yml@<full commit>
    with:
      buildrules-version: <MAJOR.MINOR.PATCH>
      buildrules-sha256: <sha256 of buildrules-cli-<version>-linux-x86_64.tar.gz of that release>
```

The sha256 is the line of the release's `SHA256SUMS` for that tarball. The repository needs, at its root:

- `RULES.toml`, with the cells, aliases and ignored directories of its `.buckconfig` (docs/rules-toml.md), and Buck2's prelude as the
  external cell `prelude`, pinned to the commit of the buck2 release of this repository's tools/buck2;
- `docs/corpus-differences.md`, the page of its listed differences, with the table that docs/corpus-differences.md describes. The table
  may have no rows.

The workflow gives the engine one external cell, `prelude`. A package that loads a file of any other external cell fails in the
comparison, and the summary shows that failure as a difference of the kind `package`.

The check of the calling job becomes a required check of the repository when its count of differences is 0 on main. Until then it only
reports.

## The repositories

Each repository's row is changed by hand when the repository starts to call the workflow, and when its check becomes required.

| repository | how the nodes are compared | differences on main | required |
|---|---|---|---|
| buildrules | `cli_checks` of ci.yml on each pull request; compare-nodes.yml every day | 0 | yes: the check `build` waits for `cli_checks` |
| tierstore | not yet | | no |
| jobscheduler | not yet | | no |
| hostkeeper | not yet | | no |
| mopm | not yet | | no |
| ucdk | not yet | | no |
| the two repositories of the project that buildrules grew out of | not yet | | no |
