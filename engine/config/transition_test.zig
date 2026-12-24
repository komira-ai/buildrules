//! Transitions applied (transition.zig) and the configured graph they make (configured.zig, cquery.zig): the transitions this
//! repository's rules use and the shape a downstream repository's release rules use, carried here as fixtures; an outgoing
//! `transition_dep`, a split one, a rule's incoming transition and its forward node; each refusal of what an `impl` returns; the check
//! that a transition is idempotent; a transition that returns its input; and a transition's result computed once per graph. Each
//! want is written with `{L}`, `{A}` and `{M}` for the kit's platforms and `{LM}`, `{LA}`, `{LMA}` for the configurations the
//! fixtures give on `{L}` (`fill`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
const eval = @import("starlark_eval");
const t = std.testing;

/// rules/matrix.bzl's `_impl`, as that file has it: the target platform with the constraint value `refs.value` set, tagged once. Its
/// transitions are the `rust_at`, `isa_at` and `mojo_at` cells of rules/matrix.bzl.
const matrix_impl =
    \\def _impl(platform, refs):
    \\    val = refs.value[ConstraintValueInfo]
    \\    constraints = dict(platform.configuration.constraints)
    \\    constraints[val.setting.label] = val
    \\    # A transition must be idempotent: applying it to its own output gives the same platform, so the tag is added once.
    \\    tag = "+" + val.label.name
    \\    label = platform.label if tag in platform.label else platform.label + tag
    \\    return PlatformInfo(
    \\        label = label,
    \\        configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values),
    \\    )
    \\
;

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

/// ci/build_setting.bzl's `_with` (its `_AWS_LAMBDA` and `_CLOUD_RUN`, the `setting_at` rule's transition_deps).
const with_impl =
    \\def _with(platform, refs):
    \\    """The target platform with the constraint value `refs.value` set (its setting's other value replaced), tagged once (a transition must be idempotent)."""
    \\    val = refs.value[ConstraintValueInfo]
    \\    constraints = dict(platform.configuration.constraints)
    \\    constraints[val.setting.label] = val
    \\    tag = "+" + val.label.name
    \\    label = platform.label if tag in platform.label else platform.label + tag
    \\    return PlatformInfo(label = label, configuration = ConfigurationInfo(constraints = constraints, values = platform.configuration.values))
    \\
;

/// The shape of a downstream repository's release rules: the platform a ref names, returned as it is.
const referenced_impl =
    \\def _darwin_arm64_impl(platform, refs):
    \\    return refs.darwin_arm64[PlatformInfo]
    \\
;

/// A rule's implementation, never run.
const rule_impl = "def _r(ctx):\n    return []\n";

/// A rule `at` whose `deps` take `TR`, with `defs` (which defines `TR`) before it.
fn atRule(comptime defs: []const u8) []const u8 {
    return rule_impl ++ defs ++ "at = rule(impl = _r, attrs = {\"deps\": attrs.list(attrs.transition_dep(cfg = TR), default = [])})\n";
}

const at_build = "load(\":defs.bzl\", \"at\")\nat(name = \"a\", deps = [\":b\"])\nstub(name = \"b\")\n";

const on_linux = "--target-platforms=//cfg:linux_x86_64";
const on_arm = "--target-platforms=//cfg:linux_arm64";

/// A configuration the tests name: its placeholder, its platform label, and its constraint values (each `//cfg:<name>`).
const Named = struct { key: []const u8, label: []const u8, values: []const []const u8 };

const named_cfgs = [_]Named{
    .{ .key = "{LM}", .label = "root//cfg:linux_x86_64+macos", .values = &.{ "macos", "x86_64" } },
    .{ .key = "{LA}", .label = "root//cfg:linux_x86_64+arm64", .values = &.{ "linux", "arm64" } },
    .{ .key = "{LMA}", .label = "root//cfg:linux_x86_64+macos_aarch64", .values = &.{ "macos", "arm64" } },
};

