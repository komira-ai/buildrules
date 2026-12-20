//! A configured target's plugin lists (plugins.zig) and the plugins of the kinds its rule uses, configured as its execution dependencies
//! (configured.zig), read from `Targets` over a repository in memory; each want written with `{L}` for the configuration of
//! `//cfg:linux_x86_64`, the target platform and the one execution platform.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

const rules_text = "execution_platforms = [\"linux\"]\n" ++ kit.rules_src ++ "\n[platforms]\nlinux = \"root//cfg:linux_x86_64\"\n";

/// The kinds `K` and `L`, and rules over them: `alias_k` and `alias_l` give a plugin dependency of each; `lib` pulls and pushes `K`
/// and uses it; `bin` pulls `K` only and uses it; `blind` pulls and pushes `K` and uses no kind; `all` pulls and pushes every kind;
/// `both` has a plugin dependency of `K` and pulls and pushes it; `with_tool` has an `exec_dep` and pulls `K`; `tc` is a toolchain rule;
/// `nest` holds plugin dependencies of `K` in a list, a tuple, a dict's keys and values and a `one_of`; `twice` names dependencies in
/// three attributes, `a` and `c` pulling `K` only and `b` pulling and pushing it; `tc_uses` is a toolchain rule that pulls `K` and uses it,
/// and `with_tc` names a toolchain dependency.
const defs_bzl =
    \\K = plugins.kind()
    \\L = plugins.kind()
    \\
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\alias_k = rule(impl = _impl, attrs = {"actual": attrs.plugin_dep(kind = K)})
    \\alias_l = rule(impl = _impl, attrs = {"actual": attrs.option(attrs.plugin_dep(kind = L), default = None)})
    \\lib = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(pulls_and_pushes_plugins = [K]), default = [])}, uses_plugins = [K])
    \\bin = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(pulls_plugins = [K, L]), default = [])}, uses_plugins = [K, L])
    \\blind = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(pulls_and_pushes_plugins = [K]), default = [])})
    \\all = rule(impl = _impl, attrs = {"actual": attrs.dep(pulls_and_pushes_plugins = plugins.All)}, uses_plugins = [L])
    \\both = rule(impl = _impl, attrs = {
    \\    "p": attrs.dict(attrs.string(), attrs.plugin_dep(kind = K)),
    \\    "deps": attrs.tuple(attrs.dep(pulls_and_pushes_plugins = [K]), attrs.one_of(attrs.int(), attrs.dep(pulls_plugins = [K]))),
    \\}, uses_plugins = [K])
    \\with_tool = rule(impl = _impl, attrs = {"tool": attrs.exec_dep(), "deps": attrs.list(attrs.dep(pulls_plugins = [K]))}, uses_plugins = [K])
    \\tc = rule(impl = _impl, attrs = {}, is_toolchain_rule = True)
    \\tc_uses = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(pulls_plugins = [K]), default = [])}, uses_plugins = [K], is_toolchain_rule = True)
    \\with_tc = rule(impl = _impl, attrs = {"toolchain": attrs.toolchain_dep()})
    \\nest = rule(impl = _impl, attrs = {
    \\    "l": attrs.list(attrs.plugin_dep(kind = K), default = []),
    \\    "t": attrs.option(attrs.tuple(attrs.plugin_dep(kind = K)), default = None),
    \\    "dk": attrs.dict(attrs.plugin_dep(kind = K), attrs.string(), default = {}),
    \\    "dv": attrs.dict(attrs.string(), attrs.plugin_dep(kind = K), default = {}),
    \\    "o": attrs.option(attrs.one_of(attrs.int(), attrs.plugin_dep(kind = K)), default = None),
    \\}, uses_plugins = [K])
    \\twice = rule(impl = _impl, attrs = {
    \\    "a": attrs.list(attrs.dep(pulls_plugins = [K]), default = []),
    \\    "b": attrs.list(attrs.dep(pulls_and_pushes_plugins = [K]), default = []),
    \\    "c": attrs.list(attrs.dep(pulls_plugins = [K]), default = []),
    \\}, uses_plugins = [K])
    \\
    \\def _to_arm(platform, refs):
    \\    val = refs.value[ConstraintValueInfo]
    \\    constraints = dict(platform.configuration.constraints)
    \\    constraints[val.setting.label] = val
    \\    label = platform.label if "+arm" in platform.label else platform.label + "+arm"
    \\    return PlatformInfo(label = label, configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values))
    \\
    \\TO_ARM = transition(impl = _to_arm, refs = {"value": "//cfg:arm64"})
    \\moved = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep(pulls_and_pushes_plugins = [K]), default = [])}, uses_plugins = [K], cfg = TO_ARM)
    \\
