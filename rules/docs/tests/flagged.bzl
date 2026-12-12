"""program_with_flags: a program and flags it is always started with, as one program (RunInfo). The tests of docs_site's `:<name>_repro`
(rules/docs/tests/fixture_faulty/BUCK) give `docs_repro` the variant of docsite with `--fault FAULT` this way, so the flag is the fixture's
and no rule or shipped tool has it."""

def _program_with_flags_impl(ctx):
    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.attrs.program[RunInfo], ctx.attrs.flags))]

program_with_flags = rule(
    impl = _program_with_flags_impl,
    attrs = {
        # The flags, before the arguments the program is started with.
        "flags": attrs.list(attrs.string()),
        "program": attrs.dep(providers = [RunInfo]),
    },
)
