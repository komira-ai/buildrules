//! Transitions applied (transition.zig) and the configured graph they make (configured.zig, cquery.zig): the transitions this
//! repository's rules use and the shape a downstream repository's release rules use, carried here as fixtures; an outgoing
//! `transition_dep`, a split one, a rule's incoming transition and its forward node; and a transition that returns its input. What a
//! transition reads is in transition_reads_test.zig, and what is refused in transition_refusals_test.zig.
//! Each want is written with `{L}`, `{A}` and `{M}` for the kit's platforms and `{LM}`, `{LA}`, `{LMA}` for the configurations the
//! fixtures give on `{L}` (`fill`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
const t = std.testing;
const fx = @import("transition_kit_test.zig");
const matrix_impl = fx.matrix_impl;
const with_impl = fx.with_impl;
const rule_impl = fx.rule_impl;
const atRule = fx.atRule;
const at_build = fx.at_build;
const on_linux = fx.on_linux;
const fill = fx.fill;
const expectRun = fx.expectRun;
const sweepOn = fx.sweepOn;
const deps = fx.deps;
const split_defs = fx.split_defs;
const moved_defs = fx.moved_defs;
const moved_build = fx.moved_build;

/// rules/matrix.bzl's `_macos_impl` (its `macos_at` cell): the OS and the CPU replaced, tagged once.
const macos_impl =
    \\def _macos_impl(platform, refs):
    \\    os = refs.os[ConstraintValueInfo]
    \\    cpu = refs.cpu[ConstraintValueInfo]
    \\    constraints = dict(platform.configuration.constraints)
    \\    constraints[os.setting.label] = os
    \\    constraints[cpu.setting.label] = cpu
    \\    tag = "+macos_aarch64"
    \\    label = platform.label if tag in platform.label else platform.label + tag
    \\    return PlatformInfo(
    \\        label = label,
    \\        configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values),
    \\    )
    \\
;

/// The shape of a downstream repository's release rules: the platform a ref names, returned as it is.
const referenced_impl =
    \\def _darwin_arm64_impl(platform, refs):
    \\    return refs.darwin_arm64[PlatformInfo]
    \\
;

const on_arm = "--target-platforms=//cfg:linux_arm64";

