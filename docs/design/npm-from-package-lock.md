# npm from package-lock.json

Status: design, not built. Nothing in this page is code yet.

The build engine reads `package-lock.json` directly. Each package's pin is the lockfile's own `integrity`. No tool
computes a SHA-256 ahead of time, and no pin list is generated or checked in. kpin (`rules/kpin`), every
`pins.lock.bzl`, the npm table of `buildrules npm sync` and `buildrules autopin` are deleted at the end.

## 1. The end state

### What a user writes

Three files, all written by people or by npm:

| file | written by | read by |
|---|---|---|
| `package.json` | the user | npm, the engine (scripts, dependency ranges) |
| `package-lock.json` | `npm install` | npm, the engine (the tree, the pins) |
| `BUCK` | the user | the engine |

A BUCK file names the lockfile and nothing else about the packages:

```python
load("@buildrules//rules/node:modules.bzl", "jest_test", "npm_modules", "tsc_check")

npm_modules(
    name = "modules",
    lockfile = "package-lock.json",
)

tsc_check(name = "typecheck", modules = ":modules", srcs = ["package.json", "tsconfig.json"] + glob(["lib/**"]))
```

`npm_modules` keeps today's other attributes and gains two optional ones: `omit` (section 4) and
`install_scripts` (section 5).

Nothing is generated and nothing is checked in beside these files. There is no `pins.toml`, no `pins.lock.bzl`, no
`buildrules.lock.bzl` for npm and no `buildrules.bzl` for npm. `npm install` changes the lockfile. The next build
reads the new lockfile. No second command runs in between.

`npm ci && npm test` keeps working on the same files. The engine never writes `package.json` or
`package-lock.json`.

### What the engine reads

At load time, when the engine evaluates a BUCK file that calls `npm_modules`, it reads `package-lock.json` and
`package.json` through the package's `Tree` (`engine/tree`). Both reads are recorded, so an edit of either file
makes the engine evaluate that package again, and nothing else.

From the lockfile it takes, for each entry of `packages`: the path key, `name`, `version`, `resolved`,
`integrity`, `link`, `inBundle`, `dev`, `optional`, `devOptional`, `peer`, `os`, `cpu`, `libc`,
`hasInstallScript`, `bin`, and the dependency maps of each entry (`dependencies`, `optionalDependencies`,
`peerDependencies`). Section 3 says what each one does. Other fields (`license`, `engines`, `funding`,
`deprecated`) are not read.

From package.json it takes the four dependency maps (`dependencies`, `devDependencies`, `optionalDependencies`,
`peerDependencies`), `workspaces`, and `scripts` (the steps of `npm_package` run the scripts, as today). It reads
the same keys from the package.json of each workspace member.

### The pin of a package

A package's pin is its `integrity`, as npm wrote it: a SHA-512 SRI string, or a SHA-1 one for very old entries. A
pin is three things: the hash kind, the hash, and the size. The lockfile has no size, so an npm pin has none
(section 6). A download is an ordinary action keyed by its pin. Its action record points at the file, stored by its
SHA-256 like every other file of the store. The URL is not part of the key. No pin index exists, here or in the
store.

## 2. Today

### What kpin does

kpin (`rules/kpin`, a Zig tool) turns a `pins.toml` and one or more `package-lock.json` files into a
`pins.lock.bzl`. Buck2 needs that file because a Starlark macro cannot read JSON and because Buck2's
`download_file` accepts only a SHA-1 or a SHA-256, never a SHA-512.

| command | network | what it does |
|---|---|---|
| `kpin lock` | no | reads `pins.toml`, each `--npm` lockfile and the old lock; writes the lock. An npm entry the old lock does not have fails: "has no sha256 yet: run `kpin update`" |
| `kpin check` | no | makes the lock again and compares bytes. `--previous FILE` (the lock of the merge base) raises an alarm, exit 3, when a hash changed for a version already locked |
| `kpin update` | yes | moves the versions of `pins.toml`, downloads each tarball the lock lacks, checks its SHA-512 against the lockfile, and records its SHA-256 and size |

