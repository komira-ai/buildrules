//! What of a transition is refused (transition.zig, configured.zig): each wrong result of an `impl`, one that is not idempotent, one that
//! fails, a ref or an attribute it may not read, a cycle through it, and a target it makes incompatible.
//! Each want is written with `{L}`, `{A}` and `{M}` for the kit's platforms and `{LM}`, `{LA}`, `{LMA}` for the configurations the
//! fixtures give on `{L}` (`fill`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const t = std.testing;
const fx = @import("transition_kit_test.zig");
const matrix_impl = fx.matrix_impl;
const rule_impl = fx.rule_impl;
const atRule = fx.atRule;
const on_linux = fx.on_linux;
const fill = fx.fill;
const expectRun = fx.expectRun;
const split_defs = fx.split_defs;
const moved_defs = fx.moved_defs;
const moved_build = fx.moved_build;
const t_build = fx.t_build;

/// Expects `cquery` to refuse with `why` (filled).
fn expectRefusal(defs: []const u8, build: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(defs, build, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

/// The refusal `cquery` gives (its error stream, its last newline left out), for one that holds the interpreter's rendering.
fn refusal(a: Allocator, defs: []const u8, build: []const u8, argv: []const []const u8) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
    return kit.cqueryRefusal(a, &files, argv);
}

test "transition: a dependency that reaches its target again through a transition is refused with the cycle printed" {
    const build = "load(\":defs.bzl\", \"at\")\nat(name = \"a\", deps = [\":a\"])\n";
    try expectRefusal(atRule(matrix_impl ++ "TR = transition(impl = _impl, refs = {\"value\": \"//cfg:macos\"})\n"), build, &.{ "//pkg:a", on_linux }, "Configured target cycle detected (`->` means \"depends on\"):\n  root//pkg:a ({LM}) ->\n  root//pkg:a ({LM})");
}

/// A rule `t` whose incoming transition `BAD` returns `body` (with `K` the label of `//cfg:os`), split or not.
fn bad(comptime body: []const u8, comptime split: []const u8) []const u8 {
    return rule_impl ++ "def _bad(platform, refs):\n    K = refs.s[ConstraintSettingInfo].label\n    return " ++ body ++ "\n" ++
        "BAD = transition(impl = _bad, refs = {\"s\": \"//cfg:os\", \"v\": \"//cfg:linux\", \"cpu\": \"//cfg:cpu\"}, split = " ++ split ++ ")\n" ++
        "t = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

const bad_header = "Error computing transition `root//pkg/defs.bzl:BAD ({L})`\n";

test "transition: a transition output of the wrong type is refused with Buck2's words" {
    try expectRefusal(bad("\"x\"", "False"), t_build, &.{ "//pkg:t", on_linux }, bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    const split = bad_header ++ "transition function marked `split` must return a dict of `str` to `PlatformInfo`";
    try expectRefusal(bad("platform", "True"), t_build, &.{ "//pkg:t", on_linux }, split);
    try expectRefusal(bad("{1: platform}", "True"), t_build, &.{ "//pkg:t", on_linux }, split);
    try expectRefusal(bad("{\"k\": 1}", "True"), t_build, &.{ "//pkg:t", on_linux }, split);
}

test "transition: a PlatformInfo that makes no configuration is refused, naming what is wrong" {
    const cases = [_][2][]const u8{
        .{ "PlatformInfo(label = 1, configuration = platform.configuration)", "the `label` of a `PlatformInfo` must be a string, not 1" },
        .{ "PlatformInfo(label = \"x\", configuration = 1)", "the `configuration` of a `PlatformInfo` must be a `ConfigurationInfo`, not 1" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = [], values = {}))", "the `constraints` of a `ConfigurationInfo` must be a dict, not []" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = {\"a\": \"b\"}))", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = 1))", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = {}, root_values = {\"a\": \"b\"}))", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {\"k\": refs.v[ConstraintValueInfo]}, values = {}))", "a key of the `constraints` of a `ConfigurationInfo` must be a `TargetLabel`, not \"k\"" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: 1}, values = {}))", "a value of the `constraints` of a `ConfigurationInfo` must be a `ConstraintValueInfo`, not 1" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: ConstraintValueInfo(setting = 1, label = K)}, values = {}))", "the `setting` of a `ConstraintValueInfo` must be a `ConstraintSettingInfo`, not 1" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: ConstraintValueInfo(setting = ConstraintSettingInfo(label = \"s\"), label = K)}, values = {}))", "the `label` of a `ConstraintSettingInfo` must be a `TargetLabel`, not \"s\"" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: ConstraintValueInfo(setting = refs.s[ConstraintSettingInfo], label = \"v\")}, values = {}))", "the `label` of a `ConstraintValueInfo` must be a `TargetLabel`, not \"v\"" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: ConstraintValueInfo(setting = refs.s[ConstraintSettingInfo], label = refs.s[ConstraintSettingInfo])}, values = {}))", "the `label` of a `ConstraintValueInfo` must be a `TargetLabel`, not ConstraintSettingInfo(label=root//cfg:os, default=None)" },
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {refs.cpu[ConstraintSettingInfo].label: refs.v[ConstraintValueInfo]}, values = {}))", "key `root//cfg:cpu` in constraints dict does not match constraint value `root//cfg:linux`" },
        .{ "PlatformInfo(label = \"a b\", configuration = platform.configuration)", "`a b`: configuration label contains a character it may not have" },
    };
    inline for (cases) |c| try expectRefusal(bad(c[0], "False"), t_build, &.{ "//pkg:t", on_linux }, bad_header ++ c[1]);
}

