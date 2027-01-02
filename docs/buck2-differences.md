# Differences from Buck2

The build engine reads the build files, the `.bzl` files and the prelude of Buck2 as Buck2 reads them. Its rules API is Buck2's. This
page lists the known differences. Each row names the place that holds it: a page, a help text, or code and its tests. Two lists are held
by a check: `buildrules check-corpus` fails on a difference of targets that [corpus-differences.md](corpus-differences.md) does not list,
and a test fails when [prelude-stubs.md](prelude-stubs.md) and the stubs of the code differ.

The blocks of this page run in an empty directory with no network, in page order, and the build holds their output to the page.

## 1. The files of a repository

| Buck2 | buildrules | where it is held |
|---|---|---|
| `BUCK` files, and `PACKAGE` files | `RULES` files, and `RULES.defaults` files, with the same form; `build_file_name = "BUCK"` in `RULES.toml` reads `BUCK` and `PACKAGE` | [rules-toml.md](rules-toml.md), "build_file_name" |
| `.buckconfig` | `RULES.toml`: cells, external cells, cell aliases, platforms, toolchains, the file of globals, ignored paths and typed configuration keys | [rules-toml.md](rules-toml.md) |
| `[buck2]`, `[http]` and `[buck2_re_client]` of `.buckconfig` | no equivalent: the engine refuses them and says why | [rules-toml.md](rules-toml.md), "Sections of .buckconfig that are gone" |
| `[repositories]`, `[repository_aliases]`, `[buildfile]`, `[project]` | moved to `[cells]`, `[cell_aliases]`, `build_file_name` and `ignore` | the same section |
| a git external cell needs a commit | an external cell needs a commit and the SHA-256 of its tree, checked before the first read | [rules-toml.md](rules-toml.md), "external_cells" |

A repository can build with both while it moves. `buildrules convert` writes a `RULES` file beside each `BUCK` file, byte for byte, and
`buildrules convert --check` fails when the two differ:

```sh group=convert
printf '%s\n' 'filegroup(name = "docs", srcs = [])' > BUCK
buildrules convert > /dev/null
buildrules convert --check
```

```output
Files: 1 (same: 1, differ: 0)
```

An edit of `BUCK` with no edit of `RULES` makes the check fail:

```sh group=convert
printf '%s\n' 'filegroup(name = "docs", srcs = ["README.md"])' > BUCK
buildrules convert --check > /dev/null || echo "exit $?"
```

```output
exit 1
```

`buildrules convert-config` prints the `RULES.toml` that a `.buckconfig` maps to, and lists each key that it could not map.

## 2. The commands

| Buck2 | buildrules | where it is held |
|---|---|---|
| a daemon that each command talks to | no daemon: each command is one process, and the store keeps what a build keeps between commands | `buildrules build --help` |
| `-c SECTION.KEY=VALUE` for any key | `--config KEY=VALUE` for a key that `RULES.toml` declares, read as its type; any other key is refused | `buildrules build --help` |
| BXL scripts | queries of the stored graph and small programs that read their JSON | [bxl-replacements.md](bxl-replacements.md) |

The local runner also refuses `--tree`, and takes only the configuration key `rerun` ([local.md](local.md), "Limits").

## 3. Rules and the prelude

| Buck2 | buildrules | where it is held |
|---|---|---|
| each native of Buck2 | the natives that the engine does not have yet are stubs: a file that names one loads, and a call of it fails | [prelude-stubs.md](prelude-stubs.md), which a test holds to the code |
| the targets of each `BUCK` file | the same targets, except the differences of [corpus-differences.md](corpus-differences.md), each with the question that a ruling answers | `buildrules check-corpus`, which fails on a difference that the page does not list |
| the actions of the prelude's rules (`buck2 aquery`) | the same actions, except the rules listed with their reason in the files `engine/aquery/testdata/*excluded.txt` | the tests of `engine/aquery`, which fail when a listed rule matches or a rule that is not listed does not |
| the test types of `ExternalRunnerTestInfo` | only `type = "custom"`; the runner refuses another type by name, and refuses `run_from_project_root = False` | the tests of `engine/test` |

## 4. What the engine adds

These are not in Buck2. A repository that does not use them sees no difference.

- `npm_lock()` and `npm_script()` read a `package-lock.json` and the scripts of a `package.json` while a package is evaluated, and the
  actions `npm_unpack`, `npm_tree` and `npm_scripts` lay out a `node_modules` tree (`rules/npm`). Buck2 does not load these rules.
- The store keeps the result of each test, whatever its status, so the same test at the same inputs does not run again. The configuration key
  `rerun` runs each test again ([local-cache.md](local-cache.md)).
