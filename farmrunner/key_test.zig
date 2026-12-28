//! The predicted key of a target of a stored graph through the C ABI's `Api` (keys.zig, plan.zig, capi.zig): the key of each target of a
//! graph the engine wrote equals the key engine/key makes of the same configured node in the same process, for a target of each rule kind
//! and one moved to the execution platform's configuration by an execution dependency; an edit of one attribute changes the key of that target and
//! of each target that depends on it, and of no other; and every refusal, by its code and its full message, among them a graph written
//! before configured targets were recorded, which gives a named error and no key.
const std = @import("std");
const Allocator = std.mem.Allocator;
const capi = @import("capi.zig");
const kit = @import("key_kit.zig");
const plan_kit = @import("plan_kit.zig");
const reader = @import("keys.zig");
const query = @import("query");
const labels = @import("labels");
const key = @import("key");
const bg = @import("buck2_graph");
const gs = bg.graph;
const ct = bg.configured;
const target_key = key.target_key;
const t = std.testing;

fn expect(code: capi.Code, got: i32) !void {
    if (@intFromEnum(code) != got) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@intFromEnum(code), got);
}

/// The labels of `names` whose keys differ between `x` and `y`, joined by spaces.
fn changed(a: Allocator, names: []const []const u8, x: []const key.Digest, y: []const key.Digest) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (names, x, y) |name, p, q| {
        if (std.mem.eql(u8, &p, &q)) continue;
        if (out.items.len != 0) try out.append(a, ' ');
        try out.appendSlice(a, name);
    }
    return out.items;
}

test "predicted_key_equals_engine_key: each target's key from the graph is the key engine/key makes of its configured node in the same build" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: kit.Store = undefined;
    try store.init(&kit.repo, true);
    defer store.deinit();
    const want = try kit.engineKeys(a, &kit.repo, &kit.targets);
    const got = try kit.cKeys(a, store.path, &kit.targets);
    for (kit.targets, want, got) |name, w, g| {
        if (!std.mem.eql(u8, &w, &g)) std.debug.print("{s}: engine/key {x}, the graph {x}\n", .{ name, w, g });
        try t.expectEqualSlices(u8, &w, &g);
    }
    // Every target has a key of its own.
    for (got, 0..) |x, i| for (got[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, &x, &y));

    // `//p:base` has two configured nodes, each with a node row: the target's, and the one `//p:gen`'s execution dependency made, for the
    // execution platform's configuration. `//p:lib` has one.
    var objects = gs.DirStore.init(t.allocator, store.tmp.dir);
    var r = try gs.GraphReader.open(t.allocator, objects.store(), "main", .head);
    defer r.deinit();
    var s = try r.scan(ct.name, &[_]u8{ct.node_row}, &[_]u8{ct.node_row + 1});
    defer s.deinit();
    var configs: std.ArrayList([]const u8) = .empty;
    while (try s.next()) |e| {
        const n = try ct.decodeNode(a, e.value);
        if (!std.mem.eql(u8, n.label, "root//p:base") and !std.mem.eql(u8, n.label, "root//p:lib")) continue;
        try configs.append(a, try std.fmt.allocPrint(a, "{s} {s}", .{ n.label, n.configuration.name }));
    }
    std.mem.sort([]const u8, configs.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    try t.expectEqualStrings("root//p:base root//cfg:exec\nroot//p:base root//cfg:linux\nroot//p:lib root//cfg:linux", try std.mem.join(a, "\n", configs.items));
}

test "predicted_key_of_plan_targets: the key of each target of a plan is asked of its graph by the label the plan gives, in any spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: kit.Store = undefined;
    try store.init(&kit.repo, true);
    defer store.deinit();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);
    const plan = try plan_kit.planOf(&api, g, .{ .edits = &.{.{ .path = "p/base.c" }} });
    defer _ = api.close(plan);
    var waves: usize = 0;
    try kit.expectOk(api.planWaveCount(plan, &waves));
    var seen: std.ArrayList([]const u8) = .empty;
    for (0..waves) |k| {
        var size: usize = 0;
        try kit.expectOk(api.planWaveSize(plan, k, &size));
        for (0..size) |i| {
            var label: ?[*]const u8 = null;
            var label_len: usize = 0;
            var kind: ?[*]const u8 = null;
            var kind_len: usize = 0;
            var tests: usize = 0;
            try kit.expectOk(api.planTarget(plan, k, i, .{ .label = &label, .label_len = &label_len, .kind = &kind, .kind_len = &kind_len, .tests = &tests }));
            const text = label.?[0..label_len];
            const want = (try kit.engineKeys(a, &kit.repo, &.{text}))[0];
            try t.expectEqualSlices(u8, &want, &try kit.cKey(&api, g, text));
            try seen.append(a, text);
        }
    }
    // The edit of base.c reaches base and every target that depends on it, through the execution dependency too.
    try t.expectEqualStrings("root//p:base root//p:gen root//p:lib root//q:top", try std.mem.join(a, " ", seen.items));
    try t.expectEqualStrings("", try kit.message(&api, g));
    // A label without its cell and one with a sub-target name the same target.
    const lib = try kit.cKey(&api, g, "root//p:lib");
    try t.expectEqualSlices(u8, &lib, &try kit.cKey(&api, g, "//p:lib"));
    try t.expectEqualSlices(u8, &lib, &try kit.cKey(&api, g, "root//p:lib[out]"));
}

