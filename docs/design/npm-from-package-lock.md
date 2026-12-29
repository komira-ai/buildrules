# npm from package-lock.json

Status: design, being built. Steps 1 to 9 of section 10 are built: `engine/npm_lock` reads package-lock.json and refuses
every shape of section 3, holds package.json to it (section 7, check 1), and chooses the entries of a target platform (section 4,
Platforms); `engine/fetch` reads an SRI string into a pin (`sriPin`) and hashes a download with SHA-256 and the pin's kind in one
pass (section 6); `engine/rules_toml` reads `[npm]` (section 1, The settings); `npm_lock(path)`, a native of the build file in
`engine/rule` (`npm.zig`), reads a package's lockfile through its recorded tree at load time and gives its entries, a registry
package's with the path of its tarball below the registry (`tarball`) and its URL at the `registry` setting (`url`); and
`npm_modules` (`rules/npm/defs.bzl`) builds the tree of section 4 with a `download_file` per tarball and the engine's own actions
`npm_unpack` and `npm_tree` (`engine/actions/npm.zig`, run in-process by `engine/job`'s executor, `npm.zig`), a workspace's links
to its members and the members' own nested entries included (section 4, Workspaces). Its tree is the one
`npm ci --ignore-scripts` makes. `npm_test` and `npm_build` (`rules/npm/defs.bzl`) read their script with `npm_script(path, script)`, a
native of the build file in `engine/rule` over `engine/npm_lock`'s `script.plan`, which refuses at load time each shape of section 4,
Running a script in the tree; each runs the commands as one command of `npm_run` (`rules/npm/run.zig`), a run action for `npm_build` and
the command of its `ExternalRunnerTestInfo` for `npm_test`. node is `buildrules//rules/npm:node`, the pinned node toolchain of step 0
(`rules/npm/node.bzl`): rules/node's node 24.21.0, unpacked from the archive `rules/node/pins.bzl` pins by sha256 and size, beside the
libraries it loads, one directory of `bin/node` and `lib/`; `npm_run` runs it with `LD_LIBRARY_PATH` naming that `lib`, and
`npm_scripts` is handed the directory. It is built for linux x86_64 only, where rules/node unpacks it. `npm_modules`
makes the platform choice of the tree when an entry has `os`, `cpu` or `libc`: `npm_platforms(path)`, a native of the build file in
`engine/rule` over `engine/npm_lock`'s `choose`, gives each platform's entries at load time, and the target's analysis declares the
downloads, unpacks and tree of the entries its target platform chooses, that platform named by the config settings of
`buildrules//platforms` (each (OS, CPU) pair in either vocabulary); it fails with that platform's refusals, or, for a platform with none of
the three pairs, with `npm_modules: the target platform <label> has no npm os, cpu and libc`. Not built yet, and refused by name by `npm_modules`: a workspace
member's `bin`, which npm links in `.bin` and makes executable among the member's own files.
Install scripts (step 8, section 5) need a choice in `npm_modules`' `install_scripts`, checked when the BUCK file loads: `"skip"`,
or `"run"`, which runs a package's scripts as the engine's `npm_scripts` action with the same pinned node, each read without a shell by
`engine/npm_lock`'s `script.read` (section 4's reading, as `script.plan` reads step 7's), a node-gyp package refused by that action.
The downloads, unpacks and tree are actions of the
`npm_modules` target, so one tree and its downloads are shared by every build of that target, not yet by two targets: an action's
key holds its output's path, which is the target's. The other steps are not code yet.

The build engine reads `package-lock.json` directly. Each package's pin is the lockfile's own `integrity`. No tool
computes a SHA-256 ahead of time, and no pin list is generated or checked in. The rules on this page are the
engine's own. They are written for what the engine needs, not ported from the Buck2 rules of `rules/node`.

## 1. The end state

### What a user writes

Three files, all written by people or by npm:

| file | written by | read by |
|---|---|---|
| `package.json` | the user | npm, the engine (dependency ranges, workspaces, scripts) |
| `package-lock.json` | `npm install` | npm, the engine (the tree, the pins) |
| `BUCK` | the user | the engine |

```python
load("@buildrules//rules/npm:defs.bzl", "npm_build", "npm_modules", "npm_test")

npm_modules(
    name = "modules",
    lockfile = "package-lock.json",
)

npm_test(
    name = "test",
    script = "test",
    modules = ":modules",
    srcs = ["package.json", "tsconfig.json", "jest.config.js"] + glob(["lib/**", "test/**"]),
)

npm_build(
    name = "dist",
    script = "build",
    out = "dist",
    modules = ":modules",
    srcs = ["package.json", "tsconfig.json"] + glob(["lib/**"]),
)
```

Nothing is generated and nothing is checked in beside these files. `npm install` changes the lockfile. The next
build reads the new lockfile. No second command runs in between. The engine never writes `package.json` or
`package-lock.json`, so `npm ci && npm test` work on the same files.

### The rules, and why each attribute exists

Three rules. Each attribute is there because the engine needs it; nothing is there because an older rule had it.

`npm_modules` makes the node_modules tree of one lockfile (section 4).

| attribute | why |
|---|---|
| `name`, `visibility` | every target has them |
| `lockfile` | the one source of the tree and the pins. package.json is read from the same directory, where npm reads it |
| `install_scripts` | optional. A lockfile whose installed packages have install scripts cannot be built without a choice for each (section 5) |

`npm_test` runs one script of package.json in the tree, as a test: it passes when the script exits 0.
`npm_build` runs one script and keeps a directory it writes as the target's output.

| attribute | rule | why |
|---|---|---|
| `name`, `visibility` | both | every target has them |
| `script` | both | the command lives in package.json, where the user and npm already keep it. Its `pre<script>` and `post<script>` run around it, as under `npm run` |
| `modules` | both | the tree the script runs in |
| `srcs` | both | the sandbox gives an action only its declared inputs |
| `out` | `npm_build` | the directory the script writes, relative to package.json |

node is the engine's pinned node toolchain, not an attribute. A script runs without a shell (section 4).

package.json has no key of these rules. The BUCK file names each target and the script it runs. The repository's
packages have these targets:

| package | targets |
|---|---|
| `examples/node` | `:modules` (it has no scripts) |
| `infra/site` | `:modules`; `:typecheck`, an `npm_test` of the `typecheck` script; `:test`, an `npm_test` of `test` |
| `beta/node/web`, `beta/mixed/web` | `:modules`; `:test`, an `npm_test` of `test`; `:dist`, an `npm_build` of `build` with `out = "dist"` |

### The settings

Two keys in a new `[npm]` section of `RULES.toml`, the repository's engine settings (docs/rules-toml.md):

```toml
[npm]
registry = "https://registry.npmjs.org"   # the default; set it to use a mirror
max_download_bytes = 268435456           # 256 MiB, the default
```

`registry` is where every package is downloaded from (section 8). `max_download_bytes` caps a download whose pin
has no size (section 6). No other setting exists. Both have defaults, so a repository that sets neither works.

### What the engine reads

At load time, when the engine evaluates a BUCK file that calls `npm_modules`, it reads `package-lock.json` and
`package.json` through the package's `Tree` (`engine/tree`). Both reads are recorded, so an edit of either file
makes the engine evaluate that package again, and nothing else.

From the lockfile it takes, for each entry of `packages`: the path key, `name`, `version`, `resolved`,
`integrity`, `link`, `inBundle`, `optional`, `os`, `cpu`, `libc`, `hasInstallScript`, `bin`, and the entry's
dependency maps (`dependencies`, `optionalDependencies`, `peerDependencies`). Section 3 says what each one does.
Of the root entry and the members' entries it also takes `devDependencies`, for the agreement check (section 7)
and the platform choice (section 4), and `bundleDependencies`, for the agreement check. No other field is read.

From package.json, and from the package.json of each workspace member, it takes the four dependency maps
(`dependencies`, `devDependencies`, `optionalDependencies`, `peerDependencies`), `bundleDependencies` (or
`bundledDependencies`), `workspaces`, and `scripts`; and from the root's alone, `overrides` (section 7).

### The pin of a package

A package's pin is its `integrity`, as npm wrote it: a SHA-512, SHA-384 or SHA-256 SRI string. A SHA-1 integrity
is refused (section 3). A pin is three things: the hash kind, the hash, and the size. The lockfile has no size, so an npm pin has none
(section 6). A download is an ordinary action keyed by its pin. Its action record points at the file, stored by its
SHA-256 like every other file of the store. The URL is not part of the key: every package comes from the one
configured registry, by name and version. No pin index exists, here or in the
store.

## 2. What is deleted

Short context. None of it is ported. The last step of section 10 deletes it.

- **kpin** (`rules/kpin`): a Zig tool whose `lock`, `check` and `update` turn `pins.toml` and package-lock.json files
  into a `pins.lock.bzl`. That file holds a SHA-256 and a size per tarball (`KPIN_LOCK_VERSION = 1`, an `NPM` dict
  of `name`, `version`, `url`, `sri512`, `sha256`, `size`). It exists because Starlark under Buck2 cannot read JSON
  and Buck2's `download_file` cannot check a SHA-512.
- **The generated files**: `pins.toml` and `pins.lock.bzl` in `examples/node` and `infra/site`.
- **The other npm table**: `buildrules npm sync` and `npm check` (`cli/src/npm_cmd.zig`), which write and check an
  npm `buildrules.lock.bzl`, and the beta stage's two lines that run them (`beta/node/STEPS`, `beta/mixed/STEPS`).
- **`buildrules autopin`** (`cli/src/autopin*.zig`), which regenerates both kinds of table on Dependabot pull
  requests. A pull request that changes package-lock.json needs nothing else.
- **The Buck2 npm rules of `rules/node`** (the engine's rules of section 1 are new, in `rules/npm`, and share only
  the name `npm_modules`): `rules/node`'s `npm_modules` and its `npm`, `tarballs` and `sri512` attributes;
  `npm_package` with its `table`, `path`, `node`, `step_data`, `step_tools`, `step_env`, `exclude` and `data`,
  its `"buildrules"` key in package.json (`steps`, `actions`, `dist`) and its `:check`, `:ci`, `:dist` and
  `:package.json.steps` targets; `tsc_check`, `jest_test`, `node_tree_build` and `node_tree_test`, which each fix one
  command that a package.json script already names; `checks.bzl`'s table checks; `check.zig`.
- **kpin's lines** in `ci/BUCK`, `tools/scrub/BUCK`, `ci/no_shell_allow.tsv`, `ci/stages_check.zig`, and the
  mentions in `README.md`, `cli/README.md`, `docs/contract.md` section 13, `docs/why.md` and comments.

Not carried over, and why:

- `omit` (`npm ci --omit=dev`): no package needs a tree without its dev tools. A tree is what `npm ci` installs.
- `tools` and `env` for a script: no script of the repository needs a command beyond node and the tree's `.bin`, or
  a variable. They are added when one does.
- Checks of a generated table against its inputs: there is no table.
- Coverage of a script's run (today's `jest_test(coverage = True)`) belongs to the design of the coverage rules.

