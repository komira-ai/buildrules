# cli/convert: `buildrules convert`

While Buck2 and the build engine run side by side, each package has two build files with the same text: BUCK, which Buck2 reads, and
RULES, which the engine reads (RULES.toml's `build_file_name`). A directory's package file is PACKAGE for Buck2 and RULES.defaults for
the engine. The dialect of a RULES file is Buck2's, so a RULES file is a copy of its BUCK file, byte for byte.

    buildrules convert [DIR...]           # write the copies
    buildrules convert --check [DIR...]   # hold each copy to its BUCK or PACKAGE file

Each DIR is a path below the working directory; the working directory itself when none is given. The walk does not enter `.git`, `.hg`,
`.jj` or `buck-out`, nor a symbolic link to a directory; a DIR that is a symbolic link is refused.

## convert

For each BUCK file it writes RULES beside it, and for each PACKAGE file RULES.defaults, with the same bytes. It prints `wrote PATH` for
each copy, then `Files: N (written: N, same: N)`. A copy that is already there with the same bytes is `same` and is not written again.

These are refused, each on a line of standard error with its file (and line, where there is one):

- a BUCK or PACKAGE file that uses a refused construct (below), with the line of each use;
- a BUCK or PACKAGE file that is not Starlark, with the line of the lexer's error;
- a BUCK or PACKAGE file that is a symbolic link, or is not a regular file;
- a RULES or RULES.defaults file that is already there with other bytes (convert does not overwrite it: someone may have edited it), or
  is not a regular file;
- a file that cannot be read, and a DIR that cannot be opened or listed.

One refusal and nothing is written: the run prints every refusal, then `nothing written`, and exits 1. The copies are written after every
file has been read and checked, each created new. When one cannot be written, the copies this run wrote before it are removed again, so
a run writes every copy or none.

## convert --check

It writes nothing. For each pair it prints a line when the copy is missing, differs from its BUCK or PACKAGE file (with the line of the
first difference), is not a regular file, or has no BUCK or PACKAGE file beside it; then `Files: N (same: N, differ: N)`. It exits 1 when
any pair differs, so a BUCK file edited after conversion, and not converted again, is found. It compares bytes only: it does not scan
for refused constructs, which `convert` does before it writes a copy.

Which of the two files people edit while both systems run is not decided here: the check holds them equal either way.

A directory may hold both PACKAGE and RULES.defaults: the engine reads the package file named for its build file (RULES.toml's
`build_file_name`: RULES.defaults beside RULES, PACKAGE beside BUCK) and not the other, as Buck2 reads PACKAGE alone
(docs/rules-toml.md).

## Refused constructs

A construct the engine does not read as Buck2 does would make the two systems build different things from files that say the same. A
file that uses one is refused. A use is an identifier of the name, as the engine's lexer reads the file: in a string or a comment the
name is not a use, in an f-string's expression it is, and so is a field of that name (`native.enforce_visibility_intersection`).

The refused names are the stubs of the engine (docs/prelude-stubs.md; none now), read from the engine's code (`rule.stubs`), and these:

| name | why |
|---|---|
| `enforce_visibility_intersection` | the build engine does not read it (engine/rule/package_file.zig), so a package's visibility is not intersected with its parent's |

The test `refused: the README's table lists each name of read_differently, with its reason, and no other` (refused_test.zig) holds this
table to the code (`read_differently` in refused.zig).

## Tests and coverage

`:unit` runs every test file; each command line a test runs is run again with output streams that fail (the exit code must not change)
and with the allocator failing at each allocation in turn (each such run must end 1, out of memory, and leave the tree as it found it).
`:coverage` is held to `coverage_floor.txt`.