test "predicted_key_changes_with_one_attribute: a target's key and its dependents' change with its attribute, and no other target's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var before: kit.Store = undefined;
    try before.init(&kit.repo, true);
    defer before.deinit();
    const keys = try kit.cKeys(a, before.path, &kit.targets);
    // `//p:lib`'s flags: lib, and top, which depends on it. Not base, below it, nor gen, which depends on base alone.
    // `//p:base`'s flags: base, lib above it, gen through its execution dependency, and top. Not g, tc or solo.
    const edits = [_][3][]const u8{
        .{ "lib(name = \"lib\", src = \"lib.c\", deps = [\":base\"]", "lib(name = \"lib\", src = \"lib.c\", deps = [\":base\"], flags = [\"-O2\"]", "root//p:lib root//q:top" },
        .{ "lib(name = \"base\", src = \"base.c\")", "lib(name = \"base\", src = \"base.c\", flags = [\"-O2\"])", "root//p:base root//p:lib root//p:gen root//q:top" },
    };
    for (edits) |e| {
        const fs = try kit.edited(a, &kit.repo, "p/RULES", e[0], e[1]);
        var after: kit.Store = undefined;
        try after.init(fs, true);
        defer after.deinit();
        const now = try kit.cKeys(a, after.path, &kit.targets);
        try t.expectEqualStrings(e[2], try changed(a, &kit.targets, keys, now));
        // And each is still the key engine/key makes of the edited repository.
        const want = try kit.engineKeys(a, fs, &kit.targets);
        for (want, now) |w, g| try t.expectEqualSlices(u8, &w, &g);
    }
}

test "predicted_key_refused_by_name: a graph with no table configured, a target with no configured node, a label of no target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    var d: key.Digest = @splat(7);
    const untouched = d;

    // A graph the engine wrote with no table configured, and one written as a producer before configured targets were recorded writes
    // it (plan_kit.zig's): the named error, and no key.
    var plain: kit.Store = undefined;
    try plain.init(&kit.repo, false);
    defer plain.deinit();
    var old: plan_kit.Store = undefined;
    try old.init(.{});
    defer old.deinit();
    for ([_][2][]const u8{ .{ plain.path, "root//p:lib" }, .{ old.path, "root//lib:base" } }) |x| {
        const g = try kit.open(&api, x[0]);
        defer _ = api.close(g);
        try expect(.no_configured_node, api.graphPredictedKey(g, x[1].ptr, x[1].len, &d));
        try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "`{s}` has no configured node in the graph at trunk 1: the graph records no configured target (its manifest lists no table `configured`)", .{x[1]}), try kit.message(&api, g));
        try t.expectEqualStrings("NoConfiguredNode", std.mem.span(capi.lastError()));
        try t.expectEqualSlices(u8, &untouched, &d);
    }

    var store: kit.Store = undefined;
    try store.init(&kit.repo, true);
    defer store.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);
    const cases = [_]struct { target: []const u8, code: capi.Code, message: []const u8 }{
        // Incompatible with `//cfg:linux`: its producer configured no node of it.
        .{ .target = "root//p:never", .code = .no_configured_node, .message = "`root//p:never` has no configured node in the graph at trunk 1" },
        .{ .target = "root//p:nothing", .code = .unknown_target, .message = "Unknown target `nothing` from package `root//p`." },
        .{ .target = "root//nowhere:x", .code = .unknown_target, .message = "No package `root//nowhere`: no build file in its directory." },
    };
    for (cases) |c| {
        try expect(c.code, api.graphPredictedKey(g, c.target.ptr, c.target.len, &d));
        try t.expectEqualStrings(c.message, try kit.message(&api, g));
        try t.expectEqualSlices(u8, &untouched, &d);
    }
    for ([_][]const u8{ "", "not a label", "other//p:lib" }) |x| {
        try expect(.bad_pattern, api.graphPredictedKey(g, x.ptr, x.len, &d));
        const m = try kit.message(&api, g);
        try t.expect(std.mem.startsWith(u8, m, try std.fmt.allocPrint(arena.allocator(), "`{s}` is not a target: ", .{x})));
    }
    // After a refusal, an answer: the message is empty again.
    _ = try kit.cKey(&api, g, "root//p:lib");
    try t.expectEqualStrings("", try kit.message(&api, g));
}

