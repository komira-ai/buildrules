//! An `attrs.arg` value in an analysis (macros.zig): each macro resolved from the providers of the target it names, the value a
//! `ResolvedStringWithMacros` that a `cmd_args` takes and renders as one argument, Buck2's refusals, and the cases of Buck2's
//! tests/core/analysis test_resolved_string_with_macros run over its own data.
//!
//! The repository: `pkg/defs.bzl` declares `tool` (its default output `tool.sh` and `RunInfo(args = cmd_args(tool.sh, "--fast"))`),
//! `two` (default outputs `a.o` and `b.o`, other output `h.d`, a sub-target `one` of `a.o` alone), `none` (`DefaultInfo()` alone),
//! `vars` and `vars2` (`TemplatePlaceholderInfo`s), `bad` (a sub-target whose `OutInfo` holds a lambda), `_nest(v, n)` (`v` inside `n`
//! lists) and `r`, whose attributes `a` and `b` (default `""`) are `attrs.arg()`s and `deps` a list of dependencies; the implementation
//! of `r` returns `OutInfo(out = <the test's expression>)`, `a` the value of its `a`. An output is at `out/<target>/<path>`.

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const t = std.testing;

const defs =
    \\OutInfo = provider(fields = ["out"])
    \\def _tool(ctx):
    \\    out = ctx.actions.declare_output("tool.sh")
    \\    ctx.actions.run(outputs = [out.as_output()])
    \\    return [DefaultInfo(default_outputs = [out]), RunInfo(args = cmd_args(out, "--fast"))]
    \\tool = rule(impl = _tool, attrs = {})
    \\def _two(ctx):
    \\    a = ctx.actions.declare_output("a.o")
    \\    b = ctx.actions.declare_output("b.o")
    \\    h = ctx.actions.declare_output("h.d")
    \\    ctx.actions.run(outputs = [a.as_output(), b.as_output(), h.as_output()])
    \\    return [DefaultInfo(default_outputs = [a, b], other_outputs = [h], sub_targets = {"one": [DefaultInfo(default_output = a)]})]
    \\two = rule(impl = _two, attrs = {})
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\none = rule(impl = _none, attrs = {})
    \\def _vars(ctx):
    \\    return [DefaultInfo(), TemplatePlaceholderInfo(
    \\        unkeyed_variables = {"cc": "clang", "cflags": cmd_args("-O2", "-g")},
    \\        keyed_variables = {"flags": "-x", "paths": {"DEFAULT": "d", "inc": "i"}, "only": {"inc": "i"}},
    \\    )]
    \\vars = rule(impl = _vars, attrs = {})
    \\def _vars2(ctx):
    \\    return [DefaultInfo(), TemplatePlaceholderInfo(unkeyed_variables = {"cc": "gcc", "ldflags": "-lm"})]
    \\vars2 = rule(impl = _vars2, attrs = {})
    \\def _bad(ctx):
    \\    return [DefaultInfo(sub_targets = {"s": [DefaultInfo(), OutInfo(out = lambda: 1)]})]
    \\bad = rule(impl = _bad, attrs = {})
    \\def _nest(v, n):
    \\    for i in range(n):
    \\        v = [v]
    \\    return v
    \\def _r(ctx):
    \\    a = ctx.attrs.a
    \\    return [DefaultInfo(), OutInfo(out =
;

const defs_tail =
    \\)]
    \\r = rule(impl = _r, attrs = {"a": attrs.arg(), "b": attrs.arg(default = ""), "deps": attrs.list(attrs.dep(), default = [])})
    \\
;

const targets =
    \\load("//pkg:defs.bzl", "bad", "none", "r", "tool", "two", "vars", "vars2")
    \\tool(name = "tool")
    \\two(name = "two")
    \\none(name = "none")
    \\vars(name = "vars")
    \\vars2(name = "vars2")
    \\bad(name = "bad")
    \\
;

/// The repository with `r(name = "t", <given>)`, its implementation returning `OutInfo(out = <out>)`.
fn files(comptime given: []const u8, comptime out: []const u8) [3][2][]const u8 {
    return .{ .{ "pkg/defs.bzl", defs ++ " " ++ out ++ defs_tail }, .{ "pkg/RULES", targets ++ "r(name = \"t\", " ++ given ++ ")\n" }, .{ "pkg/a.c", "int a;\n" } };
}

/// Expects the analysis of `//pkg:t` to give `OutInfo(out = <want>)`.
fn expectOut(comptime given: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    const fs = files(given, out);
    try kit.expectOutcomeOf(&fs, "//pkg:t", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++ want ++ ")])", true);
}

