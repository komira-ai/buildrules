//! A configured target as the node a query reads (nodes.zig): the values of its attributes as `query.graph.Value`s, each variant of
//! `attrs.node_value.NodeValue`.

const std = @import("std");
const attrs = @import("attrs");
const query = @import("query");
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const t = std.testing;
const NV = attrs.node_value.NodeValue;
const graph = query.graph;

fn expectValue(want: graph.Value, v: NV) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try cquery.nodes.value(arena.allocator(), v);
    try t.expect(valueEql(want, got));
}

fn valueEql(x: graph.Value, y: graph.Value) bool {
    if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
    return switch (x) {
        .none => true,
        .bool => |b| b == y.bool,
        .int => |i| i == y.int,
        .string => |s| std.mem.eql(u8, s, y.string),
        .text => |s| std.mem.eql(u8, s, y.text),
        .select_fail => |s| std.mem.eql(u8, s, y.select_fail),
        .select_incompatible => |s| std.mem.eql(u8, s, y.select_incompatible),
        .list, .tuple, .concat => |xs| blk: {
            const ys = switch (y) {
                .list, .tuple, .concat => |z| z,
                else => unreachable,
            };
            if (xs.len != ys.len) break :blk false;
            for (xs, ys) |p, q| {
                if (!valueEql(p, q)) break :blk false;
            }
            break :blk true;
        },
        .dict => |es| blk: {
            if (es.len != y.dict.len) break :blk false;
            for (es, y.dict) |p, q| {
                if (!valueEql(p.key, q.key) or !valueEql(p.value, q.value)) break :blk false;
            }
            break :blk true;
        },
        .select => |s| blk: {
            if (s.entries.len != y.select.entries.len or (s.default == null) != (y.select.default == null)) break :blk false;
            for (s.entries, y.select.entries) |p, q| {
                if (!std.mem.eql(u8, p.key, q.key) or !valueEql(p.value, q.value)) break :blk false;
            }
            if (s.default) |d| break :blk valueEql(d.*, y.select.default.?.*);
            break :blk true;
        },
    };
}

test "nodes: a scalar, a string and an enum variant are the value they are" {
    try expectValue(.none, .none);
    try expectValue(.{ .bool = true }, .{ .bool = true });
    try expectValue(.{ .int = -3 }, .{ .int = -3 });
    try expectValue(.{ .string = "x" }, .{ .string = "x" });
    try expectValue(.{ .string = "v" }, .{ .enum_variant = "v" });
}

test "nodes: a source is its package then its path, as Buck2 displays it, three slashes in the root package" {
    try expectValue(.{ .text = "root///AGENTS.md" }, .{ .source_file = &.{ .package = .{ .cell = "root", .path = "" }, .path = "AGENTS.md" } });
    try expectValue(.{ .text = "root//pkg/a.c" }, .{ .source_file = &.{ .package = .{ .cell = "root", .path = "pkg" }, .path = "a.c" } });
    try expectValue(.{ .text = "root//pkg/sub/b.c" }, .{ .source_file = &.{ .package = .{ .cell = "root", .path = "pkg" }, .path = "sub/b.c" } });
}

test "nodes: an unconfigured configured_dep is the pair of its target and its platform, as Buck2 writes it" {
    const pair: attrs.node_value.ConfiguredDep = .{
        .target = .{ .label = .{ .cell = "root", .package = "pkg", .name = "x", .sub = &.{"s"} }, .text = "root//pkg:x[s]" },
        .platform = .{ .label = .{ .cell = "root", .package = "cfg", .name = "p" }, .text = "root//cfg:p" },
    };
    const want = [_]graph.Value{ .{ .text = "root//pkg:x[s]" }, .{ .text = "root//cfg:p" } };
    try expectValue(.{ .tuple = &want }, .{ .configured_dep = &pair });
}

test "nodes: a list, a tuple, a concatenation and a dict hold their members' values in order" {
    const xs = [_]NV{ .{ .int = 1 }, .{ .string = "s" } };
    const want = [_]graph.Value{ .{ .int = 1 }, .{ .string = "s" } };
    try expectValue(.{ .list = &want }, .{ .list = &xs });
    try expectValue(.{ .tuple = &want }, .{ .tuple = &xs });
    try expectValue(.{ .concat = &want }, .{ .concat = &xs });
    try expectValue(.{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .int = 2 } }} }, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .int = 2 } }} });
    try expectValue(.{ .list = &.{} }, .{ .list = &.{} });
}

