//! Configuration modifiers (modifier.zig): the constructor of the root package file called for a target `cquery` asks for and for an
//! exec dep, with the modifiers of the target's package and its own, through `cquery` over a repository in memory (the kit's `cfg/RULES`,
//! `stub` and `tool_user`); the modifiers as the grammar reads and writes them back, and its soft errors, through the graph; and the
//! natives of the prelude's modifier files.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// A constructor as Buck2's test constructors are: `stage0` takes each modifier string with a `//` (the package's groups', the
/// target's, then the command line's) as a ref; `stage1` sets each ref's constraint value on the platform in that order, a later one for
/// a setting over an earlier, and names the platform after it: `<platform>[+exec]+<sorted names>`.
const ctor_bzl =
    \\def s0(legacy_platform, package_modifiers, target_modifiers, cli_modifiers, rule_name, aliases, extra_data, configuring_exec_dep):
    \\    mods = []
    \\    for group in package_modifiers or []:
    \\        mods.extend(group["modifiers"])
    \\    mods.extend(target_modifiers or [])
    \\    mods.extend(cli_modifiers)
    \\    refs = [m for m in mods if type(m) == "string" and "//" in m]
    \\    return (refs, struct(platform = legacy_platform, exec = configuring_exec_dep))
    \\
    \\def s1(refs, params):
    \\    p = params.platform
    \\    constraints = dict(p.configuration.constraints) if p else {}
    \\    names = []
    \\    for v in refs.values():
    \\        cv = v[ConstraintValueInfo]
    \\        constraints[cv.setting.label] = cv
    \\        names.append(cv.label.name)
    \\    label = (p.label if p else "cfg") + ("+exec" if params.exec else "") + "+" + ",".join(sorted(names))
    \\    return PlatformInfo(label = label, configuration = ConfigurationInfo(constraints = constraints, values = {}))
    \\
;

const root_package = "load(\"//ctor:ctor.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\")\n";

/// A package's modifiers as the prelude's `set_cfg_modifiers` writes them: one group of `modifiers` (Starlark text), after the parent's.
fn group(comptime modifiers: []const u8) []const u8 {
    return "set_modifiers((get_parent_modifiers() or []) + [{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierPackageLocation\", \"package_path\": \"x\"}, \"modifiers\": " ++ modifiers ++ ", \"rule_name\": None}])\n";
}

const on_linux = "--target-platforms=//cfg:linux_x86_64";

/// The text of the configuration `label` with the constraint values `values` (names in `//cfg`), as the constructor makes one.
fn cfgText(a: Allocator, label: []const u8, values: []const []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var cs: std.ArrayList(config.Constraint) = .empty;
    for (values) |v| {
        const setting = if (std.mem.eql(u8, v, "linux") or std.mem.eql(u8, v, "macos")) "//cfg:os" else "//cfg:cpu";
        try cs.append(a, .{ .setting = try kit.label(&repo, a, setting), .value = try kit.label(&repo, a, try std.mem.concat(a, u8, &.{ "//cfg:", v })) });
    }
    const c = try config.Configuration.of(a, label, cs.items);
    return c.text(a);
}

/// The text of the configuration of the platform `//cfg:<name>`.
fn platformText(a: Allocator, name: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const c = try config.platform.configurationOf(&g, try kit.label(&repo, a, try std.mem.concat(a, u8, &.{ "//cfg:", name })));
    return c.text(a);
}

/// `files` with the constructors (`ctor/ctor.bzl`, `ctor/echo.bzl`) and the root package file `root` first.
fn with(a: Allocator, root: []const u8, files: []const [2][]const u8) ![]const [2][]const u8 {
    const head = [_][2][]const u8{ .{ "ctor/ctor.bzl", ctor_bzl }, .{ "ctor/echo.bzl", echo_bzl }, .{ "RULES.defaults", root } };
    return std.mem.concat(a, [2][]const u8, &[_][]const [2][]const u8{ &head, files });
}

