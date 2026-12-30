//! A target configured with its dependencies (configured.zig), through `cquery` over a repository in memory (the kit's `cfg/RULES`) and
//! through `Targets` itself: its compatibility, its dependencies by the form they are written in, its queries and macros, cycles and
//! visibility. Its execution platform and toolchains are in configured_execution_test.zig.
//! Each want is written with `{L}`, `{A}` and `{M}` for the configurations of `//cfg:linux_x86_64`, `//cfg:linux_arm64` and
//! `//cfg:macos_arm64`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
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

/// A rule `src_user` of an `attrs.source` and a list of them; `//pkg:gen` the target they name, `//pkg:arm_only` one only Linux arm64
/// takes.
const source_files = [_][2][]const u8{
    .{ "pkg/defs.bzl", "def _impl(ctx):\n    return [DefaultInfo()]\nsrc_user = rule(impl = _impl, attrs = {\"src\": attrs.option(attrs.source(), default = None), \"srcs\": attrs.list(attrs.source(), default = [])})\n" },
    .{ "pkg/RULES",
        \\load("//pkg:defs.bzl", "src_user")
        \\stub(name = "gen")
        \\stub(name = "arm_only", target_compatible_with = ["//cfg:is_linux_arm64"])
        \\src_user(name = "u", src = ":gen", srcs = [":gen[sub]", "RULES"])
        \\src_user(name = "bad", srcs = [":arm_only"])
        \\
    },
};

test "configured: an attrs.source naming a target is a dep built for the target's configuration, printed with its configured label, and one incompatible makes its target refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = [_][]const u8{ "//pkg:u", on_mac, "-a", "src", "-a", "srcs" };
    const want = try fill(a,
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:u ({M})": {
        \\    "src": "root//pkg:gen ({M})",
        \\    "srcs": [
        \\      "root//pkg:gen[sub] ({M})",
        \\      "root//pkg/RULES"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    try t.expectEqualStrings(want, try kit.cquery(a, &source_files, linux_then_mac, &argv));
    try kit.expectCqueryWith(&source_files, linux_then_mac, &argv, want);
    // The target is a dependency of the node, a `dep`, once for the attribute and its sub-target.
    var repo = try kit.Repo.init(a, &source_files, linux_then_mac);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const mac = try a.create(config.Configuration);
    mac.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const u = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:u")), mac, .pattern)).?;
    try expectTexts(&.{try fill(a, "root//pkg:gen ({M})")}, try labelTexts(a, u.deps));
    try t.expectEqualSlices(attrs.types.DepKind, &.{.dep}, u.dep_kinds);
    const why = "root//pkg:bad ({M}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:arm_only\n    is incompatible with {M} (root//cfg:is_linux_arm64 unsatisfied), check the target's compatibility attributes";
    try t.expectEqualStrings(try fill(a, try std.mem.concat(a, u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" })), try kit.cquery(a, &source_files, linux_then_mac, &.{ "//pkg:bad", on_mac }));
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
    // A query value: each literal a dep built for the target's configuration, in the order they stand in its reprint.
    try expectTexts(&.{ a_m, b_m }, v_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep }, v.dep_kinds);
    const q = v.get("q").?.query;
    try t.expectEqualStrings("( deps(root//pkg:a) + root//pkg:b)", q.text);
    try t.expectEqual(@as(usize, 2), q.literals.len);
    try t.expectEqual(@as(usize, 7), q.literals[0].start);
    try t.expectEqual(@as(usize, 18), q.literals[0].end);
    try t.expectEqualStrings(a_m, q.literals[0].target.text);
    try t.expectEqual(@as(usize, 22), q.literals[1].start);
    try t.expectEqual(@as(usize, 33), q.literals[1].end);
    try t.expectEqualStrings(b_m, q.literals[1].target.text);
    // A query macro of an arg likewise, each macro's literals its own.
    try expectTexts(&.{ a_m, b_m }, m_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep }, m.dep_kinds);
    const parts = m.get("cmd").?.arg.parts;
    try t.expectEqualStrings(a_m, parts[0].macro.what.query.literals[0].target.text);
    try t.expectEqualStrings(b_m, parts[2].macro.what.query.literals[0].target.text);
    try t.expectEqualStrings("deps(root//pkg:a, 1)", parts[0].macro.what.query.query);
    // Each dependency once, with the kind it was first met as, the attributes in the order of their names: `tool` in the query macro
    // of `cmd` (a dep, in the target's configuration), `b` in `deps`, `tool` again as an exec_dep (in the execution platform's
    // configuration, so another node), `a` in the query (`b` met again), and the toolchain with the execution platform.
    try expectTexts(&.{ tool_m, b_m, tool_l, a_m, tc }, all_deps);
    try t.expectEqualSlices(attrs.types.DepKind, &.{ .dep, .dep, .exec_dep, .dep, .toolchain_dep }, all.dep_kinds);
}

test "configured: each target literal of an attrs.query and of a query macro is a dep configured for the target's configuration, with the kind it was met as" {
    try kit.sweepRuns({}, queryNodes);
}

test "configured: cquery prints a query attribute as its reprint, and a target whose query literal is incompatible is refused as for any dep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{.{ "pkg/RULES", query_build }};
    const got = try kit.cquery(a, &files, linux_then_mac, &.{ "//pkg:v", on_mac, "-a", "q" });
    try t.expectEqualStrings(try fill(a, "exit 0\nout:\n{\n  \"root//pkg:v ({M})\": {\n    \"q\": \"( deps(root//pkg:a) + root//pkg:b)\"\n  }\n}\nerr:\n"), got);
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

const group_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\Link = exec_group()
    \\Cc = exec_group()
    \\named = rule(impl = _impl, attrs = {"d": attrs.option(attrs.exec_dep(exec_group = Link), default = None)}, exec_groups = [Link, Cc])
    \\default_constraint = rule(impl = _impl, attrs = {"c": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])})
    \\named_constraint = rule(impl = _impl, attrs = {"c": attrs.exec_compatible_with(exec_group = Link, default = [])}, exec_groups = [Link])
    \\default_group = rule(impl = _impl, attrs = {"d": attrs.option(attrs.exec_dep(exec_group = DefaultExecGroup), default = None), "a": attrs.arg(exec_group = DefaultExecGroup, default = "")})
    \\
