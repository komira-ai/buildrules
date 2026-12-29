//! The affected targets of an edit through the C ABI's `Api` (plan.zig, capi.zig): a graph opened in a directory store, a plan made from
//! it and read through its accessors alone, compared with what engine/query's `affected` answers on the same store; and every refusal, by
//! its code and its name. The graph is plan_kit.zig's, the graph of engine/query's affected_test.zig.
const std = @import("std");
const capi = @import("capi.zig");
const kit = @import("plan_kit.zig");
const plans = @import("plan.zig");
const query = @import("query");
const Edit = query.affected.Edit;
const t = std.testing;

fn expect(code: capi.Code, got: i32) !void {
    if (@intFromEnum(code) != got) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@intFromEnum(code), got);
}

/// A store holding the graph, an `Api` and a graph handle open at its head.
const Fixture = struct {
    store: kit.Store,
    api: capi.Api,
    graph: u64,
    arena: std.heap.ArenaAllocator,

    fn init(f: *Fixture, shape: kit.Shape) !void {
        try f.store.init(shape);
        errdefer f.store.deinit();
        f.api = .{ .gpa = t.allocator };
        f.graph = try kit.openHead(&f.api, f.store.path);
        f.arena = .init(t.allocator);
    }

    fn deinit(f: *Fixture) void {
        f.arena.deinit();
        _ = f.api.close(f.graph);
        // Every handle a test made is closed by its end.
        if (f.api.handles.live != 0) @panic("a test left a handle open");
        f.api.deinit();
        f.store.deinit();
    }

    fn c(f: *Fixture, ask: kit.Ask) ![]const u8 {
        return kit.cAnswer(f.arena.allocator(), &f.api, f.graph, ask);
    }

    fn zig(f: *Fixture, ask: kit.Ask) ![]const u8 {
        return kit.zigAnswer(f.arena.allocator(), f.store.path, ask);
    }

    /// The text of the graph's message.
    fn message(f: *Fixture) ![]const u8 {
        var p: ?[*]const u8 = null;
        var n: usize = 0;
        try expect(.ok, f.api.message(f.graph, &p, &n));
        return p.?[0..n];
    }
};

test "affected_c_equals_zig_answer_on_fixture: the C plan holds the waves, the order, the tests and the notes engine/query's affected answers" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const asks = [_]kit.Ask{
        .{ .edits = &.{.{ .path = "lib/base.c" }} },
        .{ .edits = &.{.{ .path = "lib/util.c" }} },
        .{ .edits = &.{.{ .path = "rules/inner.bzl" }} },
        .{ .edits = &.{ .{ .path = "app/main.c" }, .{ .path = "tool/gen.sh" }, .{ .path = "deep/sub/data.txt" } } },
        .{ .edits = &.{.{ .path = "lib/old.c", .present = false }} },
        .{ .edits = &.{ .{ .path = "nowhere.txt" }, .{ .path = "rules/orphan.bzl" }, .{ .path = "lib/BUCK", .present = false } } },
        .{ .edits = &.{.{ .path = "lib/base.c" }}, .needed_for = "root//app:bin_test" },
        .{ .edits = &.{.{ .path = "lib/base.c" }}, .needed_for = "//tool:gen" },
        .{ .edits = &.{} },
    };
    for (asks) |ask| try t.expectEqualStrings(try f.zig(ask), try f.c(ask));
    // The first, as engine/query's affected_test.zig has it: `bin`, one edge from `base` but two through `util`, is in wave 2.
    try t.expectEqualStrings(
        \\trunk 1
        \\rule files: loads
        \\0 root//lib:base cxx_library
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\2 root//lib:util_test cxx_test
        \\3 root//app:bin_test cxx_test
        \\
    , try f.c(asks[0]));
    // A target to build that needs none of them: no wave, and a note says so.
    try t.expectEqualStrings("trunk 1\nrule files: loads\nnote: `root//tool:gen` needs none of the affected targets\n", try f.c(asks[7]));
}