test "modifiers: a PACKAGE modifier applies to every target below it, and to none elsewhere" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try with(a, root_package, &.{
        .{ "pkg/RULES.defaults", comptime group("[\"//cfg:arm64\"]") },
        .{ "pkg/RULES", "stub(name = \"x\")\n" },
        .{ "pkg/sub/RULES", "stub(name = \"y\")\n" },
        .{ "top/RULES", "stub(name = \"z\")\n" },
    });
    const arm = try cfgText(a, "root//cfg:linux_x86_64+arm64", &.{ "linux", "arm64" });
    const want = try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg/sub:y ({s})\nroot//pkg:x ({s})\nroot//top:z ({s})\nerr:\n", .{ arm, arm, try platformText(a, "linux_x86_64") });
    try kit.expectCquery(files, &.{ "//pkg:x", "//pkg/sub:y", "//top:z", on_linux }, want);
}

test "modifiers: a target modifier overrides its package's, and a child package's group comes after its parent's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try with(a, root_package ++ comptime group("[\"//cfg:macos\"]"), &.{
        .{ "pkg/RULES.defaults", comptime group("[\"//cfg:arm64\", \"//cfg:linux\"]") },
        .{ "pkg/RULES", "stub(name = \"x\", modifiers = [\"//cfg:x86_64\"])\nstub(name = \"y\")\n" },
    });
    // The package's groups, the root's first: macos, then arm64 and linux; then the target's x86_64 over arm64.
    const want = try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:x ({s})\nroot//pkg:y ({s})\nerr:\n", .{
        try cfgText(a, "root//cfg:linux_x86_64+arm64,linux,macos,x86_64", &.{ "linux", "x86_64" }),
        try cfgText(a, "root//cfg:linux_x86_64+arm64,linux,macos", &.{ "linux", "arm64" }),
    });
    try kit.expectCquery(files, &.{ "//pkg:x", "//pkg:y", on_linux }, want);
}

test "modifiers: a modifier naming no configuration target is refused with the text, one that is no label is a soft error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = "stub(name = \"nope\", modifiers = [\"//cfg:nope\"])\nstub(name = \"plain\", modifiers = [\"//pkg:x\"])\nstub(name = \"x\")\n" ++
        "stub(name = \"word\", modifiers = [\"not a label\", \"//cfg:arm64\"])\nstub(name = \"bad\", modifiers = [\"//cfg:\"])\n";
    const files = try with(a, root_package, &.{.{ "pkg/RULES", build }});
    try t.expectEqualStrings(
        "Resolving modifiers for target `root//pkg:nope`\nUnknown target `nope` from package `root//cfg`.",
        try kit.cqueryRefusal(a, files, &.{ "//pkg:nope", on_linux }),
    );
    try t.expectEqualStrings(
        "Resolving modifiers for target `root//pkg:plain`\nParameter `refs` to post-constraint analysis function must only contain configuration rules. root//pkg:x is not a configuration rule.",
        try kit.cqueryRefusal(a, files, &.{ "//pkg:plain", on_linux }),
    );
    // A ref that is no label: the label's own refusal.
    const bad = try kit.cqueryRefusal(a, files, &.{ "//pkg:bad", on_linux });
    try t.expect(std.mem.startsWith(u8, bad, "Resolving modifiers for target `root//pkg:bad`\n"));
    // A modifier that is no label is passed on as written, and reported.
    const want = try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:word ({s})\nerr:\nWarning: soft error cfg_modifier_unresolvable: Modifier is not a target label: `not a label`\n", .{try cfgText(a, "root//cfg:linux_x86_64+arm64", &.{ "linux", "arm64" })});
    try kit.expectCquery(files, &.{ "//pkg:word", on_linux }, want);
}

/// A constructor whose `stage0` fails with the JSON of the modifiers it is given: what the grammar wrote back, in its order.
/// (A package file has no `def`: the function is in `ctor/echo.bzl`, which `with` adds.)
const echo_bzl = "def s0(**kwargs):\n    fail(json.encode([kwargs[\"package_modifiers\"], kwargs[\"target_modifiers\"], kwargs[\"cli_modifiers\"], kwargs[\"rule_name\"], kwargs[\"aliases\"], kwargs[\"extra_data\"], kwargs[\"configuring_exec_dep\"], kwargs[\"legacy_platform\"] == None]))\n";

const echo_root = "load(\"//ctor:echo.bzl\", \"s0\")\n" ++
    "set_cfg_constructor(stage0 = s0, stage1 = s0, key = \"buck.cfg_modifiers\", aliases = {\"a\": \"b\"}, extra_data = [1])\n";