## 3. Reading package-lock.json

### Versions

| `lockfileVersion` | answer |
|---|---|
| 3 (npm 9 and later) | read: `packages` only |
| 2 (npm 7 and 8) | read: `packages` only. The `dependencies` section, which v2 keeps for npm 6, is ignored, as npm 7 and later ignore it |
| 1 (npm 5 and 6) | refused: `package-lock.json is lockfileVersion 1, which has no "packages" paths; run npm install --lockfile-version=3 with npm 7 or later` |
| missing, or another number | refused: `package-lock.json has no lockfileVersion 2 or 3` |

Version 1 is refused because it has no path keys. The tree would have to be laid out again from the dependency
graph, which is npm's job, not ours.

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
| `resolved`, a URL in the registry layout (`.../<name>/-/<base>-<version>.tgz`, `<base>` the name without its scope) | supported: a registry package. Only the layout is read: the engine downloads `<registry>/<name>/-/<base>-<version>.tgz` from the configured registry, whatever the host, scheme or `#` fragment of `resolved` |
| `resolved` absent, `integrity` present (npm's `omit-lockfile-registry-resolved`) | supported: a registry package, downloaded by name and version like any other |
| `integrity`, `sha512-...`, `sha384-...` or `sha256-...` | supported: the pin |
| `integrity`, several hashes separated by spaces | supported: the strongest of SHA-512, SHA-384 and SHA-256 is the pin, as npm's own reader picks the strongest. The others are not checked. Two different hashes of the same algorithm are refused: `integrity has two sha512 hashes` |
| `integrity`, `sha1-...` only | refused: `<name>@<version>: integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512` |
| `integrity`, another algorithm or malformed | refused: `integrity <text> is not sha512-, sha384- or sha256-<base64>` |
| `integrity` absent | refused: `has no integrity; nothing pins its bytes` |
| `inBundle: true` | supported: no download. The files come from the parent's tarball. The assembly checks that the parent's tarball holds `<path>/package.json` |
| `link: true`, `resolved` a path inside the lockfile's directory (a workspace member) | supported: a relative symlink at the path, as npm makes it (section 4) |
| `link: true`, `resolved` a path outside the lockfile's directory | refused: `links to <resolved>, outside the directory of package-lock.json; make it a workspace member or publish it` |
| an entry with no `node_modules/` in its path and no `resolved` (a workspace member's own entry) | read for its dependency maps; its files are the member's source files |
| `resolved` a URL not in the registry layout (a tarball on another server) | refused: `<resolved> is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry` |
| `resolved` `file:...` (a tarball or a directory) | refused: `resolved <resolved> is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member` |
| `resolved` `git+ssh:`, `git+https:`, `github:` (a git dependency) | refused: `is a git dependency (<resolved>); only registry packages are downloaded. Publish it to the registry` |
| `optional` | read for the platform choice (section 4) |
| `dev`, `devOptional`, `peer` | not read: the tree holds every entry `npm ci` installs by default, which includes them |
| `dependencies`, `optionalDependencies`, `peerDependencies` of an entry, and `devDependencies` of the root and the members | read to find what is reachable only through an excluded optional entry (section 4) |
| `os`, `cpu`, `libc` | read for the platform choice (section 4) |
| `hasInstallScript: true` | read for the script choice (section 5) |
| `hasShrinkwrap: true` (the package ships its own npm-shrinkwrap.json) | read like any other entry. npm 7 to 11 load a dependency's shrinkwrap into the tree under that package while they build it (`loadVirtual({ root: node })` in arborist's `build-ideal-tree.js`), so its packages are written to package-lock.json at their paths. npm 12 no longer reads a dependency's shrinkwrap and resolves its dependencies like any others. Either way the lockfile lists every package |
| `bin` | the `.bin` links of the assembly. The files a `bin` names are made 0755, as npm does. Where two packages of one `node_modules` have a bin of one name, the first in the lockfile's order is linked, as npm links it; a bin naming a file its package does not have is not linked, as npm skips it |
| the same `name@version` at several paths | one download and one unpack; the unpacked files are placed at each path |
| the same `name@version` with two different integrities | refused: `<name>@<version> has two integrities (<a> at <path a>, <b> at <path b>)` |

package.json `workspaces` is supported (section 4).

An `npm-shrinkwrap.json` beside the lockfile is refused: `npm-shrinkwrap.json is beside package-lock.json; npm ci
reads the shrinkwrap, so name it as the lockfile or delete one`. npm ci prefers the shrinkwrap, so reading the other
file would build another tree.

### Why the engine reads it, and not Starlark

The read is one native function of the engine, `npm_lock(path)`, called by `npm_modules`. It returns the entries as
plain values, one struct per entry: its path, kind, name, version, pin, tarball, link, flags, platform lists and dependency
maps (the field table is in `engine/rule/npm.zig`). It is not a general `read_json`. The reasons: the refusals above
are Zig code with Zig tests in one place; a macro gets values already checked; and no BUCK file can grow its own
JSON reading.

## 4. The node_modules tree

### Built as an action

The tree is the output of one action of the `npm_modules` target. Its input is a spec made at analysis from the
lockfile's entries: for each path, the unpacked package it holds (by the output of that package's unpack action),
or the link it is, and the `.bin` links. Its output is a directory laid out exactly at the lockfile's paths, rooted
at the lockfile's directory.

