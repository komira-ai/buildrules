//! The queries of an analysis (context.zig, `Queries`; macros.zig): an `attrs.query()` value a list of `Dependency` in the order of the
//! query's result, and each query macro's expansion as Buck2 writes it (app/buck2_build_api/src/interpreter/rule_defs/
//! resolve_query_macro.rs at the commit analysis.zig names), over a table of queries (`kit_test.zig`, `Fixture.FakeQuery`) that gives
//! each query text its result, or a refusal, and records the texts it evaluated.
//!
//! The repository: `pkg/defs.bzl` declares `one` (one default output `o.txt`), `two` (default outputs `a.o` and `b.o`, other output
//! `h.d`), `none` (`DefaultInfo()` alone) and `r`, whose attributes `a` and `b` are `attrs.arg()`s (default `""`) and `q` an
//! `attrs.option(attrs.query())`; the implementation of `r` returns `OutInfo(out = <the test's expression>)`. `//pkg:t` is an `r`
//! whose query names `:two`, `:one` and `:none`, so each is one of its dependencies and analysed first; `//pkg:extra` is a `none` that
//! is no dependency of it. An output is at `out/<target>/<path>`.

const std = @import("std");
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const t = std.testing;

const Fake = kit.Fixture.FakeQuery;

const defs_head =
    \\OutInfo = provider(fields = ["out"])
    \\def _one(ctx):
    \\    o = ctx.actions.declare_output("o.txt")
    \\    ctx.actions.run(outputs = [o.as_output()])
    \\    return [DefaultInfo(default_outputs = [o])]
    \\one = rule(impl = _one, attrs = {})
    \\def _two(ctx):
    \\    a = ctx.actions.declare_output("a.o")
    \\    b = ctx.actions.declare_output("b.o")
    \\    h = ctx.actions.declare_output("h.d")
    \\    ctx.actions.run(outputs = [a.as_output(), b.as_output(), h.as_output()])
    \\    return [DefaultInfo(default_outputs = [a, b], other_outputs = [h])]
    \\two = rule(impl = _two, attrs = {})
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\none = rule(impl = _none, attrs = {})
    \\def _r(ctx):
    \\    a = ctx.attrs.a
    \\    b = ctx.attrs.b
    \\    q = ctx.attrs.q
    \\    return [DefaultInfo(), OutInfo(out =
;

const defs_tail =
    \\)]
    \\r = rule(impl = _r, attrs = {"a": attrs.arg(default = ""), "b": attrs.arg(default = ""), "q": attrs.option(attrs.query(), default = None)})
    \\
;

const build_head =
    \\load("//pkg:defs.bzl", "none", "one", "r", "two")
    \\one(name = "one")
    \\two(name = "two")
    \\none(name = "none")
    \\none(name = "extra")
    \\
;

/// The repository with `r(name = "t", <given>)`, its implementation returning `OutInfo(out = <out>)`.
fn files(comptime given: []const u8, comptime out: []const u8) [2][2][]const u8 {
    return pt.files(defs_head ++ " " ++ out ++ defs_tail, build_head ++ "r(name = \"t\", " ++ given ++ ")\n");
}

/// The query of `//pkg:t`, its reprint (the text the evaluator is asked: reprint.zig in engine/attrs), and its result in an order that is
/// neither that of the literals nor of the labels.
const text = ":two + :one + :none";
const reprinted = "(( root//pkg:two + root//pkg:one) + root//pkg:none)";
const result: Fake = .{ .text = reprinted, .results = &.{ "//pkg:one", "//pkg:two", "//pkg:none" } };

fn expectOut(comptime given: []const u8, comptime out: []const u8, comptime want: []const u8, queries: ?[]const Fake) !void {
    const fs = files(given, out);
    try kit.expectOutcomeWith(&fs, "//pkg:t", "storable true: Providers([" ++ pt.default_info ++ ", OutInfo(out=" ++ want ++ ")])", true, queries);
}

fn expectFails(comptime given: []const u8, comptime out: []const u8, comptime message: []const u8, queries: ?[]const Fake) !void {
    const fs = files(given, out);
    try kit.expectRefusedWith(&fs, "//pkg:t", message, true, queries);
}

test "query: an attrs.query value is a list of Dependency, one per target of the result, in the order of the result, each with its providers" {
    try expectOut("q = \"" ++ text ++ "\"", "[type(q), [type(x) for x in q], [x.label.name for x in q], [len(x[DefaultInfo].default_outputs) for x in q], repr(q)]",
        \\["list", ["Dependency", "Dependency", "Dependency"], ["one", "two", "none"], [1, 2, 0], "[<dependency root//pkg:one ({L})>, <dependency root//pkg:two ({L})>, <dependency root//pkg:none ({L})>]"]
    , &.{result});
    // An empty result is an empty list.
    try expectOut("q = \"" ++ text ++ "\"", "q", "[]", &.{.{ .text = reprinted }});
}

