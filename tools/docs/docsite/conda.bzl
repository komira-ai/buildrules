"""`conda_prefix`: a conda-forge package pinned in rules/pins/pins.bzl unpacked into a directory, the package's prefix. BUCK unpacks
the three the tests of the publish script run bash from (`publish_integration`): bash (bin/bash), and readline and ncurses (lib/), the
libraries it links, which the test names on LD_LIBRARY_PATH. Nothing else of the three is used, and glibc is the farm's.

A `.conda` package is a zip whose payload is the member `pkg-*.tar.zst`. `conda_payload` (rules/coverage) writes that payload as a tar,
and the pinned `unpack` (rules/core/unpack.bzl) unpacks it, refusing a tar that is not the one measured: `payload_sha256` and
`payload_size` are the tar's (the pinned file downloaded, its sha256 compared with the pin, its `pkg-*.tar.zst` member decompressed with
zstd and hashed; docs/pins.md). The links of the three tars are all relative and inside them. tools/docs/docblocks/python.bzl does the
same for the one package it unpacks.
"""

load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")

def _impl(ctx):
    tar = ctx.actions.declare_output(ctx.label.name + ".tar")
    ctx.actions.run(
        cmd_args(ctx.attrs._conda_payload[RunInfo], ctx.attrs.package[DefaultInfo].default_outputs[0], tar.as_output()),
        category = "conda_payload",
    )
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    ctx.actions.run(
        unpack_cmd(ctx.label, ctx.attrs._unpack, tar, out, ctx.attrs.payload_sha256, ctx.attrs.payload_size, ctx.attrs.max_output, 0, "tar"),
        category = "conda_prefix_unpack",
    )
    return [DefaultInfo(default_output = out)]

conda_prefix = rule(
    impl = _impl,
    doc = "The pinned conda-forge package `package` unpacked into a directory, its prefix; the payload tar held to its sha256 and size.",
    attrs = {
        # The pinned `.conda` file (rules/pins/pins.bzl).
        "package": attrs.dep(),
        # The sha256 and the size in bytes of the payload tar, and the most bytes it may unpack to.
        "payload_sha256": attrs.string(),
        "payload_size": attrs.int(),
        "max_output": attrs.int(),
        "_conda_payload": attrs.exec_dep(default = "buildrules//rules/coverage:conda_payload", providers = [RunInfo]),
        "_unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)