test "nodes: a one_of is the alternative it took, a select its branches and its default, and a failed select its message" {
    const inner: NV = .{ .int = 7 };
    try expectValue(.{ .int = 7 }, .{ .one_of = .{ .value = &inner, .index = 1 } });
    const d: NV = .{ .string = "d" };
    const branches = [_]attrs.node_value.Select.Branch{.{ .condition = "root//cfg:x", .value = .{ .int = 1 } }};
    const dv: graph.Value = .{ .string = "d" };
    const with_default: attrs.node_value.Select = .{ .branches = &branches, .default = &d };
    const without: attrs.node_value.Select = .{ .branches = &branches, .default = null };
    try expectValue(.{ .select = .{ .entries = &.{.{ .key = "root//cfg:x", .value = .{ .int = 1 } }}, .default = &dv } }, .{ .select = &with_default });
    try expectValue(.{ .select = .{ .entries = &.{.{ .key = "root//cfg:x", .value = .{ .int = 1 } }}, .default = null } }, .{ .select = &without });
    try expectValue(.{ .select_fail = "m" }, .{ .select_fail = "m" });
    try expectValue(.{ .select_incompatible = "m" }, .{ .select_incompatible = "m" });
}

test "nodes: every variant of a value is read, and each allocation of the reading can be refused" {
    const inner: NV = .{ .int = 7 };
    const d: NV = .{ .list = &.{.{ .string = "d" }} };
    const target: attrs.node_value.TransitionDep = .{ .target = .{ .label = .{ .cell = "root", .package = "pkg", .name = "x" }, .text = "root//pkg:x (cfg)" } };
    const pair: attrs.node_value.ConfiguredDep = .{ .target = target.target, .platform = .{ .label = .{ .cell = "root", .package = "cfg", .name = "p" }, .text = "root//cfg:p" } };
    const branches = [_]attrs.node_value.Select.Branch{
        .{ .condition = "root//cfg:x", .value = .{ .string = "one" } },
        .{ .condition = "root//cfg:y", .value = .{ .list = &.{.{ .int = 2 }} } },
    };
    const sel: attrs.node_value.Select = .{ .branches = &branches, .default = &d };
    const items = [_]NV{
        .none,
        .{ .bool = false },
        .{ .enum_variant = "v" },
        .{ .one_of = .{ .value = &inner, .index = 0 } },
        .{ .select = &sel },
        .{ .select_fail = "f" },
        .{ .select_incompatible = "i" },
        .{ .dict = &.{.{ .key = .{ .list = &.{.{ .string = "k" }} }, .value = .{ .select = &sel } }} },
        .{ .transition_dep = &target },
        .{ .configured_dep = &pair },
        .{ .concat = &.{ .{ .string = "a" }, .{ .string = "b" } } },
    };
    const Run = struct {
        fn run(_: void, a: std.mem.Allocator, _: bool) !void {
            _ = try cquery.nodes.value(a, .{ .list = &items });
            _ = try cquery.nodes.value(a, .{ .tuple = &items });
        }
    };
    try kit.sweepAll({}, Run.run);
}

