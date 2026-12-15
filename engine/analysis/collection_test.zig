//! The collection a rule's implementation returns and a dependency as an implementation sees it (collection.zig): Buck2's refusals of
//! what an implementation returns, `dep[...]`, `in` and `.get`, and a collection as a value.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const eval = @import("starlark_eval");
const t = std.testing;

const default_info = pt.default_info;

/// A rule `r` whose implementation returns `returns` (read with `ctx` and `FooInfo`, `BarInfo`), one target `//pkg:t`.
fn returning(comptime returns: []const u8) [2][2][]const u8 {
    return pt.files(
        \\FooInfo = provider(fields = ["a"])
        \\def _impl(ctx):
        \\    return
    ++ " " ++ returns ++ "\n" ++
        \\r = rule(impl = _impl, attrs = {})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
}

test "collection: what an implementation returns must be a list of provider instances, each provider once, DefaultInfo among them" {
    const cases = [_][2][]const u8{
        .{ "None", "expected a list of Provider objects, got None" },
        .{ "(DefaultInfo(),)", "expected a list of Provider objects, got (" ++ default_info ++ ",)" },
        .{ "[DefaultInfo(), 1]", "expected a Provider object, got 1" },
        .{ "[DefaultInfo, FooInfo(a = 1)]", "expected a Provider object, got DefaultInfo" },
        .{ "[DefaultInfo(), FooInfo(a = 1), FooInfo(a = 2)]", "provider of type `FooInfo` specified twice (FooInfo(a=1) and FooInfo(a=2))" },
        .{ "[FooInfo(a = 1)]", "collection [FooInfo(a=1)] did not receive a `DefaultInfo` provider" },
        .{ "[]", "collection [] did not receive a `DefaultInfo` provider" },
    };
    inline for (cases) |c| {
        const fs = comptime returning(c[0]);
        try kit.expectRefused(&fs, "//pkg:t", c[1]);
    }
    const fs = comptime returning("[FooInfo(a = [1]), DefaultInfo()]");
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([FooInfo(a=[1]), " ++ default_info ++ "])");
}

test "collection: a provider of the user's named DefaultInfo is not the builtin DefaultInfo" {
    const fs = pt.files(
        \\MyDefaultInfo = provider(fields = [])
        \\DefaultInfo = MyDefaultInfo
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
    try kit.expectRefused(&fs, "//pkg:t", "collection [MyDefaultInfo()] did not receive a `DefaultInfo` provider");
}

/// `//pkg:b` returns `DefaultInfo()` and `FooInfo(a = 1)`; `//pkg:t` depends on it (`d`, and twice in `ds`) and returns `OutInfo(out
/// = <expr>)`, `<expr>` read with `ctx` and `dep` (`ctx.attrs.d`).
fn onDep(comptime expr: []const u8) [2][2][]const u8 {
    return pt.files(
        \\FooInfo = provider(fields = ["a"])
        \\BarInfo = provider(fields = [])
        \\OutInfo = provider(fields = ["out"])
        \\def _b(ctx):
        \\    return [DefaultInfo(), FooInfo(a = 1)]
        \\b = rule(impl = _b, attrs = {})
        \\def _t(ctx):
        \\    dep = ctx.attrs.d
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\t = rule(impl = _t, attrs = {"d": attrs.dep(), "ds": attrs.list(attrs.dep(), default = [])})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "t", d = ":b", ds = [":b", ":b"])
        \\
    );
}

fn expectOnDep(comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = comptime onDep(expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

fn expectOnDepRefused(comptime expr: []const u8, message: []const u8) !void {
    const fs = comptime onDep(expr);
    try kit.expectRefused(&fs, "//pkg:t", message);
}

test "collection: subscript of a missing provider names the dep and the provider" {
    try expectOnDepRefused("dep[BarInfo]", "Error accessing dependencies of `root//pkg:b ({L})`\n\nCaused by:\n    provider collection does not have a key `BarInfo`, available keys are: [`DefaultInfo`, `FooInfo`]");
}

test "collection: dep[...], in and .get read the dependency's providers; a key that is no provider type is refused" {
    try expectOnDep("[dep[FooInfo], dep[FooInfo].a, FooInfo in dep, BarInfo in dep, dep.get(FooInfo), dep.get(BarInfo)]", "[FooInfo(a=1), 1, True, False, FooInfo(a=1), None]");
    const op = "provider collection operation {s} parameter type must be a provider type but not and instance of provider (for example, `RunInfo` or user defined provider type), got `{s}`";
    const context = "Error accessing dependencies of `root//pkg:b ({L})`\n\nCaused by:\n    ";
    try expectOnDepRefused("dep[1]", context ++ comptime fmt(op, .{ "[]", "int" }));
    try expectOnDepRefused("dep[dep[FooInfo]]", context ++ comptime fmt(op, .{ "[]", "Provider" }));
    try expectOnDepRefused("dep.get(1)", context ++ comptime fmt(op, .{ ".get", "int" }));
    try expectOnDepRefused("1 in dep", comptime fmt(op, .{ "in", "int" }));
    try expectOnDepRefused("dep[provider(fields = [])]", context ++ "The result of `provider()` must be assigned to a top-level variable before it can be called");
    try expectOnDepRefused("dep.get()", "get: missing argument");
}

fn fmt(comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.comptimePrint(f, args);
}

test "collection: a dependency has its label and its providers, is written with its label, and equals another on the same label" {
    try expectOnDep("[repr(dep), type(dep), repr(dep.label), dep.providers, dir(dep), hasattr(dep, \"nope\")]", "[\"<dependency root//pkg:b ({L})>\", \"Dependency\", \"root//pkg:b ({L})\", [" ++ default_info ++ ", FooInfo(a=1)], [\"get\", \"label\", \"providers\"], False]");
    try expectOnDep("[ctx.attrs.ds[0] == ctx.attrs.ds[1], ctx.attrs.ds[0] == dep, len(dict([(ctx.attrs.ds[0], 1), (ctx.attrs.ds[1], 2)]))]", "[True, True, 1]");
}

/// What `probe(c, P, Missing)` of the rule's module gives for the collection of `//pkg:b` (`onDep`).
const probe_defs =
    \\FooInfo = provider(fields = ["a"])
    \\BarInfo = provider(fields = [])
    \\def _impl(ctx):
    \\    return [DefaultInfo(), FooInfo(a = 1)]
    \\b = rule(impl = _impl, attrs = {})
    \\def probe(c):
    \\    return [c[FooInfo], FooInfo in c, BarInfo in c, c.get(FooInfo), c.get(BarInfo), type(c), dir(c), json.encode(c), hasattr(c, "nope")]
    \\def index(c, k):
    \\    return c[k]
    \\def get(c, k):
    \\    return c.get(k)
    \\def contains(c, k):
    \\    return k in c
    \\def get_none(c):
    \\    return c.get()
    \\
;

fn probeRun(_: void, a: Allocator, refused: bool) !void {
    const fs = pt.files(probe_defs,
        \\load("//pkg:defs.bzl", "b")
        \\b(name = "b")
        \\
    );
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const c = f.analyse("//pkg:b") catch |e| return if (e == error.Refused or e == error.AnalysisFailed) error.OutOfMemory else e;
    const v = c.toValue();
    const got = f.call("//pkg:b", try f.symbol("//pkg:b", "probe"), &.{v}) catch |e| return if (e == error.Starlark or e == error.MemoryLimit) error.OutOfMemory else e;
    const shown = try kit.repr(a, v);
    const shown_got = try kit.repr(a, got);
    if (!refused) try t.expectEqualStrings("Providers([" ++ default_info ++ ", FooInfo(a=1)])", shown);
    if (!refused) try t.expectEqualStrings("[FooInfo(a=1), True, False, FooInfo(a=1), None, \"ProviderCollection\", [\"get\"], \"{\\\"DefaultInfo\\\":{\\\"default_output\\\":null,\\\"default_outputs\\\":null,\\\"other_outputs\\\":null,\\\"sub_targets\\\":null},\\\"FooInfo\\\":{\\\"a\\\":1}}\", False]", shown_got);
    const op = "provider collection operation {s} parameter type must be a provider type but not and instance of provider (for example, `RunInfo` or user defined provider type), got `int`";
    const cases = [_][2][]const u8{
        .{ "index", "provider collection does not have a key `BarInfo`, available keys are: [`DefaultInfo`, `FooInfo`]" },
        .{ "get", comptime fmt(op, .{".get"}) },
        .{ "contains", comptime fmt(op, .{"in"}) },
    };
    for (cases, 0..) |cs, i| {
        const key: eval.value.Value = if (i == 0) try f.symbol("//pkg:b", "BarInfo") else eval.value.Value.of(1);
        try expectStarlark(f.call("//pkg:b", try f.symbol("//pkg:b", cs[0]), &.{ v, key }));
        if (!refused) try t.expectEqualStrings(cs[1], f.failure.message);
    }
    try expectStarlark(f.call("//pkg:b", try f.symbol("//pkg:b", "index"), &.{ v, eval.value.Value.of(1) }));
    if (!refused) try t.expectEqualStrings(comptime fmt(op, .{"[]"}), f.failure.message);
    try expectStarlark(f.call("//pkg:b", try f.symbol("//pkg:b", "get_none"), &.{v}));
    if (!refused) try t.expectEqualStrings("get: missing argument", f.failure.message);
}

/// Expects `call` to have failed: `error.Starlark`, or the error of an allocation refused.
fn expectStarlark(call: anyerror!eval.value.Value) !void {
    if (call) |_| return error.TestUnexpectedResult else |e| if (e != error.Starlark) return e;
}

test "collection: a collection is indexed, asked and written to JSON by provider, and written as Buck2 writes it" {
    try kit.sweepRuns({}, probeRun);
}

/// The analysis of `//pkg:t` (`onDep`) run twice on one table of dependencies: two runs of its implementation, two collections, equal.
fn twiceRun(_: void, a: Allocator, refused: bool) !void {
    const fs = comptime onDep("[dep[FooInfo], dep.label, ctx.label, {\"k\": [1, 2]}]");
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const first = f.analyse("//pkg:t") catch |e| return if (e == error.Refused or e == error.AnalysisFailed) error.OutOfMemory else e;
    const n = try f.node("//pkg:t");
    const second = analysis.run(a, .{ .node = n, .deps = f.depProviders() }, &f.failure) catch |e| return if (e == error.AnalysisFailed) error.OutOfMemory else e;
    try t.expect(first != second);
    try t.expect(first.providers[1] != second.providers[1]);
    const same = f.call("//pkg:t", .{ .builtin = &equal }, &.{ first.toValue(), second.toValue() }) catch |e| return if (e == error.Starlark or e == error.MemoryLimit) error.OutOfMemory else e;
    const shown_first = try kit.repr(a, first.toValue());
    const shown_second = try kit.repr(a, second.toValue());
    if (refused) return;
    try t.expectEqual(eval.value.Value.true, same);
    try t.expectEqualStrings(shown_first, shown_second);
}

/// `equal(c, d)`: whether the collections `c` and `d` hold equal providers, in the same order.
const equal: eval.value.Builtin = .{ .name = "equal", .call = equalFn };

fn equalFn(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    const c = analysis.Collection.fromValue(args.positional[0]).?;
    const d = analysis.Collection.fromValue(args.positional[1]).?;
    if (c.providers.len != d.providers.len) return eval.value.Value.false;
    for (c.providers, d.providers) |x, y| {
        if (!try eval.value.equals(ev, x.toValue(), y.toValue())) return eval.value.Value.false;
    }
    return eval.value.Value.true;
}

test "collection: two impl runs give equal collections" {
    try kit.sweepRuns({}, twiceRun);
}
