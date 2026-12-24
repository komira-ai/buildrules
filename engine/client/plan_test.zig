//! The plan of a request (plan.zig): the configured targets its patterns name, a dependency before what depends on it and each once,
//! the platform each is configured for, and the patterns and RULES.toml it refuses.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const plan = @import("plan.zig");
const kit = @import("local_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn made(a: Allocator, fs: []const [2][]const u8, platform: ?labels.Label, patterns: []const labels.Pattern) !plan.Made {
    const co = try kit.Checkout.memory(a, fs);
    return plan.make(a, co.tree, platform, patterns);
}

/// Prints the entries and the patterns of `p`: each target's label and platform, and what each pattern gave.
fn showPlan(p: plan.Plan) void {
    for (p.entries, 0..) |e, i| std.debug.print("  entry {d}: {s}, platform {s}, {d} dependencies\n", .{ i, e.label, e.platform, e.deps.len });
    for (p.patterns, 0..) |x, i| switch (x) {
        .named => |n| std.debug.print("  pattern {d}: {d} targets\n", .{ i, n.len }),
        .refused => |why| std.debug.print("  pattern {d}: refused: {s}\n", .{ i, why }),
    };
}

/// The plan `m` is; when RULES.toml was refused, prints why and fails.
fn planFrom(m: plan.Made) !plan.Plan {
    switch (m) {
        .plan => |p| return p,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    }
}

fn planOf(a: Allocator, patterns: []const labels.Pattern) !plan.Plan {
    return planFrom(try made(a, &kit.files, kit.linux, patterns));
}

/// Why `m` refused RULES.toml; when it made a plan, prints it and fails.
fn refusedOf(m: plan.Made) ![]const u8 {
    switch (m) {
        .refused => |why| return why,
        .plan => |p| {
            std.debug.print("expected RULES.toml to be refused, got a plan:\n", .{});
            showPlan(p);
            return error.TestUnexpectedResult;
        },
    }
}

/// The targets the pattern `pat` of `p` named; when it was refused or the plan has no such pattern, prints the plan and fails.
fn namedOf(p: plan.Plan, pat: usize) ![]const plan.Named {
    if (pat < p.patterns.len) switch (p.patterns[pat]) {
        .named => |n| return n,
        .refused => {},
    };
    std.debug.print("expected pattern {d} to name targets\n", .{pat});
    showPlan(p);
    return error.TestUnexpectedResult;
}

/// The target `at` the pattern `pat` of `p` named.
fn namedAt(p: plan.Plan, pat: usize, at: usize) !plan.Named {
    const n = try namedOf(p, pat);
    if (at < n.len) return n[at];
    std.debug.print("expected target {d} of pattern {d}; it named {d}\n", .{ at, pat, n.len });
    showPlan(p);
    return error.TestUnexpectedResult;
}

/// Why the pattern `pat` of `p` was refused; when it was not, prints the plan and fails.
fn refusalAt(p: plan.Plan, pat: usize) ![]const u8 {
    if (pat < p.patterns.len) switch (p.patterns[pat]) {
        .refused => |why| return why,
        .named => {},
    };
    std.debug.print("expected pattern {d} to be refused\n", .{pat});
    showPlan(p);
    return error.TestUnexpectedResult;
}

/// Fails, printing the plan, unless it holds `n` entries.
fn expectEntries(p: plan.Plan, n: usize) !void {
    if (p.entries.len == n) return;
    std.debug.print("expected {d} entries, got {d}\n", .{ n, p.entries.len });
    showPlan(p);
    return error.TestUnexpectedResult;
}

/// Fails, printing the plan, unless pattern `pat` named `n` targets.
fn expectNamed(p: plan.Plan, pat: usize, n: usize) !void {
    const got = try namedOf(p, pat);
    if (got.len == n) return;
    std.debug.print("expected pattern {d} to name {d} targets, got {d}\n", .{ pat, n, got.len });
    showPlan(p);
    return error.TestUnexpectedResult;
}