test "nodes: a configured target is read with its dependencies by kind, its tests and inputs, and its attributes; each allocation can be refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &kit.rich_files);
    defer f.deinit();
    const Run = struct {
        f: *kit.Fixture,
        fn run(r: @This(), a: std.mem.Allocator, refused: bool) !void {
            const c = try r.f.node("//pkg:t");
            const n = try cquery.nodes.convert(a, c);
            // A target with a configuration dependency, and (below) a forward node and a transition dependency.
            _ = try cquery.nodes.convert(a, try r.f.node("//pkg:u"));
            if (refused) return;
            var check = std.heap.ArenaAllocator.init(t.allocator);
            defer check.deinit();
            const chk = check.allocator();
            try t.expectEqualStrings("root//prelude/prelude.bzl:node", n.rule_type);
            try t.expectEqualStrings("RULES", n.buildfile);
            try t.expectEqualStrings("root//pkg:b ({L}),root//pkg:a ({L}),root//pkg:tc ({L}) ({E}),root//pkg:e ({E})", try r.f.plainIn(chk, try ids(chk, n.deps)));
            try t.expectEqualStrings("root//pkg:b ({L}),root//pkg:a ({L})", try r.f.plainIn(chk, try ids(chk, n.target_deps)));
            try t.expectEqualStrings("root//pkg:tc ({L}) ({E})", try r.f.plainIn(chk, try ids(chk, n.toolchain_deps)));
            try t.expectEqualStrings("root//pkg:e ({E})", try r.f.plainIn(chk, try ids(chk, n.exec_deps)));
            try t.expectEqualStrings("", try ids(chk, n.configuration_deps));
            try t.expectEqualStrings("root//pkg:tst ({L})", try r.f.plainIn(chk, try ids(chk, n.tests)));
            var files: std.ArrayList(u8) = .empty;
            for (n.inputs) |p| try files.print(chk, "{s};", .{try p.text(chk)});
            try t.expectEqualStrings("root//pkg/a.txt;root//pkg/b.txt;root//pkg/d/x.txt;root//pkg/d/y.txt;root//pkg/b.txt;root//pkg/a.txt;root//pkg/a.txt;root//pkg/a.txt;root//pkg/b.txt;", files.items);
            try t.expectEqualStrings("root//cfg:exec", n.execution_platform.?);
            var names: std.ArrayList(u8) = .empty;
            for (n.attrs) |x| try names.print(chk, "{s},", .{x.name});
            try t.expect(std.mem.indexOf(u8, names.items, "flag,") != null);
        }
    };
    try kit.sweepAll(Run{ .f = &f }, Run.run);
}

fn ids(a: std.mem.Allocator, xs: []const graph.Id) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (xs, 0..) |x, i| try out.print(a, "{s}{s}", .{ if (i == 0) "" else ",", try x.text(a) });
    return out.items;
}

test "nodes: a configuration dependency of a target is one of its configuration_deps" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.rich_files);
    defer f.deinit();
    const n = try cquery.nodes.convert(a, try f.node("//pkg:u"));
    try t.expectEqualStrings("root//cfg:linux_os ({L})", try f.plain(try ids(a, n.configuration_deps)));
    try t.expectEqualStrings("root//cfg:linux_os ({L})", try f.plain(try ids(a, n.deps)));
}

test "nodes: a forward node is the rule type `forward` with the attribute `actual` alone, a transition dependency is the configured label; each allocation can be refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.initConfig(arena.allocator(), &kit.moved_files);
    defer f.deinit();
    const Run = struct {
        f: *kit.Fixture,
        fn run(r: @This(), a: std.mem.Allocator, refused: bool) !void {
            const m = try cquery.nodes.convert(a, try r.f.node("//pkg:m"));
            const x = try cquery.nodes.convert(a, try r.f.node("//pkg:x"));
            if (refused) return;
            try t.expectEqualStrings("forward", m.rule_type);
            try t.expectEqual(@as(usize, 1), m.attrs.len);
            try t.expectEqualStrings("actual", m.attrs[0].name);
            try t.expect(std.mem.startsWith(u8, m.attrs[0].value.text, "root//pkg:m (root//cfg:linux+macos_os#"));
            for (x.attrs) |attr| {
                if (!std.mem.eql(u8, attr.name, "deps")) continue;
                try t.expect(std.mem.startsWith(u8, attr.value.list[0].text, "root//pkg:b (root//cfg:linux"));
            }
        }
    };
    try kit.sweepAll(Run{ .f = &f }, Run.run);
}

test "nodes: a tests attribute holds the labels in it, and a value that is no label or list of them names none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &kit.rich_files);
    defer f.deinit();
    const c = try f.node("//pkg:t");
    const at = c.node.rule.index("tests").?;
    const label = c.get("tests").?.list[0];
    const values = try a.dupe(NV, c.values);
    var changed = c.*;
    changed.values = values;
    // A string among the labels of the list is passed over.
    values[at] = .{ .list = try a.dupe(NV, &.{ .{ .string = "s" }, label }) };
    const mixed = try cquery.nodes.convert(a, &changed);
    try t.expectEqualStrings("root//pkg:tst ({L})", try f.plain(try ids(a, mixed.tests)));
    // A value that is neither a label nor a list names no test.
    values[at] = .{ .string = "s" };
    const none = try cquery.nodes.convert(a, &changed);
    try t.expectEqual(@as(usize, 0), none.tests.len);
}

