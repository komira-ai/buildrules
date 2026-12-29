"""`npm_node`: the pinned node of the npm rules (rules/npm/defs.bzl; docs/design/npm-from-package-lock.md, section 10, step 0), the target
`buildrules//rules/npm:node` (rules/npm/BUCK).

One directory, laid out as the npm rules run node:

- `bin/node`, the node of a release archive (`dist`: a directory holding `bin/node`, which rules/node's `node_dist` unpacks from the
  archive rules/node/pins.bzl pins by sha256 and size, and refuses unless it prints the pinned version);
- `lib/`, the libraries that node loads beyond the C library (`libs`: a directory holding `lib/`, rules/node's `native_libs`).

Its `RunInfo` is `bin/node`, the directory an input of whatever runs it. `npm_run` (rules/npm/run.zig) runs node with `LD_LIBRARY_PATH`
naming the `lib` beside its `bin`, and an `npm_scripts` action (`npm_modules`' install scripts) is handed the directory itself, so both
find the libraries the same way and neither depends on the machine's.

The engine builds it as any other target; Buck2 builds it too, which is how a farm test runs the real node (engine/test/BUCK).
"""

def _npm_node_impl(ctx):
    dist = ctx.attrs.dist[DefaultInfo].default_outputs[0]
    libs = ctx.attrs.libs[DefaultInfo].default_outputs[0]
    node = ctx.actions.copied_dir("node", {"bin": dist.project("bin"), "lib": libs.project("lib")})
    return [
        DefaultInfo(default_output = node),
        RunInfo(args = cmd_args(node.project("bin/node"), hidden = node)),
    ]

npm_node = rule(
    impl = _npm_node_impl,
    doc = "The node of the npm rules: one directory holding `bin/node` and the `lib/` it loads; its RunInfo is `bin/node`.",
    attrs = {
        # A directory holding bin/node.
        "dist": attrs.dep(),
        # A directory whose lib/ holds the libraries node links beyond the C library.
        "libs": attrs.dep(),
    },
)
