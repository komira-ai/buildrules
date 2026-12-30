"""`unpacked_archive`: the pinned archive of Buck2's source (engine/rules_toml/BUCK) unpacked, for the tests to read.

The archive is unpacked by the pinned `unpack` (rules/core/unpack.bzl) with its sha256, its size and a limit on what it may decompress to.
Nothing is stripped: the output holds the one top directory of the archive, `buck2-<commit>`, the name GitHub gives the archive of a commit,
which upstream_test.zig holds to the commit RULES.toml pins.
"""

load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")

# The most bytes the archive may decompress to: the pinned archive decompresses to a tar of 91607040 bytes (81235673 bytes of files), and
# 128 MiB leaves room without letting a bomb through.
_MAX_OUTPUT = 128 * 1024 * 1024

def _impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    ctx.actions.run(
        unpack_cmd(ctx.label, ctx.attrs.unpack, ctx.attrs.archive[DefaultInfo].default_outputs[0], out, ctx.attrs.sha256, ctx.attrs.size_bytes, _MAX_OUTPUT, 0, "tar.gz"),
        category = "buck2_source_unpack",
    )
    return [DefaultInfo(default_output = out)]

unpacked_archive = rule(
    impl = _impl,
    doc = "The archive `archive` (pinned by `sha256` and `size_bytes`) unpacked into a directory, its top directory kept.",
    attrs = {
        "archive": attrs.dep(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)
