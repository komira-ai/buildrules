//! A target's execution platform, its `exec_dep`s and its `toolchain_dep`s (configured.zig), through `cquery` over a repository in memory
//! (the kit's `cfg/RULES`, `tool_user` and `toolchain_rule`) and through `Targets` itself.
//! Each want is written with `{L}`, `{A}` and `{M}` for the configurations of `//cfg:linux_x86_64`, `//cfg:linux_arm64` and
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
const on_mac = fx.on_mac;
const exec_build = fx.exec_build;

test "configured: an exec_dep of a target built for macOS arm64 on a Linux execution platform gets the Linux configuration" {
    // Its `attrs.dep` keeps the target's configuration. An exec_dep configured for the target's configuration would print `{M}`.
    try expectRun(exec_build, rulesWith("[\"linux\"]"), &.{ "//pkg:app", on_mac, "-a", "deps" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:app ({M})": {
        \\    "deps": [
        \\      "root//pkg:lib ({M})"
        \\    ],
        \\    "exec_deps": [
        \\      "root//pkg:tool ({L})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
}

/// Buck2's tests/core/configurations test_toolchain_overconfiguration, on the kit's platforms: `top` is built for macOS (`cat` there),
/// and its toolchain's exec_dep `base` depends on `top` again on macOS only. Linux (`dog`) is the first execution platform.
const overconfiguration_build =
    \\tool_user(name = "top", toolchain = ":tc")
    \\toolchain_rule(name = "tc", exec_deps = [":base"])
    \\tool_user(name = "base", dep = select({"//cfg:macos": ":top", "//cfg:linux": None}))
    \\
;

test "configured: a toolchain is configured with the target's execution platform, never the target's own (toolchain over-configuration)" {
    // On Linux, the first execution platform, `base` has no dependency: the toolchain is `tc (macOS) (Linux)` and its exec_dep `base`
    // is built for Linux. A toolchain configured for the target's own platform, or for each execution platform in turn, would build
    // `base` for macOS, reach `top` again, and report a cycle.
    try expectRun(overconfiguration_build, linux_then_mac, &.{ "//pkg:top", "//pkg:tc", on_mac, "-a", "toolchain", "-a", "exec_deps" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:tc ({M}) ({L})": {
        \\    "exec_deps": [
        \\      "root//pkg:base ({L})"
        \\    ],
        \\    "toolchain": null
        \\  },
        \\  "root//pkg:top ({M})": {
        \\    "exec_deps": [],
        \\    "toolchain": "root//pkg:tc ({M})"
        \\  }
        \\}
        \\err:
        \\
    );
    // With macOS first, the toolchain's exec platform is macOS: the cycle is there, and the first platform that holds is the one tried.
    try expectRefusal(overconfiguration_build, rulesWith("[\"mac\", \"linux\"]"), &.{ "//pkg:top", on_mac },
        \\Configured target cycle detected (`->` means "depends on"):
        \\  root//pkg:top ({M}) ->
        \\  root//pkg:tc ({M}) ({M}) ->
        \\  root//pkg:base ({M}) ->
        \\  root//pkg:top ({M})
    );
}

fn overconfigured(_: void, a: Allocator, refused: bool) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", overconfiguration_build ++ exec_build ++ "tool_user(name = \"twice\", deps = [\":lib\", \":lib\"], dep = \":lib\")\n" }};
    var repo = try kit.Repo.init(a, &files, linux_then_mac);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const mac = try a.create(config.Configuration);
    mac.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const top = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:top")), mac, .named)).?;
    try t.expectEqual(@as(usize, 1), top.deps.len);
    const tc = top.deps[0];
    try t.expectEqualStrings("linux", top.execution.?.name);
    try t.expectEqualStrings("linux", tc.execution.?.name);
    try t.expectEqual(@as(usize, 1), tc.deps.len);
    try t.expect(top.get("no_such_attribute") == null);
    // A dependency named twice is one dependency; a target with no exec_dep or toolchain_dep has no execution platform.
    const twice = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:twice")), mac, .pattern)).?;
    try t.expectEqual(@as(usize, 1), twice.deps.len);
    try t.expect(twice.execution == null);
    // Every allocation is made whether or not one was refused: the sweep refuses each.
    const want = [_][]const u8{ try fill(a, "root//pkg:tc ({M}) ({L})"), try fill(a, "root//pkg:base ({L})"), try fill(a, "root//pkg:tc ({M})") };
    const got = [_][]const u8{ try tc.label.text(a), try tc.deps[0].label.text(a), top.get("toolchain").?.dep.target.text };
    if (refused) return;
    for (want, got) |w, x| try t.expectEqualStrings(w, x);
}

test "configured: a toolchain_dep's node is the toolchain built with the target's execution platform, its exec_deps built for it" {
    try kit.sweepRuns({}, overconfigured);
}

