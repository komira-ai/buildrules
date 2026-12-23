# The build file of the project testdata/RULES.toml describes, staged as its root BUCK, the same text in Buck2 and in the engine: one
# line `RULE <name>` for each rule a build file gets from Buck2's prelude (each member of the `native` of prelude//prelude.bzl whose
# type is `Rule`), sorted. engine/check_load's `:buck2_rules` is what the pinned Buck2 prints for it; upstream_test.zig compares the engine's lines with it.
load("@prelude//prelude.bzl", prelude_native = "native")

[print("RULE " + n) for n in sorted(dir(prelude_native)) if type(getattr(prelude_native, n)) == "Rule"]