test "c_plan_lists_only_dependents_of_one_source_edit: a source marks its owners and the targets that depend on them, nothing else" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try t.expectEqualStrings(
        \\trunk 1
        \\rule files: loads
        \\0 root//app:bin cxx_binary root//app:bin_test
        \\1 root//app:bin_test cxx_test
        \\
    , try f.c(.{ .edits = &.{.{ .path = "app/main.c" }} }));
    // util and what depends on it; not base, which util depends on.
    try t.expectEqualStrings(
        \\trunk 1
        \\rule files: loads
        \\0 root//lib:util cxx_library root//lib:util_test
        \\1 root//app:bin cxx_binary root//app:bin_test
        \\1 root//lib:util_test cxx_test
        \\2 root//app:bin_test cxx_test
        \\
    , try f.c(.{ .edits = &.{.{ .path = "lib/util.c" }} }));
}

test "rule_file_edit_marks_via_loads_and_is_not_evaluated: a rule file marks the packages table loads names, read from the graph alone" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    // The store holds the graph and no repository: no rule file of the edits exists anywhere, so none can be evaluated. defs.bzl marks
    // app and lib (their build files load it) and defs_export (its sources hold it); gone/BUCK is no package's build file; tool is not
    // marked: tool/BUCK loads inner.bzl, not defs.bzl.
    try t.expectEqualStrings(
        \\trunk 1
        \\rule files: loads
        \\0 root//lib:base cxx_library
        \\0 root//rules:defs_export export_file
        \\1 root//lib:util cxx_library root//lib:util_test
        \\2 root//app:bin cxx_binary root//app:bin_test
        \\2 root//lib:util_test cxx_test
        \\3 root//app:bin_test cxx_test
        \\
    , try f.c(.{ .edits = &.{.{ .path = "rules/defs.bzl" }} }));
    // A build file marks every target of its package, and so does a deleted one.
    const build_file = "trunk 1\nrule files: loads\n0 root//tool:gen genrule\n";
    try t.expectEqualStrings(build_file, try f.c(.{ .edits = &.{.{ .path = "tool/BUCK" }} }));
    try t.expectEqualStrings(build_file ++ "note: build file `tool/BUCK` is not in the tree: every target its package has at trunk 1 is marked\n", try f.c(.{ .edits = &.{.{ .path = "tool/BUCK", .present = false }} }));
    // A rule file no build file loads marks nothing, and a note says so: the plan has no other word for a rule file.
    try t.expectEqualStrings("trunk 1\nrule files: loads\nnote: rule file `rules/orphan.bzl` is loaded by no build file at trunk 1\n", try f.c(.{ .edits = &.{.{ .path = "rules/orphan.bzl" }} }));
}

test "rule_files_flag_reports_graph_loads_or_unrecorded: the flag is the graph's, the same for a source edit and a rule file edit" {
    for ([_]?u32{ 1, null }) |loads| {
        var f: Fixture = undefined;
        try f.init(.{ .loads = loads });
        defer f.deinit();
        const want: capi.RuleFiles = if (loads == null) .unrecorded else .loads;
        for ([_][]const Edit{ &.{.{ .path = "lib/base.c" }}, &.{.{ .path = "rules/defs.bzl" }}, &.{} }) |list| {
            const plan = try kit.planOf(&f.api, f.graph, .{ .edits = list });
            defer _ = f.api.close(plan);
            var got: u32 = 0;
            try expect(.ok, f.api.planRuleFiles(plan, &got));
            try t.expectEqual(@intFromEnum(want), got);
        }
    }
    // With no loads recorded, a rule file marks only the targets whose sources hold it, and a note says why.
    var f: Fixture = undefined;
    try f.init(.{ .loads = null });
    defer f.deinit();
    const ask: kit.Ask = .{ .edits = &.{.{ .path = "rules/defs.bzl" }} };
    try t.expectEqualStrings(
        \\trunk 1
        \\rule files: unrecorded
        \\0 root//rules:defs_export export_file
        \\note: rule file `rules/defs.bzl`: the graph at trunk 1 records no loads (its manifest lists no table `loads`), so the packages that load it are not marked
        \\
    , try f.c(ask));
    try t.expectEqualStrings(try f.zig(ask), try f.c(ask));
}