The work is split in three, from cheap and shared to specific:

1. **Download**, one per pin (section 6). Shared by every lockfile, every package and every repository that pins
   the same bytes.
2. **Unpack**, one per tarball, as npm unpacks: strip the first path component, refuse `..` and absolute paths,
   drop symlinks and hard links, a file 0644 with the tarball's execute bits (0644, 0744, 0755, ...), a directory 0755.
   Then check that its package.json names the locked name and version. Its input
   is the downloaded file's SHA-256, so it is shared like the download.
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

Targets in one BUCK package share the tree by depending on `:modules`.

### Platforms

Entries with `os`, `cpu` or `libc` are chosen per target platform, at analysis, with npm's rules: a value matches
a list when it matches none of the list's `!name` entries and, if the list has plain names, one of them; a list that is
`["any"]` matches every value; `libc` is checked on Linux only. The platforms of this repository map to npm's names:

| platform | `os` | `cpu` | `libc` |
|---|---|---|---|
| `linux-x86_64` | `linux` | `x64` | `glibc` |
| `linux-arm64` | `linux` | `arm64` | `glibc` |
| `macos-arm64` | `darwin` | `arm64` | none |

A platform with no row is refused by name: `npm_modules: the target platform <p> has no npm os, cpu and libc`. An
entry the platform excludes is left out when it is `optional`, and refused when it is not: `needs <field> <list>
and is not optional`. The root, the members and the links to them are not checked and always stay, as npm installs
them on every platform. As npm does, the entries reachable only through a left-out entry go too: the engine follows
each entry's dependency maps, resolved the way Node resolves them, and the packages below a package's directory. An
entry reached from a left-out entry stays when the root, a member or a kept entry depends on it, or when nothing
depends on it and the package it is below stays.
The downloads and unpacks of all entries are declared once. A platform builds only the ones it chooses. Two
platforms build two trees over shared unpacks.