/// A rule of `pkg/g.bzl` that declares the default group and the named groups `Link` and `Pack`, with an exec dep in the default group
/// and a constraint attribute for `Link`, and three targets of it: `mac_tool` runs on macOS alone.
const groups_files = [_][2][]const u8{
    .{ "pkg/g.bzl",
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\Link = exec_group()
    \\Pack = exec_group()
    \\
    \\grouped = rule(impl = _impl, attrs = {
    \\    "tool": attrs.option(attrs.exec_dep(exec_group = DefaultExecGroup), default = None),
    \\    "link_with": attrs.exec_compatible_with(exec_group = Link, default = []),
    \\}, exec_groups = [DefaultExecGroup, Link, Pack])
    \\
    },
    .{ "pkg/RULES",
    \\load(":g.bzl", "grouped")
    \\node(name = "t")
    \\node(name = "mac_tool", target_compatible_with = ["//cfg:is_macos"])
    \\grouped(name = "default_on_mac", tool = ":mac_tool")
    \\grouped(name = "link_on_mac", tool = ":t", link_with = ["//cfg:macos_os"])
    \\grouped(name = "link_nowhere", tool = ":t", link_with = ["//cfg:linux_os"])
    \\
    },
};

/// The kit's RULES.toml with the execution platforms `exec`, then `macos`.
const exec_then_macos = "execution_platforms = [\"exec\", \"macos\"]\n" ++ kit.rules_src["execution_platforms = [\"exec\"]\n".len..];

/// Expects the targets of `pkg` (`t` and the three of the rule with groups) whose attribute `attr` holds `value`, as `attrfilter` reads
/// it on Linux, to be `want` (each a name of `pkg`, configured for Linux), in the order of the set.
fn expectFiltered(attr: []const u8, value: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "exit 0\nout:\n");
    for (want) |w| try out.print(a, "root//pkg:{s} ({{L}})\n", .{w});
    try out.appendSlice(a, "err:\n");
    const expr = try std.fmt.allocPrint(a, "attrfilter({s}, '{s}', set(//pkg:t //pkg:default_on_mac //pkg:link_on_mac //pkg:link_nowhere))", .{ attr, value });
    try kit.expectRunWith(exec_then_macos, &groups_files, &.{ expr, kit.on_linux }, out.items);
}

test "nodes: each named group's platform is buck.exec_group_platforms: a group takes none of the default group's, and one with none is <NONE>" {
    // The default group's tool of `default_on_mac` runs on macOS alone; its groups `Link` and `Pack`, with no dependency, take the
    // first platform all the same.
    try expectFiltered("buck.execution_platform", "root//cfg:macos", &.{"default_on_mac"});
    // `link_on_mac`'s own constraint moves its `Link` alone: its default group stays on the first platform.
    try expectFiltered("buck.exec_group_platforms", "root//cfg:macos", &.{"link_on_mac"});
    try expectFiltered("buck.execution_platform", "root//cfg:exec", &.{ "link_on_mac", "link_nowhere" });
    // No platform has Linux's OS: `link_nowhere`'s `Link`, which has no dependency, has no platform, and the target is configured.
    try expectFiltered("buck.exec_group_platforms", "<NONE>", &.{"link_nowhere"});
    // `Pack` of each takes the first platform; a target of a rule with no group has no groups.
    try expectFiltered("buck.exec_group_platforms", "root//cfg:exec", &.{ "default_on_mac", "link_on_mac", "link_nowhere" });
}

test "nodes: with each allocation refused in turn, reading the named groups' platforms runs out of memory or gives the same targets" {
    try kit.expectSweptWith(exec_then_macos, &groups_files, &.{ "attrfilter(buck.exec_group_platforms, 'root//cfg:exec', set(//pkg:t //pkg:link_on_mac))", kit.on_linux }, "exit 0\nout:\nroot//pkg:link_on_mac ({L})\nerr:\n");
}
