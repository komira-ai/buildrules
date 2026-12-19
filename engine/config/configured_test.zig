//! A target configured with its dependencies (configured.zig): its compatibility, its execution platform, its `exec_dep`s and
//! `toolchain_dep`s, through `cquery` over a repository in memory (the kit's `cfg/RULES`, `tool_user` and `toolchain_rule`), and through
//! `Targets` itself. Each want is written with `{L}`, `{A}` and `{M}` for the configurations of `//cfg:linux_x86_64`, `//cfg:linux_arm64`
//! and `//cfg:macos_arm64`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
const t = std.testing;

/// The platforms of RULES.toml these tests name: `linux_again` is a second name of `linux`'s target.
const platforms_toml =
    \\
    \\[platforms]
    \\linux = "root//cfg:linux_x86_64"
    \\linux_again = "root//cfg:linux_x86_64"
    \\linux_arm = "root//cfg:linux_arm64"
    \\mac = "root//cfg:macos_arm64"
    \\
;

/// RULES.toml with `execution_platforms = <list>` (a TOML array) and the platforms above.
fn rulesWith(comptime list: []const u8) []const u8 {
    // execution_platforms is a top-level key: it goes before the first table of RULES.toml.
    return "execution_platforms = " ++ list ++ "\n" ++ kit.rules_src ++ platforms_toml;
}

const linux_then_mac = rulesWith("[\"linux\", \"mac\"]");

/// `text` with `{L}`, `{A}` and `{M}` replaced by the configurations of the kit's platforms, as Buck2 prints them (`label#hash`).
fn fill(a: Allocator, text: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var out = text;
    for ([_][2][]const u8{ .{ "{L}", "//cfg:linux_x86_64" }, .{ "{A}", "//cfg:linux_arm64" }, .{ "{M}", "//cfg:macos_arm64" } }) |p| {
        const c = try config.platform.configurationOf(&g, try kit.label(&repo, a, p[1]));
        out = try std.mem.replaceOwned(u8, a, out, p[0], try c.text(a));
    }
    return out;
}

/// Expects `cquery` over `files` (`pkg/RULES` holding `build`) and RULES.toml `rules` with `argv` to give `want` (filled), as the kit
/// joins it; also run with allocations refused (kit `expectCqueryWith`).
fn expectRun(build: []const u8, rules: []const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    const filled = try fill(arena.allocator(), want);
    const got = try kit.cquery(arena.allocator(), &files, rules, argv);
    try t.expectEqualStrings(filled, got);
    try kit.expectCqueryWith(&files, rules, argv, filled);
}

