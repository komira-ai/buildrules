//! `cmd_args` (cmd_args.zig) as an implementation makes and changes it (provider_test `expectShows`, each also run with allocations
//! refused).

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const typing = @import("typing.zig");
const expectShows = pt.expectShows;
const expectShowsRefused = pt.expectShowsRefused;

test "cmd_args: arguments flattened from lists, hidden ones and each option written as Buck2 writes them" {
    try expectShows("", "cmd_args(\"foo\", hidden = [\"bar\"], format = \"x{}y\", quote = \"shell\")", "cmd_args(\"foo\", hidden=[\"bar\"], format=\"x{}y\", quote=\"shell\")");
    try expectShows("", "cmd_args(\"a\", [\"b\", [test_artifact(\"c\")]], ctx.label, ctx.label.raw_target(), ctx.label.path, cmd_args(\"d\"), RunInfo())", "cmd_args(\"a\", \"b\", <source artifact c>, root//pkg:t ({L}), root//pkg:t, root//pkg, cmd_args(\"d\"), RunInfo(args=cmd_args()))");
    try expectShows("", "cmd_args(\"a\", hidden = \"h\", delimiter = \",\", format = \"{}\", prepend = \"p\", quote = \"shell\", ignore_artifacts = True, experimental_salt_hidden = True, absolute_prefix = \"ap\", absolute_suffix = \"as\", parent = 2, relative_to = (test_artifact(\"d\"), 1), replace_regex = [])", "cmd_args(\"a\", hidden=[\"h\"], relative_to=<source artifact d>, relative_to_parent=1, absolute_prefix=\"ap\", absolute_suffix=\"as\", parent=2, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", prepend=\"p\", quote=\"shell\")");
    try expectShows("", "[cmd_args(relative_to = test_artifact(\"d\")), cmd_args(format = \"{}\"), cmd_args(ignore_artifacts = False, parent = 0)]", "[cmd_args(relative_to=<source artifact d>), cmd_args(), cmd_args()]");
    try expectShows("", "[type(cmd_args()), dir(cmd_args()), hasattr(cmd_args(), \"inputs\")]", "[\"cmd_args\", [\"add\", \"copy\", \"relative_to\"], False]");
}