fn indexOfTarget(p: plan.Plan, target: []const u8) !u32 {
    for (p.entries, 0..) |e, i| if (std.mem.eql(u8, e.target, target)) return @intCast(i);
    std.debug.print("no entry for {s}\n", .{target});
    return error.TestUnexpectedResult;
}

test "plan: a target and what it depends on are entries, a dependency before its dependent and each once (defect: a dependent keyed before its dependency)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planOf(a, &.{ kit.target("p", "app"), kit.target("p", "a"), kit.target("p", "app") });
    try expectEntries(p, 3);
    const app = try indexOfTarget(p, "root//p:app");
    const x = try indexOfTarget(p, "root//p:a");
    const y = try indexOfTarget(p, "root//p:b");
    try t.expect(x < app and y < app);
    try t.expectEqualSlices(u32, &.{ x, y }, p.entries[app].deps);
    try t.expectEqual(@as(usize, 0), p.entries[x].deps.len);
    try t.expectEqualStrings("root//cfg:linux", p.entries[app].platform);
    try t.expectEqualStrings("app", p.entries[app].rule);
    try t.expect(std.mem.startsWith(u8, p.entries[app].label, "root//p:app (root//cfg:linux#"));
    // Each pattern names its own targets; one asked twice gives the same entry.
    try t.expectEqual(@as(usize, 3), p.patterns.len);
    try t.expectEqual(app, (try namedAt(p, 0, 0)).entry);
    try t.expectEqual(x, (try namedAt(p, 1, 0)).entry);
    try t.expectEqual(app, (try namedAt(p, 2, 0)).entry);
    try t.expectEqualStrings("root//p:app", (try namedAt(p, 0, 0)).label);
    // The closure of a root is its entries and its dependencies', in the order of the plan; its dependencies leave it out.
    try t.expectEqualSlices(u32, &.{ x, y, app }, try p.closure(a, &.{app}));
    try t.expectEqualSlices(u32, &.{x}, try p.closure(a, &.{x}));
    try t.expectEqualSlices(u32, &.{ x, y }, try p.dependencies(a, app));
    try t.expectEqual(@as(usize, 0), (try p.dependencies(a, x)).len);
}

test "plan: a sub-target keeps its path, and a package or a directory holds the targets it names, a configuration rule left out (defect: platform targets planned as builds)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planOf(a, &.{ kit.targetSub("p", "dirs", &.{"content"}), kit.pkg("cfg"), kit.pkg("p"), kit.below("q"), kit.below("") });
    const sub = try namedAt(p, 0, 0);
    try t.expectEqualStrings("root//p:dirs[content]", sub.label);
    try t.expectEqual(@as(usize, 1), sub.sub.len);
    try t.expectEqualStrings("content", sub.sub[0]);
    try t.expectEqualStrings("root//p:dirs", p.entries[sub.entry].target);
    try expectNamed(p, 1, 0);
    try expectNamed(p, 2, 14);
    try expectNamed(p, 3, 1);
    try t.expectEqualStrings("root//q:c", (try namedAt(p, 3, 0)).label);
    try expectNamed(p, 4, 15);
    try expectEntries(p, 15);
}

test "plan: a pattern refused leaves no entry of its own, and the others are planned (defect: a refused pattern's targets built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planOf(a, &.{ kit.target("p", "nothing"), kit.target("p", "a"), kit.pkg("nowhere"), kit.target("nowhere", "x") });
    try t.expect((try refusalAt(p, 0)).len != 0);
    try expectNamed(p, 1, 1);
    _ = try refusalAt(p, 2);
    _ = try refusalAt(p, 3);
    try expectEntries(p, 1);
}