;

const build =
    \\load(":defs.bzl", "alias_k", "alias_l", "lib", "bin", "blind", "all", "both", "with_tool", "tc", "moved", "nest", "twice", "tc_uses", "with_tc")
    \\stub(name = "impl")
    \\stub(name = "other")
    \\stub(name = "l_impl")
    \\alias_k(name = "pm", actual = ":impl")
    \\alias_k(name = "pm2", actual = ":other")
    \\alias_l(name = "lpm", actual = ":l_impl")
    \\alias_l(name = "none")
    \\lib(name = "a", deps = [":pm"])
    \\lib(name = "b", deps = [":a", ":pm", ":lpm"])
    \\bin(name = "top", deps = [":b", ":a", ":lpm"])
    \\bin(name = "stop", deps = [":pm2"])
    \\lib(name = "past_stop", deps = [":stop"])
    \\blind(name = "blind", deps = [":b"])
    \\all(name = "everything", actual = ":b")
    \\all(name = "with_l", actual = ":lpm")
    \\both(name = "both", p = {"x": ":impl"}, deps = (":pm", ":pm2"))
    \\with_tool(name = "tool_too", tool = ":impl", deps = [":a"])
    \\lib(name = "empty", deps = [":none"])
    \\alias_k(name = "bad", actual = ":tcx")
    \\tc(name = "tcx")
    \\lib(name = "via_bad", deps = [":bad"])
    \\stub(name = "mac_only", target_compatible_with = ["//cfg:macos"])
    \\lib(name = "mac_lib", target_compatible_with = ["//cfg:macos"])
    \\blind(name = "pulls_mac", deps = [":mac_lib"])
    \\stub(name = "bad_impl", deps = [":mac_only"])
    \\alias_k(name = "pm_bad", actual = ":bad_impl")
    \\lib(name = "uses_bad", deps = [":pm_bad"])
    \\moved(name = "moved", deps = [":a"])
    \\nest(name = "in_list", l = [":impl", ":tcx"])
    \\nest(name = "in_tuple", t = (":tcx",))
    \\nest(name = "in_key", dk = {":tcx": "x"})
    \\nest(name = "in_value", dv = {"x": ":tcx"})
    \\nest(name = "in_one_of", o = ":tcx")
    \\nest(name = "unknown", l = [":nowhere"])
    \\twice(name = "thrice", a = [":a"], b = [":a"], c = [":a"])
    \\twice(name = "stronger", a = [":a"], b = [":b"])
    \\alias_l(name = "lpm_impl", actual = ":impl")
    \\bin(name = "two_kinds", deps = [":pm", ":lpm_impl"])
    \\alias_k(name = "hidden_pm", actual = "//vis:private")
    \\lib(name = "pulls_hidden", deps = ["//vis:pub_pm"])
    \\alias_k(name = "pm_mac", actual = ":mac_only")
    \\tc_uses(name = "tc_mac", deps = [":pm_mac"])
    \\with_tc(name = "uses_tc_mac", toolchain = ":tc_mac")
    \\tc_uses(name = "tc_ok", deps = [":pm"])
    \\with_tc(name = "uses_tc_ok", toolchain = ":tc_ok")
    \\
;

/// Another package: `private`, visible to its own package alone, and `pub_pm`, a public plugin dependency of `K` on it.
const vis_build =
    \\load("//pkg:defs.bzl", "alias_k")
    \\stub(name = "private")
    \\alias_k(name = "pub_pm", actual = ":private", visibility = ["PUBLIC"])
    \\
;

