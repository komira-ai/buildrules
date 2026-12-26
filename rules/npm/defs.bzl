"""`npm_modules`: the node_modules tree of one package-lock.json, built by the build engine (docs/design/npm-from-package-lock.md,
sections 1 and 4).

```python
load("@buildrules//rules/npm:defs.bzl", "npm_modules")

npm_modules(
    name = "modules",
    lockfile = "package-lock.json",
)
```

The engine reads the lockfile when it loads the BUCK file (`npm_lock`, engine/rule/npm.zig), so an edit of it evaluates the package again.
The tree is three kinds of actions, from cheap and shared to specific:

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

These rules run in the engine only: `npm_lock`, `ctx.actions.npm_unpack` and `ctx.actions.npm_tree` are the engine's own.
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
