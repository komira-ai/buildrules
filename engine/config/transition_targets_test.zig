//! Transitions targets define (configured.zig, `Targets.transition_targets`), with a fake for the host that analyses: it gives, for the
//! target `//pkg:gives` (and any sub-target of it), the transition object `TR` made a target's, for `//pkg:none` none, and for
//! `//pkg:refuses` a refusal of its own. Each place Buck2 applies one, once per graph for each label, and each refusal; and a graph with
//! no such host, which keeps a `transition_dep`'s value and refuses an `incoming_transition`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const attrs = @import("attrs");
const Transition = attrs.transition.Transition;
const t = std.testing;

/// `TR` drops every constraint of the platform, and fails when it is given `refs` (a transition a target defines is given none).
const defs =
    \\def _r(ctx):
    \\    return []
    \\def _bare(platform, refs = None):
    \\    if refs != None:
    \\        fail("refs given")
    \\    return PlatformInfo(label = "bare", configuration = ConfigurationInfo(constraints = {}, values = {}))
    \\TR = transition(impl = _bare, refs = {})
    \\carrier = rule(impl = _r, attrs = {}, cfg = TR)
    \\tt = rule(impl = _r, attrs = {}, is_configuration_rule = True)
    \\by_gives = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:gives")})
    \\by_sub = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:gives[x]")})
    \\by_none = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:none")})
    \\by_refuses = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:refuses")})
    \\by_nowhere = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:nowhere")})
    \\by_incompatible = rule(impl = _r, attrs = {"dep": attrs.transition_dep(cfg = "//pkg:incompatible")})
    \\by_pair = rule(impl = _r, attrs = {"dep": attrs.transition_dep()})
    \\incoming = rule(impl = _r, attrs = {}, supports_incoming_transition = True)
    \\
;

const build =
    \\load(":defs.bzl", "by_gives", "by_incompatible", "by_none", "by_nowhere", "by_pair", "by_refuses", "by_sub", "carrier", "incoming", "tt")
    \\carrier(name = "carrier")
    \\tt(name = "gives")
    \\tt(name = "none")
    \\tt(name = "refuses")
    \\tt(name = "incompatible", target_compatible_with = ["//cfg:linux"])
    \\stub(name = "b")
    \\by_gives(name = "gives_b", dep = ":b")
    \\by_gives(name = "gives_b_too", dep = ":b")
    \\by_sub(name = "sub_b", dep = ":b")
    \\by_none(name = "none_b", dep = ":b")
    \\by_refuses(name = "refuses_b", dep = ":b")
    \\by_nowhere(name = "nowhere_b", dep = ":b")
    \\by_incompatible(name = "incompatible_b", dep = ":b")
    \\by_pair(name = "pair_b", dep = (":b", ":gives"))
    \\incoming(name = "moved", incoming_transition = ":gives")
    \\incoming(name = "stays")
    \\
;

const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };

/// The fake host that analyses (the file comment); `asked` holds each configured label it was asked about, with its sub-target.
const Fake = struct {
    g: *config.Graph,
    asked: std.ArrayList([]const u8) = .empty,

    fn get(ptr: *anyopaque, node: *const config.configured.Node, sub: []const []const u8) config.graph.Error!?*const Transition {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        const a = f.g.a;
        const l = node.label.label;
        try f.asked.append(a, try std.fmt.allocPrint(a, "{s}{s}", .{ try node.label.text(a), if (sub.len == 0) "" else sub[0] }));
        if (std.mem.eql(u8, l.name, "none")) return null;
        if (std.mem.eql(u8, l.name, "refuses")) return f.g.refuse("the fake refuses `{s}`", &.{try l.text(a)});
        const carrier = try f.g.node(.{ .cell = l.cell, .package = l.package, .name = "carrier" });
        const tr = try a.create(Transition);
        tr.* = carrier.rule.cfg.?.*;
        tr.refs = &.{};
        tr.target = .{ .cell = l.cell, .package = l.package, .name = l.name, .sub = sub };
        return tr;
    }
};

