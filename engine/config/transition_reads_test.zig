//! What a transition's `impl` is given and reads (transition.zig): the platform, the providers of its refs, the target's attributes; a
//! `transition_dep` whose package is not loaded, or whose `cfg` is a label; and its result, computed once per graph.
//! Each want is written with `{L}`, `{A}` and `{M}` for the kit's platforms and `{LM}`, `{LA}`, `{LMA}` for the configurations the
//! fixtures give on `{L}` (`fill`).

const std = @import("std");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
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
const t_build = fx.t_build;

test "transition: impl is given the platform, the providers of each ref, and the target's attributes, each as Buck2 gives it" {
    const defs = rule_impl ++
        \\def _look(platform, refs, attrs):
        \\    s = refs.os[ConstraintSettingInfo]
        \\    checks = [
        \\        repr(s) == "ConstraintSettingInfo(label=root//cfg:os, default=None)",
        \\        (s.label.cell, s.label.package, s.label.name) == ("root", "cfg", "os"),
        \\        dir(s.label) == ["cell", "name", "package"] and not hasattr(s.label, "path"),
        \\        type(s.label) == "TargetLabel" and str(s.label) == "root//cfg:os",
        \\        refs.linux[ConstraintValueInfo].setting.label == s.label,
        \\        refs.linux[ConfigurationInfo].constraints[s.label].label == refs.linux[ConstraintValueInfo].label,
        \\        repr(refs.linux).startswith("Providers([ConstraintValueInfo(setting=ConstraintSettingInfo(label=root//cfg:os, default=None), label=root//cfg:linux), ConfigurationInfo("),
        \\        len(refs.both[ConfigurationInfo].constraints) == 2,
        \\        refs.mac[PlatformInfo].label == "root//cfg:macos_arm64",
        \\        type(platform) == "PlatformInfo" and platform.label == "root//cfg:linux_x86_64",
        \\        len(platform.configuration.constraints) == 2 and platform.configuration.values == {} and platform.configuration.root_values == {},
        \\        attrs.n == 14 and attrs.flag == True and attrs.s == "x" and attrs.choice == "red" and attrs.cmd == "c" and attrs.q == "deps(root//pkg:b)",
        \\        attrs.names == ["a", "b"] and attrs.pair == ("p", 1) and attrs.env == {"k": "v"},
        \\        attrs.dep == "root//pkg:b" and attrs.td == "root//pkg:b" and attrs.cd == "root//pkg:b" and attrs.lab == "root//pkg:b" and attrs.src_label == "root//pkg:b",
        \\        attrs.either == 3 and attrs.opt == None and attrs.missing == None,
        \\    ]
        \\    if not all(checks):
        \\        fail("check {} failed".format([i for i in range(len(checks)) if not checks[i]]))
        \\    return platform
        \\SAME = transition(impl = lambda platform, refs: platform, refs = {})
        \\LOOK = transition(
        \\    impl = _look,
        \\    refs = {"os": "//cfg:os", "linux": "//cfg:linux", "both": "//cfg:is_linux_arm64", "mac": "//cfg:macos_arm64"},
        \\    attrs = ["n", "flag", "s", "choice", "cmd", "q", "names", "pair", "env", "dep", "td", "cd", "lab", "src_label", "either", "opt", "missing"],
        \\)
        \\look = rule(impl = _r, cfg = LOOK, attrs = {
        \\    "n": attrs.int(), "flag": attrs.bool(), "s": attrs.string(), "choice": attrs.enum(["red", "blue"]), "cmd": attrs.arg(),
        \\    "q": attrs.query(), "names": attrs.list(attrs.string()), "pair": attrs.tuple(attrs.string(), attrs.int()),
        \\    "env": attrs.dict(attrs.string(), attrs.string()), "dep": attrs.dep(), "td": attrs.transition_dep(cfg = SAME), "cd": attrs.configured_dep(), "lab": attrs.label(),
        \\    "src": attrs.source(), "src_label": attrs.source(), "either": attrs.one_of(attrs.string(), attrs.int()),
        \\    "opt": attrs.option(attrs.int(), default = None),
        \\})
        \\
    ;
    const build =
        \\load(":defs.bzl", "look")
        \\look(name = "t", n = 14, flag = True, s = "x", choice = "red", cmd = "c", q = "deps(:b)", names = ["a", "b"], pair = ("p", 1),
        \\     env = {"k": "v"}, dep = ":b", td = ":b", cd = (":b", "//cfg:macos_arm64"), lab = ":b", src = "f.txt", src_label = ":b", either = 3)
        \\stub(name = "b")
        \\
    ;
    try expectRun(defs, build, &.{ "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nerr:\n");
    try sweepOn(defs, build, "//pkg:t");
}

test "transition: a transition_dep whose cfg is a label keeps its value: applying it needs the analysis of the target that gives it" {
    const defs = rule_impl ++ "at = rule(impl = _r, attrs = {\"deps\": attrs.list(attrs.transition_dep(cfg = \"//cfg:t\"), default = [])})\n";
    try expectRun(defs, at_build, &.{ "//pkg:a", on_linux, "-a", "deps" }, "exit 0\nout:\n{\n  \"root//pkg:a ({L})\": {\n    \"deps\": [\n      \"root//pkg:b\"\n    ]\n  }\n}\nerr:\n");
}

test "transition: a transition result is computed once per graph for each transition, configuration and attribute values, not per edge" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs = rule_impl ++ matrix_impl ++
        \\def _reads(platform, refs, attrs):
        \\    return _impl(platform = platform, refs = refs)
        \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos"})
        \\READS = transition(impl = _reads, refs = {"value": "//cfg:macos"}, attrs = ["n"])
        \\at = rule(impl = _r, attrs = {"deps": attrs.list(attrs.transition_dep(cfg = TR), default = [])})
        \\at_n = rule(impl = _r, attrs = {"n": attrs.int(), "deps": attrs.list(attrs.transition_dep(cfg = READS), default = [])})
        \\
    ;
    const build =
        \\load(":defs.bzl", "at", "at_n")
        \\at(name = "a1", deps = [":b", ":c"])
        \\at(name = "a2", deps = [":b"])
        \\at_n(name = "x", n = 1, deps = [":b"])
        \\at_n(name = "y", n = 1, deps = [":c"])
        \\at_n(name = "z", n = 2, deps = [":b"])
        \\stub(name = "b")
        \\stub(name = "c")
        \\
    ;
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, t.allocator);
    defer g.deinit();
    var targets = config.configured.Targets.init(&g);
    const linux = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const mac = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:macos_arm64"));
    const Step = struct { target: []const u8, cfg: *const config.Configuration, calls: usize };
    // A transition that is not split calls its impl twice: once, and once more on its output.
    const steps = [_]Step{
        .{ .target = "//pkg:a1", .cfg = &linux, .calls = 2 },
        .{ .target = "//pkg:a2", .cfg = &linux, .calls = 2 },
        .{ .target = "//pkg:a1", .cfg = &mac, .calls = 4 },
        .{ .target = "//pkg:x", .cfg = &linux, .calls = 6 },
        .{ .target = "//pkg:y", .cfg = &linux, .calls = 6 },
        .{ .target = "//pkg:z", .cfg = &linux, .calls = 8 },
    };
    for (steps) |s| {
        const n = try g.node(try kit.label(&repo, a, s.target));
        _ = (try targets.requested(n, s.cfg, .pattern)).?;
        try t.expectEqual(s.calls, g.impl_calls);
    }
}

