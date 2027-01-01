# cli/convert_config: `buildrules convert-config`

While Buck2 and the build engine run side by side, Buck2 reads `.buckconfig` and the engine reads `RULES.toml` (docs/rules-toml.md).
`buildrules convert-config` maps the first to the second, so a repository starts its `RULES.toml` from what its `.buckconfig` says.

    buildrules convert-config > RULES.toml

It reads `.buckconfig` at the root of the working directory and the `read_config` calls of the repository, and prints the result on
standard output. It writes nothing. It takes no argument. Exit 0 with the result printed; 1 when `.buckconfig` is missing, cannot be
read or is malformed (with its line), printing nothing; 2 on an argument. As for every command of the CLI, a stream that cannot be
written does not change the exit code.

## The mapping

| .buckconfig | RULES.toml |
|---|---|
| `[cells]` or `[repositories]`: `name = path` | `[cells]`: `name = "path"`, with no `./` in front and no `/` at the end; `.` for the root |
| `[cell_aliases]` or `[repository_aliases]`: `alias = cell` | `[cell_aliases]` |
| `[external_cells]`: `prelude = bundled` | `[external_cells.prelude]`, pinned to the prelude of the Buck2 release whose prelude this repository pins (docs/prelude-pin.md) |
| `[buildfile]`: `includes = FILE` | `globals = "FILE"` (`//a:b.bzl` is `a/b.bzl`, `cell//a:b.bzl` is `cell//a/b.bzl`) |
| no `[buildfile] includes`, and a cell named `prelude` | `globals = "prelude//prelude.bzl"`, the file Buck2 gives every build file |
| `[buildfile]`: `name = BUCK` | nothing: the engine reads RULES, the default of `build_file_name`, which `buildrules convert` copies from each BUCK file |
| `[parser]`: `target_platform_detector_spec` | `[platforms]` and `[[platform_detectors]]`: each `target:CELL//PATH/...->PLATFORM` is a detector of the cell's path joined with PATH, deepest paths first |
| `[build]`: `execution_platforms = TARGET` | `[platforms]` and `execution_platforms` |
| `[project]`: `ignore = A, B` | `ignore = ["A", "B"]` |
| a key that a `read_config` of the repository reads | `[config.KEY]`, typed from its reads, its default the value set |

A platform is named by the target name of its label (`linux_x86_64` of `buildrules//platforms:linux_x86_64`); a second label with the
same target name is named `CELL-TARGET`.

The engine takes the first detector whose path holds a package; Buck2 matches a spec within its own cell. A detector of a deeper path
is put first, so a cell inside another keeps its own platform. Buck2 takes the first spec of a cell that matches a package, so a later
spec of the same cell at or below the path of an earlier one matches nothing and is listed. A cell that no spec names gets the platform of the detector of the
path above it, where Buck2 gave it none; the output lists each such cell.

## The config keys

The scan reads each build file below the root (a file named as `[buildfile] name` says, `BUCK.v2` or `BUCK` when it says nothing,
and each PACKAGE file), the globals file, and each `.bzl` file that one of those reaches through its `load()`s. A `.bzl` file that no build
file loads is not read, since Buck2 never evaluates it (Buck2's own test data, whose build files have other names). The scan does
not enter `.git`, `.hg`, `.jj` or `buck-out`, or a path that `[project] ignore` ignores, and it follows no symbolic link. Each file is
parsed with the engine's Starlark parser, and each call of `read_config` or `read_root_config` (or `native.` either) is a read, wherever
it is in the file.

The engine names a key by its `key` alone; a RULES.toml key has no section (engine/rule/package.zig). So all the reads of one key make one
declaration:

- A literal default gives the type and the value: a string gives `string`, an int gives `int`, `True` or `False` gives `bool`, and a list
  of strings gives `list`. The engine then gives each read what Buck2 gives when nothing sets the key.
- With no default, or `None`, Buck2 gives None, and RULES.toml has no None. A read that is the only argument of `int(...)` is declared `int`
  0, and any other read is declared `string` "".
- When `.buckconfig` sets a value for the section and key, that value is the default, read as the type. This holds only when Buck2
  answers every read of the key from the root's `.buckconfig`, which is a `read_root_config` or a `read_config` in a file of the root
  cell. Buck2 answers a `read_config` in another cell from that cell's own configuration, so such a key is listed instead.

The output lists each declared key with the read that gave its type. Its `doc` names the reads and asks for a description. These are
not declared, and the output lists each with the reason:

- a read whose section or key is not a string literal;
- a read of `[buildrules_re]` or `[buck2_re_client]`: these say where a build runs, and the client that runs a build chooses that;
- a key that is not a name;
- a key read from two sections;
- reads of one key that give two types or two defaults;
- a default that is not a literal;
- a value set in `.buckconfig` that is not of the type, holds a `$(...)`, or is set for a `list` key;
- a value set in `.buckconfig` for a key that a file outside the root cell reads with `read_config`.

## What the output lists

Comment lines at the top of the output list what to review:

- each config key declared, with its type and value and how it was typed;
- each section, key or read that did not map, with the reason;
- what mapped with a change of meaning;
- each file whose reads are not known: it could not be listed, read or parsed, or a `load()` names no file of the repository. Also each
  external cell whose files are loaded (its files are not in the tree), and the `.buckconfig` of each cell other than the root, which
  is not read.

A line names the section and the key, never the value: a value of `[buildrules_re]` or `[buck2_re_client]` is an endpoint or a worker
property, and these never reach the output. Each section and key of `.buckconfig` maps, is declared, or is listed. These are listed:

- `[buck2]`, `[http]` and `[buck2_re_client]`, which have no equivalent (docs/rules-toml.md, "Sections of .buckconfig that are gone");
- `[buildrules_re]`;
- an external cell of another origin (`git`), and its section `[external_cell_NAME]`. RULES.toml pins such a cell by the digest of its
  tree, which `.buckconfig` does not hold;
- a value RULES.toml refuses: a name or path of another form, an alias that leads to no cell (directly or through other aliases), a
  second globals file, or a detector of an external cell;
- any other key of `[buildfile]`, `[parser]`, `[build]` or `[project]`;
- a key of any other section that no `read_config` reads;
- an include line (`<file:...>`). It is not read, because `.buckconfig.local` and files like it hold the settings of one machine.

Each value the mapping writes is one the engine's reader of RULES.toml (engine/rules_toml) takes; an ignore entry is judged by that reader
itself. The tests load every result they print with it.

## Tests and coverage

`:unit` runs every test file on trees held in memory (engine/tree's `MemTree`). Each command line a test runs is run again with output
streams that fail (the exit code must not change), and again with the allocator failing at each allocation in turn (each such run must
end 1, out of memory, with nothing on standard output). `repo_test.zig` converts `buckconfig.fixture`, a copy of this repository's
`.buckconfig`, and holds the result to the checked-in `RULES.toml`. `:coverage` is held to `coverage_floor.txt`.
