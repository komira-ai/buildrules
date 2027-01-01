//! Transitions applied to providers another module made (transition.zig's adoption): engine/analysis replaces providers.zig's
//! `PlatformInfo` and its kin in a file's globals, so an `impl` returns values providers.zig did not make. The fakes here stand for
//! them; each test configures `//pkg:t` through an incoming transition that uses them, as the transition tests do with
//! providers.zig's own values.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
const eval = @import("starlark_eval");
const fx = @import("transition_kit_test.zig");
const t = std.testing;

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
/// A host value named as a provider whose attributes give none of its fields.
const fake_hollow_kind: eval.value.HostKind = .{ .name = "PlatformInfo", .repr = fakeRepr, .attr = fakeAttr };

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

/// A label another module made: its attributes (`cell`, `package`, `name`, and `sub_target` when it has one) and its key.
const FakeLabel = struct { fields: eval.value.Struct, key: []const u8 };

/// The attribute `name` of a `FakeLabel`; reading one whose value is the string `"!fail"` fails.
fn fakeLabelAttr(ev: *eval.interp.Eval, ptr: *const anyopaque, name: []const u8) eval.interp.Error!?eval.value.Value {
    const l: *const FakeLabel = @ptrCast(@alignCast(ptr));
    const v = l.fields.field(name) orelse return null;
    if (v == .string and std.mem.eql(u8, v.string, "!fail")) return ev.fail("the fake label's `{}` cannot be read", &.{.{ .s = name }});
    return v;
}

fn fakeLabelKey(ptr: *const anyopaque) []const u8 {
    const l: *const FakeLabel = @ptrCast(@alignCast(ptr));
    return l.key;
}

/// The other module's label kinds, one of a name engine/config does not read as a label, and one named as a label with no attributes.
const fake_label_kinds = [_]eval.value.HostKind{
    .{ .name = "TargetLabel", .repr = fakeRepr, .attr = fakeLabelAttr, .key = fakeLabelKey },
    .{ .name = "ProvidersLabel", .repr = fakeRepr, .attr = fakeLabelAttr, .key = fakeLabelKey },
    .{ .name = "Label", .repr = fakeRepr, .attr = fakeLabelAttr, .key = fakeLabelKey },
    .{ .name = "TargetLabel", .repr = fakeRepr, .key = fakeLabelKey },
};

/// `fake_label(kind, cell, package, name[, sub_target])`: a label of `fake_label_kinds[kind]` whose attributes are the arguments, the
/// fifth its `sub_target` when given; its key is `cell//package:name`.
fn fakeLabel(ev: *eval.interp.Eval, _: ?eval.value.Value, args: eval.value.Args) eval.interp.Error!eval.value.Value {
    const p = args.positional;
    const l = try ev.arena.create(FakeLabel);
    const names: []const []const u8 = &.{ "cell", "package", "name", "sub_target" };
    const n: usize = @min(p.len - 1, 4);
    var key: std.Io.Writer.Allocating = .init(ev.arena);
    for (p[1..@min(p.len, 4)], 0..) |x, i| key.writer.print("{s}{s}", .{ if (i == 1) "//" else if (i == 2) ":" else "", if (x == .string) x.string else "?" }) catch return ev.oom();
    l.* = .{ .fields = .{ .names = names[0..n], .values = try ev.arena.dupe(eval.value.Value, p[1 .. 1 + n]) }, .key = key.written() };
    return .{ .host = .{ .kind = &fake_label_kinds[@intCast(eval.int.toI64(p[0].int).?)], .ptr = l } };
}

