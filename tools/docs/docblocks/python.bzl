"""`conda_python`: the CPython pinned in rules/pins/pins.bzl (row `python`) unpacked into a directory, the interpreter the tests of
docblocks' python runner bind (BUCK, `langs_integration`, which runs `<directory>/bin/python3.12`).

A `.conda` package is a zip whose payload is the member `pkg-*.tar.zst`. `conda_payload` (rules/coverage) writes that payload as a tar,
and the pinned `unpack` (rules/core/unpack.bzl) unpacks it, refusing a tar that is not the one measured: the payload of the pinned package
is 116357120 bytes with sha256 1f3db32d48bcfd8e05ca0d5d2a923fde50d8bf78a7b3ea3d427f2d0ff3e55c61 (the pinned file downloaded, its sha256
compared with the pin, its `pkg-*.tar.zst` member decompressed with zstd and hashed; docs/pins.md). The tar's links are all relative and
inside it. The directory is the package's prefix: bin/python3.12, lib/python3.12/ and the rest.
"""

load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")

# The payload's sha256 and length in bytes.
_PAYLOAD_SHA256 = "1f3db32d48bcfd8e05ca0d5d2a923fde50d8bf78a7b3ea3d427f2d0ff3e55c61"
_PAYLOAD_SIZE = 116357120

# The most bytes the tar may hold: it holds 116357120, and 144 MiB leaves room without letting a bomb through.
_MAX_OUTPUT = 144 * 1024 * 1024

def _impl(ctx):
    tar = ctx.actions.declare_output(ctx.label.name + ".tar")
    ctx.actions.run(
        cmd_args(ctx.attrs._conda_payload[RunInfo], ctx.attrs.package[DefaultInfo].default_outputs[0], tar.as_output()),
        category = "conda_payload",
    )
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    ctx.actions.run(
        unpack_cmd(ctx.label, ctx.attrs._unpack, tar, out, _PAYLOAD_SHA256, _PAYLOAD_SIZE, _MAX_OUTPUT, 0, "tar"),
        category = "conda_python_unpack",
    )
    return [DefaultInfo(default_output = out)]

conda_python = rule(
    impl = _impl,
    doc = "The pinned conda-forge CPython package `package` unpacked into a directory: its prefix, bin/python3.12 and lib/python3.12/.",
    attrs = {
        # The pinned `.conda` file (rules/pins/pins.bzl, row `python`).
        "package": attrs.dep(),
        "_conda_payload": attrs.exec_dep(default = "buildrules//rules/coverage:conda_payload", providers = [RunInfo]),
        "_unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)
