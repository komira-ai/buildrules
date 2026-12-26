# The two rules an execution platform takes (as Buck2's own tests write them): one platform of the project, and the registration of the list.

def _execution_platform_impl(ctx):
    return [
        DefaultInfo(),
        ExecutionPlatformInfo(
            label = ctx.label.raw_target(),
            configuration = ctx.attrs.platform[PlatformInfo].configuration,
            executor_config = CommandExecutorConfig(
                local_enabled = ctx.attrs.local_enabled,
                remote_enabled = ctx.attrs.remote_enabled,
            ),
        ),
    ]

execution_platform = rule(
    impl = _execution_platform_impl,
    attrs = {
        "local_enabled": attrs.bool(default = True),
        "platform": attrs.dep(providers = [PlatformInfo]),
        "remote_enabled": attrs.bool(default = False),
    },
)

def _execution_platforms_impl(ctx):
    return [
        DefaultInfo(),
        ExecutionPlatformRegistrationInfo(platforms = [p[ExecutionPlatformInfo] for p in ctx.attrs.platforms]),
    ]

execution_platforms = rule(
    impl = _execution_platforms_impl,
    attrs = {
        "platforms": attrs.list(attrs.dep(providers = [ExecutionPlatformInfo])),
    },
)