/// Expects the analysis of `//pkg:t` to fail with `message`.
fn expectFails(comptime given: []const u8, comptime out: []const u8, comptime message: []const u8) !void {
    const fs = files(given, out);
    try kit.expectRefusedOf(&fs, "//pkg:t", message, true);
}

test "macros: location of a target with several outputs gives each default output, in order, joined by a space in one argument" {
    // Buck2 at the commit analysis.zig names joins them (`add_outputs_to_arg`); it does not refuse them.
    try expectOut("a = \"-o $(location :two) -c\"", "[get_args(a), get_args(cmd_args(a, \"z\")), repr(a)]",
        \\[["-o out/two/a.o out/two/b.o -c"], ["-o out/two/a.o out/two/b.o -c", "z"], "\"-o $(location <build artifact a.o bound to root//pkg:two ({L})>) -c\""]
    );
    // The sub-target's outputs alone; a target with none gives nothing, and is written `$(location ...)`.
    try expectOut("a = \"$(location :two[one])\"", "get_args(a)", "[\"out/two/a.o\"]");
    try expectOut("a = \"x$(location :none)y\"", "[get_args(a), repr(a)]", "[[\"xy\"], \"\\\"x$(location ...)y\\\"\"]");
    // What it reads: the default outputs and the other outputs.
    try expectOut("a = \"$(location :two)\"", "render_args(cmd_args(a)).inputs", "[\"out/two/a.o\", \"out/two/b.o\", \"out/two/h.d\"]");
}

test "macros: exe uses RunInfo: its arguments, joined by a space, and the target built for the execution platform" {
    try expectOut("a = \"$(exe :tool) --x\"", "get_args(a)", "[\"out/tool/tool.sh --fast --x\"]");
    try expectOut("a = \"$(exe_target :tool)\"", "get_args(a)", "[\"out/tool/tool.sh --fast\"]");
    try expectFails("a = \"$(exe :none)\"", "None",
        \\Error resolving `$(exe root//pkg:none ({E}))`.
        \\
        \\Caused by:
        \\    Expected a RunInfo provider from target `root//pkg:none ({E})`.
    );
}

test "macros: escaped `$$` stays as written, and a `\\$(` section is a literal without its `\\`" {
    try expectOut("a = \"echo $$HOME $$(pwd) \\\\$(date)\"", "[get_args(a), a == \"echo $$HOME $$(pwd) $(date)\", repr(a)]",
        \\[["echo $$HOME $$(pwd) $(date)"], True, "\"echo $$HOME $$(pwd) $(date)\""]
    );
}

test "macros: a macro inside a format string is one argument, the format applied to it whole" {
    try expectOut("a = \"$(exe :tool)\"", "get_args(cmd_args(a, format = \"--tool={}\"))", "[\"--tool=out/tool/tool.sh --fast\"]");
    try expectOut("a = \"-I$(location :two)\"", "get_args(cmd_args(a, format = \"[{}]\", prepend = \"-p\"))", "[\"-p\", \"[-Iout/two/a.o out/two/b.o]\"]");
    try expectOut("a = \"$(location :two)\"", "get_args(cmd_args(a, cmd_args(a, delimiter = \",\")))", "[\"out/two/a.o out/two/b.o\", \"out/two/a.o out/two/b.o\"]");
}

test "macros: a placeholder without a target is the first dependency's that has it, in the order of the dependencies" {
    try expectOut("a = \"$(cc) $(cflags) $(ldflags)\", deps = [\":vars\", \":vars2\"]", "get_args(a)", "[\"clang -O2 -g -lm\"]");
    try expectOut("a = \"$(cc)\", deps = [\":vars2\", \":vars\"]", "[get_args(a), repr(a)]", "[[\"gcc\"], \"\\\"\\\"gcc\\\"\\\"\"]");
    try expectFails("a = \"$(cxx)\", deps = [\":vars\", \":none\"]", "None",
        \\Error resolving `$(cxx)`.
        \\
        \\Caused by:
        \\    There was no mapping for cxx.
    );
}

/// `//pkg:t` analysed before its dependency `//pkg:vars`: a placeholder without a target finds no providers for it.
fn placeholderAlone(_: void, a: std.mem.Allocator, refused: bool) !void {
    const fs = files("a = \"$(cc)\", deps = [\":vars\"]", "a");
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    if (f.analyseAlone("//pkg:t")) |_| return error.TestUnexpectedResult else |e| switch (e) {
        error.AnalysisFailed => {},
        error.Refused => return error.OutOfMemory,
        else => return e,
    }
    if (refused and !std.mem.startsWith(u8, f.failure.message, "Error resolving")) return error.OutOfMemory;
    try t.expectEqualStrings("Error resolving `$(cc)`.\n\nCaused by:\n    required dependency `root//pkg:vars ({L})` was not found", try f.plain(f.failure.message));
}

