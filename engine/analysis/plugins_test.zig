//! `ctx.plugins` (context.zig): for each plugin kind a rule uses, a `Dependency` of each plugin engine/config configured for the target
//! as an execution dependency; and an `attrs.plugin_dep` value in `ctx.attrs`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const labels = @import("labels");
const t = std.testing;

const default_info = pt.default_info;

/// Kinds `K` and `L`; `p` gives a plugin of `K` (`FooInfo(a = <name>)` each); `lib` pulls and pushes `K`; `t` returns
/// `OutInfo(out = <expr>)`: `user` uses `K` and `L`, `blind` uses no kind and pulls the same plugins.
fn files(comptime expr: []const u8) [2][2][]const u8 {
    return pt.files(
        \\K = plugins.kind()
        \\L = plugins.kind()
        \\M = plugins.kind()
        \\FooInfo = provider(fields = ["a"])
        \\OutInfo = provider(fields = ["out"])
        \\def _b(ctx):
        \\    return [DefaultInfo(), FooInfo(a = ctx.label.name)]
        \\b = rule(impl = _b, attrs = {})
        \\p = rule(impl = _b, attrs = {"actual": attrs.plugin_dep(kind = K)})
        \\lib = rule(impl = _b, attrs = {"deps": attrs.list(attrs.dep(pulls_and_pushes_plugins = [K]), default = [])})
        \\def _t(ctx):
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\deps = attrs.list(attrs.dep(pulls_plugins = [K]), default = [])
        \\user = rule(impl = _t, attrs = {"deps": deps}, uses_plugins = [K, L])
        \\blind = rule(impl = _t, attrs = {"deps": deps})
        \\shows_p = rule(impl = _t, attrs = {"actual": attrs.plugin_dep(kind = K)})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "p", "lib", "user", "blind", "shows_p")
        \\b(name = "impl")
        \\b(name = "impl2")
        \\p(name = "pm", actual = ":impl")
        \\p(name = "pm2", actual = ":impl2")
        \\lib(name = "lib", deps = [":pm", ":pm2"])
        \\user(name = "t", deps = [":lib"])
        \\blind(name = "blind", deps = [":lib"])
        \\shows_p(name = "sp", actual = ":impl")
        \\
    );
}

fn expectOut(comptime target: []const u8, comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = comptime files(expr);
    try kit.expectOutcome(&fs, "//pkg:" ++ target, "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

fn expectOutRefused(comptime target: []const u8, comptime expr: []const u8, message: []const u8) !void {
    const fs = comptime files(expr);
    try kit.expectRefused(&fs, "//pkg:" ++ target, message);
}

test "ctx.plugins: each plugin of a kind the rule uses is a Dependency configured for the execution platform, in its list's order" {
    try expectOut("t", "[repr(ctx.plugins[K]), [d[FooInfo].a for d in ctx.plugins[K]], ctx.plugins[L], K in ctx.plugins, L in ctx.plugins, M in ctx.plugins]", "[\"[<dependency root//pkg:impl ({E})>, <dependency root//pkg:impl2 ({E})>]\", [\"impl\", \"impl2\"], [], True, True, False]");
    try expectOutRefused("t", "ctx.plugins[M]", "The rule did not declare that it uses plugins of kind M");
}

test "ctx.plugins: a rule that does not declare uses_plugins gets no plugin, though its dependencies push some (defect: plugins visible without declaration)" {
    try expectOut("blind", "K in ctx.plugins", "False");
    try expectOutRefused("blind", "ctx.plugins[K]", "The rule did not declare that it uses plugins of kind K");
}

test "ctx.plugins: a kind no global names is refused as no kind, and so is any other value" {
    try expectOutRefused("t", "ctx.plugins[plugins.kind()]", "Plugin kind has not yet been assigned to a global");
    try expectOutRefused("t", "plugins.All in ctx.plugins", "Expected a plugin kind, got a <all_plugins>");
}

test "ctx.attrs: a plugin_dep is the TargetLabel of its target" {
    try expectOut("sp", "[repr(ctx.attrs.actual), type(ctx.attrs.actual)]", "[\"root//pkg:impl\", \"TargetLabel\"]");
}

test "ctx.plugins: freezing what an analysis returns freezes the dependencies of its plugins" {
    try expectOutRefused("t", "[test_freeze(ctx.plugins), ctx.plugins[K].append(1)]", "cannot append to frozen list");
}

/// The table of `f` without the plugins `impl` and `impl2`.
const Hiding = struct {
    f: *kit.Fixture,

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const h: *Hiding = @ptrCast(@alignCast(ctx));
        if (std.mem.startsWith(u8, l.label.name, "impl")) return null;
        const d = h.f.depProviders();
        return d.get(d.ctx, l);
    }
};

/// `//pkg:t` analysed with the providers of its plugins missing from the table.
fn hiddenRun(_: void, a: Allocator, refused: bool) !void {
    const fs = comptime files("ctx.plugins[K]");
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    _ = f.analyse("//pkg:t") catch |e| return if (refused and (e == error.AnalysisFailed or e == error.Refused)) error.OutOfMemory else e;
    var h: Hiding = .{ .f = &f };
    const run = analysis.run(a, .{ .node = try f.node("//pkg:t"), .deps = .{ .ctx = &h, .get = Hiding.get } }, &f.failure);
    if (run) |_| return error.TestUnexpectedResult else |e| if (e != error.AnalysisFailed) return e;
    if (refused and !std.mem.startsWith(u8, f.failure.message, "required")) return error.OutOfMemory;
    try t.expectEqualStrings("required dependency `root//pkg:impl ({E})` was not found", try f.plain(f.failure.message));
}

test "ctx.plugins: a plugin with no providers in the table is refused naming it" {
    try kit.sweepRuns({}, hiddenRun);
}
