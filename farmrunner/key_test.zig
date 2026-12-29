//! The predicted key of a target of a stored graph through the C ABI's `Api` (keys.zig, plan.zig, capi.zig), over rows of table
//! `configured` written by hand (key_kit.zig): a target with a row gives exactly the key engine/key's encoding makes of that row, each
//! dependency contributing its own, a dependency in the execution platform's configuration among them; a change of one attribute of a row
//! changes the key of that node and of each that depends on it, and of no other; and every refusal, by its code and its full message, among
//! them a graph written before configured targets were recorded, which gives a named error and no key.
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

/// A directory store holding plan_kit.zig's graph with the rows of `specs` as its table `configured`.
fn chainStore(store: *plan_kit.Store, a: Allocator, specs: []const kit.Spec) !void {
    try store.init(.{ .configured = .{ .rows = try kit.rowsOfSpecs(a, specs) } });
}

test "predicted_key_of_each_row: each target with a row gives exactly the key of its row, each dependency contributing its own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: plan_kit.Store = undefined;
    try chainStore(&store, a, &kit.chain);
    defer store.deinit();
    const want = try kit.wantKeys(a, &kit.chain, &kit.chain_targets);
    const got = try kit.cKeys(a, store.path, &kit.chain_targets);
    for (kit.chain_targets, want, got) |name, w, g| {
        if (!std.mem.eql(u8, &w, &g)) std.debug.print("{s}: from its row {x}, the call {x}\n", .{ name, w, g });
        try t.expectEqualSlices(u8, &w, &g);
    }
    // Every target has a key of its own.
    for (got, 0..) |x, i| for (got[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, &x, &y));
    // `//tool:gen`'s dependency contributes the key of base's node for the execution platform, which is not the key of base's target.
    const exec_base = try kit.want(a, &kit.chain, "root//lib:base (root//cfg:e#01)");
    try t.expect(!std.mem.eql(u8, &exec_base, &want[0]));
    const gen = try kit.nodeOf(a, kit.chain[6]);
    try t.expectEqualSlices(u8, &(try kit.keyOf(a, gen, &.{.{ .label = "root//lib:base (root//cfg:e#01)", .key = exec_base }})), &got[5]);
}

test "predicted_key_of_plan_targets: the key of each target and test of a plan is asked of its graph by the label the plan gives, in any spelling" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var store: plan_kit.Store = undefined;
    try chainStore(&store, a, &kit.chain);
    defer store.deinit();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);
    const plan = try plan_kit.planOf(&api, g, .{ .edits = &.{.{ .path = "lib/base.c" }} });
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
            try seen.append(a, label.?[0..label_len]);
            for (0..tests) |j| {
                var test_label: ?[*]const u8 = null;
                var test_len: usize = 0;
                try kit.expectOk(api.planTest(plan, k, i, j, &test_label, &test_len));
                try seen.append(a, test_label.?[0..test_len]);
            }
        }
    }
    // The edit of base.c reaches base and every target that depends on it, each wave's targets followed by their tests (util_test and
    // bin_test are each a test of a target and a target of a later wave); each has its row's key.
    try t.expectEqualStrings("root//lib:base root//lib:util root//lib:util_test root//app:bin root//app:bin_test root//lib:util_test root//app:bin_test", try std.mem.join(a, " ", seen.items));
    for (seen.items) |text| {
        try t.expectEqualSlices(u8, &(try kit.wantKeys(a, &kit.chain, &.{text}))[0], &try kit.cKey(&api, g, text));
    }
    try t.expectEqualStrings("", try kit.message(&api, g));
    // A label without its cell and one with a sub-target name the same target.
    const util = try kit.cKey(&api, g, "root//lib:util");
    try t.expectEqualSlices(u8, &util, &try kit.cKey(&api, g, "//lib:util"));
    try t.expectEqualSlices(u8, &util, &try kit.cKey(&api, g, "root//lib:util[out]"));
}

