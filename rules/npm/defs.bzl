"""The npm rules of the build engine (docs/design/npm-from-package-lock.md, sections 1 and 4): `npm_modules`, the node_modules tree of one
package-lock.json; `npm_test`, a script of package.json run in that tree as a test; and `npm_build`, a script run in that tree whose
directory `out` is the target's output.

```python
load("@buildrules//rules/npm:defs.bzl", "npm_build", "npm_modules", "npm_test")

npm_modules(
    name = "modules",
    lockfile = "package-lock.json",
    install_scripts = {
        "fsevents": "skip",     # installed as npm ci --ignore-scripts installs it
        "esbuild": "run",       # its scripts run as an action: no network, only its own directory writable
    },
)

npm_test(
    name = "test",
    script = "test",
    modules = ":modules",
    srcs = ["package.json", "jest.config.js"] + glob(["lib/**", "test/**"]),
)

npm_build(
    name = "dist",
    script = "build",
    out = "dist",
    modules = ":modules",
    srcs = ["package.json", "tsconfig.json"] + glob(["lib/**"]),
)
```

`npm_modules`: the engine reads the lockfile when it loads the BUCK file (`npm_lock`, engine/rule/npm.zig), so an edit of it evaluates the
package again. With no `"run"` choice (below), the tree is three kinds of actions, from cheap and shared to specific:

- one `download_file` for each tarball, pinned by the lockfile's `integrity` and fetched from the registry RULES.toml's `[npm]` names
  (the URL is not part of its key);
- one `npm_unpack` for each tarball: unpacked as npm unpacks it, its package.json holding the locked name and version;
- one `npm_tree`: each unpacked package placed at each of its paths, each bundled package checked in the tarball of the package it is
  below, each link to a workspace member made a relative symlink to the member's directory, and each package's bins linked in the
  `.bin` of its `node_modules`, their files made 0755.

The same name and version at several paths is one download and one unpack. The target's output (`DefaultInfo`) is a directory laid out
at the lockfile's paths, rooted at the lockfile's directory: it holds `node_modules`, as `npm ci --ignore-scripts` makes it, without
npm's own record of the tree (`node_modules/.package-lock.json`). The tree's key holds only what changes the tree (each package's path,
its unpacked files and its bins, and each link's path and directory), so an edit of a field the tree does not use, such as `funding`,
rebuilds nothing.

Workspaces (section 4, Workspaces): one lockfile, at the workspace root, makes one tree. A member's own entry (a path with no
`node_modules`) installs nothing; its link (a `link: true` entry at `node_modules/<name>`) is a symlink to its directory, which
resolves where the tree is placed beside the members' files; and the member's own `node_modules/...` entries are in the tree at their
paths below the member. A link outside the directory of the lockfile is refused when the lockfile is read (`npm_lock`).

Platforms (section 4, Platforms): when an entry has `os`, `cpu` or `libc`, the engine chooses each platform's entries when it loads the
BUCK file (`npm_platforms`, engine/rule/npm.zig, over engine/npm_lock's `choose`), and the analysis of the target declares the downloads,
unpacks, bins and install scripts of the entries its target platform installs, and no other. An entry the platform excludes is left
out when it is `optional`, as npm ci leaves it out, and with it what only it reaches; one that is not optional fails the analysis on that
platform, and loads and builds on the others: `npm_modules: package-lock.json: packages["<path>"]: needs <field> <list> and is not
optional`. The target platform is `linux-x86_64`, `linux-arm64` or `macos-arm64` by the config settings of buildrules//platforms
(`is_<os>_<cpu>`, `is_prelude_<os>_<cpu>`, `is_both_<os>_<cpu>`); any other fails the analysis: `npm_modules: the target platform <label>
has no npm os, cpu and libc`. A lockfile with no such entry builds the same tree on every platform, as before.

Not built yet, and refused by name when the lockfile needs it: a member's `bin` (npm links it in `.bin` and makes its file, one of
the member's sources, 0755). The install-script choices below are checked first, so a member's script is named before the member is
refused. They are checked over every entry of the lockfile, whatever the platform: a package left out on one platform still needs its
choice, and its `"run"` runs nothing there.

Install scripts (section 5) run only when `install_scripts` says so. Each package the lockfile marks `hasInstallScript`, by its name,
and the root (`"."`) and each workspace member (by its path) whose package.json has a `preinstall`, `install`, `postinstall` or `prepare`
script, needs a choice: `"skip"` installs it as `npm ci --ignore-scripts` does; `"run"` (an installed package only) runs its
`preinstall`, `install` and `postinstall` with the pinned node (`buildrules//rules/node:node`) as one `npm_scripts` action for each of
its paths, over the tree without any script run, with no network and only the package's directory writable; the tree is then laid out
again with each such directory in place of the package's, and what is below it taken from that directory. Packages whose scripts run
at two paths one below the other are refused. The BUCK file fails to load, every refusal one line of one message, when a
package needs a choice and has none (`npm_modules: <n> packages have install scripts and no choice in install_scripts: ...`), when a
choice names a package that needs none (`npm_modules: install_scripts names <name>, which has no install script in package-lock.json`),
or a choice is neither `"skip"` nor `"run"`, or is `"run"` for the root or a member. A package built with node-gyp (a `binding.gyp`, or
a script that calls `node-gyp`) fails its `npm_scripts` action, as does a script that needs a shell or the network.

`npm_test` and `npm_build`: the engine reads the script `script` of the package's package.json when it loads the BUCK file (`npm_script`,
engine/rule/npm.zig), with its `pre<script>` before it and its `post<script>` after it, as `npm run` runs them. Each is read without a shell:
commands joined by `&&`, quotes, a backslash and leading `NAME=value` words. A script that needs a shell (a pipe, a redirection, `;`, `||`,
`$`, a glob, ...), or that runs `npm` or `npx`, fails the load: `the script "<text>" cannot be run without a shell: <why> at byte <n>`.
`npm run x` inside a script is refused too, with the fix: give the script `x` a target of its own.

Both run the commands with `npm_run` (rules/npm/run.zig), one process that copies package.json and `srcs` into a scratch directory, links
the `modules` tree beside package.json, and runs each command in order with the pinned node, in the directory of package.json, the first
that fails ending the run. A command is `node` or a bin of the tree's `node_modules/.bin`, which is run by node. The environment is fixed:
a scratch `HOME` and `TMPDIR`, `TZ=UTC`, and a `PATH` of node's directory and the tree's `node_modules/.bin`, with the command's own
assignments; nothing is inherited. `npm_test` is a test (`ExternalRunnerTestInfo`): it passes when every command exits 0. `npm_build`
is one action whose output is the directory `out`, relative to package.json, that its commands wrote; one that writes no `out` fails.

These rules run in the engine only: `npm_lock`, `npm_platforms`, `npm_script`, `ctx.actions.npm_unpack`, `ctx.actions.npm_tree` and
`ctx.actions.npm_scripts` are the engine's own. The node of `npm_test` and `npm_build` is the engine's pinned node toolchain (section 10, step 0), which they take as
the `RunInfo` of `buildrules//rules/npm:node`.
No target of that name exists yet: until the toolchain gives it, neither rule builds in a repository.
"""

