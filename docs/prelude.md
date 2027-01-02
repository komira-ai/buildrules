# The prelude

Buck2's prelude is the set of `.bzl` files that define Buck2's own rules (`cxx_library`, `python_binary`, `genrule` and the others) and
the functions each build file gets. The build engine uses the prelude of Buck2 as it is: it does not copy, change or fork a file of it.
The prelude is an external cell of `RULES.toml`, pinned by a commit of the Buck2 repository and by the digest of its tree.

## How to pin it

Give the prelude a section in `[external_cells]`, and make its `prelude.bzl` the file of globals, so that each build file gets what
Buck2 gives it:

```toml
globals = "prelude//prelude.bzl"

[external_cells.prelude]
git = "https://github.com/facebook/buck2.git"
commit = "0123456789abcdef0123456789abcdef01234567"
sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
subdir = "prelude"
```

The commit and the `sha256` of this block are placeholders. Use these values:

- `commit`: the commit of the Buck2 release that you pin. `buck2 --version` prints it after the date. Use the commit of the prelude with
  the Buck2 program of the same release: the two change together.
- `sha256`: the digest of the tree of the directory `prelude/` at that commit. [rules-toml.md](rules-toml.md), section "The digest of an
  external cell's tree", gives the command that computes it.
- `subdir`: `prelude`, the directory of the commit that is the cell.

The engine computes the digest of the tree before it reads the first file of the cell. When the digest is not the `sha256` of
`RULES.toml`, the engine refuses each read of the cell, and the error gives the two digests. A changed, added or removed file changes the
digest, so a build cannot read a prelude other than the one you pinned.

`buildrules convert-config` prints this section for a `.buckconfig` with `prelude = bundled`: it pins the prelude that this repository
pins.

## What works today

- `buildrules check-load --cell prelude --cell-dir DIR` loads each `.bzl` file of the prelude through the engine. `DIR` holds the tree of
  the cell, which must match the pin. It prints a line for each file and the natives that the engine does not have yet.
- `buildrules check-corpus` evaluates the `BUCK` files of a checkout with the prelude (`--cell-dir prelude=DIR`) and compares each target
  with Buck2's ([corpus-differences.md](corpus-differences.md)).
- No command of `buildrules` fetches an external cell yet. `check-load` and `check-corpus` read the tree that `--cell-dir` gives, and the
  tests of this repository get the prelude from the archive of the pinned commit.

A native of Buck2 that the engine does not have yet is a stub: a file that names it loads, and a call of it fails with an error that names
this repository's list. [prelude-stubs.md](prelude-stubs.md) lists each stub and the work that replaces it.

## Moving the pin

The prelude and the Buck2 program move together. This repository pins both; [prelude-pin.md](prelude-pin.md) gives each file that holds
the pin, the steps of a move and the tests that check it. In your own repository, change `commit` and `sha256` together, in one commit.