const fake_label_builtin: eval.value.Builtin = .{ .name = "fake_label", .call = fakeLabel };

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
    const globals = try a.alloc(eval.value.Named, n.globals.len + 7);
    @memcpy(globals[0..n.globals.len], n.globals);
    globals[n.globals.len + 6] = .{ .name = "fake_label", .value = .{ .builtin = &fake_label_builtin } };
    globals[n.globals.len + 2] = .{ .name = "fake_setting", .value = .{ .builtin = &fake_setting_builtin } };
    globals[n.globals.len + 3] = .{ .name = "fake_value", .value = .{ .builtin = &fake_value_builtin } };
    globals[n.globals.len + 4] = .{ .name = "fake_bare", .value = .{ .host = .{ .kind = &fake_bare_kind, .ptr = &fake_bare_struct } } };
    globals[n.globals.len + 5] = .{ .name = "fake_hollow", .value = .{ .host = .{ .kind = &fake_hollow_kind, .ptr = &fake_bare_struct } } };
    globals[n.globals.len] = .{ .name = "fake_platform", .value = .{ .builtin = &fake_platform_builtin } };
    globals[n.globals.len + 1] = .{ .name = "fake_index", .value = .{ .host = .{ .kind = &fake_provider_kind, .ptr = &fake_type } } };
    std.mem.sort(eval.value.Named, globals, {}, byName);
    n.globals = globals;
    return n;
}

/// A rule `t` whose incoming transition `TR` is `_tr`, defined by `body`, with the fakes in its globals.
fn fakeDefs(comptime body: []const u8) []const u8 {
    return fx.rule_impl ++ body ++ "TR = transition(impl = _tr, refs = {\"p\": \"//cfg:linux_x86_64\", \"v\": \"//cfg:os\"})\nt = rule(impl = _r, attrs = {}, cfg = TR)\n";
}