/// The JSON `stage0` of `echo_root` fails with for `target`, over `files`.
fn echoed(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    const got = try kit.cqueryRefusal(a, files, &.{target});
    const at = std.mem.indexOf(u8, got, "fail: ") orelse return got;
    const rest = got[at + "fail: ".len ..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
}

test "modifiers: modifier order is deterministic: match keys by their text, the first of one label kept, DEFAULT then _type last" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const target =
        \\stub(name = "x", modifiers = [{"_type": "ModifiersMatch", "root//cfg:linux": "//cfg:x86_64", "DEFAULT": "//cfg:arm64", "//cfg:linux": "//cfg:arm64", "bad key": None}, "//cfg:macos", "not a label", 3, None])
        \\
    ;
    const files = try with(a, echo_root, &.{
        .{ "pkg/RULES.defaults", comptime group("[\"//cfg:macos\", {\"_type\": \"ModifiersMatch\"}]") ++ "write_package_value(\"other.key\", 1)\n" },
        .{ "pkg/sub/RULES.defaults", sub_package },
        .{ "pkg/sub/RULES", target ++ "stub(name = \"y\", modifiers = {\"k\": \"//cfg:arm64\"})\n" },
    });
    const want = "[[{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierPackageLocation\",\"package_path\":\"x\"},\"modifiers\":[\"root//cfg:macos\",{\"_type\":\"ModifiersMatch\"}],\"rule_name\":null}," ++ sub_groups ++ "]," ++
        "[{\"root//cfg:linux\":\"root//cfg:arm64\",\"bad key\":null,\"DEFAULT\":\"root//cfg:arm64\",\"_type\":\"ModifiersMatch\"},\"root//cfg:macos\",\"not a label\",3,null]," ++
        "[],\"stub\",{\"a\":\"b\"},[1],false,true]";
    // The same twice: each call writes the modifiers anew from what the packages and the target hold.
    try t.expectEqualStrings(want, try echoed(a, files, "//pkg/sub:x"));
    try t.expectEqualStrings(want, try echoed(a, files, "//pkg/sub:x"));
    // A target's modifiers that are no list are kept as written.
    const y = try echoed(a, files, "//pkg/sub:y");
    try t.expect(std.mem.indexOf(u8, y, "7],{\"k\":\"//cfg:arm64\"},[],\"stub\"") != null);
}

/// The groups `pkg/sub/RULES.defaults` adds to its parent's: two that fit, the second with a rule name and its keys out of order; then one
/// that does not fit each way a group can fail to; then a value that is no group.
const sub_package = "set_modifiers(get_parent_modifiers() + [" ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierTargetLocation\"}, \"modifiers\": None}, " ++
    "{\"rule_name\": \"stub\", \"_type\": \"TaggedModifiers\", \"modifiers\": [\"//cfg:arm64\"], \"location\": {\"_type\": \"ModifierTargetLocation\"}}, " ++
    "{\"_type\": \"TaggedModifiers\"}, " ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierPackageLocation\"}, \"modifiers\": []}, " ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierPackageLocation\", \"package_path\": 1}, \"modifiers\": []}, " ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"Other\"}, \"modifiers\": []}, " ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierTargetLocation\"}, \"modifiers\": [], \"rule_name\": 1}, " ++
    "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierTargetLocation\"}}, " ++
    "{\"_type\": 1}, 7])\n";

/// What `stage0` is given for `sub_package`'s groups: those that fit written in the grammar's order, the others as written, their keys
/// sorted.
const sub_groups = "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierTargetLocation\"},\"modifiers\":null,\"rule_name\":null}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierTargetLocation\"},\"modifiers\":[\"root//cfg:arm64\"],\"rule_name\":\"stub\"}," ++
    "{\"_type\":\"TaggedModifiers\"}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierPackageLocation\"},\"modifiers\":[]}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierPackageLocation\",\"package_path\":1},\"modifiers\":[]}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"Other\"},\"modifiers\":[]}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierTargetLocation\"},\"modifiers\":[],\"rule_name\":1}," ++
    "{\"_type\":\"TaggedModifiers\",\"location\":{\"_type\":\"ModifierTargetLocation\"}}," ++
    "{\"_type\":1},7";

