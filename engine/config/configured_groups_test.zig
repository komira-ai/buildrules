//! The named execution groups of a target (configured.zig and groups.zig; engine/analysis/docs/execution-groups.md): each group's
//! execution platform, chosen from the target's `exec_compatible_with`, the group's own `attrs.exec_compatible_with` and the group's
//! dependencies alone, and each dependency of a group built for its group's platform. Through `cquery` over a repository in memory, and
//! through `Targets` itself. Each want is written with `{L}` and `{M}` for the configurations of `//cfg:linux_x86_64` and
//! `//cfg:macos_arm64`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;
const fx = @import("configured_kit_test.zig");
const rulesWith = fx.rulesWith;
const linux_then_mac = fx.linux_then_mac;
const fill = fx.fill;
const expectRun = fx.expectRun;
const expectRefusal = fx.expectRefusal;
const on_linux = fx.on_linux;

/// The rules of the tests, in `pkg/g.bzl`: `grouped` declares the default group and the named groups `Link` and `Pack`, with an exec
/// dep in each, a toolchain and an arg in `Link`, and a constraint attribute for the default group and for `Link`; `only_named`
/// declares `Link` alone.
const groups_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\Link = exec_group()
    \\Pack = exec_group()
    \\
    \\grouped = rule(impl = _impl, attrs = {
    \\    "main": attrs.option(attrs.exec_dep(exec_group = DefaultExecGroup), default = None),
    \\    "linker": attrs.option(attrs.exec_dep(exec_group = Link), default = None),
    \\    "packers": attrs.list(attrs.exec_dep(exec_group = Pack), default = []),
    \\    "link_tc": attrs.option(attrs.toolchain_dep(exec_group = Link), default = None),
    \\    "link_cmd": attrs.arg(exec_group = Link, default = ""),
    \\    "default_with": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = []),
    \\    "link_with": attrs.exec_compatible_with(exec_group = Link, default = []),
    \\}, exec_groups = [DefaultExecGroup, Link, Pack])
    \\
    \\only_named = rule(impl = _impl, attrs = {
    \\    "linker": attrs.option(attrs.exec_dep(exec_group = Link), default = None),
    \\}, exec_groups = [Link])
    \\
;

/// The targets the groups' dependencies name: `t` runs anywhere, `mac_tool` on macOS alone, `tc` a toolchain whose exec dep is `t`.
const tools_build =
    \\load(":g.bzl", "grouped", "only_named")
    \\stub(name = "t")
    \\stub(name = "mac_tool", target_compatible_with = ["//cfg:macos"])
    \\toolchain_rule(name = "tc", exec_deps = [":t"])
    \\
;

/// Expects `cquery` over `g.bzl` and `pkg/RULES` holding `tools_build` and `build`, with RULES.toml `rules` and `argv`, to give `want`
/// (filled); also with allocations refused.
fn expectGroups(comptime build: []const u8, rules: []const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{ .{ "pkg/RULES", tools_build ++ build }, .{ "pkg/g.bzl", groups_bzl } };
    const filled = try fill(arena.allocator(), want);
    try t.expectEqualStrings(filled, try kit.cquery(arena.allocator(), &files, rules, argv));
    try kit.expectCqueryWith(&files, rules, argv, filled);
}