test "predicted_key_null_and_wrong_handle_refused: 0, a closed handle and a plan are refused, and so are a NULL key and a NULL target" {
    var store: plan_kit.Store = undefined;
    try store.init(.{});
    defer store.deinit();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.open(&api, store.path);
    const plan = try plan_kit.planOf(&api, g, .{ .edits = &.{} });
    defer _ = api.close(plan);
    var d: key.Digest = undefined;
    try expect(.bad_argument, api.graphPredictedKey(g, "root//lib:base", 14, null));
    try expect(.bad_argument, api.graphPredictedKey(g, null, 3, &d));
    try expect(.invalid_handle, api.graphPredictedKey(0, "root//lib:base", 14, &d));
    try expect(.invalid_handle, api.graphPredictedKey(plan, "root//lib:base", 14, &d));
    try kit.expectOk(api.close(g));
    try expect(.invalid_handle, api.graphPredictedKey(g, "root//lib:base", 14, &d));
    try t.expectEqualStrings("InvalidHandle", std.mem.span(capi.lastError()));
}

const cfg = " (root//cfg:l#00)";

/// A node row of the graph of plan_kit.zig: the target `label`, configured as `cfg`, depending on `deps` (labels, configured the same).
fn node(a: Allocator, label: []const u8, deps: []const []const u8) !ct.Node {
    const ds = try a.alloc([]const u8, deps.len);
    for (deps, ds) |x, *y| y.* = try std.mem.concat(a, u8, &.{ x, cfg });
    return .{
        .configured = try std.mem.concat(a, u8, &.{ label, cfg }),
        .label = label,
        .rule = "root//rules/defs.bzl:r",
        .attributes = &.{ .{ .name = "name", .canonical = "\"x\"" }, .{ .name = "srcs", .canonical = "[]" } },
        .sources = &.{ .{ .path = "lib/a.c", .seen = .{ .file = @splat(1) } }, .{ .path = "lib/d", .seen = .{ .directory = @splat(2) } }, .{ .path = "lib/gone", .seen = .{ .failed = "not_found" } }, .{ .path = "lib/l", .seen = .{ .other = @splat(3) } } },
        .modules = &.{.{ .path = "rules/defs.bzl", .seen = .{ .file = @splat(4) } }},
        .config_keys = @splat(5),
        .configuration = .{ .name = "root//cfg:l", .hash = "00" },
        .engine = "engine 1",
        .execution = .{ .name = "exec", .configuration = .{ .name = "root//cfg:e", .hash = "01" } },
        .deps = ds,
    };
}

/// The target row of `label`, naming its node configured as `cfg`.
fn targetRow(a: Allocator, label: []const u8) !ct.Target {
    return .{ .label = label, .configured = try std.mem.concat(a, u8, &.{ label, cfg }) };
}

/// The key `n` has when each of its dependencies contributes the key `deps` gives it, made with engine/key's encoding alone.
fn keyOf(a: Allocator, n: ct.Node, deps: []const target_key.Dep) !key.Digest {
    const attributes = try a.alloc(target_key.Attribute, n.attributes.len);
    for (n.attributes, attributes) |x, *y| y.* = .{ .name = x.name, .canonical = x.canonical };
    const reads = try a.alloc(key.validity.Read, n.sources.len);
    for (n.sources, reads) |x, *y| y.* = .{ .path = x.path, .seen = switch (x.seen) {
        .file => |v| .{ .file = v },
        .directory => |v| .{ .directory = v },
        .other => |v| .{ .other = v },
        .failed => .{ .failed = .not_found },
    } };
    const k = try target_key.key(a, .{
        .label = n.label,
        .rule = n.rule,
        .attributes = attributes,
        .sources = reads,
        .modules = &.{.{ .path = "rules/defs.bzl", .seen = .{ .file = @splat(4) } }},
        .toolchains = &.{},
        .config_keys = n.config_keys,
        .configuration = .{ .name = "root//cfg:l", .hash = "00" },
        .engine = n.engine,
        .execution = .{ .name = "exec", .configuration = .{ .name = "root//cfg:e", .hash = "01" } },
        .deps = deps,
    }, false);
    try t.expect(!k.final);
    return k.digest;
}

