# Moving the prelude pin

The build engine loads Buck2's own prelude, unchanged. The prelude is not in this repository. It is the directory `prelude/` of
facebook/buck2 at one commit, an external cell of `RULES.toml`. The build fetches GitHub's archive of that commit by its pin, as an input of
the tests that check it; no command of the engine fetches it yet.

The prelude and the buck2 program move together. The commit of the prelude is the commit of the buck2 release that `tools/buck2` pins:
`buck2 --version` prints it after the date (`buck2 2026-11-14-5b3b13d3eacefe325bf971369197e33c5f4b3968` for the release of 2026-11-15).
A pull request that moves one moves the other.

## What holds the pin

| file | what it holds |
|---|---|
| `tools/buck2` | the buck2 release: the URL, size and sha256 of the binary for each host |
| `RULES.toml` | `[external_cells.prelude]`: `git`, `commit`, `subdir = "prelude"`, and `sha256`, the digest of the tree of `prelude/` |
| `engine/rules_toml/BUCK` | GitHub's archive of the commit: its URL (`https://github.com/facebook/buck2/archive/<commit>.tar.gz`), `_SHA256` and `_SIZE` |
| `engine/rules_toml/archive.bzl` | `_MAX_OUTPUT`, the most bytes the archive may decompress to |
| `tools/buck2_cases/BUCK` | `buck2_release.zst`: the linux-x86_64 file of the release of `tools/buck2`, which runs over the prelude to give the rules and actions the engine is compared with |

The URL of the archive goes through `buildrules.url_map` like every pinned download, so a machine with a mirror fetches it there; the sha256
and size are still checked. The engine checks the tree of the cell against `sha256` before it reads a file of the cell, and refuses every read
when they differ (docs/rules-toml.md, "external_cells").

## How to move it

Do these steps in a scratch directory, not in the repository. The archive and its files are data: do not run anything from them.

1. Move `tools/buck2` to the new release, and `buck2_release.zst` of `tools/buck2_cases/BUCK` with it. Run `buck2 --version` of the new
   binary and copy the commit after the date.
2. Download `https://github.com/facebook/buck2/archive/<commit>.tar.gz`. Take its sha256 (`sha256sum`) and its size in bytes
   (`stat -c %s`). Put the URL and both values in `engine/rules_toml/BUCK`.
3. Take the size of the decompressed archive (`gunzip -c <archive> | wc -c`). If `_MAX_OUTPUT` in `engine/rules_toml/archive.bzl` does not
   leave room above it, raise `_MAX_OUTPUT` and change the comment above it to the new size.
4. Unpack the archive (`tar -xzf`). It holds one directory, `buck2-<commit>`. In `buck2-<commit>/prelude`, compute the digest of the tree
   with the command of docs/rules-toml.md ("The digest of an external cell's tree"). Check that the directory has no symlink
   (`find . -type l` prints nothing): the engine refuses a tree with one.
5. Put the commit and the digest in `[external_cells.prelude]` of `RULES.toml`.
6. Change the commit in every other place that names it: `git grep <old commit>` lists them all. They include the engine's sources and tests
   that follow Buck2 at that commit (`engine/labels`, `engine/tree/glob.zig`, `engine/tree/cases.tsv`) and the documents that name the
   release (`graphstore/docs/build-graph-tables.md`). For a source that follows upstream behaviour, read the upstream change between the two
   commits before you change the commit.

## What to run again

The pull request check builds and runs all of these. A pin that does not match fails the first three.

- `//tools/buck2_cases:pin_unit`: the release `tools/buck2_cases` runs is the one `tools/buck2` pins (its linux-x86_64 url, sha256 and
  size), and the commit that release's `buck2 --version` prints is the `commit` of `[external_cells.prelude]`. A move of `tools/buck2`
  without the prelude, or of the prelude without `tools/buck2`, fails it.
- `//engine/rules_toml:tests`: the archive is of the pinned commit, and the digest of its `prelude/`, computed by the test with the
  standard library's directory walk, is `sha256`.
- `//engine/tree:tests`: the archive's `prelude/` read as a directory of this machine (`DirTree`), checked by `ExternalTree`, and
  `load("@prelude//:rules.bzl", ...)` read from it.
- The tests that compare the engine with Buck2 at the commit of step 6: `//engine/labels:tests` (labels, patterns and load strings) and
  `//engine/tree:tests` (Buck2's glob cases in `cases.tsv`).
- The Starlark conformance suites (`//starlark/conformance:tests`, `//starlark/conformance:run_goldens`) have their own pins
  (`starlark/conformance/data/PINS.tsv`; starlark/README.md, "Re-pinning"). They do not move with this pin. Run them again, and move their
  pins too, when the new prelude uses Starlark that the old one did not.

A test that fails after the move because Buck2 changed its behaviour is a change of the engine, in the same pull request. Do not edit an
expectation to make it pass. A case the engine does not follow yet goes in the exclusions file of its suite, with the reason.
