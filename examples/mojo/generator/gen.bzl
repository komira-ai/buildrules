"""The generator of this example as a build action: `greeting_gen <input> <out>` (greeting_gen.zig) writes the directory that `[generated.greeting]` of mopm.toml names
as its `out`. The input is an input of the action, so an edit of it runs the generator again; the directory is the target's default output, which
`mojo_package(generated = {...})` gives the library's compile."""

def _impl(ctx):
    out = ctx.actions.declare_output("greeting", dir = True)
    ctx.actions.run(cmd_args(ctx.attrs.tool[RunInfo], ctx.attrs.input, out.as_output()), category = "greeting_gen")
    return [DefaultInfo(default_output = out)]

greeting_dir = rule(
    impl = _impl,
    attrs = {
        "input": attrs.source(),
        "tool": attrs.exec_dep(providers = [RunInfo]),
    },
)