/// The rows of plan_kit.zig's graph that tests by hand: base, util on base, bin on util and base, each as the producer writes it; util_test
/// with a read whose class no reader knows; gen on a configured node with no row; defs_export whose node row holds another label; d with
/// no node row; x and y on each other; bin_test whose target row holds another label.
fn handRows(a: Allocator) ![]const gs.table.Entry {
    var odd = try node(a, "root//lib:util_test", &.{});
    odd.sources = &.{.{ .path = "lib/x", .seen = .{ .failed = "gone" } }};
    const nodes = [_]ct.Node{
        try node(a, "root//lib:base", &.{}),
        try node(a, "root//lib:util", &.{"root//lib:base"}),
        try node(a, "root//app:bin", &.{ "root//lib:util", "root//lib:base" }),
        odd,
        try node(a, "root//tool:gen", &.{"root//tool:missing"}),
        try node(a, "root//cyc:x", &.{"root//cyc:y"}),
        try node(a, "root//cyc:y", &.{"root//cyc:x"}),
    };
    var targets: std.ArrayList(ct.Target) = .empty;
    for ([_][]const u8{ "root//lib:base", "root//lib:util", "root//app:bin", "root//lib:util_test", "root//tool:gen", "root//rules:defs_export", "root//deep:d", "root//cyc:x" }) |l| {
        try targets.append(a, try targetRow(a, l));
    }
    const rows = try kit.rowsOf(a, &nodes, targets.items);
    // By hand: the node row of defs_export holding `root//rules:other`, and the target row of bin_test holding `root//app:elsewhere`.
    var other = try node(a, "root//rules:other", &.{});
    other.label = "root//rules:defs_export";
    const extra = [_]gs.table.Entry{
        .{ .key = try a.dupe(u8, &ct.key(ct.node_row, gs.table.keys.h64("root//rules:defs_export" ++ cfg))), .value = try ct.encodeNode(a, other) },
        .{ .key = try a.dupe(u8, &ct.key(ct.target_row, gs.table.keys.h64("root//app:bin_test"))), .value = try ct.encodeTarget(a, .{ .label = "root//app:elsewhere", .configured = "root//app:bin_test" ++ cfg }) },
    };
    const all = try std.mem.concat(a, gs.table.Entry, &.{ rows, &extra });
    std.mem.sort(gs.table.Entry, all, {}, struct {
        fn less(_: void, x: gs.table.Entry, y: gs.table.Entry) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
    return all;
}

test "predicted_key_from_rows_by_hand: each dependency contributes its key, once each; and each damaged row is refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: plan_kit.Store = undefined;
    try store.init(.{ .configured = .{ .rows = try handRows(a) } });
    defer store.deinit();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);

    // bin first: its dependencies' keys are made on the way (base once, though two paths reach it), then asked for again.
    const bin = try kit.cKey(&api, g, "root//app:bin");
    const base = try keyOf(a, try node(a, "root//lib:base", &.{}), &.{});
    const util = try keyOf(a, try node(a, "root//lib:util", &.{"root//lib:base"}), &.{.{ .label = "root//lib:base" ++ cfg, .key = base }});
    const want_bin = try keyOf(a, try node(a, "root//app:bin", &.{ "root//lib:util", "root//lib:base" }), &.{ .{ .label = "root//lib:base" ++ cfg, .key = base }, .{ .label = "root//lib:util" ++ cfg, .key = util } });
    try t.expectEqualSlices(u8, &want_bin, &bin);
    try t.expectEqualSlices(u8, &util, &try kit.cKey(&api, g, "root//lib:util"));
    try t.expectEqualSlices(u8, &base, &try kit.cKey(&api, g, "root//lib:base"));
    try t.expectEqualSlices(u8, &bin, &try kit.cKey(&api, g, "root//app:bin"));

    const cases = [_]struct { target: []const u8, code: capi.Code, message: []const u8 }{
        .{ .target = "root//lib:util_test", .code = .graph_refused, .message = "the configured node `root//lib:util_test (root//cfg:l#00)` read `lib/x`, which failed as `gone`, a class this reader does not know" },
        .{ .target = "root//tool:gen", .code = .no_configured_node, .message = "`root//tool:gen`: the graph at trunk 1 holds no configured node `root//tool:missing (root//cfg:l#00)`" },
        .{ .target = "root//rules:defs_export", .code = .graph_refused, .message = "the node row of `root//rules:defs_export (root//cfg:l#00)` in table `configured` holds `root//rules:other (root//cfg:l#00)`" },
        .{ .target = "root//deep:d", .code = .no_configured_node, .message = "`root//deep:d`: the graph at trunk 1 holds no configured node `root//deep:d (root//cfg:l#00)`" },
        .{ .target = "root//cyc:x", .code = .graph_refused, .message = "`root//cyc:x`: the configured node `root//cyc:x (root//cfg:l#00)` depends on itself through `root//cyc:y (root//cfg:l#00)`" },
        .{ .target = "root//app:bin_test", .code = .graph_refused, .message = "the target row of `root//app:bin_test` in table `configured` holds `root//app:elsewhere`" },
        // A target of the graph with no target row.
        .{ .target = "root//cyc:y", .code = .no_configured_node, .message = "`root//cyc:y` has no configured node in the graph at trunk 1" },
    };
    var d: key.Digest = undefined;
    for (cases) |c| {
        try expect(c.code, api.graphPredictedKey(g, c.target.ptr, c.target.len, &d));
        try t.expectEqualStrings(c.message, try kit.message(&api, g));
    }
    // A refusal keeps no key half made: the keys made before are still given.
    try t.expectEqualSlices(u8, &bin, &try kit.cKey(&api, g, "root//app:bin"));
}