/// `text` with each placeholder replaced by its configuration's name as Buck2 prints it (`label#hash`).
fn fill(a: Allocator, text: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var out = text;
    for ([_][2][]const u8{ .{ "{L}", "//cfg:linux_x86_64" }, .{ "{A}", "//cfg:linux_arm64" }, .{ "{M}", "//cfg:macos_arm64" } }) |p| {
        const c = try config.platform.configurationOf(&g, try kit.label(&repo, a, p[1]));
        out = try std.mem.replaceOwned(u8, a, out, p[0], try c.text(a));
    }
    for (named_cfgs) |n| {
        var cs: std.ArrayList(config.Constraint) = .empty;
        for (n.values) |v| {
            const setting = if (std.mem.eql(u8, v, "linux") or std.mem.eql(u8, v, "macos")) "//cfg:os" else "//cfg:cpu";
            try cs.append(a, .{ .setting = try kit.label(&repo, a, setting), .value = try kit.label(&repo, a, try std.mem.concat(a, u8, &.{ "//cfg:", v })) });
        }
        const c = try config.Configuration.of(a, n.label, cs.items);
        out = try std.mem.replaceOwned(u8, a, out, n.key, try c.text(a));
    }
    return out;
}

/// Expects `cquery` with `argv` over `pkg/defs.bzl` (`defs`) and `pkg/RULES` (`build`) to give `want` (filled), also with allocations
/// refused (kit `expectCquery`).
fn expectRun(defs: []const u8, build: []const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build }, .{ "pkg/f.txt", "" } };
    try kit.expectCquery(&files, argv, try fill(arena.allocator(), want));
}

/// Expects `cquery` to refuse with `why` (filled).
fn expectRefusal(defs: []const u8, build: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(defs, build, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

/// Configures `target` on `{L}` over `pkg/defs.bzl` (`defs`) and `pkg/RULES` (`build`) with each allocation of the interpreter refused
/// in turn (kit `sweepConfigured`): what a transition makes and calls stops cleanly when memory runs out.
fn sweepOn(defs: []const u8, build: []const u8, target: []const u8) !void {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build }, .{ "pkg/f.txt", "" } };
    try kit.sweepConfigured(&files, target, "//cfg:linux_x86_64", null);
}

/// The refusal `cquery` gives (its error stream, its last newline left out), for one that holds the interpreter's rendering.
fn refusal(a: Allocator, defs: []const u8, build: []const u8, argv: []const []const u8) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
    return kit.cqueryRefusal(a, &files, argv);
}

fn deps(comptime dep: []const u8) []const u8 {
    return "exit 0\nout:\n{\n  \"root//pkg:a ({L})\": {\n    \"deps\": [\n      \"root//pkg:b (" ++ dep ++ ")\"\n    ]\n  }\n}\nerr:\n";
}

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

const split_defs = rule_impl ++
    \\def _split(platform, refs):
    \\    return {"mac": refs.m[PlatformInfo], "linux": refs.l[PlatformInfo]}
    \\SPLIT = transition(impl = _split, refs = {"l": "//cfg:linux_x86_64", "m": "//cfg:macos_arm64"}, split = True)
    \\sp = rule(impl = _r, attrs = {"dep": attrs.split_transition_dep(cfg = SPLIT), "deps": attrs.list(attrs.split_transition_dep(cfg = SPLIT), default = [])})
    \\
;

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

const moved_defs = rule_impl ++ matrix_impl ++
    \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos"})
    \\moved = rule(impl = _r, attrs = {"deps": attrs.list(attrs.dep(), default = [])}, cfg = TR)
    \\
;

const moved_build =
    \\load(":defs.bzl", "moved")
    \\moved(name = "m", deps = [":b"])
    \\stub(name = "b")
    \\stub(name = "user", deps = [":m"])
    \\
;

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