test "transition: one applied again to its output must give the same configuration, else the diff is printed" {
    const again = bad_header ++ "transition applied again to transition output did not produce identical `PlatformInfo`, the diff:\n";
    // The label grows each time.
    try expectRefusal(bad("PlatformInfo(label = platform.label + \"+\", configuration = platform.configuration)", "False"), t_build, &.{ "//pkg:t", on_linux }, again ++ "- label: root//cfg:linux_x86_64+\n+ label: root//cfg:linux_x86_64++\n");
    // The OS flips each time.
    const flip = rule_impl ++
        \\def _flip(platform, refs):
        \\    os = refs.os[ConstraintSettingInfo].label
        \\    to = refs.linux if platform.configuration.constraints[os].label.name == "macos" else refs.macos
        \\    c = dict(platform.configuration.constraints)
        \\    c[os] = to[ConstraintValueInfo]
        \\    return PlatformInfo(label = platform.label, configuration = ConfigurationInfo(constraints = c, values = {}))
        \\BAD = transition(impl = _flip, refs = {"os": "//cfg:os", "linux": "//cfg:linux", "macos": "//cfg:macos"})
        \\t = rule(impl = _r, attrs = {}, cfg = BAD)
        \\
    ;
    try expectRefusal(flip, t_build, &.{ "//pkg:t", on_linux }, again ++ "- constraint: root//cfg:os -> root//cfg:macos\n+ constraint: root//cfg:os -> root//cfg:linux\n");
    // The CPU comes and goes: a setting on one side only.
    const toggle = rule_impl ++
        \\def _toggle(platform, refs):
        \\    cpu = refs.cpu[ConstraintSettingInfo].label
        \\    c = dict(platform.configuration.constraints)
        \\    if cpu in c:
        \\        c.pop(cpu)
        \\    else:
        \\        c[cpu] = refs.arm[ConstraintValueInfo]
        \\    return PlatformInfo(label = platform.label, configuration = ConfigurationInfo(constraints = c, values = {}))
        \\BAD = transition(impl = _toggle, refs = {"cpu": "//cfg:cpu", "arm": "//cfg:arm64"})
        \\t = rule(impl = _r, attrs = {}, cfg = BAD)
        \\
    ;
    try expectRefusal(toggle, t_build, &.{ "//pkg:t", on_linux }, again ++ "+ constraint: root//cfg:cpu -> root//cfg:arm64\n");
    const bare_build = t_build ++ "platform(name = \"bare\", constraint_values = [\"//cfg:linux\"])\n";
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try refusal(arena.allocator(), toggle, bare_build, &.{ "//pkg:t", "--target-platforms=//pkg:bare" });
    try t.expect(std.mem.startsWith(u8, got, "Error computing transition `root//pkg/defs.bzl:BAD (root//pkg:bare#"));
    try t.expect(std.mem.endsWith(u8, got, "the diff:\n- constraint: root//cfg:cpu -> root//cfg:arm64"));
}

test "transition: an impl that fails, or whose second application fails or gives no PlatformInfo, is refused with the call's error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const header = try fill(a, bad_header);
    const boom = try refusal(a, bad("fail(\"boom\")", "False"), t_build, &.{ "//pkg:t", on_linux });
    try t.expect(std.mem.startsWith(u8, boom, header));
    try t.expect(std.mem.indexOf(u8, boom, "fail: boom") != null);
    try t.expect(std.mem.indexOf(u8, boom, "defs.bzl") != null);
    const once = rule_impl ++
        \\def _once(platform, refs):
        \\    if platform.label.endswith("+"):
        \\        return SECOND
        \\    return PlatformInfo(label = platform.label + "+", configuration = platform.configuration)
        \\BAD = transition(impl = _once, refs = {})
        \\t = rule(impl = _r, attrs = {}, cfg = BAD)
        \\
    ;
    try expectRefusal("SECOND = \"x\"\n" ++ once, t_build, &.{ "//pkg:t", on_linux }, bad_header ++ "applying transition again on transition output: transition function not marked as `split` must return a `PlatformInfo`");
    const second = try refusal(a, "SECOND = fail\n" ++ (rule_impl ++
        \\def _once(platform, refs):
        \\    if platform.label.endswith("+"):
        \\        return SECOND("again")
        \\    return PlatformInfo(label = platform.label + "+", configuration = platform.configuration)
        \\BAD = transition(impl = _once, refs = {})
        \\t = rule(impl = _r, attrs = {}, cfg = BAD)
        \\
    ), t_build, &.{ "//pkg:t", on_linux });
    try t.expect(std.mem.startsWith(u8, second, try std.mem.concat(a, u8, &.{ header, "applying transition again on transition output: " })));
    try t.expect(std.mem.indexOf(u8, second, "fail: again") != null);
}

