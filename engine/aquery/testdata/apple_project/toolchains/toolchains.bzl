# The fake tools of the Apple project: a tool is the command line of one word that names it, a program no fixture action runs. The
# prelude's apple_tools target (prelude//apple/tools:apple-tools) leaves its ad hoc code signing tool unset in the open-source build, so
# that it fails its analysis: `fake_apple_tools` gives its provider over fake tools.
load("@prelude//apple:apple_toolchain_types.bzl", "AppleToolsInfo")
load("@prelude//js:worker_tool.bzl", "WorkerToolInfo")

def _fake_tool_impl(ctx):
    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.attrs.tool))]

fake_tool = rule(
    impl = _fake_tool_impl,
    attrs = {
        "tool": attrs.string(),
    },
)

def _fake(name):
    return RunInfo(args = cmd_args("fake-" + name))

# The Apple tools of the prelude's Apple rules (`_apple_tools`), each a fake tool.
_APPLE_TOOLS = [
    "adhoc_codesign_tool",
    "assemble_bundle",
    "codesign_manifest_tree_postprocessor",
    "dedupe_swift_module_map",
    "dry_codesign_tool",
    "framework_sanitizer",
    "info_plist_processor",
    "ipa_package_maker",
    "make_modulemap",
    "make_vfsoverlay",
    "provisioning_manifest",
    "resolve_signing_context",
    "selective_debugging_dsym_allowlist_tool",
    "selective_debugging_scrubber",
    "signing_context_tree_postprocessor",
    "signing_info",
    "spm_packager",
    "split_arch_combine_dsym_bundles_tool",
    "static_archive_linker",
    "xcframework_maker",
]

def _fake_apple_tools_impl(_ctx):
    return [DefaultInfo(), AppleToolsInfo(**{n: _fake(n.replace("_", "-")) for n in _APPLE_TOOLS})]

fake_apple_tools = rule(
    impl = _fake_apple_tools_impl,
    attrs = {},
)

# A toolchain with no files: the prelude reads an Xcode toolchain (`_apple_xctoolchain`) only when its DefaultInfo has an output.
def _fake_empty_toolchain_impl(_ctx):
    return [DefaultInfo()]

fake_empty_toolchain = rule(
    impl = _fake_empty_toolchain_impl,
    attrs = {},
    is_toolchain_rule = True,
)

# A target with no files: the provisioning profiles of the fbsource cell.
def _fake_empty_impl(_ctx):
    return [DefaultInfo()]

fake_empty = rule(
    impl = _fake_empty_impl,
    attrs = {},
)

# The worker of the prelude's JS rules: a fake tool as their worker reads it. The prelude's own worker_tool puts its runner, an output of
# the prelude, in the command, and Buck2 refuses that input in js_library's actions, which expect content-based paths only.
def _fake_worker_tool_impl(_ctx):
    return [DefaultInfo(), RunInfo(args = cmd_args("fake-worker")), WorkerToolInfo(command = cmd_args("fake-worker", "--worker-flag"))]

fake_worker_tool = rule(
    impl = _fake_worker_tool_impl,
    attrs = {},
)

# A simulator of apple_test (`_ipad_simulator` and the like): the local resource is a fake command that sets up nothing.
def _fake_simulator_impl(_ctx):
    return [DefaultInfo(), LocalResourceInfo(setup = cmd_args("fake-simulator"), resource_env_vars = {"SIMULATOR": "id"})]

fake_simulator = rule(
    impl = _fake_simulator_impl,
    attrs = {},
)