/// The target `target` configured on Linux, as text: a line `plugins <kind>: <target> <how>, ...` for each kind of its lists, a line
/// `uses <kind>: <configured label>, ...` for each kind its rule uses, and `deps: <configured label>, ...`; or `error: <message>`.
fn describe(a: Allocator, target: []const u8) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs_bzl }, .{ "pkg/RULES", build }, .{ "vis/RULES", vis_build } };
    var repo = try kit.Repo.init(a, &files, rules_text);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const node = configure(&repo, &g, a, target) catch |e| switch (e) {
        error.Refused => {
            const message = try std.fmt.allocPrint(a, "error: {s}", .{g.message});
            return std.mem.replaceOwned(u8, a, message, try linuxText(&repo, &g, a), "{L}");
        },
        else => return e,
    };
    const linux = try linuxText(&repo, &g, a);
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    for (node.plugins) |l| {
        try w.print("plugins {s}:", .{l.kind.name});
        for (l.entries, 0..) |e, i| try w.print("{s} {s} {s}", .{ if (i == 0) "" else ",", try e.target.text(a), @tagName(e.how) });
        try w.writeAll("\n");
    }
    for (node.uses) |u| {
        try w.print("uses {s}:", .{u.kind.name});
        for (u.deps, 0..) |d, i| try w.print("{s} {s}", .{ if (i == 0) "" else ",", try d.label.text(a) });
        try w.writeAll("\n");
    }
    try w.writeAll("deps:");
    for (node.deps, 0..) |d, i| try w.print("{s} {s}", .{ if (i == 0) "" else ",", try d.label.text(a) });
    return std.mem.replaceOwned(u8, a, out.written(), linux, "{L}");
}

/// The text of the Linux platform's configuration, which `describe` writes `{L}`.
fn linuxText(repo: *kit.Repo, g: *config.Graph, a: Allocator) ![]const u8 {
    return (try config.platform.configurationOf(g, try kit.label(repo, a, "//cfg:linux_x86_64"))).text(a);
}

fn configure(repo: *kit.Repo, g: *config.Graph, a: Allocator, target: []const u8) !*const config.configured.Node {
    const n = try g.node(try kit.label(repo, a, target));
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.targetConfiguration(g, n, try kit.label(repo, a, "//cfg:linux_x86_64"));
    var targets = config.configured.Targets.init(g);
    return (try targets.requested(n, cfg, .named)).?;
}