/// Configures `//pkg:<name>` for `//cfg:linux_x86_64` in a graph whose host that analyses is the fake (none with `hosted` false): the
/// configuration of its one dependency (`-` for none) and the labels the fake was asked about; or `error: ` and the refusal.
fn configured(a: Allocator, names: []const []const u8, hosted: bool) ![]const u8 {
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    var fake: Fake = .{ .g = &g };
    var targets = config.configured.Targets.init(&g);
    if (hosted) targets.transition_targets = .{ .ctx = &fake, .get = Fake.get };
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    var out: std.Io.Writer.Allocating = .init(a);
    for (names) |name| {
        const n = try g.node(try kit.label(&repo, a, try std.fmt.allocPrint(a, "//pkg:{s}", .{name})));
        const c = targets.requested(n, cfg, .named) catch |e| switch (e) {
            error.Refused => return std.fmt.allocPrint(a, "error: {s}", .{g.message}),
            else => return e,
        };
        const dep = if (c.?.deps.len == 0) "-" else c.?.deps[0].label.cfg.name;
        try out.writer.print("{s} ", .{dep});
    }
    for (fake.asked.items) |x| try out.writer.print("| {s} ", .{x});
    return out.written();
}

fn expectConfigured(names: []const []const u8, hosted: bool, want: []const u8) !void {
    const Run = struct {
        names: []const []const u8,
        hosted: bool,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try configured(a, r.names, r.hosted);
            if (!refused) return t.expectEqualStrings(r.want, got);
            if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "error: "));
        }
    };
    try kit.sweepRuns(Run{ .names = names, .hosted = hosted, .want = want }, Run.run);
}

test "transition targets: a transition_dep whose cfg is a label, its pair form and a rule's incoming_transition take the transition that target defines" {
    try expectConfigured(&.{"gives_b"}, true, "bare | root//pkg:gives (<unbound>) ");
    try expectConfigured(&.{"pair_b"}, true, "bare | root//pkg:gives (<unbound>) ");
    try expectConfigured(&.{"moved"}, true, "bare | root//pkg:gives (<unbound>) ");
    // A rule that supports one, on a target that names none, takes none.
    try expectConfigured(&.{"stays"}, true, "- ");
}

test "transition targets: the host is asked once per graph for each label, a sub-target's apart from its target's" {
    try expectConfigured(&.{ "gives_b", "gives_b_too", "pair_b", "moved", "sub_b" }, true, "bare bare bare bare bare | root//pkg:gives (<unbound>) | root//pkg:gives (<unbound>)x ");
}

test "transition targets: a target that gives no transition, and one the host refuses, are refused" {
    try expectConfigured(&.{"none_b"}, true, "error: Expected `root//pkg:none` to be a transition target, but it had no `TransitionInfo` provider.");
    try expectConfigured(&.{"refuses_b"}, true, "error: the fake refuses `root//pkg:refuses`");
}

test "transition targets: a label that names no target is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try configured(arena.allocator(), &.{"nowhere_b"}, true);
    try t.expect(std.mem.startsWith(u8, got, "error: "));
    try t.expect(std.mem.indexOf(u8, got, "nowhere") != null);
}

test "transition targets: a transition target incompatible with the <unbound> configuration is refused with its reason" {
    try expectConfigured(&.{"incompatible_b"}, true, "error: root//pkg:incompatible\n    is incompatible with <unbound> (root//cfg:linux unsatisfied), check the target's compatibility attributes");
}

test "transition targets: with no host that analyses, a transition_dep keeps its value and an incoming_transition is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // The dependency is not configured: the target has none.
    try t.expectEqualStrings("- - ", try configured(arena.allocator(), &.{ "gives_b", "pair_b" }, false));
    try expectConfigured(&.{"moved"}, false, "error: The transition `root//pkg:gives` is the `TransitionInfo` of that target's analysis, which this command does not run");
    try expectConfigured(&.{"stays"}, false, "- ");
}