test "predicted_key_changes_with_one_attribute: a node's key and its dependents' change with one attribute of its row, and no other's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var before: plan_kit.Store = undefined;
    try chainStore(&before, a, &kit.chain);
    defer before.deinit();
    const keys = try kit.cKeys(a, before.path, &kit.chain_targets);
    const edits = [_]struct { label: []const u8, cfg: kit.Cfg, changed: []const u8 }{
        // util: util, and the targets above it. Not base, below it, nor gen, defs_export or d.
        .{ .label = "root//lib:util", .cfg = .target, .changed = "root//lib:util root//lib:util_test root//app:bin root//app:bin_test" },
        // base's node for the target platform: base and all above it, but not gen, which depends on base's other node.
        .{ .label = "root//lib:base", .cfg = .target, .changed = "root//lib:base root//lib:util root//lib:util_test root//app:bin root//app:bin_test" },
        // base's node for the execution platform: gen alone, and not base's target.
        .{ .label = "root//lib:base", .cfg = .exec, .changed = "root//tool:gen" },
        // A target on nothing, that nothing depends on: itself alone.
        .{ .label = "root//deep:d", .cfg = .target, .changed = "root//deep:d" },
    };
    for (edits) |e| {
        const specs = try kit.edited(a, &kit.chain, e.label, e.cfg);
        var after: plan_kit.Store = undefined;
        try chainStore(&after, a, specs);
        defer after.deinit();
        const now = try kit.cKeys(a, after.path, &kit.chain_targets);
        try t.expectEqualStrings(e.changed, try changed(a, &kit.chain_targets, keys, now));
        // And each is still exactly the key of its edited row.
        const want = try kit.wantKeys(a, specs, &kit.chain_targets);
        for (want, now) |w, g| try t.expectEqualSlices(u8, &w, &g);
    }
}

test "predicted_key_refused_by_name: a graph with no table configured, a target with no configured node, a label of no target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    var d: key.Digest = @splat(7);
    const untouched = d;

    // A graph written as the uquery producer writes it, before configured targets were recorded (plan_kit.zig's): the named error, and
    // no key; at its head and at trunk 2.
    var old: plan_kit.Store = undefined;
    try old.init(.{});
    defer old.deinit();
    try old.second();
    for ([_][]const u8{ "root//lib:base", "root//app:bin" }) |x| {
        const g = try kit.open(&api, old.path);
        defer _ = api.close(g);
        try expect(.no_configured_node, api.graphPredictedKey(g, x.ptr, x.len, &d));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "`{s}` has no configured node in the graph at trunk 2: the graph records no configured target (its manifest lists no table `configured`)", .{x}), try kit.message(&api, g));
        try t.expectEqualStrings("NoConfiguredNode", std.mem.span(capi.lastError()));
        try t.expectEqualSlices(u8, &untouched, &d);
    }

    // Table `configured` listed with no rows: no target has a configured node.
    var empty: plan_kit.Store = undefined;
    try empty.init(.{ .configured = .{} });
    defer empty.deinit();
    {
        const g = try kit.open(&api, empty.path);
        defer _ = api.close(g);
        try expect(.no_configured_node, api.graphPredictedKey(g, "root//lib:base", 14, &d));
        try t.expectEqualStrings("`root//lib:base` has no configured node in the graph at trunk 1", try kit.message(&api, g));
        try t.expectEqualSlices(u8, &untouched, &d);
    }

    var store: plan_kit.Store = undefined;
    try chainStore(&store, a, &kit.chain);
    defer store.deinit();
    const g = try kit.open(&api, store.path);
    defer _ = api.close(g);
    const cases = [_]struct { target: []const u8, code: capi.Code, message: []const u8 }{
        // A target of the graph its producer configured no node of.
        .{ .target = "root//cyc:x", .code = .no_configured_node, .message = "`root//cyc:x` has no configured node in the graph at trunk 1" },
        .{ .target = "root//lib:nothing", .code = .unknown_target, .message = "Unknown target `nothing` from package `root//lib`." },
        .{ .target = "root//nowhere:x", .code = .unknown_target, .message = "No package `root//nowhere`: no build file in its directory." },
    };
    for (cases) |c| {
        try expect(c.code, api.graphPredictedKey(g, c.target.ptr, c.target.len, &d));
        try t.expectEqualStrings(c.message, try kit.message(&api, g));
        try t.expectEqualSlices(u8, &untouched, &d);
    }
    for ([_][]const u8{ "", "not a label", "other//lib:base" }) |x| {
        try expect(.bad_pattern, api.graphPredictedKey(g, x.ptr, x.len, &d));
        const m = try kit.message(&api, g);
        try t.expect(std.mem.startsWith(u8, m, try std.fmt.allocPrint(a, "`{s}` is not a target: ", .{x})));
        try t.expectEqualSlices(u8, &untouched, &d);
    }
    // After a refusal, an answer: the message is empty again.
    _ = try kit.cKey(&api, g, "root//lib:base");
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