test "modifiers: what does not fit the grammar is reported once per answer, a package's before a target's, in the order read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try with(a, echo_root, &.{
        .{ "pkg/RULES.defaults", "set_modifiers({\"b\": 1.5, \"a\": [2, \"q\\n\\\"\\\\\\t\\r\\b\\f\\x01\\x0b\"]})\n" },
        .{ "pkg/RULES", "stub(name = \"x\", modifiers = [{\"_type\": \"ModifiersMatch\", \"zz\": \"no\", \"aa\": [\"also no\"]}, {\"_type\": \"TaggedModifiers\"}, {1: 2}, (True, None)])\n" },
    });
    var repo = try kit.Repo.init(a, files, kit.rules_src);
    var g = try repo.graph(a, t.allocator);
    defer g.deinit();
    const n = try g.node(try kit.label(&repo, a, "//pkg:x"));
    const cfg: config.Configuration = .{ .builtin = .unspecified };
    try t.expectError(error.Refused, config.modifier.targetConfiguration(&g, n, &cfg));
    try t.expect(std.mem.startsWith(u8, g.message, "Resolving modifiers for target `root//pkg:x`\n"));
    const want = [_][]const u8{
        "Modifier does not fit the modifier grammar: `{\"a\":[2,\"q\\n\\\"\\\\\\t\\r\\b\\f\\u0001\\u000b\"],\"b\":1.5}`",
        "Modifier is not a target label: `aa`",
        "Modifier does not fit the modifier grammar: `[\"also no\"]`",
        "Modifier is not a target label: `zz`",
        "Modifier is not a target label: `no`",
        "Modifier does not fit the modifier grammar: `{\"_type\":\"TaggedModifiers\"}`",
        "Modifier does not fit the modifier grammar: `\"{1: 2}\"`",
        "Modifier does not fit the modifier grammar: `[true,null]`",
    };
    try t.expectEqual(want.len, g.soft_errors.items.len);
    for (want, g.soft_errors.items) |w, got| try t.expectEqualStrings(w, got);
    // A refused answer is not kept: asked again, it is computed, and reported, again.
    try t.expectError(error.Refused, config.modifier.targetConfiguration(&g, n, &cfg));
    try t.expectEqual(want.len * 2, g.soft_errors.items.len);
}

test "modifiers: no constructor, no modifier, or a configuration target leaves the configuration as it is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const linux = try platformText(a, "linux_x86_64");
    // No constructor: modifiers are not read.
    const none = [_][2][]const u8{ .{ "pkg/RULES.defaults", comptime group("[\"//cfg:arm64\"]") }, .{ "pkg/RULES", "stub(name = \"x\", modifiers = [\"//cfg:arm64\"])\n" } };
    try kit.expectCquery(&none, &.{ "//pkg:x", on_linux }, try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:x ({s})\nerr:\n", .{linux}));
    // A constructor, but neither the package nor the target has a modifier (`None` and `[]` are none).
    const files = try with(a, root_package ++ comptime group("[\"//cfg:arm64\"]"), &.{.{ "pkg/RULES", "stub(name = \"x\", modifiers = None)\nstub(name = \"y\", modifiers = [])\n" }});
    const quiet = try with(a, root_package, &.{.{ "pkg/RULES", "stub(name = \"x\", modifiers = None)\nstub(name = \"y\", modifiers = [])\n" }});
    try kit.expectCquery(quiet, &.{ "//pkg:x", "//pkg:y", on_linux }, try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:x ({s})\nroot//pkg:y ({s})\nerr:\n", .{ linux, linux }));
    // A configuration target, under the root's modifiers: left as it is (`cquery` configures it for its platform).
    const got = try kit.cquery(a, files, kit.rules_src, &.{ "//cfg:linux", on_linux });
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "exit 0\nout:\nroot//cfg:linux ({s})\nerr:\n", .{linux}), got);
}

test "modifiers: with no platform the constructor is given None, and the configuration it gives is taken" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try with(a, root_package, &.{.{ "pkg/RULES", "stub(name = \"x\", modifiers = [\"//cfg:arm64\", \"//cfg:arm64\"])\n" }});
    try kit.expectCquery(files, &.{"//pkg:x"}, try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:x ({s})\nerr:\n", .{try cfgText(a, "cfg+arm64", &.{"arm64"})}));
}