/// Expects the same to refuse with `why` (filled).
fn expectGroupsRefused(comptime build: []const u8, rules: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectGroups(build, rules, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

test "configured: two named groups whose constraints differ each get their own platform, and each group's exec dep is built for it" {
    // `Link` is constrained to macOS by its own attribute; `Pack` has no constraint and takes Linux, the first platform; the default
    // group's tool is built for Linux too. One target, `t`, in each group is built once for each platform its groups chose.
    try expectGroups(
        "grouped(name = \"x\", main = \":t\", linker = \":t\", packers = [\":t\"], link_with = [\"//cfg:macos\"])\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker", "-a", "packers", "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:t ({M})",
        \\    "main": "root//pkg:t ({L})",
        \\    "packers": [
        \\      "root//pkg:t ({L})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
}

test "configured: a group's dependency constrains its own group alone, never the default group or another" {
    // `mac_tool` runs on macOS alone: `Link`, which holds it, takes macOS; the default group and `Pack` keep Linux.
    try expectGroups(
        "grouped(name = \"x\", main = \":t\", linker = \":mac_tool\", packers = [\":t\"])\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker", "-a", "packers", "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:mac_tool ({M})",
        \\    "main": "root//pkg:t ({L})",
        \\    "packers": [
        \\      "root//pkg:t ({L})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    // And the other way round: the default group's tool moves the default group to macOS, and `Link` stays on Linux.
    try expectGroups(
        "grouped(name = \"x\", main = \":mac_tool\", linker = \":t\")\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker", "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:t ({L})",
        \\    "main": "root//pkg:mac_tool ({M})"
        \\  }
        \\}
        \\err:
        \\
    );
}

test "configured: the target's exec_compatible_with constrains every group; the default group's own attribute constrains it alone" {
    try expectGroups(
        "grouped(name = \"x\", exec_compatible_with = [\"//cfg:macos\"], main = \":t\", linker = \":t\", packers = [\":t\"])\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker", "-a", "packers", "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:t ({M})",
        \\    "main": "root//pkg:t ({M})",
        \\    "packers": [
        \\      "root//pkg:t ({M})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    try expectGroups(
        "grouped(name = \"x\", default_with = [\"//cfg:macos\"], main = \":t\", linker = \":t\")\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker", "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:t ({L})",
        \\    "main": "root//pkg:t ({M})"
        \\  }
        \\}
        \\err:
        \\
    );
}

test "configured: an arg's tool in a group is built for the group's platform, a location for the target's configuration" {
    try expectGroups(
        "grouped(name = \"x\", link_cmd = \"$(exe :t) $(location :t)\", link_with = [\"//cfg:macos\"])\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "link_cmd" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "link_cmd": "$(exe root//pkg:t ({M})) $(location root//pkg:t ({L}))"
        \\  }
        \\}
        \\err:
        \\
    );
}

test "configured: a group with a dependency on which no platform holds refuses the target, naming the group and each platform skipped" {
    const why = "exec_compatible_with requires `root//cfg:macos` but it was not satisfied";
    try expectGroupsRefused(
        "grouped(name = \"x\", linker = \":t\", link_with = [\"//cfg:macos\"])\n",
        rulesWith("[\"linux\", \"linux_arm\"]"),
        &.{ "//pkg:x", on_linux },
        "No compatible execution platform for `root//pkg:x ({L})` in execution group `Link`:\n  Skipped root//cfg:linux_x86_64\n    " ++ why ++ "\n  Skipped root//cfg:linux_arm64\n    " ++ why,
    );
    // An exec dep of the group that no platform runs, and no execution platform at all.
    try expectGroupsRefused(
        "grouped(name = \"x\", packers = [\":mac_tool\"])\n",
        rulesWith("[\"linux\"]"),
        &.{ "//pkg:x", on_linux },
        "No compatible execution platform for `root//pkg:x ({L})` in execution group `Pack`:\n  Skipped root//cfg:linux_x86_64\n    root//pkg:mac_tool\n        is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes",
    );
    try expectGroupsRefused(
        "grouped(name = \"x\", linker = \":t\")\n",
        kit.rules_src,
        &.{ "//pkg:x", on_linux },
        "No compatible execution platform for `root//pkg:x ({L})` in execution group `Link`: RULES.toml lists no execution_platforms",
    );
}

test "configured: a group's keys and its constraint attribute's are sorted and each kept once, so the first unsatisfied is by label" {
    // On macOS, `//cfg:x86_64` (the target's) and `//cfg:linux` (the group's) are both unsatisfied: sorted, `linux` is named.
    try expectGroupsRefused(
        "grouped(name = \"x\", exec_compatible_with = [\"//cfg:x86_64\"], linker = \":t\", link_with = [\"//cfg:linux\"])\n",
        rulesWith("[\"mac\"]"),
        &.{ "//pkg:x", on_linux },
        "No compatible execution platform for `root//pkg:x ({L})` in execution group `Link`:\n  Skipped root//cfg:macos_arm64\n    exec_compatible_with requires `root//cfg:linux` but it was not satisfied",
    );
    // A key both list is one key.
    try expectGroups(
        "grouped(name = \"x\", exec_compatible_with = [\"//cfg:linux\"], linker = \":t\", link_with = [\"//cfg:linux\", \"//cfg:linux\"])\n",
        linux_then_mac,
        &.{ "//pkg:x", on_linux, "-a", "linker" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "linker": "root//pkg:t ({L})"
        \\  }
        \\}
        \\err:
        \\
    );
}

test "configured: a group with no dependency on which no platform holds has none, and the target is configured" {
    try expectGroups(
        "grouped(name = \"x\", main = \":t\", link_with = [\"//cfg:macos\"])\n",
        rulesWith("[\"linux\"]"),
        &.{ "//pkg:x", on_linux, "-a", "main" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:x ({L})": {
        \\    "main": "root//pkg:t ({L})"
        \\  }
        \\}
        \\err:
        \\
    );
}