/// A node row of the target `label`, configured for the target platform, depending on `deps` (labels, configured the same).
fn node(a: Allocator, label: []const u8, deps: []const []const u8) !ct.Node {
    const ds = try a.alloc(kit.Dep, deps.len);
    for (deps, ds) |x, *y| y.* = .{ .label = x };
    return kit.nodeOf(a, .{ .label = label, .deps = ds });
}

/// The target row of `label`, naming its node configured for the target platform.
fn targetRow(a: Allocator, label: []const u8) !ct.Target {
    return .{ .label = label, .configured = try kit.configured(a, label, .target) };
}

/// The rows of plan_kit.zig's graph that tests by hand: base, util on base, bin on util and base, each in the table's layout; util_test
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
    const base = try kit.keyOf(a, try node(a, "root//lib:base", &.{}), &.{});
    const util = try kit.keyOf(a, try node(a, "root//lib:util", &.{"root//lib:base"}), &.{.{ .label = "root//lib:base" ++ cfg, .key = base }});
    const want_bin = try kit.keyOf(a, try node(a, "root//app:bin", &.{ "root//lib:util", "root//lib:base" }), &.{ .{ .label = "root//lib:base" ++ cfg, .key = base }, .{ .label = "root//lib:util" ++ cfg, .key = util } });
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

test "predicted_key_of_a_long_chain_and_a_self_dependency: a chain of dependencies far longer than recursion would take, and a node on itself" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//deep:d` on `n0`, each `n<i>` on `n<i+1>`, the last on nothing: node rows alone, which need no target of the graph.
    const depth = 20000;
    const specs = try a.alloc(kit.Spec, depth + 1);
    const names = try a.alloc([]const u8, depth + 1);
    names[0] = "root//deep:d";
    for (1..depth + 1) |i| names[i] = try std.fmt.allocPrint(a, "root//deep:n{d}", .{i - 1});
    for (specs, 0..) |*sp, i| sp.* = .{ .label = names[i], .deps = if (i < depth) try a.dupe(kit.Dep, &.{.{ .label = names[i + 1] }}) else &.{} };
    // The keys from the last up, each made of the one below it.
    var below: ?key.Digest = null;
    var i: usize = depth + 1;
    while (i > 0) {
        i -= 1;
        const n = try kit.nodeOf(a, specs[i]);
        below = if (below) |b| try kit.keyOf(a, n, &.{.{ .label = n.deps[0], .key = b }}) else try kit.keyOf(a, n, &.{});
    }
    var nodes: std.ArrayList(ct.Node) = .empty;
    for (specs) |sp| try nodes.append(a, try kit.nodeOf(a, sp));
    var store: plan_kit.Store = undefined;
    try store.init(.{ .configured = .{ .rows = try kit.rowsOf(a, nodes.items, &.{try targetRow(a, "root//deep:d")}) } });
    defer store.deinit();
    try t.expectEqualSlices(u8, &below.?, &(try kit.cKeys(a, store.path, &.{"root//deep:d"}))[0]);

    // A node row naming itself among its dependencies is a cycle, named.
    var api: capi.Api = .{ .gpa = t.allocator };
    defer api.deinit();
    const self = try node(a, "root//rules:defs_export", &.{"root//rules:defs_export"});
    var looped: plan_kit.Store = undefined;
    try looped.init(.{ .configured = .{ .rows = try kit.rowsOf(a, &.{self}, &.{try targetRow(a, "root//rules:defs_export")}) } });
    defer looped.deinit();
    const g = try kit.open(&api, looped.path);
    defer _ = api.close(g);
    var d: key.Digest = undefined;
    try expect(.graph_refused, api.graphPredictedKey(g, "root//rules:defs_export", 23, &d));
    try t.expectEqualStrings("`root//rules:defs_export`: the configured node `root//rules:defs_export (root//cfg:l#00)` depends on itself through `root//rules:defs_export (root//cfg:l#00)`", try kit.message(&api, g));
}

