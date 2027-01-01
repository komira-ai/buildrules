//! `attrs.configured_dep` in the configured graph (configured.zig): the dependency is built for the configuration of the platform its value
//! names, read as a platform is (platform.zig's `configurationOf`), not for the target's; the node's edge is to the dependency in that
//! configuration, and its value is the dependency's configured label; a dependency that configuration makes incompatible, a platform that is
//! not one, a toolchain rule and a dependency the target may not see are refused.

const std = @import("std");
const attrs = @import("attrs");
const kit = @import("kit_test.zig");
const ck = @import("configured_kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

const fill = ck.fill;
const on_linux = ck.on_linux;
const on_mac = ck.on_mac;

/// A rule `cd_user` of an `attrs.configured_dep`, a list of them and an `attrs.dep`.
const defs =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\cd_user = rule(impl = _impl, attrs = {
    \\    "one": attrs.option(attrs.configured_dep(), default = None),
    \\    "many": attrs.list(attrs.configured_dep(), default = []),
    \\    "plain": attrs.option(attrs.dep(), default = None),
    \\})
    \\
;

/// The targets of the tests: `b` a plain one, `arm_only` one only Linux arm64 takes, `tc` a toolchain, `//lib:private` one no other package
/// sees, and the `cd_user` targets that name them.
const build =
    \\load("//pkg:defs.bzl", "cd_user")
    \\stub(name = "b")
    \\stub(name = "arm_only", target_compatible_with = ["//cfg:is_linux_arm64"])
    \\toolchain_rule(name = "tc")
    \\cd_user(name = "u", one = (":b", "//cfg:macos_arm64"), many = [(":b[sub]", "//cfg:linux_arm64")], plain = ":b")
    \\cd_user(name = "s", one = select({"//cfg:is_linux": (":b", "//cfg:macos_arm64"), "DEFAULT": (":b", "//cfg:linux_arm64")}))
    \\cd_user(name = "ok", one = (":arm_only", "//cfg:linux_arm64"))
    \\cd_user(name = "bad", one = (":arm_only", "//cfg:macos_arm64"))
    \\cd_user(name = "not_platform", one = (":b", "//cfg:is_linux"))
    \\cd_user(name = "toolchain", one = (":tc", "//cfg:macos_arm64"))
    \\cd_user(name = "hidden", one = ("//lib:private", "//cfg:macos_arm64"))
    \\
;

const files = [_][2][]const u8{
    .{ "pkg/defs.bzl", defs },
    .{ "pkg/RULES", build },
    .{ "lib/RULES", "stub(name = \"private\")\n" },
};

/// Expects `cquery` over `files` with `argv` to give `want` (filled), also with allocations refused in turn.
fn expectRun(argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const filled = try fill(a, want);
    try t.expectEqualStrings(filled, try kit.cquery(a, &files, kit.rules_src, argv));
    try kit.expectCqueryWith(&files, kit.rules_src, argv, filled);
}

/// Expects `cquery` to refuse `target` on Linux with `why` (filled).
fn expectRefusal(target: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(&.{ target, on_linux }, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

test "configured_dep: the dependency is built for the configuration of the platform the value names, whatever the target's, and printed with its configured label" {
    const want =
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:u ({C})": {
        \\    "many": [
        \\      "root//pkg:b[sub] ({A})"
        \\    ],
        \\    "one": "root//pkg:b ({M})",
        \\    "plain": "root//pkg:b ({C})"
        \\  }
        \\}
        \\err:
        \\
    ;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRun(&.{ "//pkg:u", on_linux, "-a", "one", "-a", "many", "-a", "plain" }, try std.mem.replaceOwned(u8, a, want, "{C}", "{L}"));
    try expectRun(&.{ "//pkg:u", on_mac, "-a", "one", "-a", "many", "-a", "plain" }, try std.mem.replaceOwned(u8, a, want, "{C}", "{M}"));
}

test "configured_dep: the node's edges are to the dependency in each platform's configuration and in the target's, each a dep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const linux = try a.create(config.Configuration);
    linux.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const u = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:u")), linux, .pattern)).?;
    // In the rule's order of attributes, by name: `many`, `one`, `plain`.
    const want = [_][]const u8{ "root//pkg:b ({A})", "root//pkg:b ({M})", "root//pkg:b ({L})" };
    try t.expectEqual(want.len, u.deps.len);
    for (want, u.deps) |w, d| try t.expectEqualStrings(try fill(a, w), try d.label.text(a));
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep, .dep }, u.dep_kinds);
    // The dependency in the platform's configuration is the node the platform's own configuration gives it: one node per key.
    const mac = try a.create(config.Configuration);
    mac.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const b_mac = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:b")), mac, .pattern)).?;
    try t.expectEqual(b_mac, u.deps[1]);
}

test "configured_dep: a select picks the value for the target's configuration, and the dependency is built for the platform that value names" {
    try expectRun(&.{ "//pkg:s", on_linux, "-a", "one" }, "exit 0\nout:\n{\n  \"root//pkg:s ({L})\": {\n    \"one\": \"root//pkg:b ({M})\"\n  }\n}\nerr:\n");
    try expectRun(&.{ "//pkg:s", on_mac, "-a", "one" }, "exit 0\nout:\n{\n  \"root//pkg:s ({M})\": {\n    \"one\": \"root//pkg:b ({A})\"\n  }\n}\nerr:\n");
}

test "configured_dep: a dependency the platform's configuration takes is built on any target platform, and one it makes incompatible makes the target refused" {
    try expectRun(&.{ "//pkg:ok", on_mac, "-a", "one" }, "exit 0\nout:\n{\n  \"root//pkg:ok ({M})\": {\n    \"one\": \"root//pkg:arm_only ({A})\"\n  }\n}\nerr:\n");
    try expectRefusal("//pkg:bad", "root//pkg:bad ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:arm_only\n    is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes");
}

test "configured_dep: a platform that is not a platform() target, a toolchain rule as the dependency and a dependency the target may not see are refused with Buck2's texts" {
    try expectRefusal("//pkg:not_platform", "Expected `root//cfg:is_linux` to be a `platform()` target, but it had no `PlatformInfo` provider.");
    try expectRefusal("//pkg:toolchain", "Target `root//pkg:tc` was used not as a toolchain_dep, but is a toolchain rule");
    try expectRefusal("//pkg:hidden", "`root//lib:private` is not visible to `root//pkg:hidden` (run `buck2 uquery --output-attribute visibility root//lib:private` to check the visibility)");
}