test "query: an option(attrs.query()) left unset is None, and needs no queries" {
    try expectOut("", "q", "None", null);
    try expectOut("", "q", "None", &.{});
}

test "query: query_targets is the unconfigured label of each target of the result, joined by a space, and reads no input" {
    try expectOut("a = \"-D$(query_targets '" ++ text ++ "')\"", "[get_args(a), repr(a), render_args(cmd_args(a)).inputs]",
        \\[["-Droot//pkg:one root//pkg:two root//pkg:none"], "\"-D$(query_targets ...)\"", []]
    , &.{result});
    try expectOut("a = \"x$(query_targets '" ++ text ++ "')y\"", "get_args(a)", "[\"xy\"]", &.{.{ .text = reprinted }});
}

test "query: query_outputs is each default output of each target of the result, joined by a space, and reads them as inputs" {
    // `two` has two outputs and `none` has none; `two`'s other output is not read.
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\"", "[get_args(a), repr(a), render_args(cmd_args(a)).inputs]",
        \\[["out/one/o.txt out/two/a.o out/two/b.o"], "\"$(query_outputs ...)\"", ["out/one/o.txt", "out/two/a.o", "out/two/b.o"]]
    , &.{result});
    try expectOut("a = \"x$(query_outputs '" ++ text ++ "')y\"", "get_args(a)", "[\"xy\"]", &.{.{ .text = reprinted, .results = &.{"//pkg:none"} }});
    // The separator Buck2 ignores for `query_outputs` stays ignored.
    try expectOut("a = \"$(query_outputs ',' '" ++ text ++ "')\"", "get_args(a)", "[\"out/one/o.txt out/two/a.o out/two/b.o\"]", &.{result});
}

test "query: query_targets_and_outputs is each target before each of its outputs, a target with several outputs repeated, one with none left out" {
    try expectOut("a = \"$(query_targets_and_outputs '" ++ text ++ "')\"", "[get_args(a), repr(a), render_args(cmd_args(a)).inputs]",
        \\[["root//pkg:one out/one/o.txt root//pkg:two out/two/a.o root//pkg:two out/two/b.o"], "\"$(query_targets_and_outputs ...)\"", ["out/one/o.txt", "out/two/a.o", "out/two/b.o"]]
    , &.{result});
    // With a separator: it is between every item, the outputs' too, and never leading or trailing.
    try expectOut("a = \"[$(query_targets_and_outputs '::' '" ++ text ++ "')]\"", "get_args(a)",
        \\["[root//pkg:one::out/one/o.txt::root//pkg:two::out/two/a.o::root//pkg:two::out/two/b.o]"]
    , &.{result});
    try expectOut("a = \"[$(query_targets_and_outputs '::' '" ++ text ++ "')]\"", "get_args(a)", "[\"[]\"]", &.{.{ .text = reprinted, .results = &.{"//pkg:none"} }});
}

test "query: a query macro is rendered inside a format string as one argument; two macros of one result are equal, of another expansion or separator not" {
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\"", "get_args(cmd_args(a, format = \"[{}]\"))", "[\"[out/one/o.txt out/two/a.o out/two/b.o]\"]", &.{result});
    try expectOut("a = \"$(query_targets '" ++ text ++ "')\", b = \"$(query_targets '" ++ text ++ "')\"", "a == b", "True", &.{result});
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\", b = \"$(query_outputs '" ++ text ++ "')\"", "a == b", "True", &.{result});
    try expectOut("a = \"$(query_targets_and_outputs ',' '" ++ text ++ "')\", b = \"$(query_targets_and_outputs ',' '" ++ text ++ "')\"", "a == b", "True", &.{result});
    try expectOut("a = \"$(query_targets '" ++ text ++ "')\", b = \"$(query_outputs '" ++ text ++ "')\"", "a == b", "False", &.{result});
    try expectOut("a = \"$(query_targets_and_outputs ',' '" ++ text ++ "')\", b = \"$(query_targets_and_outputs ';' '" ++ text ++ "')\"", "a == b", "False", &.{result});
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\", b = \"$(query_outputs ':one')\"", "a == b", "False", &.{ result, .{ .text = "root//pkg:one", .results = &.{"//pkg:one"} } });
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\", b = \"$(query_outputs ':two')\"", "a == b", "False", &.{ result, .{ .text = "root//pkg:two", .results = &.{"//pkg:two"} } });
    try expectOut("a = \"$(query_outputs ':one')\", b = \"$(query_outputs ':two')\"", "a == b", "False", &.{ .{ .text = "root//pkg:one", .results = &.{"//pkg:one"} }, .{ .text = "root//pkg:two", .results = &.{"//pkg:two"} } });
    try expectOut("a = \"$(query_outputs ':one')\", b = \"$(query_outputs ':one')\"", "a == b", "True", &.{.{ .text = "root//pkg:one", .results = &.{"//pkg:one"} }});
}

