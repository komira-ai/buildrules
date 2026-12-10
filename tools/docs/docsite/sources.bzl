"""A test of the build graph: the Zig sources one `zig_test` compiles hold the files they must and none they must not.

`zig_sources_test(test = ":x_unit", required = [...], forbidden = [...])` reads the test's `ZigTestInfo.sources` (rules/zig/zig.bzl: the
repository path of every Zig file the compile is given, its root, its imports and the roots and imports of every module it imports, through
any depth) and exists, and is green, only when each `required` path is among them and no `forbidden` one is. It builds nothing: the check
is made when the target is analysed, so it holds the graph as the BUCK files declare it, which is what a compile on the farm is given
(an action has only its declared inputs, so a source `@import`s nothing the graph leaves out).

docsite uses it for `lint_has_no_dependency_on_writer`: llms-lint is written from the rules of llms.txt and not from their writer, and a
lint that compiled the writer could share its bugs. `check_sources` is the check alone, with the `refuse` of rules/rust/refusal.bzl, so
`refuses` and `accepts` hold both of its sides.
"""

load("@buildrules//rules/zig:zig.bzl", "ZigTestInfo")

def check_sources(who, sources, required, forbidden, refuse = fail):
    """Refuses each path of `required` that `sources` does not hold (the test must compile what it is about, or it proves nothing), and
    each path of `forbidden` that it holds."""
    for path in required:
        if path not in sources:
            refuse("{}: the test does not compile {}, the file it is to hold apart; it compiles {}".format(who, path, ", ".join(sources)))
    for path in forbidden:
        if path in sources:
            refuse("{}: the test compiles {}, which it must not depend on".format(who, path))

def _zig_sources_test_impl(ctx):
    check_sources(str(ctx.label.raw_target()), ctx.attrs.test[ZigTestInfo].sources, ctx.attrs.required, ctx.attrs.forbidden)
    marker = ctx.actions.write(ctx.label.name + ".passed", "ok\n")
    return [DefaultInfo(default_output = marker)]

zig_sources_test = rule(
    impl = _zig_sources_test_impl,
    doc = "Green only if the Zig sources `test` compiles hold every path of `required` and none of `forbidden` (repository paths).",
    attrs = {
        "forbidden": attrs.list(attrs.string()),
        "required": attrs.list(attrs.string()),
        "test": attrs.dep(providers = [ZigTestInfo]),
    },
)
