"""The command-line binaries of a release in one directory.

`release_binaries` copies the executable built for each release target to `<release target>/buildrules` of one output, so that the release workflow builds all three
with one command (`buck2 build --out DIR "//cli:release_binaries[ungated]"`), `release package-all` finds each at the path its target names, and the second build that
`verify` makes is the same command. It builds nothing: each executable is its own target, behind its own unit tests (zig_exe), and the directory is a copy of
their outputs. `[ungated]` is the same directory made of each executable's own `[ungated]` output, the file its tests gate, so it waits for none of those tests: the release
builds it, after its gate has built `:release_binaries` at the same commit (RELEASING.md, "The tests of the released binaries"); //cli:header_unit
holds the two to the same bytes. The names are the release targets (`linux-x86_64`, `linux-aarch64`, `macos-arm64`), which the release tool and the file-header
test (cli/header_test.zig) hold each file to.

`docs` puts the docs tools of the release (tools/docs/release.bzl) in the same directory, each at `<release target>/<tool>`, where
`release package-docs` reads them. A path whose first part is not a target of `binaries`, or that names `buildrules`, is refused. `browser` puts
the files of the directory the browser modules' target writes (tools/docs/browser, the same for every target) at `browser/<file>`, where
`release package-docs` reads them too.
"""

def _release_binaries_impl(ctx):
    exes = {}
    for target, exe in ctx.attrs.binaries.items():
        exes[target + "/buildrules"] = exe
    for path, exe in ctx.attrs.docs.items():
        parts = path.split("/")
        if len(parts) != 2 or parts[0] not in ctx.attrs.binaries or parts[1] in ("", "buildrules"):
            fail("{}: docs path {} is not `<release target>/<tool>` for a target of `binaries` and a tool other than buildrules".format(ctx.label, repr(path)))
        exes[path] = exe
    browser = {"browser": ctx.attrs.browser[DefaultInfo].default_outputs[0]} if ctx.attrs.browser else {}

    def directory(name, infos):
        return ctx.actions.copied_dir(name, {path: info.default_outputs[0] for path, info in infos.items()} | browser)

    return [DefaultInfo(
        default_output = directory("release_binaries", {path: exe[DefaultInfo] for path, exe in exes.items()}),
        sub_targets = {
            "ungated": [DefaultInfo(default_output = directory("release_binaries_ungated", {path: exe[DefaultInfo].sub_targets["ungated"][DefaultInfo] for path, exe in exes.items()}))],
        },
    )]

release_binaries = rule(
    impl = _release_binaries_impl,
    attrs = {
        # release target -> the zig_exe built for it (a zig_exe has an `[ungated]` output, which `[ungated]` copies)
        "binaries": attrs.dict(attrs.string(), attrs.dep()),
        # `<release target>/<tool>` -> the executable of that docs tool built for that target
        "docs": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        # the target whose output is the directory of the browser modules of the docs tools
        "browser": attrs.option(attrs.dep(), default = None),
    },
)