test "null_handle_refused_without_crash: 0, a closed handle and a handle of another kind are refused, and so is every NULL out pointer" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const plan = try kit.planOf(&f.api, f.graph, .{ .edits = &.{.{ .path = "lib/util.c" }} });
    var closed = try kit.planOf(&f.api, f.graph, .{ .edits = &.{} });
    try expect(.ok, f.api.close(closed));
    defer _ = f.api.close(plan);
    var p: ?[*]const u8 = null;
    var n: usize = 0;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    var x: u64 = 0;
    var r: u32 = 0;
    const paths = [_]?[*]const u8{"lib/util.c"};
    const lens = [_]usize{10};
    const one: capi.Api.Edits = .{ .count = 1, .paths = &paths, .path_lens = &lens, .present = null };
    // A plan where a graph is taken, a graph where a plan is taken, 0, and a plan closed: each the same code, and nothing is read.
    for ([_][2]u64{ .{ 0, 0 }, .{ plan, f.graph }, .{ closed, closed } }) |h| {
        try expect(.invalid_handle, f.api.affected(h[0], one, null, 0, &x));
        try expect(.invalid_handle, f.api.planTrunk(h[1], &x));
        try expect(.invalid_handle, f.api.planRuleFiles(h[1], &r));
        try expect(.invalid_handle, f.api.planWaveCount(h[1], &n));
        try expect(.invalid_handle, f.api.planWaveSize(h[1], 0, &n));
        try expect(.invalid_handle, f.api.planTarget(h[1], 0, 0, .{ .label = &p, .label_len = &n, .kind = &k, .kind_len = &kn, .tests = &n }));
        try expect(.invalid_handle, f.api.planTest(h[1], 0, 0, 0, &p, &n));
        try expect(.invalid_handle, f.api.planNoteCount(h[1], &n));
        try expect(.invalid_handle, f.api.planNote(h[1], 0, &p, &n));
        try t.expectEqualStrings("InvalidHandle", std.mem.span(capi.lastError()));
    }
    try expect(.invalid_handle, f.api.close(0));
    try expect(.invalid_handle, f.api.close(closed));
    try expect(.invalid_handle, f.api.message(0, &p, &n));
    closed = 0;
    // A NULL out pointer, before the handle is looked at.
    try expect(.bad_argument, f.api.affected(f.graph, one, null, 0, null));
    try expect(.bad_argument, f.api.planTrunk(plan, null));
    try expect(.bad_argument, f.api.planRuleFiles(plan, null));
    try expect(.bad_argument, f.api.planWaveCount(plan, null));
    try expect(.bad_argument, f.api.planWaveSize(plan, 0, null));
    const outs = [_]capi.Api.TargetOut{
        .{ .label = null, .label_len = &n, .kind = &k, .kind_len = &kn, .tests = &n },
        .{ .label = &p, .label_len = null, .kind = &k, .kind_len = &kn, .tests = &n },
        .{ .label = &p, .label_len = &n, .kind = null, .kind_len = &kn, .tests = &n },
        .{ .label = &p, .label_len = &n, .kind = &k, .kind_len = null, .tests = &n },
        .{ .label = &p, .label_len = &n, .kind = &k, .kind_len = &kn, .tests = null },
    };
    for (outs) |o| try expect(.bad_argument, f.api.planTarget(plan, 0, 0, o));
    try expect(.bad_argument, f.api.planTest(plan, 0, 0, 0, null, &n));
    try expect(.bad_argument, f.api.planTest(plan, 0, 0, 0, &p, null));
    try expect(.bad_argument, f.api.planNoteCount(plan, null));
    try expect(.bad_argument, f.api.planNote(plan, 0, null, &n));
    try expect(.bad_argument, f.api.planNote(plan, 0, &p, null));
    try expect(.bad_argument, f.api.graphOpen(capi.abi_version, kit.where(f.store.path), .head, null));
    try expect(.bad_argument, f.api.graphOpenDigest(capi.abi_version, kit.where(f.store.path), null, &x));
    // NULL texts with a length, a NULL array of edits, and a presence that is neither 0 nor 1.
    var w = kit.where(f.store.path);
    w.store = null;
    try expect(.bad_argument, f.api.graphOpen(capi.abi_version, w, .head, &x));
    w = kit.where(f.store.path);
    w.space = null;
    try expect(.bad_argument, f.api.graphOpen(capi.abi_version, w, .head, &x));
    w = kit.where(f.store.path);
    w.cell = null;
    try expect(.bad_argument, f.api.graphOpen(capi.abi_version, w, .head, &x));
    w.cell_len = 0;
    try expect(.bad_argument, f.api.graphOpen(capi.abi_version, w, .head, &x));
    const two = [_]u8{2};
    const null_path = [_]?[*]const u8{null};
    for ([_]capi.Api.Edits{
        .{ .count = 1, .paths = null, .path_lens = &lens, .present = null },
        .{ .count = 1, .paths = &paths, .path_lens = null, .present = null },
        .{ .count = 1, .paths = &paths, .path_lens = &lens, .present = &two },
        .{ .count = 1, .paths = &null_path, .path_lens = &lens, .present = null },
    }) |e| try expect(.bad_argument, f.api.affected(f.graph, e, null, 0, &x));
    try expect(.bad_argument, f.api.affected(f.graph, one, null, 3, &x));
    try t.expectEqual(@as(usize, 2), f.api.handles.live);
}