/// `//pkg:t` configured on `{L}` with the fakes: the name of the configuration it was moved to (`moved`) or is in (with its hash when
/// `full`), or `error: ` and the graph's refusal.
fn withFakes(a: Allocator, defs: []const u8, moved: bool, full: bool) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", fx.t_build } };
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
    try fx.expectRefusal(fx.bad("refs.v", "False"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    try fx.expectRefusal(fx.bad("K", "False"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    const loop = fx.rule_impl ++ "def _bad(platform, refs):\n    d = {}\n    d[\"k\"] = d\n    return d\n" ++
        "BAD = transition(impl = _bad, refs = {}, split = True)\nt = rule(impl = _r, attrs = {}, cfg = BAD)\n";
    try fx.expectRefusal(loop, fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function marked `split` must return a dict of `str` to `PlatformInfo`");
}

const fake_constraint_defs = fx.rule_impl ++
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

test "transition adoption: a host value named PlatformInfo whose attributes lack its fields is refused, naming the field" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return fake_hollow\n", "The `PlatformInfo` another module made has no field `label`");
}

/// A rule `t` whose transition `BAD` returns a dict 40 levels deep in which each level's two entries are the same dict: about 2^40
/// paths through 41 dicts.
fn fanOut(comptime split: []const u8) []const u8 {
    return fx.rule_impl ++ "def _bad(platform, refs):\n    x = {}\n    for _ in range(40):\n        x = {\"a\": x, \"b\": x}\n    return x\n" ++
        "BAD = transition(impl = _bad, refs = {}, split = " ++ split ++ ")\nt = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

test "transition adoption: a dict whose entries share a child, 40 levels deep, is refused as the wrong return type, each dict read once" {
    try fx.expectRefusal(fanOut("False"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    try fx.expectRefusal(fanOut("True"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function marked `split` must return a dict of `str` to `PlatformInfo`");
}

/// A rule `t` whose transition `BAD` returns a dict whose two entries are the dict itself.
fn selfFanOut(comptime split: []const u8) []const u8 {
    return fx.rule_impl ++ "def _bad(platform, refs):\n    d = {}\n    d[\"a\"] = d\n    d[\"b\"] = d\n    return d\n" ++
        "BAD = transition(impl = _bad, refs = {}, split = " ++ split ++ ")\nt = rule(impl = _r, attrs = {}, cfg = BAD)\n";
}

test "transition adoption: a dict whose two entries are itself is refused as the wrong return type, read once" {
    try fx.expectRefusal(selfFanOut("False"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function not marked as `split` must return a `PlatformInfo`");
    try fx.expectRefusal(selfFanOut("True"), fx.t_build, &.{ "//pkg:t", fx.on_linux }, fx.bad_header ++ "transition function marked `split` must return a dict of `str` to `PlatformInfo`");
}

test "transition adoption: a ref's providers are indexed by a provider, not by a string" {
    try expectWithFakesRefused("def _tr(platform, refs):\n    return refs.p[\"x\"]\n", "The providers of `root//cfg:linux_x86_64` are indexed by a provider, not \"x\"");
}

/// A transition `TR` that moves the target to a configuration whose one constraint is keyed by the label `setting` and valued by the
/// label `value` (each a `fake_label(...)` call), all of another module's making.
fn labelDefs(comptime setting: []const u8, comptime value: []const u8) []const u8 {
    return fx.rule_impl ++ "def _tr(platform, refs):\n    s = " ++ setting ++ "\n    return fake_platform(\"fl\", {}, {s: fake_value(fake_setting(s, None), " ++ value ++ ")})\n" ++
        "TR = transition(impl = _tr, refs = {})\nt = rule(impl = _r, attrs = {}, cfg = TR)\n";
}

test "transition adoption: a TargetLabel and a ProvidersLabel another module made, with or without a sub-target, are read as labels of their cell, package and name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    const os = try kit.label(&repo, a, "//cfg:os");
    const macos = try config.Configuration.of(a, "fl", &.{.{ .setting = os, .value = try kit.label(&repo, a, "//cfg:macos") }});
    try expectDefsWithFakes(labelDefs("fake_label(0, \"root\", \"cfg\", \"os\")", "fake_label(1, \"root\", \"cfg\", \"macos\", None)"), try macos.text(a), true, true);
    const sub = try config.Configuration.of(a, "fl", &.{.{ .setting = os, .value = try kit.label(&repo, a, "//cfg:macos[m]") }});
    try expectDefsWithFakes(labelDefs("fake_label(0, \"root\", \"cfg\", \"os\")", "fake_label(1, \"root\", \"cfg\", \"macos\", [\"m\"])"), try sub.text(a), true, true);
}

test "transition adoption: a host value that is not a label another module made stays as it is, and is refused where a label is read" {
    const why = "a key of the `constraints` of a `ConfigurationInfo` must be a `TargetLabel`, not fake";
    const value = "fake_label(1, \"root\", \"cfg\", \"macos\", None)";
    inline for (.{
        // Of a name that is no label's, or with no attributes.
        "fake_label(2, \"root\", \"cfg\", \"os\")",
        "fake_label(3, \"root\", \"cfg\", \"os\")",
        // An attribute that is not there (a `fake_label` of one argument too few has no `name`), or not a string.
        "fake_label(0, \"root\", \"cfg\")",
        "fake_label(0, \"root\", 1, \"os\")",
        // A sub-target that is neither None nor a list of strings.
        "fake_label(1, \"root\", \"cfg\", \"os\", \"m\")",
        "fake_label(1, \"root\", \"cfg\", \"os\", [1])",
    }) |setting| try expectDefsRefusedWithFakes(labelDefs(setting, value), why);
}

test "transition adoption: an attribute of a label another module made that fails to be read refuses the transition with that error" {
    const value = "fake_label(1, \"root\", \"cfg\", \"macos\", None)";
    try expectDefsRefusedWithFakes(labelDefs("fake_label(0, \"!fail\", \"cfg\", \"os\")", value), "the fake label's `cell` cannot be read");
    try expectDefsRefusedWithFakes(labelDefs("fake_label(0, \"root\", \"cfg\", \"os\", \"!fail\")", value), "the fake label's `sub_target` cannot be read");
}

/// Expects the file `defs` to be refused with a message that holds `why`.
fn expectDefsRefusedWithFakes(defs: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try withFakes(arena.allocator(), defs, false, false);
    if (!std.mem.startsWith(u8, got, "error: Error computing transition `root//pkg/defs.bzl:TR (") or std.mem.indexOf(u8, got, why) == null) {
        std.debug.print("got: {s}\nwant it to hold: {s}\n", .{ got, why });
        return error.TestUnexpectedResult;
    }
}
