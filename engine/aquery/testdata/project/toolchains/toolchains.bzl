# The fake tools of the toolchains cell: a tool is the command line of one word that names it, a program no fixture action runs.
load("@prelude//zip_file:zip_file_toolchain.bzl", "ZipFileToolchainInfo")

def _fake_tool_impl(ctx):
    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.attrs.tool))]

fake_tool = rule(
    impl = _fake_tool_impl,
    attrs = {
        "tool": attrs.string(),
    },
)

def _fake_zip_file_toolchain_impl(ctx):
    return [DefaultInfo(), ZipFileToolchainInfo(create_zip = ctx.attrs.create_zip[RunInfo])]

fake_zip_file_toolchain = rule(
    impl = _fake_zip_file_toolchain_impl,
    attrs = {
        "create_zip": attrs.dep(providers = [RunInfo]),
    },
    is_toolchain_rule = True,
)