/// Expects `cquery` to refuse with `why` (filled).
fn expectRefusal(build: []const u8, rules: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(build, rules, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

const on_linux = "--target-platforms=//cfg:linux_x86_64";
const on_mac = "--target-platforms=//cfg:macos_arm64";

const incompatible_build =
    \\stub(name = "ok")
    \\stub(name = "mac_only", target_compatible_with = ["//cfg:macos"])
    \\
;

test "configured: an incompatible target reached through a pattern is skipped with a note, and the pattern's other targets printed" {
    try expectRun(incompatible_build, kit.rules_src, &.{ "//pkg:", on_linux }, "exit 0\nout:\nroot//pkg:ok ({L})\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:mac_only ({L})\n");
}

test "configured: cquery leaves out an incompatible target it was given by name, as buck2 cquery does" {
    try expectRun(incompatible_build, kit.rules_src, &.{ "//pkg:mac_only", on_linux }, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:mac_only ({L})\n");
}

fn namedIncompatible(_: void, a: Allocator, refused: bool) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", incompatible_build ++ "stub(name = \"si\", out = select({\"//cfg:is_linux\": select_incompatible(\"never on linux\"), \"DEFAULT\": \"\"}))\n" }};
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const want = try fill(a, "root//pkg:mac_only\n    is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes");
    const mac_only = try g.node(try kit.label(&repo, a, "//pkg:mac_only"));
    // Of a pattern, it is left out; named by a command that builds it, it is refused with its reason.
    try t.expect(try ts.requested(mac_only, cfg, .pattern) == null);
    try expectRefused(ts.requested(mac_only, cfg, .named));
    if (!refused) try t.expectEqualStrings(want, g.message);
    const si = try g.node(try kit.label(&repo, a, "//pkg:si"));
    try expectRefused(ts.requested(si, cfg, .named));
    if (!refused) try t.expectEqualStrings("root//pkg:si\n    is incompatible: select resolved to select_incompatible(): never on linux", g.message);
    // A compatible target named is its node. (Every allocation is made whether or not one was refused: the sweep refuses each.)
    const ok = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:ok")), cfg, .named)).?;
    const ok_want = try fill(a, "root//pkg:ok ({L})");
    const ok_got = try ok.label.text(a);
    if (!refused) try t.expectEqualStrings(ok_want, ok_got);
}

test "configured: an incompatible target named by a command that builds it is refused with Buck2's reason" {
    try kit.sweepRuns({}, namedIncompatible);
}

fn expectRefused(r: anytype) !void {
    if (r) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
}

const dependents_build =
    \\stub(name = "mac_only", target_compatible_with = ["//cfg:macos"])
    \\stub(name = "mid", deps = [":mac_only"])
    \\stub(name = "top", deps = [":mid"])
    \\stub(name = "mac_or_arm", compatible_with = ["//cfg:macos", "//cfg:arm64"])
    \\stub(name = "on_mac_or_arm", deps = [":mac_or_arm"])
    \\stub(name = "si", out = select({"//cfg:is_linux": select_incompatible("never on linux"), "DEFAULT": ""}))
    \\stub(name = "on_si", deps = [":si"])
    \\stub(name = "both", target_compatible_with = ["//cfg:macos"], deps = [":mid"])
    \\
;

test "configured: a target depending on an incompatible target is refused naming the transitive dep whose cause it is" {
    const why = "root//pkg:mac_only\n    is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes";
    try expectRefusal(dependents_build, kit.rules_src, &.{ "//pkg:top", on_linux }, "root//pkg:top ({L}) does not pass compatibility check (will be error in future) because its transitive dep " ++ why);
    // Through a pattern too: the first target of the package that depends on one is refused.
    try expectRefusal(dependents_build, kit.rules_src, &.{ "//pkg:", on_linux }, "root//pkg:mid ({L}) does not pass compatibility check (will be error in future) because its transitive dep " ++ why);
    // A compatible_with none of whose keys matches names its first key.
    try expectRefusal(dependents_build, kit.rules_src, &.{ "//pkg:on_mac_or_arm", on_linux }, "root//pkg:on_mac_or_arm ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:mac_or_arm\n    is incompatible with {L} (root//cfg:macos unsatisfied), check the target's compatibility attributes");
    try expectRefusal(dependents_build, kit.rules_src, &.{ "//pkg:on_si", on_linux }, "root//pkg:on_si ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:si\n    is incompatible: select resolved to select_incompatible(): never on linux");
    // A target incompatible by its own cause is left out before its dependencies are read.
    try expectRun(dependents_build, kit.rules_src, &.{ "//pkg:both", on_linux }, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:both ({L})\n");
    // On the platform where each is compatible, each is printed.
    try expectRun(dependents_build, kit.rules_src, &.{ "//pkg:top", "//pkg:on_si", on_mac }, "exit 0\nout:\nroot//pkg:on_si ({M})\nroot//pkg:top ({M})\nerr:\n");
}

test "configured: an incompatible dependency in a list, an option, a dict's key or value, or a one_of makes its target refused" {
    const why = "root//pkg:t ({M}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:arm_only\n    is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes";
    const values = [_][]const u8{ "deps = [\":arm_only\"]", "dep = \":arm_only\"", "by_name = {\"x\": \":arm_only\"}", "keyed = {\":arm_only\": \"v\"}", "either = \":arm_only\"" };
    inline for (values) |v| {
        const build = "stub(name = \"arm_only\", target_compatible_with = [\"//cfg:is_linux_arm64\"])\ntool_user(name = \"t\", " ++ v ++ ")\n";
        try expectRefusal(build, kit.rules_src, &.{ "//pkg:t", on_mac }, why);
    }
}

const exec_build =
    \\stub(name = "tool")
    \\stub(name = "lib")
    \\stub(name = "lib2")
    \\tool_user(name = "app", deps = [":lib"], exec_deps = [":tool"])
    \\
;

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

test "configured: a dependency in a dict, a tuple, a one_of or naming a sub-target is printed as its configured label" {
    const build = exec_build ++ "tool_user(name = \"c\", by_name = {\"x\": \":lib\"}, keyed = {\":lib2\": \"v\"}, either = \":lib\", pair = (\":tool\", \"s\"), deps = [\":lib[sub]\"])\n";
    try expectRun(build, rulesWith("[\"linux\"]"), &.{ "//pkg:c", on_mac, "-a", "by_name", "-a", "keyed", "-a", "either", "-a", "pair", "-a", "deps" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:c ({M})": {
        \\    "by_name": {
        \\      "x": "root//pkg:lib ({M})"
        \\    },
        \\    "deps": [
        \\      "root//pkg:lib[sub] ({M})"
        \\    ],
        \\    "either": "root//pkg:lib ({M})",
        \\    "exec_deps": [],
        \\    "keyed": {
        \\      "root//pkg:lib2 ({M})": "v"
        \\    },
        \\    "pair": [
        \\      "root//pkg:tool ({L})",
        \\      "s"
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

test "configured: the target of each macro of an attrs.arg is a dependency of the macro's kind, printed with its configured label" {
    // `$(exe)` and `$(location_exec)` name exec_deps, built for Linux, the execution platform; `$(location)`, `$(exe_target)` and a keyed
    // placeholder name deps, built for the target's macOS; `$(location_toolchain)` the toolchain, built for macOS with Linux.
    const build =
        \\stub(name = "tool")
        \\stub(name = "lib")
        \\stub(name = "lib2")
        \\toolchain_rule(name = "tc")
        \\stub(name = "m", cmd = "$(exe :tool) $(location :lib) $(location_exec :lib2) $(exe_target :tool) $(flags :lib x) $(location_toolchain :tc) $(cc) $(source RULES)")
        \\stub(name = "plain", cmd = "$(cc)")
        \\
    ;
    try expectRun(build, linux_then_mac, &.{ "//pkg:m", on_mac, "-a", "cmd" }, "exit 0\nout:\n{\n  \"root//pkg:m ({M})\": {\n    \"cmd\": \"$(exe root//pkg:tool ({L})) $(location root//pkg:lib ({M})) $(location_exec root//pkg:lib2 ({L})) $(exe_target root//pkg:tool ({M})) $(flags root//pkg:lib ({M}) x) $(location_toolchain root//pkg:tc ({M})) $(cc) $(src RULES)\"\n  }\n}\nerr:\n");
    // A macro naming no target makes no dependency and needs no execution platform.
    try expectRun(build, linux_then_mac, &.{ "//pkg:plain", on_mac }, "exit 0\nout:\nroot//pkg:plain ({M})\nerr:\n");
}

test "configured: a macro's target of the wrong kind of rule, and one incompatible with the configuration, are refused as a dependency is" {
    const build =
        \\stub(name = "tool")
        \\toolchain_rule(name = "tc")
        \\stub(name = "arm_only", target_compatible_with = ["//cfg:is_linux_arm64"])
        \\stub(name = "bad_tc", cmd = "$(location_toolchain :tool)")
        \\stub(name = "bad_exe", cmd = "$(exe :tc)")
        \\stub(name = "bad_location", cmd = "$(location :tc)")
        \\stub(name = "bad_arm", cmd = "$(location :arm_only)")
        \\
    ;
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_tc", on_linux }, "Target `root//pkg:tool` was used as a toolchain_dep, but is not a toolchain rule");
    const not_dep = "Target `root//pkg:tc` was used not as a toolchain_dep, but is a toolchain rule";
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_exe", on_linux }, not_dep);
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_location", on_linux }, not_dep);
    try expectRefusal(build, linux_then_mac, &.{ "//pkg:bad_arm", on_mac }, "root//pkg:bad_arm ({M}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:arm_only\n    is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes");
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

test "configured: a target that reaches itself is refused naming each configured target of the cycle" {
    const build =
        \\stub(name = "a", deps = [":b"])
        \\stub(name = "b", deps = [":a"])
        \\
    ;
    try expectRefusal(build, kit.rules_src, &.{ "//pkg:a", on_linux },
        \\Configured target cycle detected (`->` means "depends on"):
        \\  root//pkg:a ({L}) ->
        \\  root//pkg:b ({L}) ->
        \\  root//pkg:a ({L})
    );
}

const query_build =
    \\stub(name = "a")
    \\stub(name = "b")
    \\stub(name = "tool")
    \\toolchain_rule(name = "tc")
    \\stub(name = "arm_only", target_compatible_with = ["//cfg:is_linux_arm64"])
    \\querier(name = "v", q = "deps(:a) + :b")
    \\querier(name = "m", cmd = "$(query_outputs deps(:a, 1)) $(query_targets :b)")
    \\querier(name = "all", deps = [":b"], q = ":a + :b", cmd = "$(query_targets :tool)", exec_deps = [":tool"], toolchain = ":tc")
    \\querier(name = "inc", q = "deps(:arm_only)")
    \\querier(name = "incm", cmd = "$(query_targets :arm_only)")
    \\querier(name = "qtc", q = ":tc")
    \\querier(name = "qtcm", cmd = "$(query_targets :tc)")
    \\
;

/// The texts of the configured labels of `nodes`, in order.
fn labelTexts(a: Allocator, nodes: []const *const config.configured.Node) ![]const []const u8 {
    const out = try a.alloc([]const u8, nodes.len);
    for (nodes, out) |n, *o| o.* = try n.label.text(a);
    return out;
}

fn expectTexts(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

fn queryNodes(_: void, a: Allocator, refused: bool) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", query_build }};
    var repo = try kit.Repo.init(a, &files, linux_then_mac);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const mac = try a.create(config.Configuration);
    mac.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const v = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:v")), mac, .pattern)).?;
    const m = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:m")), mac, .pattern)).?;
    const all = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:all")), mac, .pattern)).?;
    const v_deps = try labelTexts(a, v.deps);
    const m_deps = try labelTexts(a, m.deps);
    const all_deps = try labelTexts(a, all.deps);
    // Every allocation is made whether or not one was refused: the sweep refuses each.
    const a_m = try fill(a, "root//pkg:a ({M})");
    const b_m = try fill(a, "root//pkg:b ({M})");
    const tool_m = try fill(a, "root//pkg:tool ({M})");
    const tool_l = try fill(a, "root//pkg:tool ({L})");
    const tc = try fill(a, "root//pkg:tc ({M}) ({L})");
    if (refused) return;
    // A query value: each literal a dep built for the target's configuration, in the order of the literals (by text).
    try expectTexts(&.{ a_m, b_m }, v_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep }, v.dep_kinds);
    const q = v.get("q").?.query;
    try t.expectEqualStrings("deps(:a) + :b", q.text);
    try t.expectEqual(@as(usize, 2), q.literals.len);
    try t.expectEqual(@as(usize, 5), q.literals[0].start);
    try t.expectEqual(@as(usize, 7), q.literals[0].end);
    try t.expectEqualStrings(a_m, q.literals[0].target.text);
    try t.expectEqual(@as(usize, 11), q.literals[1].start);
    try t.expectEqual(@as(usize, 13), q.literals[1].end);
    try t.expectEqualStrings(b_m, q.literals[1].target.text);
    // A query macro of an arg likewise, each macro's literals its own.
    try expectTexts(&.{ a_m, b_m }, m_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep }, m.dep_kinds);
    const parts = m.get("cmd").?.arg.parts;
    try t.expectEqualStrings(a_m, parts[0].macro.what.query.literals[0].target.text);
    try t.expectEqualStrings(b_m, parts[2].macro.what.query.literals[0].target.text);
    try t.expectEqualStrings("deps(:a, 1)", parts[0].macro.what.query.query);
    // Each dependency once, with the kind it was first met as, the attributes in the order of their names: `tool` in the query macro
    // of `cmd` (a dep, in the target's configuration), `b` in `deps`, `tool` again as an exec_dep (in the execution platform's
    // configuration, so another node), `a` in the query (`b` met again), and the toolchain with the execution platform.
    try expectTexts(&.{ tool_m, b_m, tool_l, a_m, tc }, all_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep, .exec_dep, .dep, .toolchain_dep }, all.dep_kinds);
}

test "configured: each target literal of an attrs.query and of a query macro is a dep configured for the target's configuration, with the kind it was met as" {
    try kit.sweepRuns({}, queryNodes);
}

test "configured: cquery prints a query attribute as written, and a target whose query literal is incompatible is refused as for any dep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{.{ "pkg/RULES", query_build }};
    const got = try kit.cquery(a, &files, linux_then_mac, &.{ "//pkg:v", on_mac, "-a", "q" });
    try t.expectEqualStrings(try fill(a, "exit 0\nout:\n{\n  \"root//pkg:v ({M})\": {\n    \"q\": \"deps(:a) + :b\"\n  }\n}\nerr:\n"), got);
    var repo = try kit.Repo.init(a, &files, linux_then_mac);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const mac = try a.create(config.Configuration);
    mac.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const why = "does not pass compatibility check (will be error in future) because its transitive dep root//pkg:arm_only\n    is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes";
    for ([_][]const u8{ "inc", "incm" }) |name| {
        const node = try g.node(try kit.label(&repo, a, try std.mem.concat(a, u8, &.{ "//pkg:", name })));
        try t.expectError(error.Refused, ts.requested(node, mac, .pattern));
        try t.expectEqualStrings(try fill(a, try std.mem.concat(a, u8, &.{ "root//pkg:", name, " ({M}) ", why })), g.message);
    }
    // A literal naming a toolchain target is a dep that is not a toolchain_dep, which is refused as for any dep.
    for ([_][]const u8{ "qtc", "qtcm" }) |name| {
        const node = try g.node(try kit.label(&repo, a, try std.mem.concat(a, u8, &.{ "//pkg:", name })));
        try t.expectError(error.Refused, ts.requested(node, mac, .pattern));
        try t.expectEqualStrings("Target `root//pkg:tc` was used not as a toolchain_dep, but is a toolchain rule", g.message);
    }
}

test "configured: a dependency whose visibility does not hold the target is refused with Buck2's text, and one in the target's own package, a public one and one that names it are not" {
    const files = [_][2][]const u8{
        .{ "pkg/RULES", "stub(name = \"ok_same\", deps = [\":hidden\"])\nstub(name = \"hidden\")\nstub(name = \"bad\", deps = [\"//lib:private\"])\nstub(name = \"good\", deps = [\"//lib:public\", \"//lib:named\"])\n" },
        .{ "lib/RULES", "stub(name = \"private\")\nstub(name = \"public\", visibility = [\"PUBLIC\"])\nstub(name = \"named\", visibility = [\"//pkg:good\"])\n" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try kit.expectCquery(&files, &.{ "//pkg:ok_same", on_linux }, try fill(a, "exit 0\nout:\nroot//pkg:ok_same ({L})\nerr:\n"));
    try kit.expectCquery(&files, &.{ "//pkg:good", on_linux }, try fill(a, "exit 0\nout:\nroot//pkg:good ({L})\nerr:\n"));
    try kit.expectCquery(&files, &.{ "//pkg:bad", on_linux }, "exit 1\nout:\nerr:\n`root//lib:private` is not visible to `root//pkg:bad` (run `buck2 uquery --output-attribute visibility root//lib:private` to check the visibility)\n");
}
