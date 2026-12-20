# tests/docs_consumer: a repository that consumes the docs tools of a release

This directory stands for a repository that is not buildrules. It is the cell `docs_consumer` of this repository (`.buckconfig`), with a
configuration of its own (`.buckconfig`, which declares no cells) and a target platform of its own (`platforms/BUCK`, the prelude's
constraints only). From there it does what such a repository does with the docs tools (RELEASING.md, "The docs tools"):

1. It loads the docs rules from the `buildrules` cell: `load("@buildrules//rules/docs:defs.bzl", "docs_check")`.
2. It pins the docs tools in its own pins file, `pins.toml`: the tables a release publishes as `buildrules-docs-<V>.pins.toml`, which give each
   tool's sha256 and size for every release target, and each browser module's as the platform `any`.
3. It builds `:docs_check` with the docblocks that file pins.

A repository downloads the release's asset with `pinned_file` (rules/core/pinned_file.bzl). The asset of the next release does not exist while a
pull request is built, so this fixture runs this commit's build of docblocks for linux-x86_64 instead: a docs tool carries no version stamp,
so that build has the bytes the release will ship. Those builds stand in for downloads, so the cell's own platform does not configure them:
`released` (`released.bzl`) builds each in buildrules' own platform, as the release does, and a build of both cells builds the command line, the
docs tools and the Zig tests they wait for once. The cell's platform configures what the repository itself builds: `:docs_check` and its test.
`:consumer_fixture_pins_docblocks_and_builds_docs_check` holds `pins.toml` to the release
tool's pins text for this commit's builds of every docs tool and browser module (tools/release/docs.zig), holds the docblocks `:docs_check` ran to the linux-x86_64
one of them, and requires the report the check wrote.

`pins.toml` states the version `0.0.0`, which no release has: its url is never fetched here, and the test reads the version only to name the
files the pins text is computed from. A change to a docs tool's sources changes its bytes, and the test then prints the text `pins.toml` must hold.

    buck2 test docs_consumer//:consumer_fixture_pins_docblocks_and_builds_docs_check
