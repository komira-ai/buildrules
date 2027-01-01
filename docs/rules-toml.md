# RULES.toml

`RULES.toml` is one file at the root of a repository. It tells the build engine where the cells are, which platforms and toolchains to use,
and which configuration keys a build can read. It replaces the sections of `.buckconfig`.

The engine reads the file with `engine/rules_toml` (`load.zig`). It refuses a file that has a fault. The error gives the file, the line
and the key of the fault. For a fault in an item of an array, the line is the line of the key of the array. For a fault in the TOML syntax,
the error gives the file and the line only.

This page gives the shape of each key. `engine/rules_toml` checks the shape. This page also gives the meaning of each key. The modules of
the engine that use a key follow that meaning.

The tests of `engine/rules_toml` read this page. Each `toml` block on this page must load with no error.

## The sections

The file has these keys at the top level. All of them are optional. The engine refuses a key that is not on this list.

| key | TOML type | what it holds |
|---|---|---|
| `build_file_name` | string | the name of the build file of a package: `RULES` (the default) or `BUCK`; its package file is `RULES.defaults` or `PACKAGE` |
| `globals` | string | the path of one `.bzl` file, or `cell//path` for a file of a cell; each build file can use what it exports |
| `ignore` | array of strings | the paths that the engine does not read |
| `execution_platforms` | array of strings | the platforms that can run actions, by their names in `[platforms]` |
| `cells` | table | each cell: its name and its path |
| `external_cells` | table of tables | each cell that comes from another git repository, pinned |
| `cell_aliases` | table | other names for cells |
| `platforms` | table | each platform: its name and its target |
| `toolchains` | table | each toolchain: its name and its target |
| `config` | table of tables | each configuration key: its type, its default and its documentation |
| `npm` | table | where npm packages are downloaded from, and the cap of a download whose pin has no size |
| `platform_detectors` | array of tables | which platform a package gets, by its path |

Put all keys of the top level before the first table. For example, write `build_file_name`, `globals`, `ignore` and
`execution_platforms` before `[cells]`.

A name contains only the letters `A` to `Z` and `a` to `z`, the digits, `_` and `-`. This rule applies to the names of cells, external
cells, cell aliases, platforms, toolchains and configuration keys.

A path is relative to the root of the repository. It uses `/` between its parts. It has no empty part, no `.` part and no `..` part. The
root of the repository is `.`.

## A complete example

```toml
build_file_name = "RULES"
globals = "rules/globals.bzl"
ignore = ["third_party/big", "out"]
execution_platforms = ["linux-x86_64"]

[cells]
root = "."
prelude = "prelude"
rules = "rules"

[external_cells.zlib]
git = "https://github.com/example/zlib.git"
commit = "0123456789abcdef0123456789abcdef01234567"
sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

[cell_aliases]
config = "prelude"
cfg = "config"

[platforms]
linux-x86_64 = "root//platforms:linux-x86_64"
linux-arm64 = "root//platforms:linux-arm64"
macos-arm64 = "root//platforms:macos-arm64"

[toolchains]
zig = "root//toolchains:zig"
cxx = "root//toolchains:cxx"

[config.opt_level]
type = "string"
default = "2"
doc = "The optimization level that C and C++ compiles use."

[config.jobs]
type = "int"
default = 8
doc = "The number of link actions that can run at one time."

[config.strip]
type = "bool"
default = false
doc = "Remove the debug symbols from release binaries."

[config.warnings]
type = "list"
default = ["-Wall", "-Wextra"]
doc = "The warning flags of each C and C++ compile."

[npm]
registry = "https://registry.npmjs.org"
max_download_bytes = 268435456

[[platform_detectors]]
path = "mobile/arm"
platform = "linux-arm64"

[[platform_detectors]]
path = "."
platform = "linux-x86_64"
```

## build_file_name

`build_file_name` is the name of the build file in each package. The value is `RULES` or `BUCK`. The default is `RULES`. The engine
accepts `BUCK` because the two build systems run side by side for some time. The engine refuses all other values.

The value also names the package file of each directory. With `RULES`, the engine reads `RULES.defaults`. With `BUCK`, it reads
`PACKAGE`. It does not read the file of the other name. So a directory can hold both files while the two systems run side by side.
`buildrules convert --check` checks that the two files are the same.

```toml
build_file_name = "BUCK"
```

## globals

`globals` is the path of one `.bzl` file. The path ends with `.bzl`. Each build file can use the symbols that this file exports, with no
`load()`.

```toml
globals = "rules/globals.bzl"
```

The value can also be `cell//path`: a cell name or an alias, then `//`, then the path of the file in that cell. Buck2 calls such a file the
prelude import. Each build file of every cell, the build files of an external cell included, can use the symbols the file exports. When the
file exports a struct named `native`, each member of that struct is a symbol of the build files too, as Buck2 gives the members of the
prelude's `native` to its build files; a member wins over an exported symbol of the same name. A `native` that is not a struct is refused
when a package is evaluated.