test "transition fixture: rules/matrix.bzl's _impl builds a transition_dep with one constraint value replaced, its label tagged once" {
    try expectRun(atRule(matrix_impl ++ "TR = transition(impl = _impl, refs = {\"value\": \"//cfg:macos\"})\n"), at_build, &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{LM}"));
    try sweepOn(atRule(matrix_impl ++ "TR = transition(impl = _impl, refs = {\"value\": \"//cfg:macos\"})\n"), at_build, "//pkg:a");
}

test "transition fixture: ci/build_setting.bzl's _with builds a transition_dep with one constraint value replaced, its label tagged once" {
    try expectRun(atRule(with_impl ++ "TR = transition(impl = _with, refs = {\"value\": \"//cfg:arm64\"})\n"), at_build, &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{LA}"));
}

test "transition fixture: rules/matrix.bzl's _macos_impl replaces the OS and the CPU" {
    try expectRun(atRule(macos_impl ++ "TR = transition(impl = _macos_impl, refs = {\"cpu\": \"//cfg:arm64\", \"os\": \"//cfg:macos\"})\n"), at_build, &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{LMA}"));
}

test "transition fixture: a transition that returns the platform a ref names builds the dependency in that platform's configuration" {
    try expectRun(atRule(referenced_impl ++ "TR = transition(impl = _darwin_arm64_impl, refs = {\"darwin_arm64\": \"//cfg:macos_arm64\"})\n"), at_build, &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{M}"));
}

const split_build = "load(\":defs.bzl\", \"sp\")\nsp(name = \"s\", dep = \":b\", deps = [\":b\", \":c\"])\nstub(name = \"b\")\nstub(name = \"c\")\n";

test "transition: a split transition yields one configured dependency per key, a dict of each key to it" {
    try expectRun(split_defs, split_build, &.{ "//pkg:s", on_arm, "-a", "dep" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:s ({A})": {
        \\    "dep": {
        \\      "linux": "root//pkg:b ({L})",
        \\      "mac": "root//pkg:b ({M})"
        \\    },
        \\    "deps": [
        \\      {
        \\        "linux": "root//pkg:b ({L})",
        \\        "mac": "root//pkg:b ({M})"
        \\      },
        \\      {
        \\        "linux": "root//pkg:c ({L})",
        \\        "mac": "root//pkg:c ({M})"
        \\      }
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    try sweepOn(split_defs, split_build, "//pkg:s");
}

test "transition: a rule's incoming transition makes a forward node, which cquery prints with the target it moved to" {
    try expectRun(moved_defs, moved_build, &.{ "//pkg:m", on_linux }, "exit 0\nout:\nroot//pkg:m ({L})\nroot//pkg:m ({LM})\nerr:\n");
    // The forward node has `actual`; the target it moved to has none.
    try expectRun(moved_defs, moved_build, &.{ "//pkg:m", on_linux, "-a", "actual" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:m ({L})": {
        \\    "actual": "root//pkg:m ({LM})"
        \\  },
        \\  "root//pkg:m ({LM})": {}
        \\}
        \\err:
        \\
    );
    // The forward node has the attributes of the target it moved to, whose dependencies are built in its configuration.
    try expectRun(moved_defs, moved_build, &.{ "//pkg:m", on_linux, "-a", "deps" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:m ({L})": {
        \\    "deps": [
        \\      "root//pkg:b ({LM})"
        \\    ]
        \\  },
        \\  "root//pkg:m ({LM})": {
        \\    "deps": [
        \\      "root//pkg:b ({LM})"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    // A target that depends on it names the forward node.
    try expectRun(moved_defs, moved_build, &.{ "//pkg:user", on_linux, "-a", "deps" }, "exit 0\nout:\n{\n  \"root//pkg:user ({L})\": {\n    \"deps\": [\n      \"root//pkg:m ({L})\"\n    ]\n  }\n}\nerr:\n");
    try sweepOn(moved_defs, moved_build, "//pkg:user");
}

test "transition: ctargets prints the target a forward node stands for, not the node (Buck2's unwrap_forward)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", moved_defs }, .{ "pkg/RULES", moved_build }, .{ "pkg/f.txt", "" } };
    try kit.expectCtargets(&files, &.{ "//pkg:m", on_linux }, try fill(a, "exit 0\nout:\nroot//pkg:m ({LM})\nerr:\n"));
    // A target without a transition is printed as itself; the targets are in the order of their names, not of the patterns.
    try kit.expectCtargets(&files, &.{ "//pkg:user", "//pkg:m", on_linux }, try fill(a, "exit 0\nout:\nroot//pkg:m ({LM})\nroot//pkg:user ({L})\nerr:\n"));
}

test "transition: one that returns its input is a no-op: no forward node, and the dependency in the target's own configuration" {
    const defs = rule_impl ++
        \\TR = transition(impl = lambda platform, refs: platform, refs = {})
        \\same = rule(impl = _r, attrs = {}, cfg = TR)
        \\at = rule(impl = _r, attrs = {"deps": attrs.list(attrs.transition_dep(cfg = TR), default = [])})
        \\
    ;
    const build = "load(\":defs.bzl\", \"at\", \"same\")\nsame(name = \"s\")\nat(name = \"a\", deps = [\":b\"])\nstub(name = \"b\")\n";
    try expectRun(defs, build, &.{ "//pkg:s", on_linux }, "exit 0\nout:\nroot//pkg:s ({L})\nerr:\n");
    try expectRun(defs, build, &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{L}"));
}

test "transition: Buck2's diff of two configurations: the labels, then each setting whose value differs, in Buck2's order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    const os = try kit.label(&repo, a, "//cfg:os");
    const cpu = try kit.label(&repo, a, "//cfg:cpu");
    const linux = try kit.label(&repo, a, "//cfg:linux");
    const macos = try kit.label(&repo, a, "//cfg:macos");
    const arm = try kit.label(&repo, a, "//cfg:arm64");
    const x = try config.Configuration.of(a, "p", &.{ .{ .setting = os, .value = linux }, .{ .setting = cpu, .value = arm } });
    const y = try config.Configuration.of(a, "q", &.{.{ .setting = os, .value = macos }});
    try t.expectEqualStrings("- label: p\n+ label: q\n- constraint: root//cfg:cpu -> root//cfg:arm64\n- constraint: root//cfg:os -> root//cfg:linux\n+ constraint: root//cfg:os -> root//cfg:macos\n", try config.transition.diff(a, &x, &y));
    // A setting on one side only, after every setting of the other: each side runs out first once.
    const c = try config.Configuration.of(a, "q", &.{.{ .setting = cpu, .value = arm }});
    try t.expectEqualStrings("- constraint: root//cfg:cpu -> root//cfg:arm64\n+ constraint: root//cfg:os -> root//cfg:macos\n", try config.transition.diff(a, &c, &y));
    try t.expectEqualStrings("+ constraint: root//cfg:cpu -> root//cfg:arm64\n- constraint: root//cfg:os -> root//cfg:macos\n", try config.transition.diff(a, &y, &c));
    try t.expectEqualStrings("- label: q\n+ label: p\n+ constraint: root//cfg:cpu -> root//cfg:arm64\n- constraint: root//cfg:os -> root//cfg:macos\n+ constraint: root//cfg:os -> root//cfg:linux\n", try config.transition.diff(a, &y, &x));
}

const kinds_defs = moved_defs ++ "at = rule(impl = _r, attrs = {\"deps\": attrs.list(attrs.transition_dep(cfg = TR), default = [])})\n";

const kinds_build =
    \\load(":defs.bzl", "at", "moved")
    \\moved(name = "m", deps = [":b"])
    \\at(name = "x", deps = [":b"])
    \\stub(name = "b")
    \\
;

fn dependencyKinds(a: Allocator) !void {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", kinds_defs }, .{ "pkg/RULES", kinds_build }, .{ "pkg/f.txt", "" } };
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var ts = config.configured.Targets.init(&g);
    const linux = try a.create(config.Configuration);
    linux.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const m = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:m")), linux, .pattern)).?;
    const x = (try ts.requested(try g.node(try kit.label(&repo, a, "//pkg:x")), linux, .pattern)).?;
    // A forward node's one dependency, the target it moved to, is a dep.
    try t.expect(m.forward != null);
    try t.expectEqual(@as(usize, 1), m.deps.len);
    try t.expectEqual(m.forward.?, m.deps[0]);
    try t.expectEqualSlices(attrs.types.DepKind, &.{.dep}, m.dep_kinds);
    // A transition dependency is a dep too.
    try t.expectEqual(@as(usize, 1), x.deps.len);
    try t.expectEqualSlices(attrs.types.DepKind, &.{.dep}, x.dep_kinds);
}

test "transition: a forward node's dependency and a transition_dep are of the kind dep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try dependencyKinds(arena.allocator());
}

test "transition: a platform of a constraint with a default keeps the default when a transition returns it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs = rule_impl ++
        \\def _to(platform, refs):
        \\    return refs.p[PlatformInfo]
        \\TR = transition(impl = _to, refs = {"p": "//pkg:p"})
        \\t = rule(impl = _r, attrs = {}, cfg = TR)
        \\
    ;
    const build = kit.constraint_load ++
        \\load(":defs.bzl", "t")
        \\constraint(name = "os", values = ["linux", "macos"], default = "linux")
        \\platform(name = "p", constraint_values = [":os[macos]"])
        \\t(name = "t")
        \\
    ;
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build }, .{ "pkg/c.bzl", kit.constraint_bzl } };
    const argv = [_][]const u8{ "//pkg:t", on_linux };
    const got = try kit.cquery(a, &files, kit.rules_src, &argv);
    try kit.expectCquery(&files, &argv, got);
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    const os = try kit.label(&repo, a, "//pkg:os");
    var macos = os;
    macos.sub = &.{"macos"};
    var linux = os;
    linux.sub = &.{"linux"};
    const p = try config.Configuration.of(a, "root//pkg:p", &.{.{ .setting = os, .value = macos, .default = linux }});
    const needle = try std.fmt.allocPrint(a, "root//pkg:t ({s})", .{try p.text(a)});
    try t.expect(std.mem.indexOf(u8, got, needle) != null);
    try t.expect(std.mem.startsWith(u8, got, "exit 0\n"));
}
