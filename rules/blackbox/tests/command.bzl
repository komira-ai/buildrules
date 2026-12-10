"""`test_command_check`: what a `blackbox_test` target gives Buck2, read back from its providers when the check is analysed. The command of its
`ExternalRunnerTestInfo` (its inputs: what reaches the job), the property set of its executor (what the farm books it by) and the outputs of its
`DefaultInfo` (what `buck2 build` of it runs). Each is held to the texts it must hold and must not; the check fails analysis, naming the target and
the text, when one is not as it must be, and otherwise writes `<name>.passed`."""

def _impl(ctx):
    test = ctx.attrs.test
    info = test[ExternalRunnerTestInfo]
    seen = {
        "command": " ".join([str(c) for c in info.command]),
        # The executor as Buck2 prints it: its kind and the property set it is sent with (None: the platform's own, in local mode).
        "executor": str(info.default_executor),
        "outputs": " ".join([o.short_path for o in test[DefaultInfo].default_outputs]),
    }
    problems = []
    for where, has, lacks in [
        ("command", ctx.attrs.command_has, ctx.attrs.command_lacks),
        ("executor", ctx.attrs.executor_has, ctx.attrs.executor_lacks),
        ("outputs", ctx.attrs.outputs_have, ctx.attrs.outputs_lack),
    ]:
        problems += ["its {} does not hold {}".format(where, repr(text)) for text in has if text not in seen[where]]
        problems += ["its {} holds {}".format(where, repr(text)) for text in lacks if text in seen[where]]
    if problems:
        fail("{}: {}:\n  {}\n{}".format(
            ctx.label.raw_target(),
            test.label.raw_target(),
            "\n  ".join(problems),
            "\n".join(["{}: {}".format(k, v) for k, v in sorted(seen.items())]),
        ))
    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".passed", "ok\n"))]

test_command_check = rule(
    impl = _impl,
    attrs = {
        "command_has": attrs.list(attrs.string(), default = []),
        "command_lacks": attrs.list(attrs.string(), default = []),
        "executor_has": attrs.list(attrs.string(), default = []),
        "executor_lacks": attrs.list(attrs.string(), default = []),
        "outputs_have": attrs.list(attrs.string(), default = []),
        "outputs_lack": attrs.list(attrs.string(), default = []),
        "test": attrs.dep(providers = [ExternalRunnerTestInfo]),
    },
)
