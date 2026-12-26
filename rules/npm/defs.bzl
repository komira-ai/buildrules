"""The npm rules of the build engine (docs/design/npm-from-package-lock.md, sections 1 and 4): `npm_modules`, the node_modules tree of one
package-lock.json; `npm_test`, a script of package.json run in that tree as a test; and `npm_build`, a script run in that tree whose
directory `out` is the target's output.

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
package again. The tree is three kinds of actions, from cheap and shared to specific:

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

Not built yet, and refused by name when the lockfile needs them: a member's `bin` (npm links it in `.bin` and makes its file, one of
the member's sources, 0755) and the choice of a target platform's packages (an entry with `os`, `cpu` or `libc`: section 4,
Platforms). No install script runs (section 5).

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

These rules run in the engine only: `npm_lock`, `npm_script`, `ctx.actions.npm_unpack` and `ctx.actions.npm_tree` are the engine's own.
node is the engine's pinned node toolchain (section 10, step 0), which the rules take as the `RunInfo` of `buildrules//rules/npm:node`.
No target of that name exists yet: until the toolchain gives it, neither rule builds in a repository.
"""

def _npm_modules_impl(ctx):
    unpacked = {}
    packages = {}
    for path, name, version, integrity, url in ctx.attrs.packages:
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
    tree = ctx.actions.npm_tree("tree", packages, bins = ctx.attrs.bins, links = ctx.attrs.links)
    return [DefaultInfo(default_output = tree)]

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
    },
)

def npm_modules(name, lockfile, visibility = None):
    """The node_modules tree of the package-lock.json `lockfile` (a path in the package); see the file comment."""
    packages = []
    bins = {}
    links = {}
    for e in native.npm_lock(lockfile):
        if e.kind == "root":
            continue
        if e.kind == "member":
            if e.bin:
                fail("npm_modules: {}: packages[\"{}\"] is a workspace member with a bin; linking a member's bins is not built yet".format(lockfile, e.path))
            continue
        if e.kind == "link":
            links[e.path] = e.link
            continue
        if e.os or e.cpu or e.libc:
            fail("npm_modules: {}: packages[\"{}\"] has os, cpu or libc; choosing a target platform's packages is not built yet".format(lockfile, e.path))
        if e.kind == "registry":
            packages.append((e.path, e.name, e.version, e.pin, e.url))
        else:
            packages.append((e.path, e.name, e.version, "", ""))
        if e.bin:
            bins[e.path] = e.bin
    _npm_modules(name = name, packages = packages, bins = bins, links = links, visibility = visibility)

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