test "predicted_key_table_refused_by_name: table configured at another version, a row that does not decode, and a table that cannot be read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    var d: key.Digest = undefined;
    const base_node = try node(a, "root//lib:base", &.{});
    const base_target = try targetRow(a, "root//lib:base");
    const node_key = try a.dupe(u8, &ct.key(ct.node_row, gs.table.keys.h64(base_node.configured)));
    const target_key_bytes = try a.dupe(u8, &ct.key(ct.target_row, gs.table.keys.h64("root//lib:base")));
    const good = try kit.rowsOf(a, &.{base_node}, &.{base_target});
    const cases = [_]struct { shape: plan_kit.Shape.Configured, message: []const u8 }{
        .{ .shape = .{ .version = 2, .rows = good }, .message = "the graph at trunk 1 has table `configured` at version 2, which this reader does not read" },
        .{
            .shape = .{ .rows = try std.mem.concat(a, gs.table.Entry, &.{ try kit.rowsOf(a, &.{base_node}, &.{}), &.{.{ .key = target_key_bytes, .value = "\x05" }} }) },
            .message = "the row of `root//lib:base` in table `configured` does not decode: UnknownRowVersion",
        },
        .{
            .shape = .{ .rows = &.{ .{ .key = node_key, .value = "\x00\x01" }, .{ .key = target_key_bytes, .value = try ct.encodeTarget(a, base_target) } } },
            .message = "the row of `root//lib:base (root//cfg:l#00)` in table `configured` does not decode: BadRow",
        },
    };
    for (cases) |c| {
        var store: plan_kit.Store = undefined;
        try store.init(.{ .configured = c.shape });
        defer store.deinit();
        const g = try kit.open(&api, store.path);
        defer _ = api.close(g);
        try expect(.graph_refused, api.graphPredictedKey(g, "root//lib:base", 14, &d));
        try t.expectEqualStrings(c.message, try kit.message(&api, g));
    }

    // A table's object gone from the store after the graph was opened: its read fails, named. Table `configured`'s, read for the key;
    // and table `targets`'s, read to find the target first.
    const gone = [_][2][]const u8{
        .{ ct.name, "cannot read table `configured` of the graph at trunk 1: NotFound" },
        .{ "targets", "cannot read table `targets` of the graph: NotFound" },
    };
    for (gone) |x| {
        var store: plan_kit.Store = undefined;
        try store.init(.{ .configured = .{ .rows = good } });
        defer store.deinit();
        const g = try kit.open(&api, store.path);
        defer _ = api.close(g);
        var objects = gs.DirStore.init(t.allocator, store.tmp.dir);
        var m = try gs.manifest.read(t.allocator, objects.store(), "main", store.manifests[0]);
        defer m.deinit();
        for (m.manifest.tables) |tr| {
            if (std.mem.eql(u8, tr.name, x[0])) try store.tmp.dir.deleteFile(tr.key);
        }
        try expect(.graph_refused, api.graphPredictedKey(g, "root//lib:base", 14, &d));
        try t.expectEqualStrings(x[1], try kit.message(&api, g));
    }
}