test "transition: a dependency that reaches its target again through a transition is refused with the cycle printed" {
    const build = "load(\":defs.bzl\", \"at\")\nat(name = \"a\", deps = [\":a\"])\n";
    try expectRefusal(atRule(matrix_impl ++ "TR = transition(impl = _impl, refs = {\"value\": \"//cfg:macos\"})\n"), build, &.{ "//pkg:a", on_linux }, "Configured target cycle detected (`->` means \"depends on\"):\n  root//pkg:a ({LM}) ->\n  root//pkg:a ({LM})");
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

/// A rule `t` whose incoming transition `BAD` returns `body` (with `K` the label of `//cfg:os`), split or not.
fn bad(comptime body: []const u8, comptime split: []const u8) []const u8 {
    return rule_impl ++ "def _bad(platform, refs):\n    K = refs.s[ConstraintSettingInfo].label\n    return " ++ body ++ "\n" ++
        "BAD = transition(impl = _bad, refs = {\"s\": \"//cfg:os\", \"v\": \"//cfg:linux\", \"cpu\": \"//cfg:cpu\"}, split = " ++ split ++ ")\n" ++
        "t = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

const t_build = "load(\":defs.bzl\", \"t\")\nt(name = \"t\")\n";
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
        .{ "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {K: ConstraintValueInfo(setting = ConstraintSettingInfo(label = K, default = 1), label = refs.v[ConstraintValueInfo].label)}, values = {}))", "the `default` of a `ConstraintSettingInfo` must be a `ProvidersLabel`, not 1" },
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
        \\        attrs.n == 14 and attrs.flag == True and attrs.s == "x" and attrs.choice == "red" and attrs.cmd == "c" and attrs.q == "deps(:b)",
        \\        attrs.names == ["a", "b"] and attrs.pair == ("p", 1) and attrs.env == {"k": "v"},
        \\        attrs.dep == "root//pkg:b" and attrs.td == "root//pkg:b" and attrs.lab == "root//pkg:b" and attrs.src_label == "root//pkg:b",
        \\        attrs.either == 3 and attrs.opt == None and attrs.missing == None,
        \\    ]
        \\    if not all(checks):
        \\        fail("check {} failed".format([i for i in range(len(checks)) if not checks[i]]))
        \\    return platform
        \\SAME = transition(impl = lambda platform, refs: platform, refs = {})
        \\LOOK = transition(
        \\    impl = _look,
        \\    refs = {"os": "//cfg:os", "linux": "//cfg:linux", "both": "//cfg:is_linux_arm64", "mac": "//cfg:macos_arm64"},
        \\    attrs = ["n", "flag", "s", "choice", "cmd", "q", "names", "pair", "env", "dep", "td", "lab", "src_label", "either", "opt", "missing"],
        \\)
        \\look = rule(impl = _r, cfg = LOOK, attrs = {
        \\    "n": attrs.int(), "flag": attrs.bool(), "s": attrs.string(), "choice": attrs.enum(["red", "blue"]), "cmd": attrs.arg(),
        \\    "q": attrs.query(), "names": attrs.list(attrs.string()), "pair": attrs.tuple(attrs.string(), attrs.int()),
        \\    "env": attrs.dict(attrs.string(), attrs.string()), "dep": attrs.dep(), "td": attrs.transition_dep(cfg = SAME), "lab": attrs.label(),
        \\    "src": attrs.source(), "src_label": attrs.source(), "either": attrs.one_of(attrs.string(), attrs.int()),
        \\    "opt": attrs.option(attrs.int(), default = None),
        \\})
        \\
    ;
    const build =
        \\load(":defs.bzl", "look")
        \\look(name = "t", n = 14, flag = True, s = "x", choice = "red", cmd = "c", q = "deps(:b)", names = ["a", "b"], pair = ("p", 1),
        \\     env = {"k": "v"}, dep = ":b", td = ":b", lab = ":b", src = "f.txt", src_label = ":b", either = 3)
        \\stub(name = "b")
        \\
    ;
    try expectRun(defs, build, &.{ "//pkg:t", on_linux }, "exit 0\nout:\nroot//pkg:t ({L})\nerr:\n");
    try sweepOn(defs, build, "//pkg:t");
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

// ---------------------------------------------------------------------------------------------------------------------------------
// Another module's providers: engine/analysis replaces providers.zig's `PlatformInfo` and its kin in a file's globals, and an `impl`
// that calls them returns values providers.zig did not make. These stand for them: host values whose type is named as the provider and
// whose attributes are its fields.

fn fakeRepr(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    try w.writeAll("fake");
}

fn fakeAttr(_: *eval.interp.Eval, ptr: *const anyopaque, name: []const u8) eval.interp.Error!?eval.value.Value {
    const s: *const eval.value.Struct = @ptrCast(@alignCast(ptr));
    return s.field(name);
}

const fake_platform_kind: eval.value.HostKind = .{ .name = "PlatformInfo", .repr = fakeRepr, .attr = fakeAttr };
const fake_configuration_kind: eval.value.HostKind = .{ .name = "ConfigurationInfo", .repr = fakeRepr, .attr = fakeAttr };
const fake_setting_kind: eval.value.HostKind = .{ .name = "ConstraintSettingInfo", .repr = fakeRepr, .attr = fakeAttr };
const fake_value_kind: eval.value.HostKind = .{ .name = "ConstraintValueInfo", .repr = fakeRepr, .attr = fakeAttr };
/// A host value named as a provider that has no attributes: no instance of a provider, whatever its name.
const fake_bare_kind: eval.value.HostKind = .{ .name = "PlatformInfo", .repr = fakeRepr };
const fake_bare_struct: eval.value.Struct = .{ .names = &.{}, .values = &.{} };

/// `fake_setting(label, default)`: the other module's `ConstraintSettingInfo(label = label, default = default)`.
fn fakeSetting(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = &.{ "label", "default" }, .values = try ev.arena.dupe(eval.value.Value, &.{ args.positional[0], args.positional[1] }) };
    return .{ .host = .{ .kind = &fake_setting_kind, .ptr = s } };
}

