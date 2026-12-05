"""`cargo_shape`: the shape of a Cargo workspace, what `cargo --unit-graph` reads of it (docs/design/cargo-units.md, section 3.3).

The output, `shape/`, holds the root's Cargo.toml, Cargo.lock, rust-toolchain file and cargo config and each member's Cargo.toml, copied,
and an empty file for each name cargo's target discovery looks at in a member (rules/rust/cargo_shape.zig says which). A code edit leaves
it the same bytes, so what is keyed on it (the unit graphs) does not run again; a new or removed target file, or an edit of a manifest,
the lock, the toolchain file or a cargo config, changes it.

    cargo_shape(
        name = "cargo_shape",
        srcs = ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml"] + glob([".cargo/config", ".cargo/config.toml"]),
        deps = ["//crates/hello:sources"],
    )

The workspace is the root of its cell. `srcs` are files of the workspace root, at their paths there; a file cargo does not read there is
refused by name. `deps` are the members' `:sources` (cargo_package declares one: a glob of the root package cannot cross into a member's
package), each placed at its package's path. The action reads every file it is given, so it runs again after any edit; it is a copy of a few small files.
"""

load("//rules/core:platform.bzl", "LINUX_X86_64")

def _shape_impl(ctx):
    out = ctx.actions.declare_output("shape", dir = True)
    cmd = cmd_args(ctx.attrs._shape[RunInfo], "--out", out.as_output())
    for s in ctx.attrs.srcs:
        cmd.add("--file", s.short_path, s)
    # A filegroup's output is one directory holding the package's files at their paths: it is the member's directory.
    for d in ctx.attrs.deps:
        cmd.add("--member", d.label.package, d[DefaultInfo].default_outputs[0])
    ctx.actions.run(cmd, category = "cargo_shape", identifier = ctx.label.name)
    return [DefaultInfo(default_output = out)]

_cargo_shape = rule(
    impl = _shape_impl,
    doc = "The shape of a Cargo workspace: its manifests, lock, toolchain file and cargo config, and an empty file for each name cargo's target discovery looks at.",
    attrs = {
        # The members' `:sources`.
        "deps": attrs.list(attrs.dep(), default = []),
        # The files of the workspace root cargo reads.
        "srcs": attrs.list(attrs.source()),
        "_shape": attrs.exec_dep(default = "buildrules//rules/rust:cargo_shape", providers = [RunInfo]),
    },
)

def cargo_shape(name, srcs, deps = [], **kwargs):
    _cargo_shape(
        name = name,
        deps = deps,
        exec_compatible_with = LINUX_X86_64,
        srcs = srcs,
        **kwargs
    )
