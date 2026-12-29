# tests/external_cell: a repository that uses buildrules as a git external cell

A repository that uses buildrules pins it by commit as a git external cell (docs/contract.md, section 7) and builds targets of it:
`buildrules//cli:buildrules`, the command line, and `buildrules//rules/rust:sync_patch`, the program that writes a sync as a patch. In that
repository the `[cells]` of its own `.buckconfig` are the only ones: a cell that buildrules' `.buckconfig` declares for itself (`crates`,
`gitcrates`, `docs_consumer`, `rootcell`) does not exist, and a package that names one does not load. No build of buildrules from its own
root shows that.

This directory is such a repository, as `buildrules init` writes it. `.buckroot` makes it a Buck2 project of its own, though it lies inside
another. The job `completeness` of `.github/workflows/ci.yml` builds the two targets from here at the commit under test; `//ci:workflow` holds
the step. By hand, from this directory, for the commit that is checked out (a change that is not committed is not built):

    ln -s ../../buck2 buck2
    ./buck2 build -c buildrules_re.mode=local -c external_cell_buildrules.git_origin="file://$(git rev-parse --show-toplevel)" \
      -c external_cell_buildrules.commit_hash="$(git rev-parse HEAD)" buildrules//cli:buildrules buildrules//rules/rust:sync_patch

Buck2 reads the labels of every target of a package when it reads the package's `BUCK` file, so a target that needs one of buildrules' own
cells goes in a package that these two targets do not reach, as `//rules/rust/tests` is.