test "unknown_trunk_refused_by_name: a trunk the chain from the head does not hold is FR_E_UNKNOWN_TRUNK, NoTrunk, and no handle" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try f.store.second();
    var g: u64 = 7;
    for ([_]u64{ 0, 3, std.math.maxInt(u64) }) |n| {
        try expect(.unknown_trunk, f.api.graphOpen(capi.abi_version, kit.where(f.store.path), .{ .trunk = n }, &g));
        try t.expectEqualStrings("NoTrunk", std.mem.span(capi.lastError()));
        try t.expectEqual(@as(u64, 7), g);
    }
    try t.expectEqual(@as(usize, 1), f.api.handles.live);
    // Trunk 1 is on the chain from the head, at trunk 2; its manifest's digest opens the same graph.
    for ([_]u64{ 1, 2 }) |n| {
        try expect(.ok, f.api.graphOpen(capi.abi_version, kit.where(f.store.path), .{ .trunk = n }, &g));
        const plan = try kit.planOf(&f.api, g, .{ .edits = &.{.{ .path = "tool/gen.sh" }} });
        var trunk: u64 = 0;
        try expect(.ok, f.api.planTrunk(plan, &trunk));
        try t.expectEqual(n, trunk);
        try expect(.ok, f.api.close(plan));
        try expect(.ok, f.api.close(g));
    }
    try expect(.ok, f.api.graphOpenDigest(capi.abi_version, kit.where(f.store.path), &f.store.manifests[0], &g));
    const text = try kit.cAnswer(f.arena.allocator(), &f.api, g, .{ .edits = &.{.{ .path = "tool/gen.sh" }} });
    try t.expectEqualStrings("trunk 1\nrule files: loads\n0 root//tool:gen genrule\n", text);
    try expect(.ok, f.api.close(g));
}

