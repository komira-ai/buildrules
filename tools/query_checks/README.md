# query_checks

The programs that replace BXL scripts of the CI with a query of the stored graph (docs/bxl-replacements.md): each reads the JSON of
`buildrules uquery ... --json --output-attribute REGEX` and prints what the CI step of its script reads, and `side-by-side` compares the
script's output with the program's.

```
query_checks blackbox-candidate --state absent|given QUERY_JSON
query_checks mojo-versions QUERY_JSON
query_checks side-by-side --exclusions FILE NAME OLD NEW [NAME OLD NEW]...
```

A check prints its line to stdout and exits 0 when all holds, or its problems to stderr and exits 1. `side-by-side` writes a line per
pair (`same`, `excluded` with the reason, `differs` with both texts, `empty` when a side printed nothing) and exits 1 on a difference
`exclusions.txt` does not name, on an empty side, or on an entry of it no pair used. A file that cannot be read, or is not what the command reads, exits 1; a command line that is none of these
exits 2.

| file | what |
|---|---|
| `nodes.zig` | the query output: a target's attributes, the branch a `select` takes on a platform (a string holding a select is read as one), the problems a check collects |
| `blackbox_candidate.zig` | which package the black-box test of `ci/blackbox_candidate` runs, in each state, from its `pins` and its download's `url` |
| `mojo_versions.zig` | the unconfigured half of `ci/mojo_versions.bxl`: each version's toolchain, unit, graph and registry archive |
| `side_by_side.zig` | the exclusions list and the comparison |
| `cli.zig` | the command line; `query_checks_main.zig` only forwards to it |
| `exclusions.txt` | the differences accepted between a script and its program, each with its reason |

## Tests

One test target per scenario (BUCK), and `all_unit`, every file in one program, on which the coverage is measured (floor: 99% of lines
and of branch arms). The fixtures are written as the query prints this repository's graph (`testkit.zig`): a select as a selector object,
the `graph` of a Mojo unit as a string holding a selector whose branches are JSON texts.

- `blackbox_candidate_matches_the_script` (`blackbox_candidate_test.zig`): the graph of each state gives the script's line; a pin of the
  build file that is not the absent package's, a candidate the keys do not reach (not the given package checked, the other package named,
  downloaded from the other address), a download from another address, a test with no pin or with both, and a query output
  without the targets or their attributes, are each flagged with the exact message.
- `mojo_versions_matches_the_script` (`mojo_versions_test.zig`): the graph gives the program's line, which `side-by-side` accepts beside the
  script's under `exclusions.txt`; a library built with another version's toolchain (the script's message), a unit of another version or
  package, a graph of another version, a library that says another version, an import of another target, a closure that names another
  unit of `util`, a registry archive of another version or shared by two, another prebuilt unit, other natives, a registry closure that
  names another unit, a graph with no prebuilt unit, and every attribute the check reads missing, are each flagged by name at each version.
- `query_output_and_selects` (`nodes_test.zig`): what parses as a query output; the branch of a select for a setting, for none, with
  neither key nor `DEFAULT`, nested, and inside a string; values that only look like a select.
- `side_by_side_compares` (`side_by_side_test.zig`): the exclusions list as read and refused (a field before an entry, a field missing or
  out of order, an entry given twice); the same text with or without a final newline, an accepted difference, a difference of another
  pair or other text, an empty output on either side or both, an unused entry; the command on files it cannot read.
- `command_line_refused` (`cli_test.zig`): every command line refused with its message and status 2; a file that cannot be read or is no
  query output; streams that cannot be written.

Every case that runs a check also runs it with each allocation failing in turn (`kit.sweep`, `kit.sweepLib`): every such run ends with
status 1, or `error.OutOfMemory`.
