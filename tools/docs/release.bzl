"""The docs tools a release ships (RELEASING.md, "The docs tools").

`DOCS_TOOLS` names each program under tools/docs/ that a release ships, and `docs_release_binaries` maps each one, for every release target, to the
executable its package builds for that target (`//tools/docs/<tool>:<tool>_<target>`, the target's `-` written `_`). //cli:release_binaries copies
them to `<target>/<tool>` beside `<target>/buildrules`, where `release package-docs` reads them. The release tool holds its own list of the set
(tools/release/docs.zig); //tools/docs:release_set_lists_every_docs_tool is red when the two lists, the table of tools/docs/README.md and the
directory the build makes do not name the same tools.
"""

DOCS_TOOLS = [
    "cli_reference",
    "docblocks",
    "protodoc",
]

# The release targets, as cli/BUCK's `_CROSS` and tools/release/binhdr.zig name them.
_TARGETS = ["linux-x86_64", "linux-aarch64", "macos-arm64"]

def docs_release_binaries():
    """`{"<target>/<tool>": "<label of the executable>"}` for every docs tool and release target."""
    return {
        target + "/" + tool: "//tools/docs/{}:{}_{}".format(tool, tool, target.replace("-", "_"))
        for tool in DOCS_TOOLS
        for target in _TARGETS
    }