test "modifiers: an exec dep takes the constructor's configuration for its execution platform, the platform's constraints above its modifiers" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = "execution_platforms = [\"mac\"]\n" ++ kit.rules_src ++ "\n[platforms]\nmac = \"root//cfg:macos_arm64\"\n";
    const files = try with(a, root_package, &.{
        .{ "tools/RULES.defaults", comptime group("[\"//cfg:linux\", \"//cfg:x86_64\"]") },
        .{ "tools/RULES", "stub(name = \"tool\", visibility = [\"PUBLIC\"])\n" },
        .{ "use/RULES", "tool_user(name = \"u\", exec_deps = [\"//tools:tool\"])\n" },
    });
    const tool = try cfgText(a, "root//cfg:macos_arm64+exec+arm64,linux,macos,x86_64", &.{ "macos", "arm64" });
    const want = try std.fmt.allocPrint(a, "exit 0\nout:\n{{\n  \"root//use:u ({s})\": {{\n    \"exec_deps\": [\n      \"root//tools:tool ({s})\"\n    ]\n  }}\n}}\nerr:\n", .{ try platformText(a, "linux_x86_64"), tool });
    try kit.expectCqueryWith(files, rules, &.{ "//use:u", on_linux, "-a", "exec_deps" }, want);
}

test "modifiers: what the constructor gives is checked, a refusal under the target it was resolving" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const header = "Resolving modifiers for target `root//pkg:x`\n";
    const cases = [_][2][]const u8{
        .{ "def s0(**kw):\n    return [[], None]\ndef s1(refs, params):\n    return None\n", "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not [[], None]" },
        .{ "def s0(**kw):\n    return (1, None)\ndef s1(refs, params):\n    return None\n", "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not (1, None)" },
        .{ "def s0(**kw):\n    return ([1], None)\ndef s1(refs, params):\n    return None\n", "the `stage0` function of the configuration constructor must return a tuple of a list of strings and a value, not ([1], None)" },
        .{ "def s0(**kw):\n    return ((), None)\ndef s1(refs, params):\n    return refs\n", "the `stage1` function of the configuration constructor must return a `PlatformInfo`, not {}" },
        .{ "def s0(**kw):\n    return ((), None)\ndef s1(refs, params):\n    return PlatformInfo(label = \"bad label\", configuration = ConfigurationInfo(constraints = {}, values = {}))\n", "`bad label`: " },
    };
    for (cases) |c| {
        const root = "load(\"//ctor:case.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\")\n";
        const files = [_][2][]const u8{ .{ "ctor/case.bzl", c[0] }, .{ "RULES.defaults", root }, .{ "pkg/RULES", "stub(name = \"x\", modifiers = [\"//cfg:arm64\"])\n" } };
        const got = try kit.cqueryRefusal(a, &files, &.{ "//pkg:x", on_linux });
        try t.expect(std.mem.startsWith(u8, got, header));
        try t.expect(std.mem.startsWith(u8, got[header.len..], c[1]));
    }
    // A target whose metadata has the constructor's key.
    const meta = try with(a, root_package, &.{.{ "pkg/RULES", "stub(name = \"x\", metadata = {\"buck.cfg_modifiers\": []})\n" }});
    try t.expectEqualStrings(
        header ++ "Target `root//pkg:x` sets `metadata[\"buck.cfg_modifiers\"]` which is no longer supported. Use the first-class `modifiers` attribute instead.",
        try kit.cqueryRefusal(a, meta, &.{ "//pkg:x", on_linux }),
    );
    // A root package file that fails refuses every target.
    const failing = [_][2][]const u8{ .{ "RULES.defaults", "fail(\"stop\")\n" }, .{ "pkg/RULES", "stub(name = \"x\")\n" } };
    const got = try kit.cqueryRefusal(a, &failing, &.{ "//pkg:x", on_linux });
    try t.expect(std.mem.startsWith(u8, got, "Error evaluating "));
}