/// `fake_value(setting, label)`: the other module's `ConstraintValueInfo(setting = setting, label = label)`.
fn fakeConstraintValue(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = &.{ "setting", "label" }, .values = try ev.arena.dupe(eval.value.Value, &.{ args.positional[0], args.positional[1] }) };
    return .{ .host = .{ .kind = &fake_value_kind, .ptr = s } };
}

const fake_setting_builtin: eval.value.Builtin = .{ .name = "fake_setting", .call = fakeSetting };
const fake_value_builtin: eval.value.Builtin = .{ .name = "fake_value", .call = fakeConstraintValue };

/// `fake_platform(label, values)`: the other module's `PlatformInfo(label = label, configuration = ConfigurationInfo(constraints = {},
/// values = values))`; with a third argument, its `constraints`.
fn fakePlatform(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    const constraints: eval.value.Value = if (args.positional.len > 2) args.positional[2] else .{ .dict = try eval.ops.newDict(ev) };
    const configuration = try ev.arena.create(eval.value.Struct);
    configuration.* = .{
        .names = &.{ "constraints", "values", "root_values" },
        .values = try ev.arena.dupe(eval.value.Value, &.{ constraints, args.positional[1], .{ .dict = try eval.ops.newDict(ev) } }),
    };
    const platform = try ev.arena.create(eval.value.Struct);
    platform.* = .{
        .names = &.{ "label", "configuration" },
        .values = try ev.arena.dupe(eval.value.Value, &.{ args.positional[0], .{ .host = .{ .kind = &fake_configuration_kind, .ptr = configuration } } }),
    };
    return .{ .host = .{ .kind = &fake_platform_kind, .ptr = platform } };
}

const fake_platform_builtin: eval.value.Builtin = .{ .name = "fake_platform", .call = fakePlatform };

/// The other module's `ConstraintSettingInfo` as a type: its callable names it, and it admits the values of providers.zig's.
const fake_type: eval.types.Type = .{ .custom = &.{ .name = "ConstraintSettingInfo", .id = 0, .matches = fakeMatches } };

