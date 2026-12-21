"""`released(name, actual)`: `actual` built as a release builds it, in buildrules' own target platform (`buildrules//platforms:linux_x86_64`),
whatever platform configures the target that names it.

The fixture stands this commit's builds of the release's assets (the command line and the docs tools of every release target, `docblocks` for
linux-x86_64) in for the files a repository downloads with `pinned_file` (README.md). A download carries no configuration of the repository that
fetches it, and the release builds those files in buildrules' own platform. Configured in this cell's platform instead, they would be configured
targets of their own: the command line, the docs tools and every Zig module test they wait for built and run a second time, in a configuration
no release uses. Through `released` they are the configured targets the root cell builds, so a build of both cells builds them once.
"""

# `platform` (the one the target naming `actual` is configured in) is replaced, not edited: the result is the platform buildrules' targets are
# configured in (.buckconfig, target_platform_detector_spec), so `actual` gets the configuration a build of the root cell gives it.
def _root_platform_impl(platform, refs):
    return refs.platform[PlatformInfo]

_ROOT_PLATFORM = transition(impl = _root_platform_impl, refs = {"platform": "buildrules//platforms:linux_x86_64"})

def _released_impl(ctx):
    return [DefaultInfo(default_outputs = ctx.attrs.actual[DefaultInfo].default_outputs)]

released = rule(
    impl = _released_impl,
    attrs = {
        # The target whose default outputs this one hands out, configured in buildrules' own platform.
        "actual": attrs.transition_dep(cfg = _ROOT_PLATFORM),
    },
)