/// The `out` of `//pkg:x`, a stub whose `out` is `f()`, the function of `pkg/f.bzl` that returns `expr`.
fn outOf(a: Allocator, expr: []const u8) ![]const u8 {
    const bzl = try std.mem.concat(a, u8, &.{ "def f():\n    return ", expr, "\n" });
    const files = [_][2][]const u8{ .{ "pkg/f.bzl", bzl }, .{ "pkg/RULES", "load(\":f.bzl\", \"f\")\nstub(name = \"x\", out = f())\n" } };
    return kit.cquery(a, &files, kit.rules_src, &.{ "//pkg:x", on_linux, "-a", "out" });
}

fn expectOut(want: []const u8, expr: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try outOf(a, expr);
    const key = "\"out\": \"";
    const at = std.mem.indexOf(u8, got, key) orelse return t.expectEqualStrings(want, got);
    const rest = got[at + key.len ..];
    try t.expectEqualStrings(want, rest[0..std.mem.indexOfScalar(u8, rest, '"').?]);
}

fn expectFails(want: []const u8, expr: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try outOf(a, expr);
    try t.expect(std.mem.startsWith(u8, got, "exit 1\n"));
    if (std.mem.indexOf(u8, got, want) == null) {
        std.debug.print("want {s} in:\n{s}\n", .{ want, got });
        return error.TestExpectedEqual;
    }
}

test "natives: call_stack_frame names each call being run, innermost first, and the file whose code made it" {
    try expectOut("call_stack_frame root//pkg/f.bzl|f root//pkg/RULES|None", "\"|\".join([str(call_stack_frame(0).func_name) + \" \" + call_stack_frame(0).module_path, call_stack_frame(1).func_name + \" \" + call_stack_frame(1).module_path, str(call_stack_frame(2))])");
    try expectFails("Type of parameter `n` doesn't match, expected `int` not below 0, actual `-1`", "call_stack_frame(-1)");
    try expectFails("Type of parameter `n` doesn't match, expected `int` not below 0, actual `\"0\"`", "call_stack_frame(\"0\")");
}

test "natives: dedupe keeps the first of each same value, and an equal value that is not the same" {
    try expectOut("[1, [], [], 2]", "str(dedupe((lambda l: [1, l, [], 1, l, 2])([])))");
    try expectOut("a", "\" \".join(dedupe((lambda s: (s, s))(\"a\")))");
    try expectFails("Type of parameter `val` doesn't match, expected `list | tuple`, actual `int`", "dedupe(1)");
}

test "natives: soft_error fails as Buck2 outside Meta does, its category checked first" {
    try expectFails("Error produced by Starlark: starlark_my_error: it broke", "soft_error(\"starlark_my_error\", \"it broke\", quiet = True, stack = False)");
    try expectFails("soft_error originated from starlark should have category starting with `starlark_`, got: `mine`", "soft_error(\"mine\", \"m\")");
    for ([_][]const u8{ "starlark_", "starlark__x", "starlark_X", "starlark_x2" }) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        try expectFails(try std.fmt.allocPrint(a, "Invalid category, must be lower_snake_case, got `{s}`", .{c}), try std.fmt.allocPrint(a, "soft_error(\"{s}\", \"m\")", .{c}));
    }
    try expectFails("Type of parameter `message` doesn't match, expected `str`, actual `int`", "soft_error(\"starlark_x\", 1)");
    try expectFails("Type of parameter `quiet` doesn't match, expected `None | bool`, actual `int`", "soft_error(\"starlark_x\", \"m\", quiet = 1)");
}

/// A constructor that takes `//cfg:arm64` whatever it is given, with aliases and extra data, for the sweeps below.
const swept_bzl =
    \\def s0(**kwargs):
    \\    return (["//cfg:arm64"], kwargs["configuring_exec_dep"])
    \\def s1(refs, params):
    \\    cv = refs["//cfg:arm64"][ConstraintValueInfo]
    \\    return PlatformInfo(label = "swept+exec" if params else "swept", configuration = ConfigurationInfo(constraints = {cv.setting.label: cv}, values = {}))
    \\
;

const swept_root = "load(\"//ctor:swept.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\", aliases = {\"a\": \"b\"}, extra_data = [1])\n";