/// Opens a graph of the store at `path` with `api`, sets the allocator to refuse its allocations from the `i`-th on, asks the key of
/// `target`, and closes the graph; answers whether an allocation was refused, and expects a call that met one to have failed with
/// `FR_E_OUT_OF_MEMORY` and one that met none to answer `code`, with the key `want` when that is `ok`. After a refusal the same graph is
/// asked again with nothing refused, and answers as a call that met none: a refusal at any point leaves no key half made.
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
        try expectAnswer(api.graphPredictedKey(g, target.ptr, target.len, &d), code, want, d);
        return true;
    }
    try expectAnswer(got, code, want, d);
    return false;
}

fn expectAnswer(got: i32, code: capi.Code, want: key.Digest, d: key.Digest) !void {
    try expect(code, got);
    if (code == .ok) try t.expectEqualSlices(u8, &want, &d);
}

test "predicted_key_out_of_memory: each allocation of a call, refused in turn, is FR_E_OUT_OF_MEMORY, and the same graph answers after it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var store: plan_kit.Store = undefined;
    try chainStore(&store, arena.allocator(), &kit.chain);
    defer store.deinit();
    const want = (try kit.wantKeys(arena.allocator(), &kit.chain, &.{"root//app:bin"}))[0];
    var failing = std.testing.FailingAllocator.init(t.allocator, .{});
    // A key made through dependencies, and a target that is no target, whose refusal allocates its message.
    for ([_]struct { target: []const u8, code: capi.Code }{ .{ .target = "root//app:bin", .code = .ok }, .{ .target = "not a label", .code = .bad_pattern } }) |c| {
        var i: usize = 0;
        while (try keyRefusing(&failing, store.path, c.target, i, c.code, want)) : (i += 1) {}
        try t.expect(i > 0);
    }
}

test "predicted_key_reader_out_of_memory: each allocation the reader makes, refused in turn, is error.OutOfMemory, for a key and each refusal" {
    var keep = std.heap.ArenaAllocator.init(t.allocator);
    defer keep.deinit();
    var store: plan_kit.Store = undefined;
    try chainStore(&store, keep.allocator(), &kit.chain);
    defer store.deinit();
    var objects = gs.DirStore.init(t.allocator, store.tmp.dir);
    var why: []const u8 = "";
    var stored = try query.Stored.open(t.allocator, keep.allocator(), objects.store(), "main", .head, &plan_kit.resolver, &why);
    defer stored.deinit();
    const want = (try kit.wantKeys(keep.allocator(), &kit.chain, &.{"root//app:bin"}))[0];
    // A key made through dependencies; a target with no configured node; a label of no target.
    const cases = [_]struct { package: []const u8, name: []const u8, end: ?anyerror }{
        .{ .package = "app", .name = "bin", .end = null },
        .{ .package = "cyc", .name = "x", .end = error.NoConfiguredNode },
        .{ .package = "lib", .name = "nothing", .end = error.UnknownTarget },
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
            const label: labels.Label = .{ .cell = "root", .package = c.package, .name = c.name };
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