test "graph_refusals_named_by_code: no head, a missing table, an unread table version, a cycle, a store that lost its layers, an unknown target" {
    var f: Fixture = undefined;
    try f.init(.{ .loads = 2 });
    defer f.deinit();
    var x: u64 = 0;
    var w = kit.where(f.store.path);
    w.space = "other";
    w.space_len = 5;
    try expect(.no_graph, f.api.graphOpen(capi.abi_version, w, .head, &x));
    try t.expectEqualStrings("NoHead", std.mem.span(capi.lastError()));
    w = kit.where("no/such/store");
    try expect(.other, f.api.graphOpen(capi.abi_version, w, .head, &x));
    try t.expectEqualStrings("FileNotFound", std.mem.span(capi.lastError()));

    // Table `loads` at version 2 is not read: refused when a rule file is edited, and a source edit answers.
    try expect(.graph_refused, f.api.affected(f.graph, edits(&.{"rules/defs.bzl"}), null, 0, &x));
    try t.expectEqualStrings("GraphRefused", std.mem.span(capi.lastError()));
    try t.expectEqualStrings("the graph at trunk 1 has table `loads` at version 2, which this reader does not read", try f.message());
    try t.expectEqualStrings("trunk 1\nrule files: loads\n0 root//tool:gen genrule\n", try f.c(.{ .edits = &.{.{ .path = "tool/gen.sh" }} }));
    // A call that answered empties the message.
    try t.expectEqualStrings("", try f.message());
    try expect(.graph_refused, f.api.affected(f.graph, edits(&.{"cyc/x.txt"}), null, 0, &x));
    try t.expectEqualStrings("a dependency cycle among the affected targets leaves no order for `root//cyc:x`, `root//cyc:y`", try f.message());
    try expect(.unknown_target, f.api.affected(f.graph, edits(&.{"lib/base.c"}), "//lib:none", 10, &x));
    try t.expectEqualStrings("UnknownTarget", std.mem.span(capi.lastError()));
    try t.expectEqualStrings("Unknown target `none` from package `root//lib`.", try f.message());
    try expect(.bad_pattern, f.api.affected(f.graph, edits(&.{"lib/base.c"}), "//lib/...", 9, &x));
    try t.expectEqualStrings("BadPattern", std.mem.span(capi.lastError()));
    try t.expect(std.mem.startsWith(u8, try f.message(), "`//lib/...` is not a target: "));
    // A sub-target names its target.
    try t.expectEqualStrings(try f.zig(.{ .edits = &.{.{ .path = "lib/base.c" }}, .needed_for = "//app:bin" }), try f.c(.{ .edits = &.{.{ .path = "lib/base.c" }}, .needed_for = "//app:bin[out]" }));

    // A plan is read once: it answers after its graph is closed, and after the store lost every layer, as a graph opened before (and
    // never asked) cannot.
    const plan = try kit.planOf(&f.api, f.graph, .{ .edits = &.{.{ .path = "lib/util.c" }} });
    defer _ = f.api.close(plan);
    const fresh = try kit.openHead(&f.api, f.store.path);
    try f.store.dropLayers();
    try expect(.graph_refused, f.api.affected(fresh, edits(&.{"lib/base.c"}), null, 0, &x));
    var m: ?[*]const u8 = null;
    var mn: usize = 0;
    try expect(.ok, f.api.message(fresh, &m, &mn));
    try t.expect(std.mem.startsWith(u8, m.?[0..mn], "cannot read table `"));
    try expect(.ok, f.api.close(fresh));
    try expect(.ok, f.api.close(f.graph));
    f.graph = 0;
    const text = try kit.planText(f.arena.allocator(), &f.api, plan);
    try t.expect(std.mem.indexOf(u8, text, "1 root//app:bin cxx_binary root//app:bin_test\n") != null);

    // A manifest that does not list table `targets` is refused at the open.
    var bare: kit.Store = undefined;
    try bare.init(.{ .targets = false });
    defer bare.deinit();
    try expect(.graph_refused, f.api.graphOpen(capi.abi_version, kit.where(bare.path), .head, &x));
    try t.expectEqualStrings("MissingTable", std.mem.span(capi.lastError()));
}