test "transition: a built-in configuration has no data for a transition: Buck2's refusal" {
    try expectRefusal(moved_defs, moved_build, &.{"//pkg:m"}, "Error computing transition `root//pkg/defs.bzl:TR (<unspecified>)`\nAttempted to access the configuration data for the <unspecified> platform. This platform is used when the global default platform is unspecified and in that case configuration features (like `select()`) are unsupported.");
}

test "transition: a source file among the attributes a transition reads is refused with Buck2's words" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs = rule_impl ++
        \\SRC = transition(impl = lambda platform, refs, attrs: platform, refs = {}, attrs = ["src"])
        \\t = rule(impl = _r, attrs = {"src": attrs.source()}, cfg = SRC)
        \\
    ;
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", "load(\":defs.bzl\", \"t\")\nt(name = \"t\", src = \"f.txt\")\n" }, .{ "pkg/f.txt", "" } };
    const got = try kit.cqueryRefusal(a, &files, &.{ "//pkg:t", on_linux });
    try t.expect(std.mem.startsWith(u8, got, try fill(a, "Error computing transition `root//pkg/defs.bzl:SRC ({L})`\n")));
    try t.expect(std.mem.indexOf(u8, got, "Source path `f.txt` cannot be used in attributes referenced in transition") != null);
    // A source file inside a list, and as a dict's value, is refused as well.
    const nested = [_][2][]const u8{
        .{ "attrs.list(attrs.source())", "[\"f.txt\"]" },
        .{ "attrs.dict(attrs.string(), attrs.source())", "{\"k\": \"f.txt\"}" },
    };
    inline for (nested) |n| {
        const inner = [_][2][]const u8{
            .{ "pkg/defs.bzl", rule_impl ++ "SRC = transition(impl = lambda platform, refs, attrs: platform, refs = {}, attrs = [\"src\"])\nt = rule(impl = _r, attrs = {\"src\": " ++ n[0] ++ "}, cfg = SRC)\n" },
            .{ "pkg/RULES", "load(\":defs.bzl\", \"t\")\nt(name = \"t\", src = " ++ n[1] ++ ")\n" },
            .{ "pkg/f.txt", "" },
        };
        const refused = try kit.cqueryRefusal(a, &inner, &.{ "//pkg:t", on_linux });
        try t.expect(std.mem.indexOf(u8, refused, "Source path `f.txt` cannot be used in attributes referenced in transition") != null);
    }
}

test "transition: a ref to an execution platform is refused, also with each allocation of the interpreter refused in turn" {
    const files = [_][2][]const u8{
        .{ "pkg/defs.bzl", reading("//pkg:ex", "PlatformInfo") },
        .{ "pkg/RULES", t_build ++ "execution_platform(name = \"ex\", platform = \"//cfg:linux_x86_64\")\n" },
    };
    try kit.sweepConfigured(&files, "//pkg:t", "//cfg:linux_x86_64", "`root//pkg:ex` is an execution platform target");
}

/// A rule `t` whose incoming transition reads `refs.r[<provider>]`, `r` being `ref`.
fn reading(comptime ref: []const u8, comptime provider: []const u8) []const u8 {
    return rule_impl ++ "def _read(platform, refs):\n    return refs.r[" ++ provider ++ "]\n" ++
        "BAD = transition(impl = _read, refs = {\"r\": \"" ++ ref ++ "\"})\nt = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

test "transition: a ref with no provider a transition can read, and a provider the ref does not give, are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const header = try fill(a, bad_header);
    const build = t_build ++ "stub(name = \"b\")\nexecution_platform(name = \"ex\", platform = \"//cfg:linux_x86_64\")\n";
    const cases = [_][3][]const u8{
        .{ "//pkg:b", "PlatformInfo", "`root//pkg:b` is a `stub` target, which has no configuration provider" },
        .{ "//pkg:ex", "PlatformInfo", "`root//pkg:ex` is an execution platform target: the engine gives a transition the providers of a `constraint_setting`, `constraint_value`, `config_setting` or `platform` target" },
        .{ "//cfg:os", "PlatformInfo", "The target `root//cfg:os` has no provider `PlatformInfo`" },
        .{ "//cfg:os", "1", "The providers of `root//cfg:os` are indexed by a provider, not 1" },
    };
    inline for (cases) |c| {
        const got = try refusal(a, reading(c[0], c[1]), build, &.{ "//pkg:t", on_linux });
        try t.expect(std.mem.startsWith(u8, got, header));
        if (std.mem.indexOf(u8, got, c[2]) == null) {
            std.debug.print("got: {s}\nwant it to hold: {s}\n", .{ got, c[2] });
            return error.TestUnexpectedResult;
        }
    }
}