const twice_build = exec_build ++ "tool_user(name = \"t\", exec_compatible_with = [\"//cfg:linux\"], exec_deps = [\":tool\"])\n";

test "configured: the execution platform chosen is the same when a platform is listed twice" {
    const want =
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:t ({M})": {
        \\    "exec_deps": [
        \\      "root//pkg:tool ({L})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    ;
    const argv = [_][]const u8{ "//pkg:t", on_mac, "-a", "exec_deps" };
    try expectRun(twice_build, rulesWith("[\"mac\", \"linux\"]"), &argv, want);
    try expectRun(twice_build, rulesWith("[\"mac\", \"linux\", \"linux_again\"]"), &argv, want);
    try expectRun(twice_build, rulesWith("[\"linux_again\", \"mac\", \"linux\"]"), &argv, want);
    // When none holds, a platform listed twice is skipped twice, for the same reason.
    const skipped = "exec_compatible_with requires `root//cfg:arm64` but it was not satisfied";
    try expectRefusal(
        exec_build ++ "tool_user(name = \"u\", exec_compatible_with = [\"//cfg:linux\", \"//cfg:arm64\"], exec_deps = [\":tool\"])\n",
        rulesWith("[\"linux\", \"linux_again\"]"),
        &.{ "//pkg:u", on_mac },
        "No compatible execution platform for `root//pkg:u ({M})`:\n  Skipped root//cfg:linux_x86_64\n    " ++ skipped ++ "\n  Skipped root//cfg:linux_x86_64\n    " ++ skipped,
    );
}

const no_platform_build =
    \\stub(name = "tool")
    \\stub(name = "arm_only", target_compatible_with = ["//cfg:is_linux_arm64"])
    \\stub(name = "uses", deps = [":arm_only"])
    \\toolchain_rule(name = "tc_arm", exec_compatible_with = ["//cfg:is_linux_arm64"])
    \\toolchain_rule(name = "tc_mac", target_compatible_with = ["//cfg:macos"])
    \\config_setting(name = "opt", values = {"mode": "opt"})
    \\config_setting(name = "dbg", values = {"mode": "dbg"})
    \\config_setting(name = "fl", values = {"flags": "-g"})
    \\tool_user(name = "t_keys", exec_compatible_with = ["//cfg:linux", "//cfg:arm64"], exec_deps = [":tool"])
    \\tool_user(name = "t_exec", exec_deps = [":arm_only"])
    \\tool_user(name = "t_trans", exec_deps = [":uses"])
    \\tool_user(name = "t_tc_key", toolchain = ":tc_arm")
    \\tool_user(name = "t_tc_inc", toolchain = ":tc_mac")
    \\tool_user(name = "t_free", exec_compatible_with = ["//cfg:is_linux_arm64"])
    \\tool_user(name = "t_opt", exec_compatible_with = ["//cfg:arm64", ":opt"], exec_deps = [":tool"])
    \\tool_user(name = "t_dbg", exec_compatible_with = [":dbg"], exec_deps = [":tool"])
    \\tool_user(name = "t_fl", exec_compatible_with = [":fl"], exec_deps = [":tool"])
    \\
;

/// Expects `target` (on Linux, execution platforms Linux then macOS) refused as having no execution platform: on Linux for `on_l`, on
/// macOS for `on_m` (each a reason, its further lines indented four).
fn expectNoPlatform(target: []const u8, on_l: []const u8, on_m: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const why = try std.mem.concat(a, u8, &.{ "No compatible execution platform for `root//pkg:", target, " ({L})`:\n  Skipped root//cfg:linux_x86_64\n    ", on_l, "\n  Skipped root//cfg:macos_arm64\n    ", on_m });
    try expectRefusal(no_platform_build, linux_then_mac, &.{ try std.mem.concat(a, u8, &.{ "//pkg:", target }), on_linux }, why);
}

test "configured: no execution platform holding is refused, naming each platform and why it was skipped" {
    // An exec_compatible_with key: the first that does not match.
    try expectNoPlatform("t_keys", "exec_compatible_with requires `root//cfg:arm64` but it was not satisfied", "exec_compatible_with requires `root//cfg:linux` but it was not satisfied");
    // An exec_dep incompatible with the platform, by its own cause and by a dependency's.
    const arm = "root//pkg:arm_only\n        is incompatible with {L} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes";
    const arm_m = "root//pkg:arm_only\n        is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes";
    try expectNoPlatform("t_exec", arm, arm_m);
    try expectNoPlatform(
        "t_trans",
        "root//pkg:uses ({L})\n        -> root//pkg:arm_only\n            is incompatible with {L} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes",
        "root//pkg:uses ({M})\n        -> root//pkg:arm_only\n            is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes",
    );
    // A toolchain whose own exec_compatible_with does not match, and a toolchain incompatible with the target's configuration.
    const tc_key = "exec_compatible_with requires `root//cfg:is_linux_arm64` but it was not satisfied";
    try expectNoPlatform("t_tc_key", tc_key, tc_key);
    const tc_inc = "root//pkg:tc_mac\n        is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes";
    try expectNoPlatform("t_tc_inc", tc_inc, tc_inc);
    // A config_setting key matches by its config values too: RULES.toml's `mode` is "opt".
    try expectNoPlatform("t_dbg", "exec_compatible_with requires `root//pkg:dbg` but it was not satisfied", "exec_compatible_with requires `root//pkg:dbg` but it was not satisfied");
    try expectRun(no_platform_build, linux_then_mac, &.{ "//pkg:t_opt", on_linux, "-a", "exec_deps" }, "exit 0\nout:\n{\n  \"root//pkg:t_opt ({L})\": {\n    \"exec_deps\": [\n      \"root//pkg:tool ({M})\"\n    ]\n  }\n}\nerr:\n");
    try expectRefusal(no_platform_build, linux_then_mac, &.{ "//pkg:t_fl", on_linux }, "config_setting `values`: the config key `flags` is a list, and a value compares one string");
    // With no execution platform in RULES.toml.
    try expectRefusal(no_platform_build, kit.rules_src, &.{ "//pkg:t_exec", on_linux }, "No compatible execution platform for `root//pkg:t_exec ({L})`: RULES.toml lists no execution_platforms");
}

test "configured: a target with no exec_dep or toolchain_dep needs no execution platform; a toolchain alone with none takes <unspecified_exec>" {
    try expectRun(no_platform_build, linux_then_mac, &.{ "//pkg:t_free", "//pkg:tc_arm", on_linux }, "exit 0\nout:\nroot//pkg:t_free ({L})\nroot//pkg:tc_arm ({L}) (<unspecified_exec>)\nerr:\n");
    // A toolchain alone that has a platform takes it.
    try expectRun(no_platform_build, linux_then_mac, &.{ "//pkg:tc_mac", on_mac }, "exit 0\nout:\nroot//pkg:tc_mac ({M}) ({L})\nerr:\n");
}

test "configured: a toolchain_dep naming a target of no toolchain rule, and a dep or exec_dep naming one of a toolchain rule, are refused" {
    const build =
        \\stub(name = "tool")
        \\toolchain_rule(name = "tc")
        \\tool_user(name = "bad_tc", toolchain = ":tool")
        \\tool_user(name = "bad_dep", deps = [":tc"])
        \\tool_user(name = "bad_exec", exec_deps = [":tc"])
        \\toolchain_rule(name = "tc_on_tc", deps = [":tc"])
        \\
    ;
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_tc", on_linux }, "Target `root//pkg:tool` was used as a toolchain_dep, but is not a toolchain rule");
    const not_dep = "Target `root//pkg:tc` was used not as a toolchain_dep, but is a toolchain rule";
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_dep", on_linux }, not_dep);
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_exec", on_linux }, not_dep);
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:tc_on_tc", on_linux }, not_dep);
}

test "configured: a dependency naming a toolchain is refused wherever it is: a dict's key or value, a tuple, a one_of; one naming no target is refused" {
    const not_dep = "Target `root//pkg:tc` was used not as a toolchain_dep, but is a toolchain rule";
    const values = [_][]const u8{ "by_name = {\"x\": \":tc\"}", "keyed = {\":tc\": \"v\"}", "pair = (\":tc\", \"s\")", "either = \":tc\"" };
    inline for (values) |v| {
        try expectRefusal("toolchain_rule(name = \"tc\")\ntool_user(name = \"t\", " ++ v ++ ")\n", linux_then_mac, &.{ "//pkg:t", on_linux }, not_dep);
    }
    try expectRefusal("tool_user(name = \"t\", by_name = {\"x\": \":missing\"})\n", linux_then_mac, &.{ "//pkg:t", on_linux }, "Unknown target `missing` from package `root//pkg`.");
}

test "configured: a toolchain's own toolchain_dep takes the execution platform the toolchain was given" {
    const build =
        \\stub(name = "tool")
        \\toolchain_rule(name = "inner", exec_deps = [":tool"])
        \\toolchain_rule(name = "outer", toolchain = ":inner")
        \\tool_user(name = "t", toolchain = ":outer")
        \\
    ;
    // `t` on macOS runs on Linux, the first platform: `outer` and, through it, `inner` are built with Linux.
    try expectRun(build, linux_then_mac, &.{ "//pkg:t", "//pkg:outer", on_mac, "-a", "toolchain" }, "exit 0\nout:\n{\n  \"root//pkg:outer ({M}) ({L})\": {\n    \"toolchain\": \"root//pkg:inner ({M})\"\n  },\n  \"root//pkg:t ({M})\": {\n    \"toolchain\": \"root//pkg:outer ({M})\"\n  }\n}\nerr:\n");
}