```toml
globals = "prelude//prelude.bzl"

[external_cells.prelude]
git = "https://github.com/facebook/buck2.git"
commit = "5b3b13d3eacefe325bf971369197e33c5f4b3968"
sha256 = "96131a16b3225163db59426940cb78dbc4fb70342dadb41d086725dfb34c922c"
subdir = "prelude"
```

## ignore

`ignore` is an array of paths and globs. The engine does not read files below these paths. A path in no package is not in a target
pattern such as `//...`.

- An entry with none of the characters `*`, `?`, `[` and `{` is a path. It ignores that path and all paths below it.
- Another entry is a glob. It ignores each path that it matches, and all paths below that path. In a glob:
  - `*` matches zero or more characters in one part of the path.
  - `?` matches one character in one part of the path.
  - `[ab]`, `[a-z]` and `[!a]` match one character of the class in one part of the path. A `]` just after `[` or `[!` is a member
    of the class, and so is a `-` at the start or the end.
  - `**` must be a full part of the path: `**/x` matches `x` in all directories, `x/**/y` matches `y` in `x` and in all directories
    below `x`, and `x/**` matches all paths below `x`. Two `**` parts in a row match as one.
  - `{a,b}` matches `a` or `b`. A group must not contain a `{`.
  - `\` makes the next character plain: `\*` matches `*`, and `\{` matches `{`. A glob must not end with `\`.

The engine refuses a glob that does not have this form.

```toml
ignore = ["node_modules", "third_party/big", "**/*.tmp", "gen/*/cache"]
```

## cells

`[cells]` gives the name and the path of each cell. Two cells must not have the same path. A cell can be inside the directory of another
cell.

```toml
[cells]
root = "."
prelude = "prelude"
```

## external_cells

`[external_cells.<name>]` gives a cell that comes from another git repository. It has three necessary keys and one optional key:

- `git`: the URL of the repository.
- `commit`: the commit, as 40 lowercase hexadecimal digits. A branch or a tag is not a commit.
- `sha256`: the digest of the tree of the cell, as 64 lowercase hexadecimal digits. The next section tells how to compute it.
- `subdir` (optional): the directory of the commit that is the cell, as a path. Without `subdir`, or with `subdir = "."`, the cell is the
  whole commit.

The engine refuses an external cell that has no commit or no `sha256`. Without them, two builds can get different files for one cell.

The engine checks the tree of an external cell before it reads the first file of the cell. It computes the digest of the tree and compares
it with `sha256`. If the two are different, the engine refuses each read of the cell. The error gives the line of `sha256`, the digest of
the tree and the digest in `sha256`. A changed file, an added file and a removed file each change the digest.

An external cell must not have the name of a cell.

The files of an external cell have the path `.external/<name>` in the repository. The engine uses this path in the paths and keys that it
writes. The engine refuses a cell in `[cells]` at this path or below it.

The commit and the `sha256` in the examples on this page are placeholders. They do not identify a real commit.

```toml
[external_cells.zlib]
git = "https://github.com/example/zlib.git"
commit = "0123456789abcdef0123456789abcdef01234567"
sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
```

The cell of this example is the directory `prelude` of the commit:

```toml
[external_cells.prelude]
git = "https://github.com/example/tools.git"
commit = "0123456789abcdef0123456789abcdef01234567"
sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
subdir = "prelude"
```

### The digest of an external cell's tree

The digest is the SHA-256 of the manifest of the tree. The manifest has one line for each file of the tree. The lines are in byte order of
the paths of the files. Each line has these parts:

1. the SHA-256 of the bytes of the file, as 64 lowercase hexadecimal digits;
2. two spaces;
3. the path of the file, relative to the root of the cell, with `/` between its parts;
4. one newline.

This text is the output of `sha256sum` for the files in that order. To compute the digest of a directory without the engine, run this
command in the directory:

    find . -type f | sed 's|^\./||' | LC_ALL=C sort | xargs sha256sum | sha256sum

A directory is part of the digest only through its files. An empty directory is not part of the digest. The mode of a file is not part of
the digest.

The engine refuses a tree that has a path with a newline or a backslash, because no line of the manifest can name that path. The engine
also refuses a tree that has a symlink, a FIFO, a socket or a device.

## cell_aliases

`[cell_aliases]` gives other names for cells. The value of an alias is the name of a cell, an external cell or another alias. An alias must
not have the name of a cell or of an external cell. The engine refuses aliases that make a cycle, for example `a = "b"` and `b = "a"`.

An alias of an alias must name a cell or an external cell directly. The engine refuses a longer chain, for example `a = "b"`, `b = "c"`
and `c = "prelude"`. buck2 finds the value of an alias with one look-up in the names that it already knows.

```toml
[cells]
prelude = "prelude"

[cell_aliases]
config = "prelude"
cfg = "config"
```

## platforms

`[platforms]` gives the name of each platform and its target. Other sections use the name.

```toml
[platforms]
linux-x86_64 = "root//platforms:linux-x86_64"
```

## execution_platforms

`execution_platforms` is an array of platform names. Each name is in `[platforms]`, and only one time. These platforms can run actions.

```toml
execution_platforms = ["linux-x86_64", "linux-arm64"]

[platforms]
linux-x86_64 = "root//platforms:linux-x86_64"
linux-arm64 = "root//platforms:linux-arm64"
```

## toolchains

`[toolchains]` gives the name of each toolchain and its target.

```toml
[toolchains]
zig = "root//toolchains:zig"
```

## config

`[config.<key>]` declares one configuration key. A build can read only a key that this file declares. The engine refuses a read of a key
that is not declared. The error gives the file and the line of the read.

A file of an external cell is not the repository's to change, so its reads are the one exception. When a file of an external cell (Buck2's
prelude, for example) reads a key that this file does not declare, the read gives the default the file passes (`None` when it passes
none), as Buck2 gives the default of a key that the configuration does not set. A key that this file declares gives its value in every
cell. `read_root_config` reads the same keys as `read_config`.

Each key has these three fields. All three are necessary:

- `type`: one of `string`, `int`, `bool` and `list`. A `list` is an array of strings. An `int` is a 64-bit signed integer.
- `default`: the value of the key. It has the type of `type`.
- `doc`: one or more sentences that tell what the key does.

The engine refuses a default that does not have the declared type.

```toml
[config.opt_level]
type = "string"
default = "2"
doc = "The optimization level that C and C++ compiles use."

[config.features]
type = "list"
default = []
doc = "The features that each target gets."
```

An inline table is the same declaration on one line:

```toml
config.strip = { type = "bool", default = true, doc = "Remove the debug symbols from release binaries." }
```

### The digest of the configuration keys

`configKeysDigest()` gives one digest of the declared keys and their values, for the target key of each target. The digest is the SHA-256
of these bytes:

1. The text `rules-config-keys-1` and one byte 0.
2. For each key, in byte order of the names:
   - the name and one byte 0;
   - the type (`string`, `int`, `bool` or `list`) and one byte 0;
   - the value:
     - `string`: the length of the text as 8 bytes (little-endian), then the text;
     - `int`: the value as 8 bytes (little-endian, two's complement);
     - `bool`: one byte, 1 for true and 0 for false;
     - `list`: the number of items as 8 bytes (little-endian), then each item as a `string`.

The order of the keys in the file does not change the digest. A change of a type or of a value changes the digest. The `doc` text is not
part of the digest, so a change of a `doc` does not cause a new build.

## npm

`[npm]` holds the two settings of the npm packages the engine downloads (docs/design/npm-from-package-lock.md, section 1, "The
settings"). Both keys are optional, and so is the section. The engine refuses any other key.

- `registry`: a string, the URL every npm package is downloaded from, by its name and version:
  `<registry>/<name>/-/<base>-<version>.tgz`. It is an `https` URL: `https://`, a host and its port if any, and a path if any, with no
  user, query or fragment, in visible ASCII. It does not end with `/`. The default is `https://registry.npmjs.org`. Set it to use a
  mirror: the pin of each package is its `integrity`, so a mirror cannot change the bytes, and the store keeps what it already holds.
- `max_download_bytes`: an integer, 1 or more. A download whose pin has no size (an npm pin has none) stops after this many bytes and
  stores nothing. The default is 268435456 (256 MiB).

```toml
[npm]
registry = "https://npm.mirror.example/repository/npm"
max_download_bytes = 536870912
```

## platform_detectors

`[[platform_detectors]]` gives the platform that a package gets, by the path of the package. Each detector has two keys. Both are
necessary:

- `path`: a path. A detector matches each package at this path or below it. The path `.` matches all packages.
- `platform`: a name in `[platforms]`.

The engine uses the first detector that matches. Put the longest paths first.

```toml
[platforms]
linux-x86_64 = "root//platforms:linux-x86_64"
linux-arm64 = "root//platforms:linux-arm64"

[[platform_detectors]]
path = "mobile/arm"
platform = "linux-arm64"

[[platform_detectors]]
path = "."
platform = "linux-x86_64"
```

## Sections of .buckconfig that are gone

`buildrules convert-config` prints the RULES.toml a `.buckconfig` maps to, and lists each section and key that did not map
(cli/convert_config/README.md).

Some sections of `.buckconfig` have no equivalent in `RULES.toml`. The engine refuses them, and the error tells why:

| section | why it is gone |
|---|---|
| `[buck2]` | It set options of the buck2 program. `RULES.toml` describes the build, not one program that runs it. |
| `[http]` | It set the HTTP client of buck2. Each download of the engine is a pinned file, and the engine needs no settings to get it. |
| `[buck2_re_client]` | It told buck2 where to send actions. The client that runs a build makes that choice, not the repository. |

Some other sections moved to a different key. The error gives the new key:

| section | the key that replaces it |
|---|---|
| `[repositories]` | `[cells]` |
| `[repository_aliases]` | `[cell_aliases]` |
| `[buildfile]` | `build_file_name` |
| `[project]` | `ignore` |