The lock format is `KPIN_LOCK_VERSION = 1`, a `PINS` dict for non-npm pins and an `NPM` dict. An `NPM` row is
keyed `name@version` and has exactly `name`, `version`, `url`, `sri512`, `sha256` and `size`. kpin reads only
lockfileVersion 3. It refuses SHA-1 integrity, entries with no `resolved` (git and file dependencies), and
non-https URLs. It skips the root entry, `link: true` entries and `inBundle: true` entries. It does not read `os`,
`cpu`, `libc`, `dev`, `optional` or `hasInstallScript`. Its downloads go to the `resolved` URL with no auth.

No CI step runs `kpin check` today. Nothing in `.github/workflows` or `ci/BUCK` calls it.

`rules/kpin/pins.bzl` gives Starlark `npm_kwargs`, which turns an `NPM` row into `pinned_file` arguments (`url`,
`sha256`, `size_bytes`). Its only caller is `rules/node/modules.bzl`.

### The other generated npm table

`buildrules npm sync` (`cli/src/npm_cmd.zig`) does the same job for `npm_package(path = ".")` (docs/contract.md,
section 13). It writes `buildrules.lock.bzl` with an `NPM` table of the same shape, plus `os`, `cpu` and `libc`, the
SHA-256 of both files, and package.json's scripts and policy. `buildrules npm check` compares the table with the two
files. No BUCK file in the repository calls `npm_package`, and no npm `buildrules.lock.bzl` exists.

`buildrules autopin` (`cli/src/autopin*.zig`) keeps both kinds of table current on a Dependabot pull request: it
computes them, checks them with a read-only token, and pushes them with a write token. No workflow in the repository
runs it.

### Every user, and its end state

| user | today | end state |
|---|---|---|
| `rules/kpin/` | the tool, its tests, `pins.bzl`, `selftest.bzl`, `example.lock.bzl`, `coverage_floor.txt` | deleted |
| `site/` (`pins.toml`, `pins.lock.bzl`, `BUCK`) | the buildrules.dev generator loads `NPM` from its `pins.lock.bzl` | deleted by the separate change that retires the TypeScript site. No port is planned here |
| `infra/site/` (`pins.toml`, `pins.lock.bzl`, `BUCK`) | the hosting stack's checks load `NPM`: 298 rows, one per `name@version` of the 301 `resolved` entries of its lockfile | `npm_modules(name = "modules", lockfile = "package-lock.json")`; `pins.toml` and `pins.lock.bzl` deleted; the BUCK comment loses kpin |
| `examples/node/` (`pins.lock.bzl`, `BUCK`) | one hand-written row, `tslib@2.8.1` | the same one-line change; `pins.lock.bzl` deleted. It stays the smallest example |
| `beta/node/STEPS`, `beta/mixed/STEPS` (and their `web/` packages) | the beta stage runs `buildrules npm sync web` and `buildrules npm check web`, then builds `//web:ci` and `//web:dist` through `npm_package` | the two `run buildrules npm ...` lines go; `web/BUCK` is checked in by hand (`npm_package(path = ".")`), since no sync writes it |
| `ci/stages_check.zig`, the comment in `.github/workflows/beta.yml` | name `npm sync` among the stage's commands | the mention goes |
| `rules/node/modules.bzl` | loads `npm_kwargs`; declares one `pinned_file` per row; passes `sri512` to the assembly | reads the lockfile at load time; declares one download per pin (section 6) and one unpack per package; `npm` attribute removed |
| `rules/node/npm.bzl` (`npm_package`) | reads the `buildrules.lock.bzl` table | reads package.json and package-lock.json at load time; `table` argument and `:check` removed |
| `rules/node/checks.bzl` | `check_table`, `check_tarballs_cover`, `check_same_packages` | the table checks deleted; the rest stay |
| `rules/node/layout.zig`, `check.zig` | the assembly; messages that name kpin and `pins.lock.bzl` | the assembly reads the pins from the lockfile; `check.zig` is replaced by the load-time agreement check (section 7); no message names kpin |
| `rules/node/defs.bzl` | `npm_tarball`, `node_dist`, `node_test`, ... | unchanged: they use the hand pins of `rules/node/pins.bzl` |
| `rules/node/pins.bzl` | `NODE` and the esbuild tarball, hand-written SHA-256 pins | unchanged: these are toolchain pins, not lockfile entries |
| `cli/src/npm_cmd.zig` (`buildrules npm sync`, `npm check`, `--seed`, `--accept-changed`) | writes and checks the npm table | deleted, with its tests and its lines in `cli/src/main.zig` |
| `cli/src/autopin*.zig` (`buildrules autopin`) | regenerates npm tables on Dependabot pull requests | deleted: a Dependabot pull request that changes package-lock.json needs nothing else |
| `cli/src/fetch.zig`, `diag.zig`, `valid.zig` | copies of kpin's; `fetch.zig` is also used by the Cargo sync (`buckgen.zig`, `git_archive.zig`) | stay; the comments that say "from kpin" go |
| `ci/BUCK` | `//rules/kpin:scrub_files`, `:coverage_floor`, `:kpin` | the three lines deleted |
| `tools/scrub/BUCK` | `//rules/kpin:scrub_files` | the line deleted |
| `ci/no_shell_allow.tsv` | two `rules/kpin` rows | the rows deleted |
| `ci/pin_mirrors_check.zig` | allows `registry.npmjs.org` with the reason "each pinned by sha256 and integrity" | the host stays (the esbuild pin of `rules/node/pins.bzl` names it); the reason says what a lockfile pin is |
| `README.md` | lists `rules/kpin`; "kpin is pins.toml / npm only" | the lines go |
| `cli/README.md` | the `npm` and `autopin` rows; "Reused from kpin" | the rows go |
| `docs/contract.md`, section 13 | the npm table, `npm sync`, `npm check`, `--seed` | rewritten for this design |
| `docs/why.md`, idea 4 | "Build metadata is generated ahead of time and checked" | says npm is read directly by the engine |
| `rules/core/tests/README.md` | a kpin row | the row goes |
| comments in `rules/pins/pins.bzl`, `rules/pins/hosts.bzl`, `rules/pins/zig_next_version_test.zig`, `rules/toolbox/BUCK`, `rules/check/BUCK`, `tools/graph_index/BUCK`, `cli/BUCK` | "as kpin does" | reworded without kpin |
| `rules/coverage/tools/zig_cover_test.zig` | `rules/kpin` as test data | another path |

