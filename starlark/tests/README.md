# starlark/tests

The second suite of the conformance runner, `ours`: Starlark scripts written here, by hand, each following one `#[test]` function of
starlark-rust's own Rust tests at the commit `../conformance/data/PINS.tsv` pins. Upstream's tests of these features are Rust, not Starlark
scripts, so nothing here is copied or generated: each script is our source, under Apache-2.0, and says which upstream test it follows.

`ours/PORTED.tsv` lists every upstream test of the files the suite follows: the script that follows it, or `-` and why it is not ported.
Each script starts with three lines:

```
# Catches: <the defect the script catches>
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust <file>, <function>.
```

and is split into chunks as the vendored scripts are (`../conformance/README.md`): `---` ends a chunk, and a line holding `###` and a
quoted pattern is the error the chunk must fail with. A chunk whose first line is `# module NAME` is a module the other chunks of the script
`load`, not run. Every chunk loads `asserts.star` (`../conformance/asserts.star`) for its assertions.

`./buck2 build //starlark/conformance:run_ours --out -` runs every script on the `starlark` program and prints a line per chunk and per
script, the count of tests ported per upstream file, `ours N/M` and the count not ported. The build fails unless every ported script passes;
`//starlark/conformance:ours_unit` holds the table to the files of `ours/`.
