//! `plugins` (plugins.zig): `plugins.kind()` named by its global and written as Buck2 writes it, `plugins.All`, and a kind read by
//! `attrs.plugin_dep`, `attrs.dep` and `rule(uses_plugins = ...)`, a kind no global names refused where it is read.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A `.bzl` file `rules/k.bzl` that makes the kinds `K` and `L`, `KR`, the repr of `K` while the file runs, `UR` that of a kind no global
/// names, and a rule `r` that uses `K` and has a plugin dependency and a dependency that pulls and pushes every kind.
const k_bzl =
    \\K = plugins.kind()
    \\L = plugins.kind()
    \\KR = repr(K)
    \\UR = repr(plugins.kind())
    \\AR = " ".join([repr(plugins.All), type(plugins.All), type(K), repr(plugins)] + dir(plugins))
    \\
    \\def _impl(ctx):
    \\    return []
    \\
    \\r = rule(impl = _impl, attrs = {
    \\    "p": attrs.plugin_dep(kind = K, default = "//pkg:x"),
    \\    "d": attrs.list(attrs.dep(pulls_plugins = [L], pulls_and_pushes_plugins = plugins.All), default = []),
    \\}, uses_plugins = (K, L))
    \\
;

/// The value the target `x` records as `out` for `expr`, in a build file that loads the names of `rules/k.bzl` and declares a target of
/// `r` too.
fn outOf(expr: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = try std.fmt.allocPrint(a,
        \\load("//rules:defs.bzl", "simple")
        \\load("//rules:k.bzl", "K", "L", "KR", "UR", "AR", "r")
        \\r(name = "u")
        \\simple(name = "x", out = {s})
        \\
    , .{expr});
    const fs = [_][2][]const u8{ .{ "rules/defs.bzl", kit.defs_bzl }, .{ "rules/k.bzl", k_bzl }, .{ "pkg/RULES", build } };
    const json = try kit.evaluate(a, &fs, .{});
    try kit.sweep(&fs, .{}, json);
    const key = "\"out\":\"";
    const at = std.mem.indexOf(u8, json, key) orelse return t.allocator.dupe(u8, json);
    const rest = json[at + key.len ..];
    return t.allocator.dupe(u8, rest[0..std.mem.indexOfScalar(u8, rest, '"').?]);
}

fn expectOut(want: []const u8, expr: []const u8) !void {
    const got = try outOf(expr);
    defer t.allocator.free(got);
    try t.expectEqualStrings(want, got);
}

/// Expects a package whose `.bzl` file `rules/b.bzl` is `bzl` (loaded by the build file for `b`) to be refused with `message`.
fn refused(bzl: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [_][2][]const u8{ .{ "rules/b.bzl", bzl }, .{ "pkg/RULES", "load(\"//rules:b.bzl\", \"b\")\n" } };
    try kit.expectRefused(&fs, .{}, message);
}

test "plugins.kind(): named by its global, written <plugin_kind _0> while its module runs and by its name once it is frozen" {
    try expectOut("K", "repr(K)");
    try expectOut("L", "str(L)");
    try expectOut("<plugin_kind _0>", "KR");
    try expectOut("<plugin_kind <unbound>>", "UR");
    try expectOut("PluginKind", "type(K)");
    try expectOut("False True", "\"%s %s\" % (hasattr(plugins, \"nothing\"), hasattr(plugins, \"kind\"))");
    // Equal only to itself: a second kind of the same file is another kind.
    try expectOut("True False", "\"%s %s\" % (K == K, K == L)");
}

test "plugins.All and the namespace, each written as Buck2 writes it" {
    try expectOut("<all_plugins> AllPlugins PluginKind plugins All PluginKind kind", "AR");
}

test "a rule takes a plugin dependency, a dependency of plugins.All and uses_plugins of its kinds (defect: a kind refused as not one)" {
    try expectOut("ok", "\"ok\"");
}

test "plugins.kind() takes no argument, and a kind no global names is refused where a rule, plugin_dep or dep reads it" {
    try refused("plugins.kind(1)\nb = 1\n", "kind: got 1 arguments, want at most 0");
    try refused("b = rule(impl = len, attrs = {}, uses_plugins = [plugins.kind()])\n", "Plugin kind has not yet been assigned to a global");
    try refused("b = attrs.plugin_dep(kind = plugins.kind())\n", "Plugin kind has not yet been assigned to a global");
    try refused("b = attrs.dep(pulls_plugins = [plugins.kind()])\n", "Plugin kind has not yet been assigned to a global");
    try refused("b = attrs.plugin_dep(kind = plugins.All)\n", "Type of parameter `kind` doesn't match, expected `PluginKind`, actual `AllPlugins (repr: <all_plugins>)`");
    try refused("b = rule(impl = len, attrs = {}, uses_plugins = plugins.All)\n", "Type of parameter `uses_plugins` doesn't match, expected `list[PluginKind] | tuple[PluginKind, ...]`, actual `AllPlugins (repr: <all_plugins>)`");
}