## 3. Reading package-lock.json

### Versions

| `lockfileVersion` | answer |
|---|---|
| 3 (npm 9 and later) | read: `packages` only |
| 2 (npm 7 and 8) | read: `packages` only. The `dependencies` section, which v2 keeps for npm 6, is ignored, as npm 7 and later ignore it |
| 1 (npm 5 and 6) | refused: `package-lock.json is lockfileVersion 1, which has no "packages" paths; run npm install --lockfile-version=3 with npm 7 or later` |
| missing, or another number | refused: `package-lock.json has no lockfileVersion 2 or 3` |

Version 1 is refused because it has no path keys. The tree would have to be laid out again from the dependency
graph, which is npm's job, not ours. Every lockfile in the repository is version 3 today.

### Each entry

The table lists every field and shape of an entry of `packages`. "Refused" means the package's BUCK file fails to
load, with the message given. Every message starts with `package-lock.json: packages["<path>"]: ` and names one
entry. All refusals of one file are reported together.

| shape | answer |
|---|---|
| `""` (the root) | read for its dependency maps (section 7); not installed |
| path key `node_modules/a`, `node_modules/a/node_modules/b`, ... | installed at that path, relative to the directory of the lockfile. The layout is npm's because the paths are npm's |
| `name` | the package name; when absent, the text after the last `node_modules/` of the path. An alias (`"name": "b"` at `node_modules/a`) installs `b`'s files at `node_modules/a` |
| `version` | required for a package that is downloaded: `has no version` |
| `resolved`, an https URL | supported: the download URL. Its host must be on the allow-list (section 8). A `#<hex>` fragment, which some old lockfiles add, is dropped from the URL and is not a pin |
| `resolved`, an http URL | refused: `resolved is http; only https is downloaded` |
| `resolved` absent, `integrity` present | refused: `has an integrity and no resolved (npm's omit-lockfile-registry-resolved); run npm install with that setting off`. The URL is not guessed from a registry name |
| `integrity`, `sha512-...` | supported: the pin |
| `integrity`, `sha1-...` | supported: the pin, of kind SHA-1 (section 6) |
| `integrity`, several hashes separated by spaces | supported: the strongest is the pin (SHA-512 over SHA-1), as npm's own reader does. The others are not checked. Two different hashes of the same algorithm are refused: `integrity has two sha512 hashes` |
| `integrity`, `sha256-...` or `sha384-...` | refused, although npm accepts them: `integrity <text> is not sha512-<base64> or sha1-<base64>`. No lockfile in the repository has one (section 11) |
| `integrity`, malformed | refused with the same message |
| `integrity` absent, `resolved` an https URL | refused: `has no integrity; nothing pins its bytes` |
| `inBundle: true` | supported: no download. The files come from the parent's tarball. The assembly checks that the parent's tarball holds `<path>/package.json`, as `rules/node/layout.zig` does today |
| `link: true`, `resolved` a path inside the lockfile's directory (a workspace member) | supported: a relative symlink at the path, as npm makes it (section 4) |
| `link: true`, `resolved` a path outside the lockfile's directory | refused: `links to <resolved>, outside the directory of package-lock.json; make it a workspace member or publish it` |
| an entry with no `node_modules/` in its path and no `resolved` (a workspace member's own entry) | read for its dependency maps; its files are the member's source files |
| `resolved` `file:<path>.tgz` (a tarball in the repository), with `integrity` | supported: the file is a source of the package, checked against its integrity like a download |
| `resolved` `file:` outside the lockfile's directory | refused: `resolved <resolved> is outside the directory of package-lock.json` |
| `resolved` `git+ssh:`, `git+https:`, `github:` (a git dependency) | refused: `is a git dependency (<resolved>); git sources have no integrity and npm builds them with their prepare script. Publish it to a registry, or pack it and depend on the .tgz with file:` |
| `resolved` https on another host than the registry (a tarball URL) | supported, like a registry tarball, when the host is on the allow-list |
| `dev`, `optional`, `devOptional`, `peer` | read for `omit` and for the platform choice (section 4) |
| `dependencies`, `optionalDependencies`, `peerDependencies` of an entry | read to find what is reachable only through an excluded optional entry (section 4) |
| `os`, `cpu`, `libc` | read for the platform choice (section 4) |
| `hasInstallScript: true` | read for the script policy (section 5) |
| `hasShrinkwrap: true` (the package ships its own npm-shrinkwrap.json) | refused at first: `has its own npm-shrinkwrap.json; its packages may not all be in package-lock.json`. Step 1 checks with a real lockfile whether npm lists them; if it does, the entry is read like any other (section 11) |
| `bin` | the `.bin` links of the assembly, as today. The files a `bin` names are made 0755, as npm does |
| the same `name@version` at several paths | one download and one unpack; the unpacked files are placed at each path |
| the same `name@version` with two different integrities | refused: `<name>@<version> has two integrities (<a> at <path a>, <b> at <path b>)` |

package.json `workspaces` is supported (section 4). Today `buildrules npm sync` refuses it.

An `npm-shrinkwrap.json` beside the lockfile is refused: `npm-shrinkwrap.json is beside package-lock.json; npm ci
reads the shrinkwrap, so name it as the lockfile or delete one`. npm ci prefers the shrinkwrap, so reading the other
file would build another tree.

### Why the engine reads it, and not Starlark

The read is one native function of the engine, `npm_lock(path)`, called by `npm_modules` and `npm_package`. It
returns the entries as plain values: path, name, version, pin, url, flags. It is not a general `read_json`. The
reasons: the refusals above are Zig code with Zig tests in one place; a macro gets values already checked; and no
BUCK file can grow its own JSON reading. Buck2 has no such function. Under Buck2 the rules keep the `npm` table
until the engine builds these packages (section 10, steps 6 and 9).

## 4. The node_modules tree

### Built as an action

The tree is the output of one action of the `npm_modules` target. Its input is a spec made at analysis from the
lockfile's entries: for each path, the unpacked package it holds (by the output of that package's unpack action),
or the link it is, and the `.bin` links. Its output is a directory laid out exactly at the lockfile's paths, rooted
at the lockfile's directory. The steps (`tsc_check`, `jest_test`, `npm_package`'s scripts) see it next to
package.json, as they do today (`rules/node/runner.zig` links it into a copy of the package).