/// Opens a graph of the store at `path` with `api`, sets the allocator to refuse its allocations from the `i`-th on, asks the key of
/// `target`, and closes the graph; answers whether an allocation was refused, and expects a call that met one to have failed with
/// `FR_E_OUT_OF_MEMORY` and one that met none to answer `code`, with the key `want` when that is `ok`.
fn keyRefusing(failing: *std.testing.FailingAllocator, path: []const u8, target: []const u8, i: usize, code: capi.Code, want: key.Digest) !bool {
    var api: capi.Api = .{ .gpa = failing.allocator() };
    defer api.deinit();
    failing.fail_index = std.math.maxInt(usize);
    const g = try kit.open(&api, path);
    defer _ = api.close(g);
    failing.fail_index = failing.alloc_index + i;
    failing.has_induced_failure = false;
    var d: key.Digest = undefined;
    const got = api.graphPredictedKey(g, target.ptr, target.len, &d);
    failing.fail_index = std.math.maxInt(usize);
    if (failing.has_induced_failure) {
        try expect(.out_of_memory, got);
        return true;
    }
    try expect(code, got);
    if (code == .ok) try t.expectEqualSlices(u8, &want, &d);
    return false;
}

test "predicted_key_out_of_memory: each allocation of a call, refused in turn, is FR_E_OUT_OF_MEMORY, and the graph answers after" {
    var store: kit.Store = undefined;
    try store.init(&kit.repo, true);
    defer store.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const want = (try kit.cKeys(arena.allocator(), store.path, &.{"root//p:gen"}))[0];
    var failing = std.testing.FailingAllocator.init(t.allocator, .{});
    // A key, and a target that is no target, whose refusal allocates its message.
    for ([_]struct { target: []const u8, code: capi.Code }{ .{ .target = "root//p:gen", .code = .ok }, .{ .target = "not a label", .code = .bad_pattern } }) |c| {
        var i: usize = 0;
        while (try keyRefusing(&failing, store.path, c.target, i, c.code, want)) : (i += 1) {}
        try t.expect(i > 0);
    }

    // A refusal half way leaves the graph's keys as they were: the call again, with nothing refused, gives the key.
    var api: capi.Api = .{ .gpa = failing.allocator() };
    defer api.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);
    failing.fail_index = failing.alloc_index + 2;
    var d: key.Digest = undefined;
    try expect(.out_of_memory, api.graphPredictedKey(g, "root//p:gen", 11, &d));
    failing.fail_index = std.math.maxInt(usize);
    try t.expectEqualSlices(u8, &want, &try kit.cKey(&api, g, "root//p:gen"));
}

test "predicted_key_reader_out_of_memory: each allocation the reader makes, refused in turn, is error.OutOfMemory, for a key and each refusal" {
    var store: kit.Store = undefined;
    try store.init(&kit.repo, true);
    defer store.deinit();
    var keep = std.heap.ArenaAllocator.init(t.allocator);
    defer keep.deinit();
    var objects = gs.DirStore.init(t.allocator, store.tmp.dir);
    var why: []const u8 = "";
    var stored = try query.Stored.open(t.allocator, keep.allocator(), objects.store(), "main", .head, &plan_kit.resolver, &why);
    defer stored.deinit();
    const want = (try kit.cKeys(keep.allocator(), store.path, &.{"root//p:gen"}))[0];
    // A key made through a dependency and an execution dependency; a target with no configured node; a label of no target.
    const cases = [_]struct { name: []const u8, end: ?anyerror }{
        .{ .name = "gen", .end = null },
        .{ .name = "never", .end = error.NoConfiguredNode },
        .{ .name = "nothing", .end = error.UnknownTarget },
    };
    for (cases) |c| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            // Each allocation passes the failing allocator, then the arena: every one can be refused alone.
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
            var k = reader.Keys.init(t.allocator);
            defer k.deinit();
            const label: labels.Label = .{ .cell = "root", .package = "p", .name = c.name };
            const got = k.of(failing.allocator(), &stored, label, &why);
            if (failing.has_induced_failure) {
                try t.expectError(error.OutOfMemory, got);
                continue;
            }
            if (c.end) |e| try t.expectError(e, got) else try t.expectEqualSlices(u8, &want, &try got);
            break;
        }
        try t.expect(i > 0);
    }
}