/// Expects `describe(target)` to be `want`; and, with allocations refused (kit `sweepRuns`), an error or `want`.
fn expect(target: []const u8, want: []const u8) !void {
    const Run = struct {
        target: []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = describe(a, r.target) catch |e| {
                if (refused and e == error.OutOfMemory) return;
                return e;
            };
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try kit.sweepRuns(Run{ .target = target, .want = want }, Run.run);
}

test "plugins: a plugin pushed through two levels arrives once, as an exec_dep of the target that uses its kind (defect: a plugin twice)" {
    // `pm` gives `impl` directly; `a` and `b` pull and push it; `top` pulls it from `b` and from `a` and keeps it once.
    try expect("//pkg:top",
        \\plugins K: root//pkg:impl no_propagate
        \\plugins L: root//pkg:l_impl no_propagate
        \\uses K: root//pkg:impl ({L})
        \\uses L: root//pkg:l_impl ({L})
        \\deps: root//pkg:b ({L}), root//pkg:a ({L}), root//pkg:lpm ({L}), root//pkg:impl ({L}), root//pkg:l_impl ({L})
    );
    try expect("//pkg:b",
        \\plugins K: root//pkg:impl propagate
        \\uses K: root//pkg:impl ({L})
        \\deps: root//pkg:a ({L}), root//pkg:pm ({L}), root//pkg:lpm ({L}), root//pkg:impl ({L})
    );
    try expect("//pkg:pm",
        \\plugins K: root//pkg:impl direct
        \\deps:
    );
}

test "plugins: a rule that uses no kind gets no plugin dependency, whatever its lists hold (defect: plugins given without uses_plugins)" {
    try expect("//pkg:blind",
        \\plugins K: root//pkg:impl propagate
        \\deps: root//pkg:b ({L})
    );
}

test "plugins: a plugin pulled only stops at the target that pulled it" {
    try expect("//pkg:stop",
        \\plugins K: root//pkg:other no_propagate
        \\uses K: root//pkg:other ({L})
        \\uses L:
        \\deps: root//pkg:pm2 ({L}), root//pkg:other ({L})
    );
    try expect("//pkg:past_stop",
        \\uses K:
        \\deps: root//pkg:stop ({L})
    );
}

test "plugins: plugins.All pulls and pushes every kind; a kind no attribute pulls is not pulled" {
    try expect("//pkg:everything",
        \\plugins K: root//pkg:impl propagate
        \\uses L:
        \\deps: root//pkg:b ({L})
    );
    try expect("//pkg:with_l",
        \\plugins L: root//pkg:l_impl propagate
        \\uses L: root//pkg:l_impl ({L})
        \\deps: root//pkg:lpm ({L}), root//pkg:l_impl ({L})
    );
    // An `attrs.option` that holds None gives no plugin; and `lib` pulls K only, so the L plugin of `lpm` stays behind (`b` has none).
    try expect("//pkg:empty",
        \\uses K:
        \\deps: root//pkg:none ({L})
    );
}

test "plugins: a plugin given directly and pulled too stays direct, plugins in a dict, a tuple and a one_of are read, in their order" {
    try expect("//pkg:both",
        \\plugins K: root//pkg:impl direct, root//pkg:other no_propagate
        \\uses K: root//pkg:impl ({L}), root//pkg:other ({L})
        \\deps: root//pkg:pm ({L}), root//pkg:pm2 ({L}), root//pkg:impl ({L}), root//pkg:other ({L})
    );
}

test "plugins: a plugin that is also an exec_dep of an attribute is one dependency" {
    try expect("//pkg:tool_too",
        \\plugins K: root//pkg:impl no_propagate
        \\uses K: root//pkg:impl ({L})
        \\deps: root//pkg:a ({L}), root//pkg:impl ({L})
    );
}

test "plugins: a plugin dependency on a toolchain rule is refused, where it is given and wherever it would be pulled" {
    try expect("//pkg:bad", "error: Plugin dep `root//pkg:tcx` is a toolchain rule");
    try expect("//pkg:via_bad", "error: Plugin dep `root//pkg:tcx` is a toolchain rule");
}

test "plugins: a plugin dependency on a toolchain rule is refused in a list, a tuple, a dict's key and value and a one_of, and one on no target (defect: a plugin dependency in a container not read)" {
    for ([_][]const u8{ "//pkg:in_list", "//pkg:in_tuple", "//pkg:in_key", "//pkg:in_value", "//pkg:in_one_of" }) |target|
        try expect(target, "error: Plugin dep `root//pkg:tcx` is a toolchain rule");
    try expect("//pkg:unknown", "error: Unknown target `nowhere` from package `root//pkg`.");
}

test "plugins: a dependency named by attributes that pull a kind only and one that pushes it pushes it, and a plugin pulled only and then pushed is pushed (defect: the first way a plugin came kept)" {
    try expect("//pkg:thrice",
        \\plugins K: root//pkg:impl propagate
        \\uses K: root//pkg:impl ({L})
        \\deps: root//pkg:a ({L}), root//pkg:impl ({L})
    );
    try expect("//pkg:stronger",
        \\plugins K: root//pkg:impl propagate
        \\uses K: root//pkg:impl ({L})
        \\deps: root//pkg:a ({L}), root//pkg:b ({L}), root//pkg:impl ({L})
    );
}

test "plugins: a plugin of two kinds the rule uses is one dependency" {
    try expect("//pkg:two_kinds",
        \\plugins K: root//pkg:impl no_propagate
        \\plugins L: root//pkg:impl no_propagate
        \\uses K: root//pkg:impl ({L})
        \\uses L: root//pkg:impl ({L})
        \\deps: root//pkg:pm ({L}), root//pkg:lpm_impl ({L}), root//pkg:impl ({L})
    );
}

test "plugins: a plugin dependency the target cannot see is refused with Buck2's text, whatever kinds its rule uses; one pulled from a dependency is not checked (defect: plugin dependencies left out of the visibility check)" {
    try expect("//pkg:hidden_pm", "error: `root//vis:private` is not visible to `root//pkg:hidden_pm` (run `buck2 uquery --output-attribute visibility root//vis:private` to check the visibility)");
    try expect("//pkg:pulls_hidden",
        \\plugins K: root//vis:private propagate
        \\uses K: root//vis:private ({L})
        \\deps: root//vis:pub_pm ({L}), root//vis:private ({L})
    );
}

test "plugins: a plugin of a kind the rule uses is an exec_dep among the kinds of its dependencies, once (defect: a plugin given no kind)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs_bzl }, .{ "pkg/RULES", build }, .{ "vis/RULES", vis_build } };
    var repo = try kit.Repo.init(a, &files, rules_text);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const two = try configure(&repo, &g, a, "//pkg:two_kinds");
    const DepKind = std.meta.Elem(@TypeOf(two.dep_kinds));
    try t.expectEqualSlices(DepKind, &.{ .dep, .dep, .exec_dep }, two.dep_kinds);
    try t.expectEqual(two.deps.len, two.dep_kinds.len);
    try t.expectEqualSlices(DepKind, &.{ .dep, .exec_dep }, (try configure(&repo, &g, a, "//pkg:tool_too")).dep_kinds);
}