test "macros: a placeholder without a target, its dependencies not analysed, is refused naming the first of them" {
    try kit.sweepRuns({}, placeholderAlone);
}

test "macros: a placeholder with a target is the value the target's TemplatePlaceholderInfo gives, a dict's by its arg or DEFAULT" {
    try expectOut("a = \"$(flags :vars) $(paths :vars) $(paths :vars inc)\"", "get_args(a)", "[\"-x d i\"]");
    try expectFails("a = \"$(flags :none)\"", "None",
        \\Error resolving `$(flags root//pkg:none ({L}))`.
        \\
        \\Caused by:
        \\    Macro `flags` it not builtin, target `root//pkg:none ({L})` must provide `TemplatePlaceholderInfo` to resolve it
    );
    try expectFails("a = \"$(nope :vars)\"", "None",
        \\Error resolving `$(nope root//pkg:vars ({L}))`.
        \\
        \\Caused by:
        \\    There was no mapping for nope in the TemplatePlaceholderInfo for root//pkg:vars ({L}).
    );
    try expectFails("a = \"$(flags :vars inc)\"", "None",
        \\Error resolving `$(flags root//pkg:vars ({L}) inc)`.
        \\
        \\Caused by:
        \\    The mapping for flags in the TemplatePlaceholderInfo for root//pkg:vars ({L}) was not a dictionary (required because requested arg `inc`).
    );
    try expectFails("a = \"$(paths :vars lib)\"", "None",
        \\Error resolving `$(paths root//pkg:vars ({L}) lib)`.
        \\
        \\Caused by:
        \\    The mapping for paths in the TemplatePlaceholderInfo for root//pkg:vars ({L}) had no mapping for arg `lib`.
    );
    try expectFails("a = \"$(only :vars)\"", "None",
        \\Error resolving `$(only root//pkg:vars ({L}))`.
        \\
        \\Caused by:
        \\    The mapping for only in the TemplatePlaceholderInfo for root//pkg:vars ({L}) had no mapping for arg `DEFAULT`.
    );
}

test "macros: a source is its artifact, read by the command; a query is refused when the analysis is given no queries" {
    try expectOut("a = \"-c $(source a.c)\"", "[get_args(a), repr(a), render_args(cmd_args(a)).inputs]",
        \\[["-c pkg/a.c"], "\"-c $(source root//pkg/a.c)\"", ["pkg/a.c"]]
    );
    try expectFails("a = \"$(query_targets deps(:two))\"", "None",
        \\Error resolving `$(query_targets deps(root//pkg:two))`.
        \\
        \\Caused by:
        \\    the query of `root//pkg:t ({L})` is not evaluated: the analysis is given no way to evaluate queries
    );
}

test "macros: a macro written to a file is refused where it is rendered, and written with its `@`" {
    try expectOut("a = \"@$(@location :none)\"", "repr(a)", "\"\\\"@@$(location ...)\\\"\"");
    try expectFails("a = \"$(@location :two)\"", "get_args(a)", "Command line args in this position do not support write-to-file macros");
}

test "macros: a value of every kind of part is written whole as its repr, or fails with a writer too short for it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = files("a = \"x $(@location :two)$(location :none)$(source a.c)$(cc)$(cflags)$(paths :vars inc)\", deps = [\":vars\"]", "a");
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &fs);
    defer f.deinit();
    f.acting = true;
    const c = try f.analyse("//pkg:t");
    try kit.expectWritten(c.toValue());
}

test "macros: the value is a ResolvedStringWithMacros, equal to the string of its one literal, with startswith" {
    try expectOut("a = \"-O2\"", "[type(a), a == \"-O2\", \"-O2\" == a, a == \"-O3\", \"-O2\" in [a], a in [\"-O2\"], dir(a), a.startswith(\"-O\"), a.startswith(\"O\")]",
        \\["ResolvedStringWithMacros", True, False, False, True, False, ["startswith"], True, False]
    );
    try expectOut("a = \"-I$(location :two)\"", "[a == \"-I\", a == a, a.startswith(\"-I\"), a.startswith(\"-I$\")]", "[False, True, True, False]");
    try expectOut("a = \"$(location :two)x\"", "[a.startswith(\"\"), a == ctx.attrs.a]", "[False, True]");
    try expectFails("a = \"-O2\"", "a.startswith(1)", "Type of parameter `prefix` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectFails("a = \"-O2\"", "a.startswith()", "startswith: missing argument for prefix");
    try expectOut("a = \"-O2\"", "[a == 1, hasattr(a, \"nope\"), hasattr(a, \"startswith\")]", "[False, False, True]");
}

