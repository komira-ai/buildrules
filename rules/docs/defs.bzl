"""`proto_descriptors`: the one FileDescriptorSet of a repository's protobuf API, written by that repository's dump binary (README.md).

    load("@buildrules//rules/docs:defs.bzl", "proto_descriptors")

    proto_descriptors(name = "descriptors", dump = ":dump_descriptors")

The action is `proto_descriptors_run` (proto_descriptors_run.zig): it runs `<dump> --out descriptors.binpb` with an empty environment in an
empty directory, and the target is that file, the bytes the dump wrote. The directory is the action's output; the target's default output is
the file in it, so a rule that is to read the set (`protodoc pages`, and later the MCP catalog) takes `:descriptors` as it takes any file.
"""

load("@buildrules//rules/core:platform.bzl", "TOOL_EXEC")
load(":checks.bzl", "check_dump")

def _proto_descriptors_impl(ctx):
    outputs = ctx.attrs.dump[DefaultInfo].default_outputs
    check_dump(ctx.label.raw_target(), ctx.attrs.dump.label.raw_target(), len(outputs))
    out = ctx.actions.declare_output("descriptors", dir = True)
    ctx.actions.run(
        # The dump's RunInfo is an input too: the files it runs with (its hidden inputs) reach the worker with it.
        cmd_args(ctx.attrs._run[RunInfo], "--dump", outputs[0], "--dir", out.as_output(), hidden = ctx.attrs.dump[RunInfo]),
        category = "proto_descriptors",
    )
    return [DefaultInfo(default_output = out.project("descriptors.binpb"))]

proto_descriptors_rule = rule(
    impl = _proto_descriptors_impl,
    attrs = {
        # The dump binary: a target whose one default output is the program (a Rust or Zig binary), built for the platform the action runs on.
        "dump": attrs.exec_dep(providers = [RunInfo]),
        "_run": attrs.exec_dep(default = "buildrules//rules/docs:proto_descriptors_run", providers = [RunInfo]),
    },
)

def proto_descriptors(**kwargs):
    """`proto_descriptors_rule`, run on the tool execution platform (rules/core/platform.bzl, `TOOL_EXEC`) unless the call says otherwise."""
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = TOOL_EXEC
    proto_descriptors_rule(**kwargs)