fn fakeMatches(_: u64, v: eval.value.Value) bool {
    return v == .host and std.mem.eql(u8, v.host.kind.name, "ConstraintSettingInfo");
}

fn fakeAsType(_: *const anyopaque) ?*const eval.types.Type {
    return &fake_type;
}

const fake_provider_kind: eval.value.HostKind = .{ .name = "fake_callable", .repr = fakeRepr, .as_type = fakeAsType };

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// providers.zig's natives with `fake_platform` and `fake_index` (the other module's `ConstraintSettingInfo` as a provider).
fn fakeNatives(a: Allocator) !@import("rule").package.Natives {
    var n = try config.providers.natives(a);
    const globals = try a.alloc(eval.value.Named, n.globals.len + 5);
    @memcpy(globals[0..n.globals.len], n.globals);
    globals[n.globals.len + 2] = .{ .name = "fake_setting", .value = .{ .builtin = &fake_setting_builtin } };
    globals[n.globals.len + 3] = .{ .name = "fake_value", .value = .{ .builtin = &fake_value_builtin } };
    globals[n.globals.len + 4] = .{ .name = "fake_bare", .value = .{ .host = .{ .kind = &fake_bare_kind, .ptr = &fake_bare_struct } } };
    globals[n.globals.len] = .{ .name = "fake_platform", .value = .{ .builtin = &fake_platform_builtin } };
    globals[n.globals.len + 1] = .{ .name = "fake_index", .value = .{ .host = .{ .kind = &fake_provider_kind, .ptr = &fake_type } } };
    std.mem.sort(eval.value.Named, globals, {}, byName);
    n.globals = globals;
    return n;
}

/// A rule `t` whose incoming transition `TR` is `_tr`, defined by `body`, with the fakes in its globals.
fn fakeDefs(comptime body: []const u8) []const u8 {
    return rule_impl ++ body ++ "TR = transition(impl = _tr, refs = {\"p\": \"//cfg:linux_x86_64\", \"v\": \"//cfg:os\"})\nt = rule(impl = _r, attrs = {}, cfg = TR)\n";
}

/// `//pkg:t` configured on `{L}` with the fakes: the name of the configuration it was moved to (`moved`) or is in (with its hash when
/// `full`), or `error: ` and the graph's refusal.
fn withFakes(a: Allocator, defs: []const u8, moved: bool, full: bool) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", t_build } };
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = config.Graph.init(a, .{ .gpa = a, .rules = repo.rules, .resolver = repo.resolver, .repository = repo.mem.tree(), .natives = try fakeNatives(a) });
    defer g.deinit();
    const n = g.node(try kit.label(&repo, a, "//pkg:t")) catch return error.OutOfMemory;
    const cfg = try a.create(config.Configuration);
    cfg.* = config.platform.targetConfiguration(&g, n, try kit.label(&repo, a, "//cfg:linux_x86_64")) catch return error.OutOfMemory;
    var targets = config.configured.Targets.init(&g);
    const got = targets.requested(n, cfg, .pattern) catch |e| switch (e) {
        error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{g.message}),
        else => return e,
    };
    const at = (if (moved) got.?.deps[0] else got.?).label.cfg;
    return if (full) at.text(a) else a.dupe(u8, at.name);
}

/// Expects `body` (`fakeDefs`) to configure `//pkg:t` in the configuration named `want`, also with allocations refused.
fn expectWithFakes(comptime body: []const u8, want: []const u8, moved: bool) !void {
    try expectDefsWithFakes(fakeDefs(body), want, moved, false);
}