test "plan: the platform is the flag's, else a detector's, else the pattern is refused naming the target (defect: a target configured for no platform)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    // A detector, with no flag.
    const detected = try planFrom(try made(a, &kit.files, null, &patterns));
    try expectEntries(detected, 1);
    try t.expectEqualStrings("root//cfg:linux", detected.entries[0].platform);
    // The flag, over the detector: the execution platform is a platform too.
    const exec: labels.Label = .{ .cell = "root", .package = "cfg", .name = "exec" };
    const flagged = try planFrom(try made(a, &kit.files, exec, &patterns));
    try expectEntries(flagged, 1);
    try t.expectEqualStrings("root//cfg:exec", flagged.entries[0].platform);
    // Neither.
    const none = try kit.filesWith(a, "RULES.toml", kit.rules_no_detector_src);
    const refused = try planFrom(try made(a, none, null, &patterns));
    try t.expectEqualStrings("`root//p:a` has no platform: give --platform, a platform detector or default_target_platform in RULES.toml", try refusalAt(refused, 0));
    // A flag that is no platform.
    const not_platform: labels.Label = .{ .cell = "root", .package = "p", .name = "a" };
    const bad = try planFrom(try made(a, &kit.files, not_platform, &patterns));
    _ = try refusalAt(bad, 0);
}

test "plan: RULES.toml that is missing or does not load refuses the request with its text (defect: a plan over rules that did not load)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const missing = try made(a, &.{.{ "p/RULES", "" }}, kit.linux, &patterns);
    try t.expect(std.mem.startsWith(u8, try refusedOf(missing), "cannot read RULES.toml"));
    const broken = try made(a, &.{.{ "RULES.toml", "cells = 3\n" }}, kit.linux, &patterns);
    try t.expect((try refusedOf(broken)).len != 0);
    const no_prelude = try made(a, &.{.{ "RULES.toml", kit.rules_src }}, kit.linux, &patterns);
    try t.expect(no_prelude == .refused or no_prelude.plan.patterns[0] == .refused);
}

test "plan: every allocation that fails is out of memory (defect: an allocation failure taken for a refused pattern)" {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        const a = ar.allocator();
        const co = try kit.Checkout.memory(a, &kit.files);
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.pkg("q"), kit.below("q") };
        const m = plan.make(failing.allocator(), co.tree, kit.linux, &patterns) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(m == .plan);
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// A package `x`: `user` has an execution dependency on `tool`, which is configured for the execution platform as its target platform;
/// `tc_user` has a toolchain dependency on `tc`, which is configured for the target platform and the execution platform both.
const exec_defs_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\tool = rule(impl = _impl, attrs = {})
    \\user = rule(impl = _impl, attrs = {"tool": attrs.exec_dep()})
    \\tc = rule(impl = _impl, is_toolchain_rule = True, attrs = {})
    \\tc_user = rule(impl = _impl, attrs = {"toolchain": attrs.toolchain_dep()})
    \\
;

const exec_build =
    \\load("//x:defs.bzl", "tc", "tc_user", "tool", "user")
    \\tool(name = "tool")
    \\user(name = "user", tool = ":tool")
    \\tc(name = "tc")
    \\tc_user(name = "tc_user", toolchain = ":tc")
    \\
;

test "plan: an execution dependency is planned for the execution platform, and a toolchain dependency, configured for both platforms, refuses the pattern naming it (defect: a toolchain built as a target job of one platform)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try std.mem.concat(a, [2][]const u8, &.{ &kit.files, &.{ .{ "x/defs.bzl", exec_defs_bzl }, .{ "x/RULES", exec_build } } });
    const p = try planFrom(try made(a, fs, kit.linux, &.{ kit.target("x", "user"), kit.target("x", "tc_user"), kit.target("p", "a") }));
    // The execution dependency is a target of its own platform: it is planned, configured for the execution platform.
    try expectNamed(p, 0, 1);
    const tool = p.entries[try indexOfTarget(p, "root//x:tool")];
    try t.expectEqualStrings("root//cfg:exec", tool.platform);
    // The toolchain dependency carries two configurations, and a target job is given one.
    const why = try refusalAt(p, 1);
    const tail = " is configured for an execution platform, and a target job is given a target platform only";
    if (!std.mem.startsWith(u8, why, "`root//x:tc (") or !std.mem.endsWith(u8, why, tail)) {
        std.debug.print("refused with `{s}`, not one naming root//x:tc and the execution platform\n", .{why});
        return error.TestUnexpectedResult;
    }
    // The other pattern of the request is planned all the same.
    try expectNamed(p, 2, 1);
}