def _chosen(ctx):
    """The paths the target platform installs, by `ctx.attrs.choices`; None when the lockfile has no entry with `os`, `cpu` or `libc`,
    and every path is installed. Fails the analysis for a platform with no npm names, or with the refusals of the target platform."""
    if not ctx.attrs.choices:
        return None
    platform = ctx.attrs.platform
    if platform == None:
        # The configuration of the label, `cell//pkg:name (<platform>#<hash>)`, names the target platform.
        configuration = str(ctx.label).partition(" (")[2].rstrip(")").partition("#")[0]
        fail("npm_modules: the target platform {} has no npm os, cpu and libc".format(configuration))
    if ctx.attrs.refusals[platform]:
        fail("\n".join(["npm_modules: " + m for m in ctx.attrs.refusals[platform]]))
    return {path: True for path in ctx.attrs.choices[platform]}

def _npm_modules_impl(ctx):
    chosen = _chosen(ctx)
    unpacked = {}
    packages = {}
    for path, name, version, integrity, url in ctx.attrs.packages:
        if chosen != None and path not in chosen:
            continue
        if integrity == "":
            # Bundled: its files come from the tarball of the package it is below.
            packages[path] = None
            continue
        key = name + "@" + version
        if key not in unpacked:
            # npm's own name of the tarball: `<name>-<version>.tgz`, below the scope of a scoped name.
            tarball = ctx.actions.download_file("tarballs/" + name + "-" + version + ".tgz", url, **{integrity.split("-")[0]: integrity})
            unpacked[key] = ctx.actions.npm_unpack("packages/" + key, tarball, name = name, version = version)
        packages[path] = unpacked[key]
    bins = {path: bin for path, bin in ctx.attrs.bins.items() if path in packages}
    runs = [run for run in ctx.attrs.runs if run[0] in packages]
    if not runs:
        return [DefaultInfo(default_output = ctx.actions.npm_tree("tree", packages, bins = bins, links = ctx.attrs.links))]

    # The tree without any script run; each run of a package's scripts sees it, and gives the package's directory as they leave it.
    base = ctx.actions.npm_tree("base", packages, bins = bins, links = ctx.attrs.links)

    # node as the scripts run it: its bin/node, and beside it the libraries it links beyond the C library.
    dist = ctx.attrs.node[DefaultInfo].default_outputs[0]
    libs = ctx.attrs.node_libs[DefaultInfo].default_outputs[0]
    node = ctx.actions.copied_dir("node", {"bin": dist.project("bin"), "lib": libs.project("lib")})
    for path, name, version in runs:
        packages[path] = ctx.actions.npm_scripts("scripts/" + path, base, node, path = path, name = name, version = version)

        # What is below the package is in its directory as the scripts left it: each package there is taken from it, as a bundled one is.
        for below in list(packages):
            if below.startswith(path + "/"):
                packages[below] = None
    return [DefaultInfo(default_output = ctx.actions.npm_tree("tree", packages, bins = bins, links = ctx.attrs.links))]