/// The groups of `//pkg:x`, configured for Linux over execution platforms Linux then macOS, read from `Targets`.
fn nodeGroups(_: void, a: Allocator, refused: bool) !void {
    const build = tools_build ++
        \\grouped(name = "x", main = ":mac_tool", linker = ":t", link_tc = ":tc", link_with = ["//cfg:linux"])
        \\only_named(name = "n", linker = ":t")
        \\stub(name = "plain")
        \\
    ;
    const files = [_][2][]const u8{ .{ "pkg/RULES", build }, .{ "pkg/g.bzl", groups_bzl } };
    var repo = try kit.Repo.init(a, &files, rulesWith("[\"linux\", \"mac\"]"));
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const linux = try a.create(config.Configuration);
    linux.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const x = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:x")), linux, .named)).?;
    const n = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:n")), linux, .named)).?;
    const plain = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:plain")), linux, .named)).?;
    // `Link`'s toolchain, built with `Link`'s platform, and its exec dep built for it.
    const tc = for (x.deps) |d| {
        if (std.mem.eql(u8, d.label.label.name, "tc")) break d;
    } else return error.TestUnexpectedResult;
    const want = [_][]const u8{ try fill(a, "root//pkg:tc ({L}) ({L})"), try fill(a, "root//pkg:t ({L})") };
    const got = [_][]const u8{ try tc.label.text(a), try tc.deps[0].label.text(a) };
    if (refused) return;
    // The default group runs on macOS (its tool's), `Link` on Linux (its constraint's), `Pack`, with nothing, on the first platform.
    try t.expectEqualStrings("mac", x.execution.?.name);
    try t.expectEqual(@as(usize, 2), x.groups.len);
    try t.expectEqualStrings("Link", x.groups[0].id.name);
    try t.expectEqualStrings("linux", x.groups[0].execution.?.name);
    try t.expectEqualStrings("Pack", x.groups[1].id.name);
    try t.expectEqualStrings("linux", x.groups[1].execution.?.name);
    // The dependencies: the default group's tool, `Link`'s and `Link`'s toolchain, each once.
    try t.expectEqual(@as(usize, 3), x.deps.len);
    for (want, got) |w, y| try t.expectEqualStrings(w, y);
    // A rule with `Link` alone: its default group has no dependency and no platform; a rule with no group has no groups.
    try t.expect(n.execution == null);
    try t.expectEqualStrings("linux", n.groups[0].execution.?.name);
    try t.expectEqual(@as(usize, 0), plain.groups.len);
}

test "configured: a node holds each named group in its rule's order with its platform, its dependencies each once" {
    try kit.sweepRuns({}, nodeGroups);
}
