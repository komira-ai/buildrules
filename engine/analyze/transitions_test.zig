//! Transitions targets define (transitions.zig), applied by engine/config where Buck2 applies them, over the kit's graph (kit_test.zig,
//! whose `Fixture` gives engine/config each from the target's analysis): a dependency's configuration changed by an
//! `attrs.transition_dep(cfg = "<label>")`, by the pair `(dep, "<label>")` of an `attrs.transition_dep()`, and by a rule's
//! `incoming_transition`; and each refusal, with Buck2's words.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const t = std.testing;

/// `pkg/defs.bzl`: `base`, a rule whose `OsInfo` is its `os`; rules whose `OsInfo` is their dependency's, through a transition a target
/// defines; and the configuration rules whose analysis gives one: `to`, which sets the setting `setting` to `value`, `without`, which
/// removes the setting `setting`, each written as the prelude's transitions are (a closure over values the analysis made, whose labels
/// are engine/analysis's), `each`, whose sub-targets give one each, its platform named by what the impl was given: `[exec]` reads the
/// `os` of the target whose edge it is on, `[none]` names no attribute (`attrs = []`: its impl is given `attrs`, a struct of no field, as Buck2 gives it whenever
/// the list is set) and `[partial]` is a callable that is no function, given no `attrs`; `picks`, which reads the target's `want`, and
/// `flip`, which is not idempotent. `count()` counts the analyses of `to`.
const defs =
    \\OsInfo = provider(fields = ["os"])
    \\
    \\def _base(ctx):
    \\    return [DefaultInfo(), OsInfo(os = ctx.attrs.os)]
    \\
    \\base = rule(impl = _base, attrs = {"os": attrs.string()})
    \\
    \\def _reads(ctx):
    \\    return [DefaultInfo(), OsInfo(os = ctx.attrs.dep[OsInfo].os)]
    \\
    \\by_label = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:to_exec")})
    \\by_sub = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:each[exec]"), "os": attrs.string()})
    \\by_sub_none = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:each[none]")})
    \\by_sub_partial = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:each[partial]")})
    \\by_missing_sub = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:each[nope]")})
    \\by_no_info = rule(impl = _reads, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:plain")})
    \\by_option = rule(impl = _reads, attrs = {"dep": attrs.option(attrs.transition_dep(cfg = "//pkg:to_exec"), default = None)})
    \\by_pair = rule(impl = _reads, attrs = {"dep": attrs.transition_dep()})
    \\incoming = rule(impl = _base, attrs = {"os": attrs.string(), "want": attrs.string(default = "")}, supports_incoming_transition = True)
    \\
    \\def _value(setting, value):
    \\    return ConstraintValueInfo(setting = ConstraintSettingInfo(label = setting.raw_target()), label = value.raw_target())
    \\
    \\def _to(ctx):
    \\    count()
    \\    value = _value(ctx.attrs.setting, ctx.attrs.value)
    \\    def _tr(platform: PlatformInfo) -> PlatformInfo:
    \\        constraints = dict(platform.configuration.constraints)
    \\        constraints[value.setting.label] = value
    \\        return PlatformInfo(label = "to_" + value.label.name, configuration = ConfigurationInfo(constraints = constraints, values = {}))
    \\    return [DefaultInfo(), TransitionInfo(impl = _tr)]
    \\
    \\to = rule(impl = _to, attrs = {"setting": attrs.label(), "value": attrs.label()}, is_configuration_rule = True)
    \\
    \\def _without(ctx):
    \\    setting = ctx.attrs.setting.raw_target()
    \\    def _tr(platform):
    \\        constraints = dict(platform.configuration.constraints)
    \\        constraints.pop(setting, None)
    \\        return PlatformInfo(label = "without", configuration = ConfigurationInfo(constraints = constraints, values = {}))
    \\    return [DefaultInfo(), TransitionInfo(impl = _tr)]
    \\
    \\without = rule(impl = _without, attrs = {"setting": attrs.label()}, is_configuration_rule = True)
    \\
    \\def _each(ctx):
    \\    value = _value(ctx.attrs.setting, ctx.attrs.value)
    \\    tr = lambda platform, attrs = None, value = value: PlatformInfo(
    \\        label = "each_" + ("-" if attrs == None else attrs.os if hasattr(attrs, "os") else "nothing"),
    \\        configuration = ConfigurationInfo(constraints = platform.configuration.constraints | {value.setting.label: value}, values = {}),
    \\    )
    \\    return [DefaultInfo(sub_targets = {
    \\        "exec": [TransitionInfo(impl = tr, attrs = ["os"])],
    \\        "none": [TransitionInfo(impl = tr, attrs = [])],
    \\        "partial": [TransitionInfo(impl = partial(tr, value = value))],
    \\    })]
    \\
    \\each = rule(impl = _each, attrs = {"setting": attrs.label(), "value": attrs.label()}, is_configuration_rule = True)
    \\
    \\def _picks(ctx):
    \\    values = {"exec": _value(ctx.attrs.setting, ctx.attrs.exec), "linux": _value(ctx.attrs.setting, ctx.attrs.linux)}
    \\    def _tr(platform, attrs):
    \\        constraints = dict(platform.configuration.constraints)
    \\        constraints[values[attrs.want].setting.label] = values[attrs.want]
    \\        return PlatformInfo(label = "picked_" + attrs.want, configuration = ConfigurationInfo(constraints = constraints, values = {}))
    \\    return [DefaultInfo(), TransitionInfo(impl = _tr, attrs = ("want",))]
    \\
    \\picks = rule(impl = _picks, attrs = {"setting": attrs.label(), "exec": attrs.label(), "linux": attrs.label()}, is_configuration_rule = True)
    \\
    \\def _flip(ctx):
    \\    return [DefaultInfo(), TransitionInfo(impl = lambda platform: PlatformInfo(label = platform.label + "+", configuration = platform.configuration))]
    \\
    \\flip = rule(impl = _flip, attrs = {}, is_configuration_rule = True)
    \\
    \\def _broken(ctx):
    \\    fail("boom")
    \\
    \\broken = rule(impl = _broken, attrs = {}, is_configuration_rule = True)
    \\
;

/// `pkg/RULES`: `base` (whose `os` is the os of its configuration), the transition targets, and a target of each rule that reads one.
const build =
    \\load(":defs.bzl", "base", "broken", "by_label", "by_missing_sub", "by_no_info", "by_option", "by_pair", "by_sub", "by_sub_none", "by_sub_partial", "each", "flip", "incoming", "picks", "to", "without")
    \\
    \\OS = select({"//cfg:exec_os": "exec", "//cfg:linux_os": "linux", "DEFAULT": "none"})
    \\
    \\base(name = "base", os = OS)
    \\base(name = "plain", os = "plain")
    \\to(name = "to_exec", setting = "//cfg:os", value = "//cfg:exec_os")
    \\without(name = "without_os", setting = "//cfg:os")
    \\each(name = "each", setting = "//cfg:os", value = "//cfg:exec_os")
    \\picks(name = "picks", setting = "//cfg:os", exec = "//cfg:exec_os", linux = "//cfg:linux_os")
    \\flip(name = "flip")
    \\broken(name = "broken")
    \\by_label(name = "by_label", dep = ":base")
    \\by_label(name = "by_label_too", dep = ":base")
    \\by_sub(name = "by_sub", dep = ":base", os = OS)
    \\by_sub_none(name = "by_sub_none", dep = ":base")
    \\by_sub_partial(name = "by_sub_partial", dep = ":base")
    \\by_missing_sub(name = "by_missing_sub", dep = ":base")
    \\by_no_info(name = "by_no_info", dep = ":base")
    \\by_option(name = "by_option", dep = ":base")
    \\by_pair(name = "by_pair", dep = (":base", ":without_os"))
    \\by_pair(name = "by_flip", dep = (":base", ":flip"))
    \\by_pair(name = "by_broken", dep = (":base", ":broken"))
    \\incoming(name = "moved", os = OS, incoming_transition = ":to_exec")
    \\incoming(name = "picked", os = OS, want = "exec", incoming_transition = ":picks")
    \\incoming(name = "staying", os = OS)
    \\
;

const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };

/// What configuring and analysing `//pkg:<name>` for `//cfg:linux` gives: the configuration of its one dependency (the target a forward
/// node stands for, or the dependency of its attribute), `-` when it has none, and the `os` of its `OsInfo`; or `error: ` and the
/// refusal.
fn seen(a: Allocator, name: []const u8) ![]const u8 {
    var f: kit.Fixture = undefined;
    f.init(a, &files, .{}) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const target = try std.fmt.allocPrint(a, "//pkg:{s}", .{name});
    const n = f.node(target) catch |e| return if (e == error.Refused) std.fmt.allocPrint(a, "error: {s}", .{f.graph.message}) else e;
    const r = try f.analyseNode(n);
    const info = r.providers.providers[1];
    const os = info.get("os").?.string;
    const dep = if (n.deps.len == 0) "-" else n.deps[0].label.cfg.name;
    return std.fmt.allocPrint(a, "{s} {s}", .{ dep, os });
}

fn expectSeen(name: []const u8, want: []const u8) !void {
    const Run = struct {
        name: []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try seen(a, r.name);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try kit.sweepRuns(Run{ .name = name, .want = want }, Run.run);
}

/// Expects configuring `//pkg:<name>` to be refused with a message that starts with `want`.
fn expectRefused(name: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try seen(arena.allocator(), name);
    if (!std.mem.startsWith(u8, got, want)) {
        std.debug.print("got:  {s}\nwant: {s}...\n", .{ got, want });
        return error.TestUnexpectedResult;
    }
}

test "transitions: a transition_dep whose cfg is a label builds its dependency in the configuration that target's TransitionInfo gives" {
    try expectSeen("by_label", "to_exec_os exec");
    // Inside an `attrs.option`, too.
    try expectSeen("by_option", "to_exec_os exec");
}

test "transitions: a transition_dep's pair (dep, label) builds the dependency in the configuration the label's TransitionInfo gives" {
    // The transition pops the os setting by the label engine/analysis made, from the platform engine/config gave: the two are one key.
    try expectSeen("by_pair", "without none");
}

test "transitions: a rule's incoming_transition moves the target to the configuration the target it names gives, as a forward node" {
    try expectSeen("moved", "to_exec_os exec");
    // A transition that names attributes reads the target's own.
    try expectSeen("picked", "picked_exec exec");
    // With none named, the target stays in its configuration.
    try expectSeen("staying", "- linux");
}

test "transitions: a label with a sub-target reads the TransitionInfo of that sub-target, as a dependency on it reads its providers" {
    // The impl reads the `os` of the target whose edge it is on (as Buck2 reads an outgoing transition's attributes), resolved in that
    // target's configuration.
    try expectSeen("by_sub", "each_linux exec");
    try expectSeen("by_sub_none", "each_nothing exec");
    try expectSeen("by_sub_partial", "each_- exec");
}

test "transitions: the target that defines a transition is analysed once per graph, however many edges take it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &files, .{});
    defer f.deinit();
    for ([_][]const u8{ "//pkg:by_label", "//pkg:by_label_too", "//pkg:moved" }) |target| {
        const n = try f.node(target);
        try t.expectEqualStrings("to_exec_os", (n.forward orelse n.deps[0]).label.cfg.name);
    }
    try t.expectEqual(@as(u32, 1), f.calls);
}

test "transitions: a target whose analysis gives no TransitionInfo is refused with Buck2's words" {
    try expectRefused("by_no_info", "error: Expected `root//pkg:plain` to be a transition target, but it had no `TransitionInfo` provider.");
}

test "transitions: a sub-target the transition target does not have is refused with Buck2's words" {
    try expectRefused("by_missing_sub", "error: Error fetching the transition `root//pkg:each[nope]`\nerror: requested sub target named `nope` of target `root//pkg:each (<unbound>)` is not available. Available subtargets are: `[\"exec\", \"none\", \"partial\"]`");
}

test "transitions: a transition target whose analysis fails refuses the graph with the analysis's failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try seen(arena.allocator(), "by_broken");
    try t.expect(std.mem.startsWith(u8, got, "error: root//pkg:broken (<unbound>): "));
    try t.expect(std.mem.indexOf(u8, got, "boom") != null);
}

test "transitions: a transition a target defines is checked as any other, its id the target's label" {
    try expectRefused("by_flip", "error: Error computing transition `root//pkg:flip (");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try seen(arena.allocator(), "by_flip");
    try t.expect(std.mem.indexOf(u8, got, "transition applied again to transition output did not produce identical `PlatformInfo`, the diff:") != null);
}