test "transition: a ref to a config_setting gives its ConfigurationInfo, with the values it was written with and no constraint" {
    const defs = rule_impl ++
        \\def _vals(platform, refs):
        \\    c = refs.cs[ConfigurationInfo]
        \\    if c.values != {"mode": "opt"} or c.constraints != {}:
        \\        fail("values {}, constraints {}".format(c.values, c.constraints))
        \\    return platform
        \\VALS = transition(impl = _vals, refs = {"cs": "//pkg:cs"})
        \\t = rule(impl = _r, attrs = {}, cfg = VALS)
        \\
    ;
    try expectRun(defs, t_build ++ "config_setting(name = \"cs\", values = {\"mode\": \"opt\"})\n", &.{ "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nerr:\n");
    try sweepOn(defs, t_build ++ "config_setting(name = \"cs\", values = {\"mode\": \"opt\"})\n", "//pkg:t");
}

test "transition: a transition_dep in a package not yet loaded loads it, and each allocation of that refused in turn stops cleanly" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const defs = atRule(with_impl ++ "TR = transition(impl = _with, refs = {\"value\": \"//cfg:arm64\"})\n");
    const files = [_][2][]const u8{
        .{ "pkg/defs.bzl", defs },
        .{ "pkg/RULES", "load(\":defs.bzl\", \"at\")\nat(name = \"a\", deps = [\"//other:b\"])\n" },
        .{ "other/RULES", "stub(name = \"b\", visibility = [\"PUBLIC\"])\n" },
    };
    const want = "exit 0\nout:\n{\n  \"root//pkg:a ({L})\": {\n    \"deps\": [\n      \"root//other:b ({LA})\"\n    ]\n  }\n}\nerr:\n";
    try kit.expectCquery(&files, &.{ "//pkg:a", on_linux, "-a", "deps" }, try fill(arena.allocator(), want));
}

