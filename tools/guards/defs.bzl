"""`guard_data`: the lists a CI check reads, as the attribute of a target (docs/design/bxl-replacements.md).

A check that replaces a BXL script reads a graph a query printed (`buck2 uquery ... --output-all-attributes --json`), and a program cannot read
Starlark: the constants the script loaded from a `.bzl` file reach it as the `values` of a `guard_data` target, which the BUCK file makes
from the same constants. Building the target writes them as JSON, so it is an ordinary target of the build.
"""

def _guard_data_impl(ctx):
    return [DefaultInfo(default_output = ctx.actions.write_json(ctx.label.name + ".json", ctx.attrs.values))]

guard_data = rule(
    impl = _guard_data_impl,
    doc = "The lists of a CI check, `values` (name -> list of strings), written as JSON and read by the check from the graph.",
    attrs = {"values": attrs.dict(attrs.string(), attrs.list(attrs.string()))},
)