/// Expects `describe(target)` to be an error holding `part`.
fn expectRefusedWith(target: []const u8, part: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try describe(arena.allocator(), target);
    if (!std.mem.startsWith(u8, got, "error: ") or std.mem.indexOf(u8, got, part) == null) {
        std.debug.print("got `{s}`, wanted an error holding `{s}`\n", .{ got, part });
        return error.TestUnexpectedResult;
    }
}

test "plugins: a dependency that pulls plugins and is incompatible makes its target incompatible" {
    try expect("//pkg:pulls_mac", "error: root//pkg:pulls_mac ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:mac_lib\n    is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes");
}

test "plugins: a plugin incompatible with the execution platform rules that platform out, as an exec_dep does (defect: plugins left out of platform selection)" {
    try expectRefusedWith("//pkg:uses_bad", "No compatible execution platform for `root//pkg:uses_bad ({L})`:\n  Skipped root//cfg:linux_x86_64");
}

test "plugins: a toolchain configured for the execution platform it is given, a plugin it uses incompatible with that platform, rules the platform out (defect: the plugin taken as compatible)" {
    try expectRefusedWith("//pkg:uses_tc_mac", "No compatible execution platform for `root//pkg:uses_tc_mac ({L})`:\n  Skipped root//cfg:linux_x86_64");
}

test "plugins: a toolchain configured for the execution platform it is given uses its plugins configured for that platform" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs_bzl }, .{ "pkg/RULES", build }, .{ "vis/RULES", vis_build } };
    var repo = try kit.Repo.init(a, &files, rules_text);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const node = try configure(&repo, &g, a, "//pkg:uses_tc_ok");
    try t.expectEqual(@as(usize, 1), node.deps.len);
    const tc = node.deps[0];
    try t.expectEqualStrings("root//pkg:tc_ok", try tc.label.label.text(a));
    try t.expectEqual(@as(usize, 1), tc.uses.len);
    try t.expectEqual(@as(usize, 1), tc.uses[0].deps.len);
    try t.expectEqualStrings("root//pkg:impl", try tc.uses[0].deps[0].label.label.text(a));
    try t.expectEqualStrings(try linuxText(&repo, &g, a), try tc.uses[0].deps[0].label.cfg.text(a));
}

test "plugins: a forward node has the plugin lists of the target it stands for and uses no kind; that target uses its plugins" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs_bzl }, .{ "pkg/RULES", build }, .{ "vis/RULES", vis_build } };
    var repo = try kit.Repo.init(a, &files, rules_text);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const node = try configure(&repo, &g, a, "//pkg:moved");
    const actual = node.forward.?;
    try t.expectEqual(@as(usize, 1), node.plugins.len);
    try t.expectEqual(actual.plugins.ptr, node.plugins.ptr);
    try t.expectEqualStrings("root//pkg:impl", try node.plugins[0].entries[0].target.text(a));
    try t.expectEqual(config.plugins.How.propagate, node.plugins[0].entries[0].how);
    try t.expectEqual(@as(usize, 0), node.uses.len);
    try t.expectEqual(@as(usize, 1), actual.uses.len);
    try t.expectEqual(@as(usize, 1), actual.uses[0].deps.len);
}