test "transition: a label's repr written to a stream with less room than its text fails with error.WriteFailed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const v = try config.transition.labelValue(&g, try kit.label(&repo, a, "//cfg:os"));
    var room: [16]u8 = undefined;
    for (0..room.len) |n| {
        var w: std.Io.Writer = .fixed(room[0..n]);
        const got = config.transition.label_kind.repr(v.host.ptr, &w, 0);
        if (n < "root//cfg:os".len) {
            try t.expectError(error.WriteFailed, got);
        } else {
            try got;
            try t.expectEqualStrings("root//cfg:os", w.buffered());
        }
    }
}

test "transition: a transition_dep whose transition reads the target's attributes builds the dependency, with allocations refused in turn" {
    const defs = rule_impl ++ matrix_impl ++
        \\def _reads(platform, refs, attrs):
        \\    return _impl(platform = platform, refs = refs)
        \\READS = transition(impl = _reads, refs = {"value": "//cfg:macos"}, attrs = ["n"])
        \\at_n = rule(impl = _r, attrs = {"n": attrs.int(), "deps": attrs.list(attrs.transition_dep(cfg = READS), default = [])})
        \\
    ;
    try expectRun(defs, "load(\":defs.bzl\", \"at_n\")\nat_n(name = \"a\", n = 1, deps = [\":b\"])\nstub(name = \"b\")\n", &.{ "//pkg:a", on_linux, "-a", "deps" }, deps("{LM}"));
}

test "transition: a transition that reads many attributes its rule does not have is given None for each, with allocations refused in turn" {
    const defs = rule_impl ++
        \\def _none(platform, refs, attrs):
        \\    if attrs.m0 != None or attrs.m199 != None:
        \\        fail("not None")
        \\    return platform
        \\MANY = transition(impl = _none, refs = {}, attrs = ["m" + str(i) for i in range(200)])
        \\t = rule(impl = _r, attrs = {}, cfg = MANY)
        \\
    ;
    try expectRun(defs, t_build, &.{ "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nerr:\n");
}

test "transition: the repr of a ref's providers written to a stream with less room than its text fails with error.WriteFailed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const os = try config.transition.labelValue(&g, try kit.label(&repo, a, "//cfg:os"));
    const p = config.providers.named("ConstraintSettingInfo");
    const setting: config.providers.Instance = .{ .provider = p, .fields = .{ .names = config.providers.fieldNames(p), .values = &.{ os, .none } } };
    const c: config.transition.Collection = .{ .label = "root//cfg:os", .items = &.{ setting.toValue(), setting.toValue() } };
    const want = "Providers([ConstraintSettingInfo(label=root//cfg:os, default=None), ConstraintSettingInfo(label=root//cfg:os, default=None)])";
    var room: [want.len]u8 = undefined;
    for (0..room.len + 1) |n| {
        var w: std.Io.Writer = .fixed(room[0..n]);
        const got = config.transition.collection_kind.repr(&c, &w, 0);
        if (n < want.len) {
            try t.expectError(error.WriteFailed, got);
        } else {
            try got;
            try t.expectEqualStrings(want, w.buffered());
        }
    }
}