;

fn groupsRefusal(a: Allocator, comptime build: []const u8) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/RULES", "load(\":g.bzl\", \"default_constraint\", \"default_group\", \"named\")\n" ++ build }, .{ "pkg/g.bzl", group_bzl } };
    return kit.cqueryRefusal(a, &files, &.{ "//pkg:x", on_linux });
}

test "configured: a target whose rule declares named execution groups is refused by name, as is one with a constraint of the default group" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const named = try groupsRefusal(arena.allocator(), "named(name = \"x\")\n");
    try t.expect(std.mem.endsWith(u8, named, ": its rule declares the named execution groups `Link`, `Cc`, and named execution groups are not supported by the engine yet"));
    const constrained = try groupsRefusal(arena.allocator(), "default_constraint(name = \"x\")\n");
    try t.expect(std.mem.endsWith(u8, constrained, ": its attribute `c` is an `attrs.exec_compatible_with()` of the default execution group, which is not supported by the engine yet"));
}

test "configured: a target whose rule uses the default group alone is configured as any is" {
    const files = [_][2][]const u8{ .{ "pkg/RULES", "load(\":g.bzl\", \"default_group\")\ndefault_group(name = \"x\")\n" }, .{ "pkg/g.bzl", group_bzl } };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.cquery(arena.allocator(), &files, kit.rules_src, &.{ "//pkg:x", on_linux });
    try t.expect(std.mem.startsWith(u8, got, "exit 0\nout:\nroot//pkg:x ("));
}
