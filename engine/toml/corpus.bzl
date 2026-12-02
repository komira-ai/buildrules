"""`toml_test_corpus`: the pinned toml-test archive (PINS.tsv) unpacked, for the module's tests to read (corpus_test.zig).

The archive is unpacked by the pinned `unpack` (rules/core/unpack.bzl) with its sha256, its size and a limit on what it may decompress to;
its one top directory is stripped, so the output holds `LICENSE` and `tests/` at its top.
"""

load("@buildrules//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")

# The most bytes the archive may decompress to: the pinned archive holds about 330 KB of files, and 4 MiB leaves room without letting a
# bomb through.
_MAX_OUTPUT = 4 * 1024 * 1024

def _impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)
    ctx.actions.run(
        unpack_cmd(ctx.label, ctx.attrs.unpack, ctx.attrs.archive[DefaultInfo].default_outputs[0], out, ctx.attrs.sha256, ctx.attrs.size_bytes, _MAX_OUTPUT, 1, "tar.gz"),
        category = "toml_test_unpack",
    )
    return [DefaultInfo(default_output = out)]

toml_test_corpus = rule(
    impl = _impl,
    doc = "The toml-test archive `archive` (pinned by `sha256` and `size_bytes`) unpacked into a directory, its top directory stripped.",
    attrs = {
        "archive": attrs.dep(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)
