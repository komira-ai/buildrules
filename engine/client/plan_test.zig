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

fn planOf(a: Allocator, patterns: []const labels.Pattern) !plan.Plan {
    const m = try made(a, &kit.files, kit.linux, patterns);
    if (m == .refused) {
        std.debug.print("refused: {s}\n", .{m.refused});
        return error.TestUnexpectedResult;
    }
    return m.plan;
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
    try t.expectEqual(@as(usize, 3), p.entries.len);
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
    try t.expectEqual(app, p.patterns[0].named[0].entry);
    try t.expectEqual(x, p.patterns[1].named[0].entry);
    try t.expectEqual(app, p.patterns[2].named[0].entry);
    try t.expectEqualStrings("root//p:app", p.patterns[0].named[0].label);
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
    const sub = p.patterns[0].named[0];
    try t.expectEqualStrings("root//p:dirs[content]", sub.label);
    try t.expectEqual(@as(usize, 1), sub.sub.len);
    try t.expectEqualStrings("content", sub.sub[0]);
    try t.expectEqualStrings("root//p:dirs", p.entries[sub.entry].target);
    try t.expectEqual(@as(usize, 0), p.patterns[1].named.len);
    try t.expectEqual(@as(usize, 14), p.patterns[2].named.len);
    try t.expectEqual(@as(usize, 1), p.patterns[3].named.len);
    try t.expectEqualStrings("root//q:c", p.patterns[3].named[0].label);
    try t.expectEqual(@as(usize, 15), p.patterns[4].named.len);
    try t.expectEqual(@as(usize, 15), p.entries.len);
}

test "plan: a pattern refused leaves no entry of its own, and the others are planned (defect: a refused pattern's targets built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planOf(a, &.{ kit.target("p", "nothing"), kit.target("p", "a"), kit.pkg("nowhere"), kit.target("nowhere", "x") });
    try t.expect(p.patterns[0] == .refused);
    try t.expect(p.patterns[0].refused.len != 0);
    try t.expect(p.patterns[1] == .named);
    try t.expect(p.patterns[2] == .refused);
    try t.expect(p.patterns[3] == .refused);
    try t.expectEqual(@as(usize, 1), p.entries.len);
}

test "plan: the platform is the flag's, else a detector's, else the pattern is refused naming the target (defect: a target configured for no platform)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    // A detector, with no flag.
    const detected = (try made(a, &kit.files, null, &patterns)).plan;
    try t.expectEqualStrings("root//cfg:linux", detected.entries[0].platform);
    // The flag, over the detector: the execution platform is a platform too.
    const exec: labels.Label = .{ .cell = "root", .package = "cfg", .name = "exec" };
    const flagged = (try made(a, &kit.files, exec, &patterns)).plan;
    try t.expectEqualStrings("root//cfg:exec", flagged.entries[0].platform);
    // Neither.
    const none = try kit.filesWith(a, "RULES.toml", kit.rules_no_detector_src);
    const refused = (try made(a, none, null, &patterns)).plan;
    try t.expectEqualStrings("`root//p:a` has no platform: give --platform, a platform detector or default_target_platform in RULES.toml", refused.patterns[0].refused);
    // A flag that is no platform.
    const not_platform: labels.Label = .{ .cell = "root", .package = "p", .name = "a" };
    const bad = (try made(a, &kit.files, not_platform, &patterns)).plan;
    try t.expect(bad.patterns[0] == .refused);
}

test "plan: RULES.toml that is missing or does not load refuses the request with its text (defect: a plan over rules that did not load)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const missing = try made(a, &.{.{ "p/RULES", "" }}, kit.linux, &patterns);
    try t.expect(std.mem.startsWith(u8, missing.refused, "cannot read RULES.toml"));
    const broken = try made(a, &.{.{ "RULES.toml", "cells = 3\n" }}, kit.linux, &patterns);
    try t.expect(broken.refused.len != 0);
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