### Workspaces

A workspace member is an entry with no `node_modules/` in its path. Its link is a `link: true` entry at
`node_modules/<name>`. The tree holds the link as a relative symlink to the member's directory, as npm writes it.
A member's own `node_modules/...` entries go into the tree at their paths under the member. The members' files are
inputs of the scripts that run in the tree, so the link resolves inside the script's copy. One lockfile, at the
workspace root, makes one tree. A BUCK file of a member uses the root's `:modules`.

### Running a script in the tree

`npm_test` and `npm_build` copy their `srcs` into a scratch directory, place the tree beside package.json (a link to
the tree's `node_modules`), and run the script with the pinned node. The environment is fixed: a scratch `HOME` and
`TMPDIR`, `TZ=UTC`, a `PATH` of node and the tree's `node_modules/.bin`, and an `LD_LIBRARY_PATH` of the toolchain's
`lib`, beside node's `bin`. Nothing is inherited. A command is `node`
or a bin of `node_modules/.bin`, which node runs: the sandbox has no `/usr/bin/env` for a bin's `#!` line.

A script is read without a shell, because an action runs no shell: commands joined by `&&`, quotes, a backslash
and leading `NAME=value` are understood. A pipe, a redirection, `;`, `||`, `$`, a glob, `npm` or `npx` is refused
with the fix: `the script "<text>" cannot be run without a shell: <why> at byte <n>`. `npm run x` inside a script
is refused too: the fix is to name the script `x` in its own target.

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
  `"skip"` is allowed for them: a project that needs such a script runs it as its own `npm_build`.
- An installed entry with `hasInstallScript`, or a root or member script, and no choice fails the load of the
  BUCK file that declares the tree target, as the other refusals of `npm_modules` do. The message lists every such package once: `npm_modules: <n> packages have install scripts and no
  choice in install_scripts: <list>; add "skip" (install without the script, as npm ci --ignore-scripts) or "run"
  for each`.
- `"skip"` installs the package without running its scripts.
- `"run"` runs the package's lifecycle scripts as one action per path of the package, after the tree below it exists. The
  action runs the pinned node with the shell-free reading of section 4. It has no network, only the package's
  directory is writable, and its inputs are the tree it can see and node. Its output replaces the package's
  directory in the tree. A script that needs the network fails there.
- `node-gyp` (a `binding.gyp`, or a script that calls `node-gyp`) is refused even with `"run"`: `<name> builds
  native code with node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have`.
  Those belong to the C rules, not to this design.
- A choice for a package the lockfile does not have, or does not mark, fails: `install_scripts names <name>, which
  has no install script in package-lock.json`. Stale choices do not pile up.

Why:

- Skipping silently would give a tree that differs from `npm ci` without telling anyone. Refusing says so once,
  and the choice is in a reviewed file.
- Running every script by default runs code from every dependency, and most such scripts fetch a binary, which
  the sandbox forbids. The first build would fail on the first such package, far from the cause.
- pnpm made the same choice: from version 10 it runs no dependency's scripts unless the package is listed in
  `onlyBuiltDependencies`. rules_js runs scripts as actions (`lifecycle_hooks`), so their results are cached.
- In the repository's lockfiles the only entry with an install script is `fsevents`, which is darwin only. A
  `macos-arm64` tree of `infra/site` would need `"fsevents": "skip"`.

## 6. The download and its key

A download action has a pin and a URL:

- the pin: the kind (`sha512`, `sha384` or `sha256`), the hash, and the size when the source has one. An npm pin
  has no size, because the lockfile has none.
- the URL: `<registry>/<name>/-/<base>-<version>.tgz`, from the `registry` setting. It is not in the key.

The key is the hash of the kind, the hash and the size (or its absence). The action fetches the URL, hashes the
bytes with the pin's kind and with SHA-256 in the same pass (one hash, when the pin is a SHA-256), and stores
nothing unless the pin's hash matches. A pin with no size stops at `max_download_bytes`: `<name>@<version>: the
registry sent more than <n> bytes (max_download_bytes); nothing was stored`.
Then it writes the file at `cas/l/<sha256>`, the store's address for files, and the action record `ac/<key>`,
which names that SHA-256 and the size it saw. A second build with the same pin finds the record and fetches
nothing.

So:

- the store stays SHA-256 everywhere. Only the key of the download names a SHA-512 or SHA-384;
- no tool computes a SHA-256 before the build, and no list of them exists;
- a registry that serves other bytes for a locked version fails the download: `<name>@<version>: the bytes at
  <url> have sha512 <got>; package-lock.json says <want>. Nothing was stored`;
- a change of `registry` (a mirror) does not fetch again what the store holds.

The default cap is 256 MiB. The largest tarball in the repository's lockfiles is about 36 MiB (`infra/site`), so the
cap is about seven times that. The cap is there to stop a server that never stops sending, not to judge packages. The
object store takes an object's bytes whole, so the `fetch` module holds a download in memory until it is stored: the
cap bounds the bytes fetched, stored and held. A repository that needs a larger package raises it.

The download action, its record and the `fetch` module are built separately (section 10, step 0). Step 4 added the
SHA-384 pin kind, the SRI string read into a pin (`sriPin`), the one-pass hash and the `max_download_bytes` setting to them.

## 7. The checks the engine makes

Two checks, each needed by the engine on its own:

1. **package.json and package-lock.json agree.** package.json is what the user edits. A lockfile that does not
   match it is a tree the user did not ask for, and `npm ci` refuses to install it. The engine checks this at load
   time, so every build checks it. The lockfile's root entry (`packages[""]`) records the four dependency maps that
   npm saw. Each must equal package.json's map of the same name. The same holds for each workspace member's entry
   and its package.json. `bundleDependencies`, which npm also records in the root entry, must be equal too. And
   each direct dependency must have an entry where Node finds it (`node_modules/<name>`). No semver reader is
   needed: a range edited in package.json and not in the lockfile fails here even when the locked version still
   satisfies it, which is stricter than npm ci and asks only for `npm install`. The message names the first
   difference and the fix: `package.json and package-lock.json disagree: package.json has "devDependencies"
   {"jest": "^30.0.0"}, the lockfile has "^29.7.0"; run npm install and commit package-lock.json`.

   npm does not record `overrides` in the lockfile, so they cannot be compared with it. They are checked against
   the entries instead. An override of a name to an exact version (`"overrides": {"semver": "7.6.3"}`) requires
   every entry of that name to have that version: `overrides sets semver to 7.6.3, and node_modules/x/node_modules/
   semver is 7.5.0; run npm install`. An entry's name here is the one it is installed under (the path after its
   last `node_modules/`), as npm matches an override to a dependency by that name. A bundled entry is not held to
   it, since npm takes its files from its parent's tarball, where an override does not reach. Any other shape (a range, a nested override, `$name`, an `npm:` alias) is
   refused by name, since checking it needs a semver reader: `overrides["<key>"] is not an exact version; these
   rules check only exact-version overrides`. No package of the repository has `overrides`.
2. **The bytes are the locked bytes.** The pin check of each download (section 6), on every fetch.

## 8. Registry access

- **One registry.** Every package is downloaded from the `registry` setting (section 1), by name and version, in
  the layout npm uses. The host of each `resolved` URL is ignored. Entries that are not registry packages are
  refused (section 3).
- **Mirrors.** A mirror is the `registry` setting set to the mirror. The pin is the integrity, so a mirror cannot
  change the bytes, and the store keeps what it already holds.
- **What a job can reach.** The farm's network rules stay the only control of where a download job may connect.
  The engine keeps no host allow-list of its own.
- **No private registry and no auth.** The engine reads no `.npmrc` and sends no token. A package that only a
  private registry serves is not supported.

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
- From Buck2: nothing. Its download cannot check a SHA-512, so the engine checks the pin itself.

What it does not take: pnpm's layout. rules_js lays out pnpm's tree, so a project that runs under npm can behave
differently under the build. This design keeps npm's paths, so `npm ci` and the build give the same tree.

## 10. The order of work

Each step is one pull request. Each names the tests that fail before it and pass after it. All tests are Zig
tests in the module they belong to, run on the farm.

**Step 0, built elsewhere.** These steps need the engine to evaluate Starlark, analyse a target, record and run
actions in the sandbox, store action records and run tests; a pinned node toolchain; and the download action keyed
by its pin. Until these exist, the steps below that run in the engine wait for them. The node toolchain is built:
`buildrules//rules/npm:node` (section 1). `engine/test/npm_node_test.zig` builds it in the engine from the real node, and runs an
`npm_test` and an `npm_build` with it; those commands run as processes of the test, since the engine's sandbox is not yet
reached from a build. node links the C library of the machine, which that sandbox does not mount.

1. **`engine/npm_lock`: read package-lock.json.** A new module, before `rule`. It parses lockfileVersion 2 and 3
   and returns the entries, or every refusal of section 3 with its message. It is pure: bytes in, values out.
   Tests that fail first: one fixture per row of the tables of section 3 (version 1 refused; v2 read the same as
   v3; each source kind; an alias; the same version at two paths; two integrities for one version; a
   multi-hash integrity picks the strongest; SHA-1 refused; SHA-256 and SHA-384 read; the registry URL made from
   an alias's real name; `resolved` absent; a tarball URL, a `file:` source and a git source refused; an
   npm-shrinkwrap.json beside the lockfile), and every lockfile of the
   repository (`examples/node`, `infra/site`, `beta/node/web`, `beta/mixed/web`) read with no refusal.
2. **The agreement check.** In the same module: package.json against the root entry and the members' entries.
   Tests: equal maps pass; a changed range, a dependency missing from the lockfile, an extra one, a changed
   `bundleDependencies`, and a member that disagrees each fail with their message; an exact-version override that
   an entry breaks fails; a range override is refused.
3. **The platform choice.** In the same module: the entries a platform chooses. Tests: the three platforms, `!`
   lists, a list with both kinds, `libc` ignored on darwin, a required entry excluded, an excluded optional entry
   with a plain dependency of its own (both go), an unknown platform.
4. **SRI pins in `fetch`, and the `[npm]` settings.** Parse an SRI string into a pin; hash the stream with the
   pin's kind and SHA-256 at once; read `[npm]` in `engine/rules_toml`. Tests: wrong bytes store nothing; SHA-256,
   SHA-384 and SHA-512 vectors; a pin with no size stops at the cap and stores nothing; the defaults when `[npm]`
   is absent; an unknown key of `[npm]` and a `registry` that is not an https URL refused.
5. **`npm_lock()` at load time.** The native function in `rule`, reading through the `Tree`. Tests: the read is in
   the recording; a refusal fails the load with the entry's message; an edit of the lockfile marks the package
   for evaluation again.
6. **`npm_modules`.** The download, unpack and assembly actions. Tests: the tree of a fixture lockfile equals, path
   for path and file for file, a golden listing of the tree `npm ci --ignore-scripts` makes for it (written once and
   checked in as test data); nested paths, an alias, a bundled entry, `.bin` links and their 0755 modes; the
   assembly's key does not change for a `funding` edit and does change for a version bump.
7. **`npm_test` and `npm_build`.** The shell-free script reading and the run. Tests: `pre` and `post` scripts run
   in order; `&&` and quoting; each refused shape with its message; an `npm_build` whose script does not write
   `out` fails; a failing test script fails the test.
8. **Install scripts.** The refusal, `"skip"`, the stale-choice refusal, and the node-gyp refusal. Then `"run"`
   as a sandboxed action. Tests: a fixture package with a `postinstall` that writes a file; the same with a
   script that opens a socket fails; a `binding.gyp` package refused; a member with a `prepare` script and no
   choice refused.
9. **Workspaces.** Links to members, members' nested entries, and the refusal of a link outside the directory.
   Tests: a two-member fixture whose tree equals its golden `npm ci` listing, path for path.
10. **The repository's packages.** `examples/node`, `infra/site`, `beta/node/web` and `beta/mixed/web` get BUCK
    files for these rules, when the engine builds the pull-request check and the beta stage. Tests that fail
    first, built by the engine: `examples/node`'s `:modules`; `infra/site`'s `npm_test` of its `typecheck` and
    `test` scripts; each beta package's `npm_test` of `test` and `npm_build` of `build`, whose `dist` holds
    `hello.txt`, as the beta stage expects.
11. **Delete.** Everything of section 2: `rules/kpin/`; every `pins.lock.bzl` and `pins.toml`; the npm rules of
    `rules/node`; `cli/src/npm_cmd.zig` and `cli/src/autopin*.zig` with their tests and help lines; kpin's lines in
    `ci/BUCK`, `tools/scrub/BUCK`, `ci/no_shell_allow.tsv`, `ci/stages_check.zig`; the beta stage's `npm sync` and
    `npm check` lines; and the docs and comments that name them. This step only deletes, so no test fails first.
    What shows it is complete: the pull-request build, the completeness check
    (`buck2 bxl //ci:completeness.bxl:check`) and the scrub (`//tools/scrub:scrub`) stay green, and a search of the
    tree for `kpin`, `pins.lock.bzl` and `npm sync` finds nothing.

## 11. Open questions

None. The questions of earlier drafts are answered in the sections above: SHA-1 is refused and SHA-256, SHA-384
and SHA-512 are pins (section 3); a download with no size has a configurable cap (section 6); no check compares an
integrity with an earlier lockfile; the dependency maps are compared by equality, with `bundleDependencies` and
`overrides` (section 7); one registry setting replaces an allow-list, with no private registry and no auth
(section 8); package.json has no key of these rules (section 1); shrinkwrapped packages are in the lockfile
(section 3); node headers and a C toolchain for node-gyp belong to the C rules (section 5).