/// A package and a target with a modifier of each kind of the grammar, and each kind of what does not fit it.
const swept_files = [_][2][]const u8{
    .{ "ctor/swept.bzl", swept_bzl },
    .{ "RULES.defaults", swept_root },
    .{ "pkg/RULES.defaults", "set_modifiers([{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierPackageLocation\", \"package_path\": \"x\"}, \"modifiers\": " ++
        "[\"//cfg:arm64\", {\"_type\": \"ModifiersMatch\", \"//cfg:linux\": {\"_type\": \"ModifiersMatch\", \"DEFAULT\": \"also not a label\"}, \"bad key\": None, \"DEFAULT\": [\"//cfg:arm64\"]}, \"not a label\", {\"a\": [1, True, False, None, \"q\\n\", [2]]}], \"rule_name\": None}, " ++
        "{\"_type\": \"TaggedModifiers\", \"location\": {\"_type\": \"ModifierTargetLocation\"}, \"modifiers\": [\"//cfg:linux\"], \"rule_name\": \"stub\"}])\n" },
    .{ "pkg/RULES", "stub(name = \"x\", modifiers = [\"//cfg:arm64\", {\"_type\": \"ModifiersMatch\", \"DEFAULT\": \"//cfg:arm64\", \"nope\": None, \"nope2\": None}, {\"k\": [{1: 2}]}, \"not a label\"])\n" },
};

