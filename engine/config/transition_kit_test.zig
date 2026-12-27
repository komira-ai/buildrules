//! What the tests of transitions share: the transitions carried as fixtures, the rules and packages that use them, the names of the
//! configurations they give (`fill`), and a run of `cquery` over them with its answer or its refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// rules/matrix.bzl's `_impl`, as that file has it: the target platform with the constraint value `refs.value` set, tagged once. Its
/// transitions are the `rust_at`, `isa_at` and `mojo_at` cells of rules/matrix.bzl.
pub const matrix_impl =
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

/// ci/build_setting.bzl's `_with` (its `_AWS_LAMBDA` and `_CLOUD_RUN`, the `setting_at` rule's transition_deps).
pub const with_impl =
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

/// A rule's implementation, never run.
pub const rule_impl = "def _r(ctx):\n    return []\n";

/// A rule `at` whose `deps` take `TR`, with `defs` (which defines `TR`) before it.
pub fn atRule(comptime defs: []const u8) []const u8 {
    return rule_impl ++ defs ++ "at = rule(impl = _r, attrs = {\"deps\": attrs.list(attrs.transition_dep(cfg = TR), default = [])})\n";
}

pub const at_build = "load(\":defs.bzl\", \"at\")\nat(name = \"a\", deps = [\":b\"])\nstub(name = \"b\")\n";

pub const on_linux = "--target-platforms=//cfg:linux_x86_64";

/// A configuration the tests name: its placeholder, its platform label, and its constraint values (each `//cfg:<name>`).
pub const Named = struct { key: []const u8, label: []const u8, values: []const []const u8 };

pub const named_cfgs = [_]Named{
    .{ .key = "{LM}", .label = "root//cfg:linux_x86_64+macos", .values = &.{ "macos", "x86_64" } },
    .{ .key = "{LA}", .label = "root//cfg:linux_x86_64+arm64", .values = &.{ "linux", "arm64" } },
    .{ .key = "{LMA}", .label = "root//cfg:linux_x86_64+macos_aarch64", .values = &.{ "macos", "arm64" } },
};

/// `text` with each placeholder replaced by its configuration's name as Buck2 prints it (`label#hash`).
pub fn fill(a: Allocator, text: []const u8) ![]const u8 {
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
pub fn expectRun(defs: []const u8, build: []const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build }, .{ "pkg/f.txt", "" } };
    try kit.expectCquery(&files, argv, try fill(arena.allocator(), want));
}

/// Configures `target` on `{L}` over `pkg/defs.bzl` (`defs`) and `pkg/RULES` (`build`) with each allocation of the interpreter refused
/// in turn (kit `sweepConfigured`): what a transition makes and calls stops cleanly when memory runs out.
pub fn sweepOn(defs: []const u8, build: []const u8, target: []const u8) !void {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build }, .{ "pkg/f.txt", "" } };
    try kit.sweepConfigured(&files, target, "//cfg:linux_x86_64", null);
}

pub fn deps(comptime dep: []const u8) []const u8 {
    return "exit 0\nout:\n{\n  \"root//pkg:a ({L})\": {\n    \"deps\": [\n      \"root//pkg:b (" ++ dep ++ ")\"\n    ]\n  }\n}\nerr:\n";
}

pub const split_defs = rule_impl ++
    \\def _split(platform, refs):
    \\    return {"mac": refs.m[PlatformInfo], "linux": refs.l[PlatformInfo]}
    \\SPLIT = transition(impl = _split, refs = {"l": "//cfg:linux_x86_64", "m": "//cfg:macos_arm64"}, split = True)
    \\sp = rule(impl = _r, attrs = {"dep": attrs.split_transition_dep(cfg = SPLIT), "deps": attrs.list(attrs.split_transition_dep(cfg = SPLIT), default = [])})
    \\
;

pub const moved_defs = rule_impl ++ matrix_impl ++
    \\TR = transition(impl = _impl, refs = {"value": "//cfg:macos"})
    \\moved = rule(impl = _r, attrs = {"deps": attrs.list(attrs.dep(), default = [])}, cfg = TR)
    \\
;

pub const moved_build =
    \\load(":defs.bzl", "moved")
    \\moved(name = "m", deps = [":b"])
    \\stub(name = "b")
    \\stub(name = "user", deps = [":m"])
    \\
;

pub const t_build = "load(\":defs.bzl\", \"t\")\nt(name = \"t\")\n";

/// Expects `cquery` to refuse with `why` (filled).
pub fn expectRefusal(defs: []const u8, build: []const u8, argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectRun(defs, build, argv, try std.mem.concat(arena.allocator(), u8, &.{ "exit 1\nout:\nerr:\n", why, "\n" }));
}

/// A rule `t` whose incoming transition `BAD` returns `body` (with `K` the label of `//cfg:os`), split or not.
pub fn bad(comptime body: []const u8, comptime split: []const u8) []const u8 {
    return rule_impl ++ "def _bad(platform, refs):\n    K = refs.s[ConstraintSettingInfo].label\n    return " ++ body ++ "\n" ++
        "BAD = transition(impl = _bad, refs = {\"s\": \"//cfg:os\", \"v\": \"//cfg:linux\", \"cpu\": \"//cfg:cpu\"}, split = " ++ split ++ ")\n" ++
        "t = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

/// The first line of each refusal of `BAD` (`bad`).
pub const bad_header = "Error computing transition `root//pkg/defs.bzl:BAD ({L})`\n";