The work is split in three, from cheap and shared to specific:

1. **Download**, one per pin (section 6). Shared by every lockfile, every package and every repository that pins
   the same bytes.
2. **Unpack**, one per tarball: the npm unpack of `rules/node/unpack.zig` (strip the first path component, refuse
   `..` and absolute paths, drop symlinks, modes 0644 or 0755), and the check that its package.json names the
   locked name and version. Its input is the downloaded file's SHA-256, so it is shared like the download.
3. **Assemble**, one per tree: copy each unpacked package to each of its paths, make the links. Copying costs
   nothing in the store: files are stored by SHA-256, so a package at four paths is four folder records over the
   same files.

### The action key

The assembly's key is the hash of the tool, the spec and the spec's inputs. The spec holds only what changes the
tree: paths, unpack outputs, links and bins. So:

- two BUCK packages with the same lockfile build one tree;
- an edit of package.json alone does not rebuild the tree (the agreement check of section 7 still runs);
- a lockfile edit of a field the tree does not use (`funding`, `license`) evaluates the package again and gets the
  same key, so nothing rebuilds;
- a version bump of one package re-runs one download, one unpack and the assembly.

Targets in one BUCK package share the tree by depending on `:modules`, as today.

### Platforms

Entries with `os`, `cpu` or `libc` are chosen per target platform, at analysis, with npm's rules: a value matches
a list when it matches none of the list's `!name` entries and, if the list has plain names, one of them; `libc` is
checked on Linux only. The platforms of this repository map to npm's names:

| platform | `os` | `cpu` | `libc` |
|---|---|---|---|
| `linux-x86_64` | `linux` | `x64` | `glibc` |
| `linux-arm64` | `linux` | `arm64` | `glibc` |
| `macos-arm64` | `darwin` | `arm64` | none |

A platform with no row is refused by name: `npm_modules: the target platform <p> has no npm os, cpu and libc`. An
entry the platform excludes is left out when it is `optional`, and refused when it is not: `needs <field> <list>
and is not optional` (today's message). As npm does, the entries reachable only through a left-out entry go too:
the engine follows each entry's dependency maps, resolved the way Node resolves them, from the root, the members
and every kept entry. The downloads and unpacks of all entries are declared once. A platform builds only the ones
it chooses. Two platforms build two trees over shared unpacks.

### dev, optional and peer

The default is what `npm ci` installs: every entry, dev included, because the steps need the dev tools
(`typescript`, `jest`). `omit = ["dev"]` (and `"optional"`, `"peer"`) leaves out the same entries as
`npm ci --omit=...`: a `dev` entry goes with `dev`, an `optional` one with `optional`, a `peer` one with `peer`,
and a `devOptional` one only when both `dev` and `optional` are omitted.

### Workspaces

A workspace member is an entry with no `node_modules/` in its path. Its link is a `link: true` entry at
`node_modules/<name>`. The tree holds the link as a relative symlink to the member's directory, as npm writes it.
A member's own `node_modules/...` entries go into the tree at their paths under the member. The members' files are
inputs of the steps that run in the tree, so the link resolves inside the step's copy. One lockfile, at the
workspace root, makes one tree. A BUCK file of a member uses the root's `:modules`.

## 5. Install scripts

npm runs `preinstall`, `install` and `postinstall` of each installed package. A package with a `binding.gyp` and
no install script gets `node-gyp rebuild` as its install script. The lockfile marks all of these with
`hasInstallScript: true`. `prepare` runs only for the root, workspace members and git dependencies. Git
dependencies are refused (section 3).

Recommendation: **refuse by default, with a per-package choice in the BUCK file. Run a script only when it is
named, and then as a sandboxed action.**

```python
npm_modules(
    name = "modules",
    lockfile = "package-lock.json",
    install_scripts = {
        "fsevents": "skip",     # install as npm ci --ignore-scripts would
        "esbuild": "run",       # run its scripts as an action: no network, only the tree below it
    },
)
```

- The root and each workspace member count too, when their package.json has a `preinstall`, `install`,
  `postinstall` or `prepare` script (npm ci runs those). They are named `"."` and by the member's path, and only
  `"skip"` is allowed for them: a project that needs such a script writes it as a step.
- An installed entry with `hasInstallScript`, or a root or member script, and no choice fails the analysis of the
  tree target. The message lists every such package once: `npm_modules: <n> packages have install scripts and no
  choice in install_scripts: <list>; add "skip" (install without the script, as npm ci --ignore-scripts) or "run"
  for each`.
- `"skip"` installs the package as today's rules do.
- `"run"` runs the package's lifecycle scripts as one action per package, after the tree below it exists. The
  action runs the pinned node with the shell-free runner of `rules/node/shell.zig`. It has no network, only the
  package's directory is writable, and its inputs are the tree it can see and node. Its output replaces the
  package's directory in the tree. A script that needs the network fails there, with the runner's message.
- `node-gyp` (a `binding.gyp`, or a script that calls `node-gyp`) is refused even with `"run"`: `<name> builds
  native code with node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have`.
- A choice for a package the lockfile does not have, or does not mark, fails: `install_scripts names <name>, which
  has no install script in package-lock.json`. Stale choices do not pile up.

Why:

- Skipping silently, as today's rules do, gives a tree that differs from `npm ci` without telling anyone.
  Refusing says so once, and the choice is in a reviewed file.
- Running every script by default runs code from every dependency, and most such scripts fetch a binary, which
  the sandbox forbids. The first build would fail on the first such package, far from the cause.
- pnpm made the same choice: from version 10 it runs no dependency's scripts unless the package is listed in
  `onlyBuiltDependencies`. rules_js runs scripts as actions (`lifecycle_hooks`), so their results are cached.
- Today the only entry with an install script in the repository's lockfiles is `fsevents`, which is darwin only.
  No Linux build changes. A `macos-arm64` tree of `infra/site` would need `"fsevents": "skip"`.

## 6. The download and its key

A download action has a pin and a URL:

- the pin: the kind (`sha512` or `sha1`), the hash, and the size when the source has one. An npm pin has no
  size, because the lockfile has none.
- the URL: `resolved`. It is not in the key.

The key is the hash of the kind, the hash and the size (or its absence). The action fetches the URL, hashes the
bytes with the pin's kind and with SHA-256 in the same pass, and stores nothing unless the pin's hash matches.
Then it writes the file at `cas/l/<sha256>`, the store's address for files, and the action record `ac/<key>`,
which names that SHA-256 and the size it saw. A second build with the same pin finds the record and fetches
nothing.

So:

- the store stays SHA-256 everywhere. Only the key of the download names a SHA-512 or SHA-1;
- no tool computes a SHA-256 before the build, and no list of them exists;
- a registry that serves other bytes for a locked version fails the download: `<name>@<version>: the bytes at
  <url> have sha512 <got>; package-lock.json says <want>. Nothing was stored`. This is the check `kpin update` made
  once. Now every fetch makes it;
- a changed URL (a mirror, a registry move) with the same integrity does not fetch again.

A SHA-1 pin is a weak pin: SHA-1 collisions can be made. It is accepted because npm accepts it, and a lockfile
that old should still build. Section 11 asks whether it should be refused instead. No lockfile in the repository
has one.

The download action, its record and the `fetch` module are built separately (section 10, step 0). Step 4 adds the
two pin kinds and the pin with no size to them.

## 7. What replaces `kpin check`

`kpin check` and `buildrules npm check` asked whether a generated table still matched its inputs. With no table,
that question is gone. Two real questions are left, and each has a check:

1. **package.json and package-lock.json agree.** `npm ci` refuses to install when they disagree. The engine
   checks a stricter form of that rule at load time, so every build checks it and no CI step is needed. The lockfile's
   root entry (`packages[""]`) records the four dependency maps that npm saw. Each must equal package.json's map
   of the same name. The same holds for each workspace member's entry and its package.json. And each direct
   dependency must have an entry where Node finds it (`node_modules/<name>`). This is stricter than npm ci, which
   only asks that each locked version satisfies its range: a range edited in package.json and not in the lockfile
   fails here even when the locked version still satisfies it. Other package.json keys that change npm's tree
   (`overrides`, `bundleDependencies`) are not compared (section 11). The message names the first difference and
   the fix: `package.json and package-lock.json disagree: package.json has "devDependencies"
   {"jest": "^30.0.0"}, the lockfile has "^29.7.0"; run npm install and commit package-lock.json`.
2. **The bytes are the locked bytes.** The pin check of each download (section 6). It runs on every fetch, not
   once when a tool records a hash.

What is not checked any more: a lockfile whose integrity changed for a version already locked. `kpin check
--previous` raised that alarm, but nothing ran it. The change is a line in a reviewed diff of package-lock.json.
Section 11 asks whether a check should flag it.

## 8. Registry access

- **The allow-list.** A download goes only to a host on an allow-list kept with the engine's fetch settings. The
  npm registry (`registry.npmjs.org`) is on it. A lockfile entry on another host fails at load: `resolved host
  <host> is not on the download allow-list`. Every `resolved` URL in the repository's lockfiles is on
  `registry.npmjs.org` today.
- **A private registry.** None is used today. A private registry with no auth is a host added to the list. Its
  entries need nothing else, since the pin is the integrity, whoever serves the bytes.
- **Auth.** None is needed today, and none is designed. The engine reads no `.npmrc` and sends no token. A registry
  that needs one is an open question (section 11), because the token would have to reach the fetch action on the
  farm and must not reach its key or its record.
- **Mirrors.** The URL is not in the key, so a mirror can serve the same pin, as `buildrules.url_map` does for
  today's pins.

## 9. What others did

| tool | reads | pin | install scripts | layout |
|---|---|---|---|---|
| npm ci | package-lock.json (v1 to v3), or npm-shrinkwrap.json | `integrity`; SHA-512, SHA-1 for old entries | runs them; `--ignore-scripts` turns them off | the lockfile's paths |
| Bazel rules_js (`npm_translate_lock`) | pnpm-lock.yaml. Given a package-lock.json, it runs `pnpm import` first and reads the pnpm lockfile that makes | `integrity`, passed to Bazel's downloader, which takes SRI | `lifecycle_hooks` per package, `run_lifecycle_hooks = False` turns them off; they run as actions | pnpm's layout, with no hoisting |
| Buck2's prelude | no npm lockfile reader | `download_file` takes `sha1` or `sha256` and `size_bytes`, never SHA-512 | none | none |
| pnpm | pnpm-lock.yaml | `integrity` | from version 10, a dependency's scripts run only if listed in `onlyBuiltDependencies` | a content-addressed store linked into node_modules |
| Nix `importNpmLock` | package-lock.json, `packages` | `integrity` passed as the `fetchurl` hash; git entries fetched by commit | left to npm, inside the Nix build sandbox, which has no network | npm's, from the lockfile rewritten to local files |

What this design takes from them:

- From npm ci: the lockfile is the tree; package.json and the lockfile must agree; the strongest hash of an SRI
  string is the one checked.
- From rules_js: the integrity is the download's pin with no precomputed hash; scripts run as cached actions
  and can be turned off per package.
- From pnpm: no dependency's script runs unless it is named.
- From Nix: package-lock.json can be read directly, entry by entry, with the integrity as the fetch hash.
- From Buck2: nothing to reuse. Its download cannot check a SHA-512, which is why kpin exists.

What it does not take: pnpm's layout. rules_js lays out pnpm's tree, so a project that runs under npm can behave
differently under the build. This design keeps npm's paths, so `npm ci` and the build give the same tree.

## 10. The order of work

Each step is one pull request. Each names the tests that fail before it and pass after it. All tests are Zig
tests in the module they belong to, run on the farm.

**Step 0, built elsewhere.** These steps need the engine to evaluate Starlark, analyse a target, record and run
actions in the sandbox, and store action records; and they need the download action keyed by its pin. Until these
exist, the steps below that run in the engine wait for them.

1. **`engine/npm_lock`: read package-lock.json.** A new module, before `rule`. It parses lockfileVersion 2 and 3
   and returns the entries, or every refusal of section 3 with its message. It is pure: bytes in, values out.
   Tests that fail first: one fixture per row of the tables of section 3 (version 1 refused; v2 read the same as
   v3; each source kind; an alias; the same version at two paths; two integrities for one version; a
   multi-hash integrity picks SHA-512; an npm-shrinkwrap.json beside the lockfile), and every lockfile of the
   repository (`examples/node`, `infra/site`, `beta/node/web`, `beta/mixed/web`) read with no refusal.
2. **The agreement check.** In the same module: package.json against the root entry and the members' entries.
   Tests: equal maps pass; a changed range, a dependency missing from the lockfile, an extra one, and a member that
   disagrees each fail with their message.
3. **The platform choice and `omit`.** In the same module: the entries a platform and an `omit` list choose.
   Tests: the three platforms, `!` lists, a list with both kinds, `libc` ignored on darwin, a required entry
   excluded, an excluded optional entry with a plain dependency of its own (both go), an unknown platform, each
   `omit` value with `dev`, `optional` and `devOptional`.
4. **SRI pins in `fetch`.** Parse an SRI string into a pin; hash the stream with the pin's kind and SHA-256 at
   once. Tests: wrong bytes store nothing; SHA-1 and SHA-512 vectors; a pin with no size.
5. **`npm_lock()` at load time.** The native function in `rule`, reading through the `Tree`. Tests: the read is in
   the recording; a refusal fails the load with the entry's message; an edit of the lockfile marks the package
   for evaluation again.
6. **The node rules on the engine.** `npm_modules` and `npm_package` call `npm_lock()`; the unpack and assembly
   actions reuse `rules/node/unpack.zig` and `layout.zig`, which take the pins from the entries and lose every
   kpin message. Under Buck2 the rules still take `npm = NPM` (and `npm_package` its table), so every user keeps
   building there until step 9. Tests: `examples/node` builds a tree with the engine equal, file for file, to the one Buck2
   builds today; `infra/site`'s tree likewise; the assembly's key does not change for a `funding` edit and does
   change for a version bump.
7. **Install scripts.** The refusal, `"skip"`, the stale-choice refusal, and the node-gyp refusal. Then `"run"`
   as a sandboxed action. Tests: a fixture package with a `postinstall` that writes a file; the same with a
   script that opens a socket fails; a `binding.gyp` package refused; a member with a `prepare` script and no
   choice refused.
8. **Workspaces.** Links to members, members' nested entries, and the refusal of a link outside the directory.
   Tests: a two-member fixture whose tree equals `npm ci`'s layout, path for path.
9. **Move the users.** `examples/node` and `infra/site` lose `npm = NPM` and their `pins.lock.bzl` and
   `pins.toml`; `beta/node` and `beta/mixed` lose their `npm sync` and `npm check` lines and gain a `web/BUCK`. This
   lands when the engine builds those packages in the pull-request check and the beta stage. Until then Buck2 builds
   them and needs the tables. The test that fails first: the engine's `npm_modules` and `npm_package` refuse `npm`
   and `table` (`npm_modules: npm is not read; the pins come from package-lock.json`), so the old BUCK files fail to
   load on the engine until they change. Then the packages' own tests (`:typecheck`, `:test`, `//web:ci`) pass.
10. **Delete.** `rules/kpin/`; every remaining `pins.lock.bzl` and `pins.toml`; `npm_kwargs`; the `npm`
    attribute of `npm_modules` and the `table` argument of `npm_package`; `cli/src/npm_cmd.zig` and
    `cli/src/autopin*.zig` with their tests and help lines; kpin's lines in `ci/BUCK`, `tools/scrub/BUCK`,
    `ci/no_shell_allow.tsv`, `ci/stages_check.zig`; and the docs and comments of section 2. This step only deletes,
    so no test fails first. What shows it is complete: the pull-request build, the completeness check
    (`buck2 bxl //ci:completeness.bxl:check`) and the scrub (`//tools/scrub:scrub`) stay green, and a search of the
    tree for `kpin`, `pins.lock.bzl` and `npm sync` finds nothing.

## 11. Open questions

1. Should a SHA-1 integrity be refused instead of accepted as a weak pin?
2. Should `sha256-` and `sha384-` integrities, which npm accepts, become pin kinds too?
3. Should a download whose pin has no size have a byte cap?
4. Should a check flag an integrity that changed for a version the lockfile already held, as `kpin check --previous` did?
5. Must each locked version also satisfy its range (a semver reader in Zig), or is equality of the maps enough?
6. Should the agreement check also compare `overrides` and `bundleDependencies`?
7. Does the download allow-list live in the engine's fetch settings in this repository, or in the farm's?
8. How does a private registry's token reach the fetch action without entering its key or its record?
9. Should `npm_package`'s policy key in package.json (`"buildrules"`) move to the BUCK file, now that no table carries it?
10. Does npm list a package's shrinkwrapped packages in package-lock.json, so `hasShrinkwrap` can be read like any entry?
11. Are pinned node headers and a C toolchain for node-gyp a follow-up of this design, or of the C rules?