_npm_modules = rule(
    impl = _npm_modules_impl,
    doc = "The node_modules tree of a lockfile's packages; `npm_modules` gives the attributes.",
    attrs = {
        # Each installed package in the lockfile's order: its path, name, version, `integrity` and URL; a bundled one with no integrity
        # and no URL.
        "packages": attrs.list(attrs.tuple(attrs.string(), attrs.string(), attrs.string(), attrs.string(), attrs.string())),
        # The `bin` of each package that has one, by its path.
        "bins": attrs.dict(attrs.string(), attrs.dict(attrs.string(), attrs.string()), default = {}),
        # The directory of the workspace member each link points to, by the link's path.
        "links": attrs.dict(attrs.string(), attrs.string(), default = {}),
        # Each path whose package's scripts run, with its name and version, in the lockfile's order.
        "runs": attrs.list(attrs.tuple(attrs.string(), attrs.string(), attrs.string()), default = []),
        # The node the scripts run with, a directory holding bin/node, and a directory whose lib/ holds the libraries it links beyond
        # the C library; set when `runs` is not empty.
        "node": attrs.option(attrs.exec_dep(), default = None),
        "node_libs": attrs.option(attrs.exec_dep(), default = None),
        # The platform choice (`npm_platforms`), set when an entry has `os`, `cpu` or `libc`: by npm platform name, the paths it installs
        # and the refusals of its excluded entries that are not optional; and the npm platform name of the target platform, None for a
        # platform that has none.
        "choices": attrs.dict(attrs.string(), attrs.list(attrs.string()), default = {}),
        "refusals": attrs.dict(attrs.string(), attrs.list(attrs.string()), default = {}),
        "platform": attrs.option(attrs.string(), default = None),
    },
)

# The npm platform name (engine/npm_lock's platform table) of each (OS, CPU) pair of buildrules//platforms, and the three config
# settings of a pair there, one per vocabulary a target platform can state it in (platforms/BUCK). rules/core/platform.bzl's `by_os_cpu`
# keys a select the same way; it is not loaded here, as its file reads `[buildrules_re]` keys a repository using these rules need not declare.
_NPM_PLATFORMS = {"linux_aarch64": "linux-arm64", "linux_x86_64": "linux-x86_64", "macos_aarch64": "macos-arm64"}
_VOCABULARIES = ["is_", "is_prelude_", "is_both_"]