test "query: each expansion is written whole, and a writer that fills up fails at any length; the value is frozen with its outputs, and not storable" {
    try expectOut("a = \"$(query_targets '" ++ text ++ "')\"", "check_written(a)", "\"\\\"$(query_targets ...)\\\"\"", &.{result});
    try expectOut("a = \"$(query_outputs '" ++ text ++ "')\"", "check_written(a)", "\"\\\"$(query_outputs ...)\\\"\"", &.{result});
    try expectOut("a = \"$(query_targets_and_outputs '" ++ text ++ "')\"", "check_written(a)", "\"\\\"$(query_targets_and_outputs ...)\\\"\"", &.{result});
    const fs = files("a = \"$(query_targets_and_outputs ',' '" ++ text ++ "')\"", "a");
    try kit.expectOutcomeWith(&fs, "//pkg:t", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=\"$(query_targets_and_outputs ...)\")])", true, &.{result});
}

test "query: a macro written to a file is refused where it is rendered, and written with its `@`" {
    try expectOut("a = \"$(@query_targets '" ++ text ++ "')\"", "repr(a)", "\"\\\"@$(query_targets ...)\\\"\"", &.{result});
    try expectFails("a = \"$(@query_targets '" ++ text ++ "')\"", "get_args(a)", "Command line args in this position do not support write-to-file macros", &.{result});
}

test "query: the refusal of the evaluator fails the analysis with its message, an attribute's as it is and a macro's under the macro's context" {
    try expectFails("q = \"" ++ text ++ "\"", "q", "function `owner` is not implemented yet", &.{.{ .text = reprinted, .refusal = "function `owner` is not implemented yet" }});
    try expectFails("a = \"$(query_outputs '" ++ text ++ "')\"", "None",
        \\Error resolving `$(query_outputs (( root//pkg:two + root//pkg:one) + root//pkg:none))`.
        \\
        \\Caused by:
        \\    function `owner` is not implemented yet
    , &.{.{ .text = reprinted, .refusal = "function `owner` is not implemented yet" }});
    // A query the table does not know is refused by it.
    try expectFails("q = \"" ++ text ++ "\"", "q", "the fake evaluator knows no such query", &.{.{ .text = "root//pkg:one" }});
}

test "query: with no queries given, an attribute is refused naming the attribute and the target, a macro naming the target" {
    try expectFails("q = \"" ++ text ++ "\"", "q", "attribute `q` of `root//pkg:t ({L})` holds a query, and the analysis is given no way to evaluate queries", null);
    try expectFails("a = \"$(query_targets '" ++ text ++ "')\"", "None",
        \\Error resolving `$(query_targets (( root//pkg:two + root//pkg:one) + root//pkg:none))`.
        \\
        \\Caused by:
        \\    the query of `root//pkg:t ({L})` is not evaluated: the analysis is given no way to evaluate queries
    , null);
}

test "query: a target of the result whose providers the analysis is not given is refused naming the query, the target and the result" {
    const wide: Fake = .{ .text = reprinted, .results = &.{ "//pkg:one", "//pkg:extra" } };
    const message = "the query `(( root//pkg:two + root//pkg:one) + root//pkg:none)` of `root//pkg:t ({L})` gives `root//pkg:extra ({L})`, whose providers the analysis is not given";
    try expectFails("q = \"" ++ text ++ "\"", "q", message, &.{wide});
    try expectFails("a = \"$(query_targets '" ++ text ++ "')\"", "None",
        "Error resolving `$(query_targets (( root//pkg:two + root//pkg:one) + root//pkg:none))`.\n\nCaused by:\n    " ++ message, &.{wide});
}

test "query: the interface is asked once for each query an analysis resolves, with the query's text, and for none that is unset" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = comptime files("q = \"" ++ text ++ "\", a = \"$(query_targets ':one')$(query_outputs ':two')\"", "None");
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    f.acting = true;
    f.queries = &.{ result, .{ .text = "root//pkg:one", .results = &.{"//pkg:one"} }, .{ .text = "root//pkg:two", .results = &.{"//pkg:two"} } };
    _ = try f.analyse("//pkg:t");
    try t.expectEqual(@as(usize, 3), f.evaluated.items.len);
    // The attributes are in the order of the rule's: `a`, whose macros are resolved in order, then `q`.
    try t.expectEqualStrings("root//pkg:one", f.evaluated.items[0]);
    try t.expectEqualStrings("root//pkg:two", f.evaluated.items[1]);
    try t.expectEqualStrings(reprinted, f.evaluated.items[2]);
}
