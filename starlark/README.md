# starlark

Conformance data for Starlark interpreters, and the runner that holds an interpreter to it (`conformance/README.md`).

`conformance/data/eval_go/` is a byte-for-byte copy of starlark-rust's `starlark/testcases/eval/go/`: ten evaluation scripts from starlark-go
(`assign`, `bool`, `builtin`, `control`, `dict`, `float`, `function`, `misc`, `set`, `tuple`), split into 75 chunks, and the README beside them.
Nothing in it is edited or generated here. starlark-rust's own harness for them, `starlark/src/tests/go.rs`, is not copied: its lists are
`conformance/data/exclusions.tsv` and `conformance/data/tolerated.tsv`, and the file itself is pinned by its sha256.

## The pin

| upstream | commit |
|---|---|
| github.com/facebook/starlark-rust | `e275d8a166e664018e99ac8a1adaa2e7b2c51794` |
| github.com/google/starlark-go (its `LICENSE` only) | `e81fc95f7bd5bb1495fe69f27c1a99fcc77caa48` |

`conformance/data/PINS.tsv` has one row per file: the local file, its upstream repository and path, the commit, its sha256 and its size.
`//starlark/conformance:pins_unit` recomputes each sha256 and size and fails on a difference, or on a file of `data/` with no row; the runner
checks every script against its row before it runs anything.

## Licence notices

The scripts are starlark-go's, as starlark-rust carries them. starlark-rust is under the Apache License 2.0, in
`conformance/data/LICENSE-starlark-rust`; starlark-go is under a BSD 3-clause licence, whose notice is `conformance/data/LICENSE-starlark-go`.
`conformance/asserts.star` is written here, under Apache-2.0 (its SPDX header).

## Running an interpreter

An interpreter that keeps the contract of `conformance/README.md` ("The interpreter contract") is run with one target beside `:run_stub` in
`conformance/BUCK`, naming its binary (any target with `RunInfo`):

```
conformance_run(name = "run_<interp>", interp = "<target of the interpreter>", data = "data", asserts = "asserts.star", expected_pass = "expected_pass.txt")
```

and `./buck2 build //starlark/conformance:run_<interp> --out -` prints its report. The target fails when the ratchet (`expected_pass.txt`)
does not hold.

## Re-pinning

1. Pick the new starlark-rust commit, and copy the ten scripts, their README and the LICENSE from it, byte for byte, over the files in
   `conformance/data/`.
2. Replace each row of `conformance/data/PINS.tsv` with the new commit, the file's sha256 (`sha256sum`) and size in bytes, the `go.rs` row
   (`-`) included.
3. Read the new `starlark/src/tests/go.rs` and bring `exclusions.tsv` and `tolerated.tsv` to its lists, in its order, with its reasons.
4. Build `//starlark/conformance:tests` and the runs on the farm. A change of the chunk counts, the expected errors or the tolerated chunks moves
   the tests that hold them (`:chunks_unit`, `:expect_unit`, `:exclusions_unit`, `:stub_unit`) in the same pull request, which says which
   scripts changed.