def _target_platform():
    """A select of the target platform's npm platform name, None for a platform that states no pair of `_NPM_PLATFORMS`."""
    branches = {"DEFAULT": None}
    for pair, name in _NPM_PLATFORMS.items():
        for v in _VOCABULARIES:
            branches["buildrules//platforms:" + v + pair] = name
    return select(branches)

# The choices of `install_scripts`.
_CHOICES = ("skip", "run")

def _install_scripts(lockfile, entries, install_scripts):
    """The paths, names and versions whose scripts run, of the `entries` of `lockfile`, by `install_scripts`; fails on each refusal of
    the file comment, all of them in one message."""
    refusals = []
    for chosen, choice in install_scripts.items():
        if choice not in _CHOICES:
            refusals.append("npm_modules: install_scripts[\"{}\"] is \"{}\"; a choice is \"skip\" or \"run\"".format(chosen, choice))

    # What needs a choice, once each in the lockfile's order: an installed package by its name, the root and a member by their path.
    marked = {}
    own = {}
    runs = []
    for e in entries:
        if e.kind in ("root", "member"):
            key = "." if e.kind == "root" else e.path
            own[key] = True
            if e.scripts:
                marked[key] = True
        elif e.kind in ("registry", "bundled") and e.has_install_script:
            marked[e.name] = True
            if install_scripts.get(e.name) == "run":
                runs.append((e.path, e.name, e.version))
    missing = [key for key in marked if key not in install_scripts]
    if missing:
        count = "1 package has" if len(missing) == 1 else "{} packages have".format(len(missing))
        refusals.append("npm_modules: {} install scripts and no choice in install_scripts: {}; add \"skip\" (install without the script, as npm ci --ignore-scripts) or \"run\" for each".format(count, ", ".join(missing)))
    for chosen, choice in install_scripts.items():
        if chosen not in marked:
            where = lockfile
            if chosen in own:
                where = "package.json" if chosen == "." else chosen + "/package.json"
            refusals.append("npm_modules: install_scripts names {}, which has no install script in {}".format(chosen, where))
        elif chosen in own and choice == "run":
            refusals.append("npm_modules: install_scripts[\"{}\"] is \"run\"; the scripts of the root or a workspace member are only skipped here (a script it needs runs as a target of its own)".format(chosen))
    for outer in runs:
        for inner in runs:
            if inner[0].startswith(outer[0] + "/"):
                refusals.append("npm_modules: install_scripts runs both {} and {}, and packages[\"{}\"] is below packages[\"{}\"]; the scripts of a package below another whose scripts run are not run yet (skip one)".format(outer[1], inner[1], inner[0], outer[0]))
    if refusals:
        fail("\n".join(refusals))
    return runs

def npm_modules(name, lockfile, install_scripts = {}, visibility = None):
    """The node_modules tree of the package-lock.json `lockfile` (a path in the package), the choice for each package's install scripts
    in `install_scripts` (`"skip"` or `"run"`, by package name; `"."` and a member's path for the root's and a member's); see the file
    comment."""
    entries = native.npm_lock(lockfile)
    runs = _install_scripts(lockfile, entries, install_scripts)
    packages = []
    bins = {}
    links = {}
    for e in entries:
        if e.kind == "root":
            continue
        if e.kind == "member":
            if e.bin:
                fail("npm_modules: {}: packages[\"{}\"] is a workspace member with a bin; linking a member's bins is not built yet".format(lockfile, e.path))
            continue
        if e.kind == "link":
            links[e.path] = e.link
            continue
        if e.kind == "registry":
            packages.append((e.path, e.name, e.version, e.pin, e.url))
        else:
            packages.append((e.path, e.name, e.version, "", ""))
        if e.bin:
            bins[e.path] = e.bin
    choices = {}
    refusals = {}
    if [e for e in entries if e.os or e.cpu or e.libc]:
        for platform, choice in native.npm_platforms(lockfile).items():
            choices[platform] = choice.paths
            refusals[platform] = choice.refused
    _npm_modules(
        name = name,
        packages = packages,
        bins = bins,
        links = links,
        runs = runs,
        node = "buildrules//rules/node:node" if runs else None,
        node_libs = "buildrules//rules/node:native_libs" if runs else None,
        choices = choices,
        refusals = refusals,
        platform = _target_platform() if choices else None,
        visibility = visibility,
    )