/// The edits of `paths`, each there, as a C caller passes them; their arrays live in static memory.
fn edits(comptime paths: []const []const u8) capi.Api.Edits {
    const ps = comptime blk: {
        var out: [paths.len]?[*]const u8 = undefined;
        for (paths, &out) |p, *o| o.* = p.ptr;
        break :blk out;
    };
    const ls = comptime blk: {
        var out: [paths.len]usize = undefined;
        for (paths, &out) |p, *o| o.* = p.len;
        break :blk out;
    };
    const S = struct {
        const p = ps;
        const l = ls;
    };
    return .{ .count = paths.len, .paths = &S.p, .path_lens = &S.l, .present = null };
}

test "plan_index_past_the_end_refused: a wave, a target, a test or a note past the last is FR_E_INDEX_OUT_OF_RANGE, and nothing is written" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const plan = try kit.planOf(&f.api, f.graph, .{ .edits = &.{.{ .path = "nowhere.txt" }, .{ .path = "lib/base.c" }} });
    defer _ = f.api.close(plan);
    var n: usize = 99;
    var p: ?[*]const u8 = null;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    var tests: usize = 0;
    const max = std.math.maxInt(usize);
    try expect(.ok, f.api.planWaveCount(plan, &n));
    try t.expectEqual(@as(usize, 4), n);
    n = 99;
    try expect(.index_out_of_range, f.api.planWaveSize(plan, 4, &n));
    try expect(.index_out_of_range, f.api.planWaveSize(plan, max, &n));
    try t.expectEqual(@as(usize, 99), n);
    try expect(.index_out_of_range, f.api.planTarget(plan, 0, 1, .{ .label = &p, .label_len = &n, .kind = &k, .kind_len = &kn, .tests = &tests }));
    try expect(.index_out_of_range, f.api.planTarget(plan, 4, 0, .{ .label = &p, .label_len = &n, .kind = &k, .kind_len = &kn, .tests = &tests }));
    try t.expectEqual(@as(?[*]const u8, null), p);
    // base has no test; util has one.
    try expect(.index_out_of_range, f.api.planTest(plan, 0, 0, 0, &p, &n));
    try expect(.index_out_of_range, f.api.planTest(plan, 1, 0, 1, &p, &n));
    try expect(.index_out_of_range, f.api.planTest(plan, 1, 1, 0, &p, &n));
    try expect(.ok, f.api.planTest(plan, 1, 0, 0, &p, &n));
    try t.expectEqualStrings("root//lib:util_test", p.?[0..n]);
    try expect(.ok, f.api.planNoteCount(plan, &n));
    try t.expectEqual(@as(usize, 1), n);
    try expect(.index_out_of_range, f.api.planNote(plan, 1, &p, &n));
    try expect(.ok, f.api.planNote(plan, 0, &p, &n));
    try t.expectEqualStrings("no target owns `nowhere.txt` at trunk 1", p.?[0..n]);
    try t.expectEqualStrings("IndexOutOfRange", std.mem.span(capi.lastError()));
    // A plan has nothing to say.
    try expect(.ok, f.api.message(plan, &p, &n));
    try t.expectEqual(@as(usize, 0), n);
}