test "transition: an attribute the transition reads that resolves otherwise in the new configuration is refused, both values named" {
    const defs = rule_impl ++ matrix_impl ++
        \\def _reads(platform, refs, attrs):
        \\    return _impl(platform = platform, refs = refs)
        \\TR = transition(impl = _reads, refs = {"value": "//cfg:macos"}, attrs = ["mode", "nothing"])
        \\moved = rule(impl = _r, attrs = {"mode": attrs.string()}, cfg = TR)
        \\
    ;
    const build = "load(\":defs.bzl\", \"moved\")\nmoved(name = \"m\", mode = select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"}))\n";
    try expectRefusal(defs, build, &.{ "//pkg:m", on_linux }, "Target root//pkg:m configuration transitioned\nold: {L}\nnew: {LM}\nbut attribute: mode\nresolved with old configuration to: \"l\"\nresolved with new configuration to: \"d\"");
    // Resolved alike, it is taken; `nothing`, which the rule does not have, is None in both.
    const same = "load(\":defs.bzl\", \"moved\")\nmoved(name = \"m\", mode = select({\"//cfg:is_arm64\": \"a\", \"DEFAULT\": \"d\"}))\n";
    try expectRun(defs, same, &.{ "//pkg:m", on_linux }, "exit 0\nout:\nroot//pkg:m ({L})\nroot//pkg:m ({LM})\nerr:\n");
}

test "transition: a split transition where one is not split is taken, and the other way round, are refused" {
    const defs = split_defs ++ matrix_impl ++
        \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos"})
        \\one = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = SPLIT)})
        \\many = rule(impl = _r, attrs = {"dep": attrs.split_transition_dep(cfg = TR)})
        \\moved = rule(impl = _r, attrs = {}, cfg = SPLIT)
        \\
    ;
    const build = "load(\":defs.bzl\", \"many\", \"moved\", \"one\")\none(name = \"o\", dep = \":b\")\nmany(name = \"y\", dep = \":b\")\nmoved(name = \"m\")\nstub(name = \"b\")\n";
    const split_where_single = "Transition object is declared split, but transition to one is needed in this context";
    try expectRefusal(defs, build, &.{ "//pkg:o", on_linux }, split_where_single);
    try expectRefusal(defs, build, &.{ "//pkg:y", on_linux }, "Transition object is declared non-split, but split transition is needed in this context");
    try expectRefusal(defs, build, &.{ "//pkg:m", on_linux }, split_where_single);
}

test "transition: a target incompatible in the configuration a transition gives is skipped, and its dependents refused" {
    const defs = split_defs ++ matrix_impl ++
        \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos"})
        \\moved = rule(impl = _r, attrs = {}, cfg = TR)
        \\at = rule(impl = _r, attrs = {"deps": attrs.list(attrs.transition_dep(cfg = TR), default = [])})
        \\
    ;
    const build =
        \\load(":defs.bzl", "at", "moved", "sp")
        \\moved(name = "linux_only", target_compatible_with = ["//cfg:linux"])
        \\moved(name = "never", target_compatible_with = ["//cfg:x86_64", "//cfg:arm64"])
        \\stub(name = "lin", target_compatible_with = ["//cfg:linux"])
        \\at(name = "a", deps = [":lin"])
        \\sp(name = "s", dep = ":lin")
        \\
    ;
    try expectRun(defs, build, &.{ "//pkg:linux_only", on_linux }, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:linux_only ({L})\n");
    try expectRun(defs, build, &.{ "//pkg:never", on_linux }, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:never ({L})\n");
    try expectRefusal(defs, build, &.{ "//pkg:a", on_linux }, "root//pkg:a ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:lin\n    is incompatible with {LM} (root//cfg:linux unsatisfied), check the target's compatibility attributes");
    try expectRefusal(defs, build, &.{ "//pkg:s", on_linux }, "root//pkg:s ({L}) does not pass compatibility check (will be error in future) because its transitive dep root//pkg:lin\n    is incompatible with {M} (root//cfg:linux unsatisfied), check the target's compatibility attributes");
}