def _script_command(ctx, out):
    """The command line of `npm_run` (rules/npm/run.zig) that runs the target's commands, and with `out` fills that directory."""
    args = [
        ctx.attrs._npm_run[RunInfo],
        "--node",
        ctx.attrs._node[RunInfo],
        "--tree",
        ctx.attrs.modules[DefaultInfo].default_outputs[0],
        "--package-json",
        ctx.attrs.package_json,
        "--script",
        ctx.attrs.script,
    ]
    if out:
        args.extend(["--out", ctx.attrs.out, out.as_output()])
    for src in ctx.attrs.srcs:
        args.extend(["--src", src])
    for script, env, argv in ctx.attrs.commands:
        args.extend(["--command", script, str(len(env)), str(len(argv))] + env + argv)
    return cmd_args(args)

def _npm_test_impl(ctx):
    return [DefaultInfo(), ExternalRunnerTestInfo(type = "custom", command = [_script_command(ctx, None)])]

def _npm_build_impl(ctx):
    out = ctx.actions.declare_output(ctx.attrs.out, dir = True)
    ctx.actions.run(_script_command(ctx, out), category = "npm_build", identifier = ctx.attrs.script)
    return [DefaultInfo(default_output = out)]

_SCRIPT_ATTRS = {
    # Each command of the script and of its pre and post scripts, in the order they run: the script it is part of, its `NAME=value`
    # words and its program and arguments (`npm_script`).
    "commands": attrs.list(attrs.tuple(attrs.string(), attrs.list(attrs.string()), attrs.list(attrs.string()))),
    "modules": attrs.dep(),
    "package_json": attrs.source(),
    "script": attrs.string(),
    "srcs": attrs.list(attrs.source()),
    "_node": attrs.exec_dep(default = "buildrules//rules/npm:node", providers = [RunInfo]),
    "_npm_run": attrs.exec_dep(default = "buildrules//rules/npm:npm_run", providers = [RunInfo]),
}

_npm_test = rule(
    impl = _npm_test_impl,
    doc = "A script of package.json run in a node_modules tree as a test; `npm_test` gives the attributes.",
    attrs = _SCRIPT_ATTRS,
)

_npm_build = rule(
    impl = _npm_build_impl,
    doc = "A script of package.json run in a node_modules tree, the directory it writes kept; `npm_build` gives the attributes.",
    attrs = dict(_SCRIPT_ATTRS, out = attrs.string()),
)

def _commands(script):
    """The commands of `script` of the package's package.json, with its pre and post scripts, as `_SCRIPT_ATTRS` holds them."""
    return [
        (c.script, ["{}={}".format(k, v) for k, v in c.env.items()], c.argv)
        for c in native.npm_script("package.json", script)
    ]

def npm_test(name, script, modules, srcs, visibility = None):
    """The script `script` of package.json run in the tree `modules` as a test, with `srcs` (paths in the package); see the file comment."""
    _npm_test(
        name = name,
        script = script,
        commands = _commands(script),
        modules = modules,
        package_json = "package.json",
        srcs = srcs,
        visibility = visibility,
    )

def npm_build(name, script, out, modules, srcs, visibility = None):
    """The script `script` of package.json run in the tree `modules` with `srcs`, the directory `out` it writes (relative to package.json)
    the target's output; see the file comment."""
    parts = out.split("/")
    if out.startswith("/") or [p for p in parts if p in ("", ".", "..")]:
        fail("npm_build: out `{}` is not a directory below package.json".format(out))
    _npm_build(
        name = name,
        script = script,
        commands = _commands(script),
        out = out,
        modules = modules,
        package_json = "package.json",
        srcs = srcs,
        visibility = visibility,
    )