test "macros: a store keeps the value when what each of its macros resolved to is storable, and not when a location's DefaultInfo holds a lambda" {
    try expectOut("a = \"-c $(location :two)$(@location :none)$(source a.c)$(cc)\", deps = [\":vars\"]", "a",
        \\"-c $(location <build artifact a.o bound to root//pkg:two ({L})>)@$(location ...)$(source root//pkg/a.c)"clang""
    );
    const fs = files("a = \"-I$(location :bad)\"", "a");
    try kit.expectOutcomeOf(&fs, "//pkg:t", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=\"-I$(location ...)\")])", true);
}

/// The storable flag the analysis gives `//pkg:t`, whose `out` holds the value of `a = "-O2"` in a list inside `n` lists.
fn storableNested(a: std.mem.Allocator, comptime n: []const u8) !bool {
    var f: kit.Fixture = undefined;
    try f.init(a, &files("a = \"-O2\"", "_nest([a], " ++ n ++ ")"));
    defer f.deinit();
    return (try f.analyse("//pkg:t")).storable;
}

test "macros: a store does not keep the value when the list of a query's outputs, five levels below it, would be as deep as a store reads, whatever its parts" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // The value is at depth n + 2: inside 992 lists that list would be at 999, read; inside 993 at 1000, refused (engine/store's
    // provider_values_test.zig writes the same two).
    try t.expect(try storableNested(arena.allocator(), "992"));
    try t.expect(!try storableNested(arena.allocator(), "993"));
}

test "macros: two values resolved apart are equal when each part is: the same literal, target, file or placeholder value" {
    const same = "\"-c $(location :two) $(source a.c) $(cc) $(cflags) $(exe :tool)\"";
    try expectOut("a = " ++ same ++ ", b = " ++ same ++ ", deps = [\":vars\"]", "a == ctx.attrs.b", "True");
    try expectOut("a = \"$(cflags)\", b = \"$(cflags)\", deps = [\":vars\"]", "a == ctx.attrs.b", "True");
    // Each pair differs in one way: the text of a literal, the number of parts, a literal against a macro, the `@`, the kind of what a
    // macro resolved to, the target of a location, the file of a source, a string value against a cmd_args and the other way, two strings.
    inline for (.{
        .{ "-c", "-d" },
        .{ "-c", "-c $(cc)" },
        .{ "$(cc)", "-c" },
        .{ "$(@location :two)", "$(location :two)" },
        .{ "$(location :two)", "$(source a.c)" },
        .{ "$(location :two)", "$(location :tool)" },
        .{ "$(source a.c)", "$(source RULES)" },
        .{ "$(cc)", "$(cflags)" },
        .{ "$(cflags)", "$(cc)" },
        .{ "$(cc)", "$(ldflags)" },
    }) |pair| {
        try expectOut("a = \"" ++ pair[0] ++ "\", b = \"" ++ pair[1] ++ "\", deps = [\":vars\", \":vars2\"]", "a == ctx.attrs.b", "False");
    }
}

test "macros: Buck2's test_resolved_string_with_macros: startswith and in over a list of args, a macro among them" {
    // Its data (engine/testdata/buck2/analysis/test_resolved_string_with_macros_data) as Buck2 has it: each implementation fails unless
    // the checks hold, and writes `result.txt`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const dir = try std.fs.path.join(a, &.{ work, "resolved_string_with_macros" });
    const read = struct {
        fn file(al: std.mem.Allocator, d: []const u8, name: []const u8) ![]const u8 {
            return std.fs.cwd().readFileAlloc(al, try std.fs.path.join(al, &.{ d, name }), 1 << 20);
        }
    };
    const fs = [_][2][]const u8{ .{ "defs.bzl", try read.file(a, dir, "defs.bzl") }, .{ "RULES", try read.file(a, dir, "TARGETS.fixture") } };
    try kit.expectOutcomeOf(&fs, "//:test_equality", "storable true: Providers([DefaultInfo(sub_targets={}, default_outputs=[<build artifact result.txt bound to root//:test_equality ({L})>], other_outputs=[])])", true);
    try kit.expectOutcomeOf(&fs, "//:test_startswith", "storable true: Providers([DefaultInfo(sub_targets={}, default_outputs=[<build artifact result.txt bound to root//:test_startswith ({L})>], other_outputs=[])])", true);
}