fn wholePlan(gpa: std.mem.Allocator, path: []const u8) !void {
    var api: capi.Api = .{ .gpa = gpa };
    defer api.deinit();
    const oom = @intFromEnum(capi.Code.out_of_memory);
    var g: u64 = 0;
    if (api.graphOpen(capi.abi_version, kit.where(path), .head, &g) == oom) return error.OutOfMemory;
    defer _ = api.close(g);
    var x: u64 = 0;
    // Each call makes memory of its own: a plan with tests and notes, a refusal's message, and a needed_for that is no target.
    for ([_]i32{
        api.affected(g, edits(&.{ "lib/base.c", "nowhere.txt" }), "//app:bin_test", 14, &x),
        api.affected(g, edits(&.{"cyc/x.txt"}), null, 0, &x),
        api.affected(g, edits(&.{"lib/base.c"}), "//lib/...", 9, &x),
    }, 0..) |c, i| {
        if (c == oom) return error.OutOfMemory;
        if (i == 0) _ = api.close(x);
    }
}

test "plan_out_of_memory_leaks_nothing: an allocation that fails in a graph open or a plan is out of memory, and nothing leaks" {
    var s: kit.Store = undefined;
    try s.init(.{});
    defer s.deinit();
    try t.checkAllAllocationFailures(t.allocator, wholePlan, .{s.path});
}

test "plan_exported_functions_answer_as_the_api: each fr_ function of a graph and a plan gives what its Api call gives" {
    var s: kit.Store = undefined;
    try s.init(.{});
    defer s.deinit();
    try s.second();
    const st = s.path;
    var g: u64 = 0;
    try expect(.unknown_trunk, capi.fr_graph_open_trunk(capi.abi_version, st.ptr, st.len, kit.space, kit.space.len, kit.cell, kit.cell.len, 9, &g));
    try expect(.ok, capi.fr_graph_open_trunk(capi.abi_version, st.ptr, st.len, kit.space, kit.space.len, kit.cell, kit.cell.len, 1, &g));
    try expect(.ok, capi.fr_close(g));
    try expect(.ok, capi.fr_graph_open_digest(capi.abi_version, st.ptr, st.len, kit.space, kit.space.len, kit.cell, kit.cell.len, &s.manifests[1], &g));
    try expect(.ok, capi.fr_close(g));
    try expect(.ok, capi.fr_graph_open_head(capi.abi_version, st.ptr, st.len, kit.space, kit.space.len, kit.cell, kit.cell.len, &g));
    defer _ = capi.fr_close(g);
    const e = edits(&.{ "lib/util.c", "nowhere.txt" });
    var plan: u64 = 0;
    try expect(.ok, capi.fr_affected(g, e.count, e.paths, e.path_lens, e.present, null, 0, &plan));
    defer _ = capi.fr_close(plan);
    var n: u64 = 0;
    try expect(.ok, capi.fr_plan_trunk(plan, &n));
    try t.expectEqual(@as(u64, 2), n);
    var r: u32 = 0;
    try expect(.ok, capi.fr_plan_rule_files(plan, &r));
    try t.expectEqual(@intFromEnum(capi.RuleFiles.loads), r);
    var waves: usize = 0;
    try expect(.ok, capi.fr_plan_wave_count(plan, &waves));
    try t.expectEqual(@as(usize, 3), waves);
    var size: usize = 0;
    try expect(.ok, capi.fr_plan_wave_size(plan, 1, &size));
    try t.expectEqual(@as(usize, 2), size);
    var p: ?[*]const u8 = null;
    var pn: usize = 0;
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    var tests: usize = 0;
    try expect(.ok, capi.fr_plan_target(plan, 1, 0, &p, &pn, &k, &kn, &tests));
    try t.expectEqualStrings("root//app:bin", p.?[0..pn]);
    try t.expectEqualStrings("cxx_binary", k.?[0..kn]);
    try t.expectEqual(@as(usize, 1), tests);
    try expect(.ok, capi.fr_plan_test(plan, 1, 0, 0, &p, &pn));
    try t.expectEqualStrings("root//app:bin_test", p.?[0..pn]);
    try expect(.ok, capi.fr_plan_note_count(plan, &size));
    try t.expectEqual(@as(usize, 1), size);
    try expect(.ok, capi.fr_plan_note(plan, 0, &p, &pn));
    try t.expectEqualStrings("no target owns `nowhere.txt` at trunk 2", p.?[0..pn]);
    // The graph records no configured target: the key's call names the target.
    var key: [32]u8 = undefined;
    try expect(.no_configured_node, capi.fr_graph_predicted_key(g, "root//lib:base", 14, &key));
    try expect(.ok, capi.fr_message(g, &p, &pn));
    try t.expectEqualStrings("`root//lib:base` has no configured node in the graph at trunk 2: the graph records no configured target (its manifest lists no table `configured`)", p.?[0..pn]);
    // A plan that answers empties the message again.
    var again: u64 = 0;
    try expect(.ok, capi.fr_affected(g, e.count, e.paths, e.path_lens, e.present, null, 0, &again));
    defer _ = capi.fr_close(again);
    try expect(.ok, capi.fr_message(g, &p, &pn));
    try t.expectEqual(@as(usize, 0), pn);
}