test "cmd_args: what is no command-line argument, an unknown quoting style, a parent out of range and replace_regex are refused" {
    try expectShowsRefused("", "cmd_args(1)", "Type of parameter `args` doesn't match, expected `tuple[" ++ typing.arg_or_list_text ++ ", ...]`, actual `tuple (repr: (1,))`");
    try expectShowsRefused("", "cmd_args([\"a\", None])", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `NoneType (repr: None)`");
    try expectShowsRefused("", "cmd_args(hidden = [1])", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(quote = \"x\")", "Unknown quoting style `x`");
    try expectShowsRefused("", "cmd_args(parent = -1)", "Integer value is too big to fit in u32: -1");
    try expectShowsRefused("", "cmd_args(parent = 1 << 70)", "Integer value is too big to fit in u32: 1180591620717411303424");
    try expectShowsRefused("", "cmd_args(relative_to = (test_artifact(\"d\"), 4294967296))", "Integer value is too big to fit in u32: 4294967296");
    try expectShowsRefused("", "cmd_args(relative_to = \"d\")", "Type of parameter `relative_to` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot | (Artifact | CellRoot | OutputArtifact | ProjectRoot, int)`, actual `string (repr: \"d\")`");
    try expectShowsRefused("", "cmd_args(relative_to = (test_artifact(\"d\"), \"x\"))", "Type of parameter `relative_to` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot | (Artifact | CellRoot | OutputArtifact | ProjectRoot, int)`, actual `tuple (repr: (<source artifact d>, \"x\"))`");
    try expectShowsRefused("", "cmd_args(replace_regex = [(\"a\", \"b\")])", "cmd_args: `replace_regex` is not supported yet: the engine has no regular expressions");
    try expectShowsRefused("", "cmd_args(replace_regex = (\"a\", \"b\"))", "cmd_args: `replace_regex` is not supported yet: the engine has no regular expressions");
    try expectShowsRefused("", "cmd_args(replace_regex = [(1, \"b\")])", "Type of parameter `replace_regex` doesn't match, expected `list[(BuckRegex | str, str)] | (BuckRegex | str, str)`, actual `list (repr: [(1, \"b\")])`");
    try expectShowsRefused("", "cmd_args(replace_regex = 1)", "Type of parameter `replace_regex` doesn't match, expected `list[(BuckRegex | str, str)] | (BuckRegex | str, str)`, actual `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(delimiter = 1)", "Type of parameter `delimiter` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args(nope = 1)", "cmd_args: unexpected keyword argument \"nope\"");
    try expectShowsRefused("", "{cmd_args(): 1}", "Value of type `cmd_args` is not hashable");
}

/// A list that holds itself.
const looped =
    \\def looped():
    \\    l = ["a"]
    \\    l.append(l)
    \\    return cmd_args(l)
    \\
;

test "cmd_args: a list nested past the evaluator's limit is refused" {
    try expectShowsRefused(looped, "looped()", "cmd_args: a list nested more than 1000 deep");
}

test "cmd_args: add appends to the same cmd_args, copy makes another, relative_to sets the origin; each is equal only to itself" {
    try expectShows("", "(lambda c: (c.add(\"b\", [\"c\"]) == c, c, cmd_args() == cmd_args()))(cmd_args(\"a\"))", "(True, cmd_args(\"a\", \"b\", \"c\"), False)");
    try expectShows("", "(lambda c: (lambda k: (c.add(\"b\"), k, k == c))(c.copy()))(cmd_args(\"a\", hidden = \"h\", delimiter = \",\"))", "(cmd_args(\"a\", \"b\", hidden=[\"h\"], delimiter=\",\"), cmd_args(\"a\", hidden=[\"h\"], delimiter=\",\"), False)");
    try expectShows("", "cmd_args(\"a\").copy()", "cmd_args(\"a\")");
    try expectShows("", "[cmd_args(\"a\").relative_to(test_artifact(\"d\"), parent = 1), cmd_args(\"a\", delimiter = \",\").relative_to(test_artifact(\"e\")), cmd_args(relative_to = (test_artifact(\"d\"), 2)).relative_to(test_artifact(\"e\"))]", "[cmd_args(\"a\", relative_to=<source artifact d>, relative_to_parent=1), cmd_args(\"a\", relative_to=<source artifact e>, delimiter=\",\"), cmd_args(relative_to=<source artifact e>)]");
    try expectShowsRefused("", "cmd_args().relative_to()", "relative_to: missing argument for directory");
    try expectShowsRefused("", "cmd_args().relative_to(\"d\")", "Type of parameter `directory` doesn't match, expected `Artifact | CellRoot | OutputArtifact | ProjectRoot`, actual `string (repr: \"d\")`");
    try expectShowsRefused("", "cmd_args().relative_to(test_artifact(\"d\"), parent = \"x\")", "Type of parameter `parent` doesn't match, expected `int`, actual `string (repr: \"x\")`");
    try expectShowsRefused("", "cmd_args().relative_to(test_artifact(\"d\"), parent = -1)", "Integer value is too big to fit in u32: -1");
    try expectShowsRefused("", "cmd_args().add(1)", "Expected `" ++ typing.arg_or_list_text ++ "`, but got `int (repr: 1)`");
    try expectShowsRefused("", "cmd_args().add(x = 1)", "add: unexpected keyword argument \"x\"");
    try expectShowsRefused("", "cmd_args().copy(1)", "copy: got 1 arguments, want at most 0");
}

test "cmd_args: written to JSON as its arguments, hidden arguments and options, each argument as it is written" {
    try expectShows("", "json.encode(cmd_args(\"a\", test_artifact(\"x\")))", "\"{\\\"items\\\":[\\\"\\\\\\\"a\\\\\\\"\\\",\\\"<source artifact x>\\\"],\\\"hidden\\\":[],\\\"options\\\":null}\"");
    try expectShows("", "json.encode(cmd_args(hidden = \"h\", relative_to = test_artifact(\"d\"), quote = \"shell\", delimiter = \",\"))", "\"{\\\"items\\\":[],\\\"hidden\\\":[\\\"\\\\\\\"h\\\\\\\"\\\"],\\\"options\\\":{\\\"relative_to\\\":[\\\"<source artifact d>\\\",0],\\\"absolute_prefix\\\":null,\\\"absolute_suffix\\\":null,\\\"parent\\\":0,\\\"ignore_artifacts\\\":false,\\\"salt_hidden\\\":false,\\\"delimiter\\\":\\\",\\\",\\\"format\\\":null,\\\"prepend\\\":null,\\\"quote\\\":\\\"Shell\\\",\\\"replacements\\\":[]}}\"");
    try expectShows("", "json.encode(cmd_args(prepend = \"p\"))", "\"{\\\"items\\\":[],\\\"hidden\\\":[],\\\"options\\\":{\\\"relative_to\\\":null,\\\"absolute_prefix\\\":null,\\\"absolute_suffix\\\":null,\\\"parent\\\":0,\\\"ignore_artifacts\\\":false,\\\"salt_hidden\\\":false,\\\"delimiter\\\":null,\\\"format\\\":null,\\\"prepend\\\":\\\"p\\\",\\\"quote\\\":null,\\\"replacements\\\":[]}}\"");
}

/// A `cmd_args` in a dependency's provider, frozen: `add` and `relative_to` refuse to change it, `copy` makes one that changes.
const frozen_defs =
    \\OutInfo = provider(fields = ["out"])
    \\def _b(ctx):
    \\    return [DefaultInfo(), OutInfo(out = cmd_args("a"))]
    \\b = rule(impl = _b, attrs = {})
    \\def _t(ctx):
    \\    c = ctx.attrs.d[OutInfo].out
    \\    if ctx.attrs.how == "add":
    \\        c.add("x")
    \\    elif ctx.attrs.how == "relative":
    \\        c.relative_to(test_artifact("d"))
    \\    return [DefaultInfo(), OutInfo(out = c.copy().add("y"))]
    \\t = rule(impl = _t, attrs = {"d": attrs.dep(), "how": attrs.string()})
    \\
;

test "cmd_args: a frozen cmd_args refuses add and relative_to, and its copy is not frozen" {
    const fs = pt.files(frozen_defs,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "add", d = ":b", how = "add")
        \\t(name = "relative", d = ":b", how = "relative")
        \\t(name = "copy", d = ":b", how = "copy")
        \\
    );
    const immutable = "Error unpacking value for parameter `this` of type `cmd_args\n\nCaused by:\n    Immutable";
    try kit.expectRefused(&fs, "//pkg:add", immutable);
    try kit.expectRefused(&fs, "//pkg:relative", immutable);
    try kit.expectOutcome(&fs, "//pkg:copy", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=cmd_args(\"a\", \"y\"))])");
}