/// Configures `//pkg:x` of `files` for `//cfg:linux_x86_64` through the constructor, as a target a command asked for and as an exec
/// dep, twice each (the second time is the answer kept), all allocated from `a`; checks the configurations when no allocation was
/// refused. A refusal that says the interpreter ran out of memory, with an allocation refused, is `error.OutOfMemory`.
fn configureSwept(files: []const [2][]const u8, a: Allocator, refused: bool) !void {
    var repo = try kit.Repo.init(a, files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    configureBoth(&repo, &g, a, refused) catch |e| {
        if (e == error.Refused and refused and std.mem.indexOf(u8, g.message, "out of memory") != null) return error.OutOfMemory;
        if (e == error.Refused) std.debug.print("refused: {s}\n", .{g.message});
        return e;
    };
}

fn configureBoth(repo: *kit.Repo, g: *config.Graph, a: Allocator, refused: bool) !void {
    const x = try kit.label(repo, a, "//pkg:x");
    const n = try g.node(x);
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(g, try kit.label(repo, a, "//cfg:linux_x86_64"));
    for (0..2) |_| {
        const target = try config.modifier.targetConfiguration(g, n, cfg);
        const exec = try config.modifier.execDepConfiguration(g, x, cfg);
        if (refused) continue;
        // The check allocates on its own, so that each run makes the allocations of the first.
        var check = std.heap.ArenaAllocator.init(t.allocator);
        defer check.deinit();
        const c = check.allocator();
        try t.expectEqualStrings(try cfgText(c, "swept", &.{"arm64"}), try target.text(c));
        try t.expectEqualStrings(try cfgText(c, "swept+exec", &.{"arm64"}), try exec.text(c));
    }
    // An exec dep in a package that is not there is refused.
    if (config.modifier.execDepConfiguration(g, try kit.label(repo, a, "//nope:x"), cfg)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
    // Nine for each answer computed: the package's `also not a label`, `bad key`, its list under `DEFAULT` (a list is no modifier inside a
    // match), `not a label` and `{"a": ...}`; the target's `nope`, `nope2`, `{"k": ...}` and `not a label`. The two answers are computed once each.
    if (!refused) try t.expectEqual(2 * 9, g.soft_errors.items.len);
}

fn sweptRun(_: void, a: Allocator, refused: bool) !void {
    return configureSwept(&swept_files, a, refused);
}

test "modifiers: each kind of modifier is read, given to the constructor and kept, and stops cleanly at each allocation refused" {
    // Each allocation of the graph's allocator refused in turn, then each of the constructor's session (`fail_after` on its budget, set
    // once the packages are read: what the constructor is given and what it makes).
    try kit.sweepRuns({}, sweptRun);
    var k: usize = 0;
    while (true) : (k += 1) {
        kit.betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var repo = try kit.Repo.init(a, &swept_files, kit.rules_src);
        var g = try repo.graph(a, a);
        defer g.deinit();
        _ = try g.node(try kit.label(&repo, a, "//pkg:x"));
        _ = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
        const c = (try config.modifier.constructor(&g)).?;
        c.session.budget.fail_after = k;
        configureBoth(&repo, &g, a, false) catch |e| switch (e) {
            error.OutOfMemory => continue,
            error.Refused => {
                if (std.mem.indexOf(u8, g.message, "out of memory") != null) continue;
                std.debug.print("refused, and not for memory, with {d} allocations allowed: {s}\n", .{ k, g.message });
                return e;
            },
            else => return e,
        };
        break;
    }
}

/// The refusal of `//pkg:x` with the constructor `bzl` (`s0` and `s1` of `ctor/case.bzl`), with each allocation refused in turn: the
/// refusal is made whole or not at all.
const Refusing = struct {
    bzl: []const u8,
    want: []const u8,
    build: []const u8 = "stub(name = \"x\", modifiers = [\"//cfg:arm64\"])\nstub(name = \"y\")\n",
    fn run(r: Refusing, a: Allocator, refused: bool) !void {
        const root = "load(\"//ctor:case.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\")\n";
        const files = [_][2][]const u8{
            .{ "ctor/case.bzl", r.bzl },
            .{ "RULES.defaults", root },
            .{ "pkg/RULES", r.build },
        };
        var repo = try kit.Repo.init(a, &files, kit.rules_src);
        var g = try repo.graph(a, a);
        defer g.deinit();
        const n = try g.node(try kit.label(&repo, a, "//pkg:x"));
        const cfg: config.Configuration = .{ .builtin = .unspecified };
        _ = config.modifier.targetConfiguration(&g, n, &cfg) catch |e| {
            if (e != error.Refused) return e;
            if (refused and std.mem.indexOf(u8, g.message, "out of memory") != null) return error.OutOfMemory;
            if (std.mem.indexOf(u8, g.message, r.want) == null) {
                std.debug.print("want {s} in: {s}\n", .{ r.want, g.message });
                return error.TestExpectedEqual;
            }
            return;
        };
        return error.TestUnexpectedResult;
    }
};

test "modifiers: a refused constructor answer stops cleanly at each allocation refused" {
    const cases = [_]Refusing{
        .{ .bzl = "def s0(**kw):\n    return (1, None)\ndef s1(refs, params):\n    return None\n", .want = "must return a tuple of a list of strings and a value, not (1, None)" },
        .{ .bzl = "def s0(**kw):\n    return ([\"//pkg:y\"], None)\ndef s1(refs, params):\n    return None\n", .want = " //pkg:y is not a configuration rule." },
        .{ .bzl = "def s0(**kw):\n    return ([\"//pkg:none\"], None)\ndef s1(refs, params):\n    return None\n", .want = "Unknown target `none` from package `root//pkg`." },
        .{ .bzl = "def s0(**kw):\n    return ([\"not a label\"], None)\ndef s1(refs, params):\n    return None\n", .want = "Resolving modifiers for target `root//pkg:x`\n" },
        .{ .bzl = "def s0(**kw):\n    return ([], None)\ndef s1(refs, params):\n    return refs\n", .want = "must return a `PlatformInfo`, not {}" },
        .{ .bzl = "def s0(**kw):\n    fail(\"no\")\ndef s1(refs, params):\n    return None\n", .want = "fail: no" },
        .{ .bzl = "def s0(**kw):\n    return ([], None)\ndef s1(refs, params):\n    return None\n", .want = "which is no longer supported", .build = "stub(name = \"x\", metadata = {\"buck.cfg_modifiers\": []})\n" },
    };
    for (cases) |c| try kit.sweepRuns(c, Refusing.run);
}

test "natives: the natives stop cleanly at each allocation of the interpreter refused, and refuse a call missing its argument" {
    const files = [_][2][]const u8{
        .{ "pkg/f.bzl", "def f():\n    return str(call_stack_frame(0).func_name) + str(dedupe([1, 2, 1]))\n" },
        .{ "pkg/RULES", "load(\":f.bzl\", \"f\")\nstub(name = \"x\", out = f())\n" },
    };
    try kit.sweepInterpreter(&files, "//pkg:x");
    try expectFails("call_stack_frame: missing argument for n", "call_stack_frame()");
    try expectFails("dedupe: missing argument for val", "dedupe()");
    try expectFails("soft_error: missing argument for category", "soft_error()");
    try expectFails("Error produced by Starlark: starlark_x: m", "soft_error(\"starlark_x\", \"m\", quiet = None, stack = None)");
}
