//! `ctx` and one analysis run (context.zig), and the labels an implementation reads (label.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const config = @import("config");
const t = std.testing;

const default_info = pt.default_info;

fn expectShows(comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = comptime pt.shows("", expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

fn expectShowsRefused(comptime expr: []const u8, message: []const u8) !void {
    const fs = comptime pt.shows("", expr);
    try kit.expectRefused(&fs, "//pkg:t", message);
}

test "ctx: its label, attrs, actions and plugins, each written as Buck2 writes it; ctx.actions declares outputs; ctx.plugins takes only a plugin kind" {
    try expectShows("[repr(ctx), type(ctx), dir(ctx), hasattr(ctx, \"runtime\")]", "[\"<ctx label=\\\"root//pkg:t ({L})\\\" attrs=... actions=...>\", \"AnalysisContext\", [\"actions\", \"attrs\", \"label\", \"plugins\"], False]");
    try expectShows("[repr(ctx.actions), type(ctx.actions), dir(ctx.actions), repr(ctx.plugins), type(ctx.plugins)]", "[\"<ctx.actions>\", \"AnalysisActions\", [\"declare_output\"], \"<ctx.plugins>\", \"AnalysisPlugins\"]");
    try expectShowsRefused("ctx.plugins[\"kind\"]", "Expected a plugin kind, got a \"kind\"");
    try expectShowsRefused("1 in ctx.plugins", "Expected a plugin kind, got a 1");
}

test "ctx: ctx.label is the target's label: its name, package, cell, sub-target and path, raw and configured" {
    try expectShows("[ctx.label.name, ctx.label.package, ctx.label.cell, ctx.label.sub_target, repr(ctx.label.path), type(ctx.label.path), type(ctx.label)]", "[\"t\", \"pkg\", \"root\", None, \"root//pkg\", \"CellPath\", \"Label\"]");
    try expectShows("[repr(ctx.label.raw_target()), type(ctx.label.raw_target()), repr(ctx.label.configured_target()), type(ctx.label.configured_target())]", "[\"root//pkg:t\", \"TargetLabel\", \"root//pkg:t ({L})\", \"ConfiguredTargetLabel\"]");
    try expectShows("[dir(ctx.label), dir(ctx.label.configured_target()), dir(ctx.label.raw_target())]", "[[\"cell\", \"cell_root\", \"configured_target\", \"name\", \"package\", \"path\", \"project_root\", \"raw_target\", \"sub_target\"], [\"cell\", \"config\", \"name\", \"package\", \"path\", \"raw_target\", \"with_sub_target\"], [\"cell\", \"name\", \"package\", \"path\", \"with_sub_target\"]]");
    try expectShows("[ctx.label.configured_target().raw_target() == ctx.label.raw_target(), ctx.label == ctx.label.raw_target(), hasattr(ctx.label.raw_target(), \"raw_target\"), hasattr(ctx.label.configured_target(), \"sub_target\"), hasattr(ctx.label, \"nope\")]", "[True, False, False, False, False]");
    try expectShows("[json.encode([ctx.label, ctx.label.path]), len({ctx.label: 1, ctx.label.path: 2, ctx.label.raw_target(): 3})]", "[\"[\\\"root//pkg:t ({L})\\\",\\\"root//pkg\\\"]\", 3]");
    try expectShowsRefused("ctx.label.raw_target(1)", "raw_target: got 1 arguments, want at most 0");
    try expectShowsRefused("ctx.label.configured_target(1)", "configured_target: got 1 arguments, want at most 0");
}

test "ctx: with_sub_target() of a target label is a ProvidersLabel of the sub-target, of a configured target label a Label; a name Buck2 refuses is refused" {
    // As Buck2's target_label.rs: one name or a list of names, one a level; none (or an empty list) names the default providers.
    const r = "ctx.label.raw_target()";
    const c = "ctx.label.configured_target()";
    try expectShows("[repr(" ++ r ++ ".with_sub_target()), type(" ++ r ++ ".with_sub_target(\"a\")), repr(" ++ r ++ ".with_sub_target(\"a\")), " ++ r ++ ".with_sub_target([\"a\", \"b\"]).sub_target, " ++ r ++ ".with_sub_target(subtarget_name = []).sub_target]", "[\"root//pkg:t\", \"ProvidersLabel\", \"root//pkg:t[a]\", [\"a\", \"b\"], None]");
    try expectShows("[repr(" ++ c ++ ".with_sub_target(\"x_1/y.z=+,-\")), type(" ++ c ++ ".with_sub_target()), " ++ c ++ ".with_sub_target() == ctx.label, " ++ r ++ ".with_sub_target(\"a\").raw_target() == " ++ r ++ "]", "[\"root//pkg:t[x_1/y.z=+,-] ({L})\", \"Label\", True, True]");
    try expectShows("[hasattr(ctx.label, \"with_sub_target\"), hasattr(" ++ r ++ ".with_sub_target(), \"with_sub_target\")]", "[False, False]");
    try expectShowsRefused(r ++ ".with_sub_target(\"\")", "Invalid provider name ``. Inner providers names can only contain non-empty alpha numeric characters, and symbols `,`, `=`, `-`, `/`, `+` and `_`. No other characters are allowed.");
    try expectShowsRefused(r ++ ".with_sub_target([\"a\", \"b c\"])", "Invalid provider name `b c`. Inner providers names can only contain non-empty alpha numeric characters, and symbols `,`, `=`, `-`, `/`, `+` and `_`. No other characters are allowed.");
    try expectShowsRefused(r ++ ".with_sub_target(1)", "with_sub_target: for parameter subtarget_name: got int, want list[str] | str");
    try expectShowsRefused(r ++ ".with_sub_target([1])", "with_sub_target: for parameter subtarget_name: got list, want list[str] | str");
    try expectShowsRefused(r ++ ".with_sub_target(\"a\", \"b\")", "with_sub_target: got 2 arguments, want at most 1");
}

test "ctx: a configured target label's config() is the target's configuration, its name the platform's label and its hash the 16 digits after `#`" {
    // As Buck2's `StarlarkConfiguration`: the prelude's Rust rules write `<raw target>#<hash>` in `-Cmetadata`.
    const c = "ctx.label.configured_target().config()";
    try expectShows("[repr(" ++ c ++ "), type(" ++ c ++ "), dir(" ++ c ++ "), " ++ c ++ ".name, " ++ c ++ ".name + \"#\" + " ++ c ++ ".hash == repr(" ++ c ++ "), len(" ++ c ++ ".hash), hasattr(" ++ c ++ ", \"nope\")]", "[\"{L}\", \"Configuration\", [\"hash\", \"name\"], \"root//cfg:linux\", True, 16, False]");
    try expectShows("[hasattr(ctx.label, \"config\"), hasattr(ctx.label.raw_target(), \"config\")]", "[False, False]");
    try expectShowsRefused(c[0 .. c.len - 2] ++ "(1)", "config: got 1 arguments, want at most 0");
    // A built-in configuration has a name and no hash the engine computes: reading it fails, naming the configuration.
    try expectShows("[repr(test_builtin_label().config()), test_builtin_label().config().name]", "[\"<unbound>\", \"<unbound>\"]");
    try expectShowsRefused("test_builtin_label().config().hash", "the configuration `<unbound>` is one of Buck2's built-in configurations, whose hash the build engine does not compute");
}

/// A rule `r` of an attribute of each kind of value, and a dependency of each kind; `//pkg:t` returns `OutInfo(out = <expr>)`.
fn attrsOf(comptime expr: []const u8) [2][2][]const u8 {
    return pt.files(
        \\FooInfo = provider(fields = ["a"])
        \\OutInfo = provider(fields = ["out"])
        \\def _b(ctx):
        \\    return [DefaultInfo(), FooInfo(a = ctx.label.name)]
        \\b = rule(impl = _b, attrs = {})
        \\tc = rule(impl = _b, attrs = {}, is_toolchain_rule = True)
        \\def _t(ctx):
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\r = rule(impl = _t, attrs = {
        \\    "i": attrs.int(default = 1),
        \\    "yes": attrs.bool(default = True),
        \\    "s": attrs.string(default = "x"),
        \\    "e": attrs.enum(["a", "b"], default = "b"),
        \\    "l": attrs.list(attrs.int(), default = [1, 2]),
        \\    "tp": attrs.tuple(attrs.int(), attrs.string(), default = (1, "x")),
        \\    "dct": attrs.dict(attrs.string(), attrs.int(), default = {"k": 1}),
        \\    "o": attrs.option(attrs.int(), default = None),
        \\    "either": attrs.one_of(attrs.int(), attrs.string(), default = "y"),
        \\    "lb": attrs.label(default = "//pkg:b[out]"),
        \\    "d": attrs.dep(default = "//pkg:b"),
        \\    "on_exec": attrs.exec_dep(default = "//pkg:b"),
        \\    "x": attrs.exec_dep(default = "//pkg:x"),
        \\    "tool": attrs.toolchain_dep(default = "//pkg:tool"),
        \\    "keyed": attrs.dict(attrs.dep(), attrs.string(), default = {"//pkg:b": "v"}),
        \\    "by_name": attrs.dict(attrs.string(), attrs.dep(), default = {"k": "//pkg:b"}),
        \\    "pair": attrs.tuple(attrs.dep(), attrs.string(), default = ("//pkg:b", "x")),
        \\})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "r", "tc")
        \\b(name = "b")
        \\b(name = "x")
        \\tc(name = "tool")
        \\r(name = "t")
        \\
    );
}

fn expectAttrs(comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = comptime attrsOf(expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

test "ctx: ctx.attrs holds each attribute's configured value, the implicit ones too" {
    try expectAttrs("[ctx.attrs.i, ctx.attrs.yes, ctx.attrs.s, ctx.attrs.e, ctx.attrs.l, ctx.attrs.tp, ctx.attrs.dct, ctx.attrs.o, ctx.attrs.either, ctx.attrs.name]", "[1, True, \"x\", \"b\", [1, 2], (1, \"x\"), {\"k\": 1}, None, \"y\", \"t\"]");
    try expectAttrs("[type(ctx.attrs), \"name\" in dir(ctx.attrs), repr(ctx.attrs.lb), ctx.attrs.lb.sub_target, ctx.attrs.lb.configured_target() == ctx.attrs.d.label.configured_target()]", "[\"struct\", True, \"root//pkg:b[out] ({L})\", [\"out\"], True]");
}

test "ctx: a dependency of each kind holds the providers of its configured target; a toolchain's has the execution configuration" {
    try expectAttrs("[repr(ctx.attrs.d), ctx.attrs.d[FooInfo].a, repr(ctx.attrs.x), ctx.attrs.x[FooInfo].a, repr(ctx.attrs.tool), ctx.attrs.tool[FooInfo].a, repr(ctx.attrs.tool.label.configured_target())]", "[\"<dependency root//pkg:b ({L})>\", \"b\", \"<dependency root//pkg:x ({E})>\", \"x\", \"<dependency root//pkg:tool ({L})>\", \"tool\", \"root//pkg:tool ({L}) ({E})\"]");
    // One target as a dependency and as an execution dependency: two configured targets, each its own providers.
    try expectAttrs("[repr(ctx.attrs.on_exec), ctx.attrs.on_exec == ctx.attrs.d, ctx.attrs.on_exec[FooInfo].a]", "[\"<dependency root//pkg:b ({E})>\", False, \"b\"]");
    try expectAttrs("[repr(ctx.attrs.by_name[\"k\"]), repr(ctx.attrs.pair[0]), ctx.attrs.pair[1]]", "[\"<dependency root//pkg:b ({L})>\", \"<dependency root//pkg:b ({L})>\", \"x\"]");
    try expectAttrs("[repr(k) for k in ctx.attrs.keyed]", "[\"<dependency root//pkg:b ({L})>\"]");
}

test "ctx: a dependency with no providers in the table, or naming a sub-target its target has not, is refused naming it" {
    const sub = pt.files(
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {"d": attrs.option(attrs.dep(), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "b")
        \\r(name = "t", d = ":b[out]")
        \\
    );
    try kit.expectRefused(&sub, "//pkg:t", "requested sub target named `out` of target `root//pkg:b[out] ({L})` is not available. Available subtargets are: `[]`");
    try kit.sweepRuns({}, aloneRun);
}

/// Expects `run` to have failed: `error.AnalysisFailed`, or the error of an allocation refused.
fn expectFailed(run: anyerror!*const analysis.Collection) !void {
    if (run) |_| return error.TestUnexpectedResult else |e| if (e != error.AnalysisFailed) return e;
}

/// `//pkg:t` analysed before its dependency `//pkg:b`: the table has no providers for it.
fn aloneRun(_: void, a: Allocator, refused: bool) !void {
    const fs = pt.files(
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {"d": attrs.option(attrs.dep(), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "b")
        \\r(name = "t", d = ":b")
        \\
    );
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    if (f.analyseAlone("//pkg:t")) |_| return error.TestUnexpectedResult else |e| switch (e) {
        error.AnalysisFailed => {},
        error.Refused => return error.OutOfMemory,
        else => return e,
    }
    if (refused and !std.mem.startsWith(u8, f.failure.message, "required")) return error.OutOfMemory;
    try t.expectEqualStrings("required dependency `root//pkg:b ({L})` was not found", try f.plain(f.failure.message));
    // A node whose configured dependencies do not hold the one its attribute names: the attribute's label is the one named.
    const n = try f.node("//pkg:t");
    const bare: config.configured.Node = .{ .label = n.label, .node = n.node, .values = n.values, .execution = n.execution, .deps = &.{} };
    try expectFailed(analysis.run(a, .{ .node = &bare, .deps = f.depProviders() }, &f.failure));
    if (refused and !std.mem.startsWith(u8, f.failure.message, "required")) return error.OutOfMemory;
    try t.expectEqualStrings("required dependency `root//pkg:b ({L})` was not found", try f.plain(f.failure.message));
}

test "ctx: an attribute holding a value the analysis does not resolve yet is refused naming the attribute, the target and the kind" {
    // A `transition_dep` whose transition is the `TransitionInfo` of a target keeps its value when configured in a graph to which no host
    // that analyses gives that transition, as this kit's.
    const fs = pt.files(
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {"c": attrs.option(attrs.transition_dep(cfg = "//pkg:b"), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "b")
        \\r(name = "t", c = ":b")
        \\
    );
    try kit.expectRefused(&fs, "//pkg:t", "attribute `c` of `root//pkg:t ({L})` holds a value of kind `transition_dep`, which the analysis does not resolve yet");
}

test "ctx: a configured_dep is a Dependency on its target built for the configuration of the platform it names, with that target's providers" {
    const fs = pt.files(
        \\OutInfo = provider(fields = ["out"])
        \\def _leaf(ctx):
        \\    return [DefaultInfo(), OutInfo(out = repr(ctx.label))]
        \\def _impl(ctx):
        \\    c = ctx.attrs.c
        \\    return [DefaultInfo(), OutInfo(out = [type(c), repr(c.label), c[OutInfo].out, repr(ctx.attrs.d.label), ctx.attrs.none])]
        \\leaf = rule(impl = _leaf, attrs = {})
        \\r = rule(impl = _impl, attrs = {"c": attrs.configured_dep(), "d": attrs.dep(), "none": attrs.option(attrs.configured_dep(), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "leaf", "r")
        \\leaf(name = "b")
        \\r(name = "t", c = (":b", "//cfg:exec"), d = ":b")
        \\
    );
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=[\"Dependency\", \"root//pkg:b ({E})\", \"root//pkg:b ({E})\", \"root//pkg:b ({L})\", None])])");
}

/// A rule `out` whose default outputs are its sources `srcs`, targets `//pkg:none`, `//pkg:one` and `//pkg:two` of none, one and two of
/// them, and `//pkg:t` (rule `r`) whose attributes name them as sources; `//pkg:t` returns `OutInfo(out = <expr>)`.
fn sourcesOf(comptime t_attrs: []const u8, comptime expr: []const u8) [4][2][]const u8 {
    const fs = pt.files(
        \\OutInfo = provider(fields = ["out"])
        \\def _out(ctx):
        \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs)]
        \\out = rule(impl = _out, attrs = {"srcs": attrs.list(attrs.source())})
        \\def _t(ctx):
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\r = rule(impl = _t, attrs = {
        \\    "one": attrs.option(attrs.source(), default = None),
        \\    "many": attrs.list(attrs.one_of(attrs.source(), attrs.string()), default = []),
        \\})
        \\
    ,
        \\load("//pkg:defs.bzl", "out", "r")
        \\out(name = "none", srcs = [])
        \\out(name = "one", srcs = ["a.txt"])
        \\out(name = "two", srcs = ["a.txt", "b.txt"])
        \\r(
    ++ "name = \"t\", " ++ t_attrs ++ ")\n");
    return .{ fs[0], fs[1], .{ "pkg/a.txt", "a\n" }, .{ "pkg/b.txt", "b\n" } };
}

test "ctx: an attrs.source naming a target is its one default output, and in a list each of its default outputs, in order" {
    const one = comptime sourcesOf("one = \":one\"", "[repr(ctx.attrs.one), ctx.attrs.one.is_source]");
    try kit.expectOutcome(&one, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=[\"<source artifact pkg/a.txt>\", True])])");
    // Each element of a list naming a target adds that target's default outputs (none too), a file or another value one element.
    const many = comptime sourcesOf("many = [\":two\", \"x\", \":none\", \":one\", \"b.txt\"]", "[repr(x) for x in ctx.attrs.many]");
    try kit.expectOutcome(&many, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=[\"<source artifact pkg/a.txt>\", \"<source artifact pkg/b.txt>\", \"\\\"x\\\"\", \"<source artifact pkg/a.txt>\", \"<source artifact pkg/b.txt>\"])])");
}

test "ctx: an attrs.source naming a target of no default output, or of two, is refused with Buck2's text" {
    const none = comptime sourcesOf("one = \":none\"", "None");
    try kit.expectRefused(&none, "//pkg:t", "Expected a single artifact from root//pkg:none ({L}), but it returned 0 artifacts");
    const two = comptime sourcesOf("one = \":two\"", "None");
    try kit.expectRefused(&two, "//pkg:t", "Expected a single artifact from root//pkg:two ({L}), but it returned 2 artifacts");
}

/// A rule whose implementation fails (`boom`), and one that runs a long loop (`loop`).
const failing = pt.files(
    \\def _boom(ctx):
    \\    fail("boom")
    \\boom = rule(impl = _boom, attrs = {})
    \\def _loop(ctx):
    \\    for _ in range(100000):
    \\        pass
    \\    return [DefaultInfo()]
    \\loop = rule(impl = _loop, attrs = {})
    \\
,
    \\load("//pkg:defs.bzl", "boom", "loop")
    \\boom(name = "boom")
    \\loop(name = "loop")
    \\
);

fn failingRun(_: void, a: Allocator, refused: bool) !void {
    var f: kit.Fixture = undefined;
    f.init(a, &failing) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const boom: ?*const analysis.Collection = f.analyse("//pkg:boom") catch |e| switch (e) {
        error.AnalysisFailed => null,
        error.Refused => return error.OutOfMemory,
        else => return e,
    };
    try t.expect(boom == null);
    if (refused and !std.mem.eql(u8, f.failure.message, "fail: boom")) return error.OutOfMemory;
    try t.expectEqualStrings("fail: boom", f.failure.message);
    try t.expect(std.mem.startsWith(u8, f.failure.rendered, "error: fail: boom\n"));
    try t.expect(std.mem.indexOf(u8, f.failure.rendered, "pkg/defs.bzl:2:") != null);

    // An analysis the interpreter's step limit stops is refused with the interpreter's words.
    const n = try f.node("//pkg:loop");
    const session = n.node.rule.host.session;
    session.options.limits.max_steps = session.ev.steps + 1000;
    session.ev.limits.max_steps = session.options.limits.max_steps;
    try expectFailed(analysis.run(a, .{ .node = n, .deps = f.depProviders() }, &f.failure));
    try t.expect(std.mem.startsWith(u8, f.failure.message, "error: evaluation stopped: the step limit ("));
    try t.expectEqualStrings(f.failure.rendered, try std.mem.concat(a, u8, &.{ f.failure.message, "\n" }));
}

test "ctx: an implementation that fails, or that the step limit stops, fails the analysis with the interpreter's message and rendering" {
    try kit.sweepRuns({}, failingRun);
}

test "ctx: every value an analysis makes is written whole, and a writer that fills up fails at any length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = pt.files(
        \\FooInfo = provider(fields = {"a": provider_field(int, default = 1), "b": str})
        \\OutInfo = provider(fields = ["out"])
        \\def _b(ctx):
        \\    return [DefaultInfo()]
        \\b = rule(impl = _b, attrs = {})
        \\def _t(ctx):
        \\    return [DefaultInfo(), OutInfo(out = [
        \\        ctx, ctx.actions, ctx.plugins, ctx.label, ctx.label.path, ctx.label.raw_target(), ctx.label.configured_target(),
        \\        ctx.attrs.d, FooInfo, provider(fields = ["x"]), DefaultInfo, FooInfo(b = "x"),
        \\        provider_field(int, default = 1), provider_field(str),
        \\    ])]
        \\t = rule(impl = _t, attrs = {"d": attrs.dep()})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "t", d = ":b")
        \\
    );
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &fs);
    defer f.deinit();
    const c = try f.analyse("//pkg:t");
    try kit.expectWritten(c.toValue());
}

test "context: an arg value keeps whether its attribute's type has an attrs.arg(anon_target_compatible = True), at any depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs =
        \\OutInfo = provider(fields = ["out"])
        \\def _r(ctx):
        \\    x = ctx.attrs
        \\    return [DefaultInfo(), OutInfo(out = [x.a, x.b, x.c[0], x.d, x.e["k"], x.g[1], x.h, x.i["k"], x.j[0]])]
        \\r = rule(impl = _r, attrs = {
        \\    "a": attrs.arg(anon_target_compatible = True),
        \\    "b": attrs.arg(),
        \\    "c": attrs.list(attrs.arg(anon_target_compatible = True)),
        \\    "d": attrs.option(attrs.arg()),
        \\    "e": attrs.dict(attrs.string(), attrs.arg(anon_target_compatible = True)),
        \\    "g": attrs.tuple(attrs.string(), attrs.arg(anon_target_compatible = True)),
        \\    "h": attrs.one_of(attrs.arg()),
        \\    "i": attrs.dict(attrs.string(), attrs.arg()),
        \\    "j": attrs.tuple(attrs.arg()),
        \\})
        \\
    ;
    const build =
        \\load(":defs.bzl", "r")
        \\r(name = "t", a = "a", b = "b", c = ["c"], d = "d", e = {"k": "e"}, g = ("s", "g"), h = "h", i = {"k": "i"}, j = ("j",))
        \\
    ;
    const fs = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
    var f: kit.Fixture = undefined;
    try f.init(a, &fs);
    defer f.deinit();
    const c = try f.analyse("//pkg:t");
    const items = c.providers[1].values[0].list.items.items;
    const want = [_]bool{ true, false, true, false, true, true, false, false, false };
    for (items, want) |v, w| try std.testing.expectEqual(w, analysis.macros.Resolved.fromValue(v).?.anon_target_compatible);
}

test "context: makeContext refuses when its allocation is refused (defect: an undefined ctx given)" {
    try t.expectError(error.OutOfMemory, analysis.context.makeContext(t.failing_allocator, undefined));
}