/// `expectWithFakes` for the file `defs` as it is, `want` holding the configuration's hash when `full`.
fn expectDefsWithFakes(defs: []const u8, want: []const u8, moved: bool, full: bool) !void {
    const Run = struct {
        defs: []const u8,
        want: []const u8,
        moved: bool,
        full: bool,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try withFakes(a, r.defs, r.moved, r.full);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try kit.sweepRuns(Run{ .defs = defs, .want = want, .moved = moved, .full = full }, Run.run);
}

/// Expects `body` (`fakeDefs`) to be refused with a message that holds `why`.
fn expectWithFakesRefused(comptime body: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try withFakes(arena.allocator(), fakeDefs(body), false, false);
    if (!std.mem.startsWith(u8, got, "error: Error computing transition `root//pkg/defs.bzl:TR (") or std.mem.indexOf(u8, got, why) == null) {
        std.debug.print("got: {s}\nwant it to hold: {s}\n", .{ got, why });
        return error.TestUnexpectedResult;
    }
}

test "transition adoption: a PlatformInfo another module made is the configuration the target is moved to, read as providers.zig's is" {
    try expectWithFakes("def _tr(platform, refs):\n    return fake_platform(platform.label if platform.label.endswith(\"+f\") else platform.label + \"+f\", {})\n", "root//cfg:linux_x86_64+f", true);
}

test "transition adoption: the buckconfig values of another module's ConfigurationInfo are refused as providers.zig's are" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return fake_platform(\"x\", {\"a.b\": \"c\"})\n", "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform");
}

test "transition adoption: a provider another module made indexes a ref's providers by the type it names" {
    try expectWithFakes("def _tr(platform, refs):\n    if refs.v[fake_index] != refs.v[ConstraintSettingInfo]:\n        fail(\"not the setting\")\n    return platform\n", "root//cfg:linux_x86_64", false);
}

test "transition adoption: a provider another module made that the ref's target does not give, or a value that names no type, is refused" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return refs.p[fake_index]\n", "The target `root//cfg:linux_x86_64` has no provider `fake`");
    try expectWithFakesRefused("def _tr(platform, refs):\n    return refs.p[fake_platform(\"a\", {})]\n", "The providers of `root//cfg:linux_x86_64` are indexed by a provider, not fake");
}

test "transition adoption: a host value that is no provider of providers.zig, and a dict that holds itself, are refused as the wrong return type" {
    try expectRefusal(bad("refs.v", "False"), t_build, &.{ "//pkg:t", on_linux }, bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    try expectRefusal(bad("K", "False"), t_build, &.{ "//pkg:t", on_linux }, bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    const loop = rule_impl ++ "def _bad(platform, refs):\n    d = {}\n    d[\"k\"] = d\n    return d\n" ++
        "BAD = transition(impl = _bad, refs = {}, split = True)\nt = rule(impl = _r, attrs = {}, cfg = BAD)\n";
    try expectRefusal(loop, t_build, &.{ "//pkg:t", on_linux }, bad_header ++ "transition function marked `split` must return a dict of `str` to `PlatformInfo`");
}

const fake_constraint_defs = rule_impl ++
    \\def _tr(platform, refs):
    \\    m = refs.m[ConstraintValueInfo]
    \\    label = platform.label if platform.label.endswith("+fc") else platform.label + "+fc"
    \\    return fake_platform(label, {}, {m.setting.label: fake_value(fake_setting(m.setting.label, m.setting.default), m.label)})
    \\TR = transition(impl = _tr, refs = {"m": "//cfg:macos"})
    \\t = rule(impl = _r, attrs = {}, cfg = TR)
    \\
;

test "transition adoption: the constraints of another module's ConfigurationInfo, each a ConstraintValueInfo over a ConstraintSettingInfo, make the configuration the target is moved to" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    const macos = try config.Configuration.of(a, "root//cfg:linux_x86_64+fc", &.{.{ .setting = try kit.label(&repo, a, "//cfg:os"), .value = try kit.label(&repo, a, "//cfg:macos") }});
    try expectDefsWithFakes(fake_constraint_defs, try macos.text(a), true, true);
}

test "transition adoption: a value that is a host value with no attributes, named as a provider, is refused as the wrong return type" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return fake_bare\n", "transition function not marked as `split` must return a `PlatformInfo`");
}

test "transition adoption: a ref's providers are indexed by a provider, not by a string" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return refs.p[\"x\"]\n", "The providers of `root//cfg:linux_x86_64` are indexed by a provider, not \"x\"");
}