test "graph_tables_and_handles_refused: a table at a version the reader does not read, and a full handle table for a graph and for a plan" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    var x: u64 = 7;
    var newer: kit.Store = undefined;
    try newer.init(.{ .attrs = 2 });
    defer newer.deinit();
    try expect(.graph_refused, f.api.graphOpen(capi.abi_version, kit.where(newer.path), .head, &x));
    try t.expectEqualStrings("TableVersion", std.mem.span(capi.lastError()));

    // The table holds the graph's handle alone and takes no other: the plan made is closed again, and the graph still answers.
    f.api.handles.limit = 1;
    try expect(.too_many_handles, f.api.affected(f.graph, edits(&.{"lib/base.c"}), null, 0, &x));
    try expect(.too_many_handles, f.api.graphOpen(capi.abi_version, kit.where(f.store.path), .head, &x));
    try t.expectEqual(@as(u64, 7), x);
    try t.expectEqual(@as(usize, 1), f.api.handles.live);
    f.api.handles.limit = 2;
    try t.expectEqualStrings("trunk 1\nrule files: loads\n0 root//tool:gen genrule\n", try f.c(.{ .edits = &.{.{ .path = "tool/gen.sh" }} }));
}

/// A plan of one wave of `app` (rule type `kind`, testing `test_name` of `app`), and one note.
fn sample(gpa: std.mem.Allocator, test_name: []const u8, sub: []const []const u8) std.mem.Allocator.Error!*plans.Plan {
    const tests = [_]query.Id{.{ .label = .{ .cell = "root", .package = "app", .name = test_name, .sub = sub } }};
    const wave = [_]query.affected.Target{.{ .label = .{ .label = .{ .cell = "root", .package = "app", .name = "bin" } }, .kind = "kind", .tests = &tests }};
    return plans.Plan.of(gpa, .{ .trunk = 3, .rule_files = .loads, .waves = &.{&wave}, .notes = &.{"a note"} });
}

test "plan_copies_labels_with_sub_targets: a plan writes each label as its text, sub-target names in brackets, and fails each allocation cleanly" {
    const p = try sample(t.allocator, "bin_test", &.{ "a", "bc" });
    defer p.close();
    try t.expectEqual(@as(u64, 3), p.trunk);
    const x = try p.targetAt(0, 0);
    try t.expectEqualStrings("root//app:bin", x.label);
    try t.expectEqualStrings("kind", x.kind);
    try t.expectEqual(@as(usize, 1), x.tests.len);
    try t.expectEqualStrings("root//app:bin_test[a][bc]", x.tests[0]);
    try t.expectEqualStrings("a note", try p.noteAt(0));
    try t.expectEqual(p.texts.len, x.label.len + x.kind.len + x.tests[0].len + "a note".len);
    try t.checkAllAllocationFailures(t.allocator, struct {
        fn whole(gpa: std.mem.Allocator) !void {
            (try sample(gpa, "t", &.{"s"})).close();
        }
    }.whole, .{});
}
