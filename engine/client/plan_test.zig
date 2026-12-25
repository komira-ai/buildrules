//! The plan of a request (plan.zig): the configured targets its patterns name, a dependency before what depends on it and each once,
//! the platform each is configured for, and the patterns and RULES.toml it refuses.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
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

// ---------------------------------------------------------------------------------------------------------------------------------
// Patterns that name no directory, targets that are incompatible, a configuration a transition made, and allocations that fail.

/// A package `d` where `top` and `mid` both depend on `base`; `compat`, where `mac_only` is incompatible with the platform and `fine`
/// is not; and `chain`, where `needs_mac` depends on the incompatible `mac_only` and `fine2` does not.
const diamond_build =
    \\load("//p:defs.bzl", "lib", "app")
    \\lib(name = "base", src = "base.c")
    \\app(name = "mid", deps = [":base"])
    \\app(name = "top", deps = [":base", ":mid"])
    \\
;

const compat_build =
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "fine", src = "f.c")
    \\lib(name = "mac_only", src = "m.c", target_compatible_with = ["//cfg:exec_os"])
    \\
;

const chain_build =
    \\load("//p:defs.bzl", "lib", "app")
    \\lib(name = "fine2", src = "f.c")
    \\lib(name = "mac_only", src = "m.c", target_compatible_with = ["//cfg:exec_os"])
    \\app(name = "needs_mac", deps = [":mac_only"])
    \\
;

/// Package `tr`: a transition that empties the constraints of the platform it is given and keeps its label, so that what a `user`'s
/// dependency is configured as is a configuration the label `root//cfg:linux` does not give.
const tr_defs_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\def _drop_constraints(platform, refs):
    \\    platform.configuration.constraints.clear()
    \\    return platform
    \\DROP = transition(impl = _drop_constraints, refs = {})
    \\leaf = rule(impl = _impl, attrs = {})
    \\user = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.transition_dep(cfg = DROP), default = [])})
    \\
;

const tr_build =
    \\load("//tr:defs.bzl", "leaf", "user")
    \\leaf(name = "leaf")
    \\leaf(name = "leaf2")
    \\user(name = "u1", deps = [":leaf"])
    \\user(name = "u2", deps = [":leaf2"])
    \\user(name = "u3", deps = [":leaf"])
    \\
;

const extra_files = [_][2][]const u8{
    .{ "d/RULES", diamond_build },
    .{ "d/base.c", "int base;\n" },
    .{ "compat/RULES", compat_build },
    .{ "compat/f.c", "int f;\n" },
    .{ "compat/m.c", "int m;\n" },
    .{ "chain/RULES", chain_build },
    .{ "chain/f.c", "int f;\n" },
    .{ "chain/m.c", "int m;\n" },
    .{ "tr/defs.bzl", tr_defs_bzl },
    .{ "tr/RULES", tr_build },
};

/// RULES.toml whose platform `linux`, the one its detector gives, names a cell that does not exist.
const rules_bad_platform_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "no_cell//cfg:linux"
    \\
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux"
    \\
;

/// The repository of most tests and the packages above.
fn withExtra(a: Allocator) ![]const [2][]const u8 {
    return std.mem.concat(a, [2][]const u8, &.{ &kit.files, &extra_files });
}

/// A tree that answers as `inner` does, but fails each listing of the directory `dir`.
const ListFails = struct {
    inner: tree.Tree,
    dir: []const u8,

    fn asTree(f: *ListFails) tree.Tree {
        return .{ .ptr = f, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn of(ptr: *anyopaque) *ListFails {
        return @ptrCast(@alignCast(ptr));
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        return of(ptr).inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const f = of(ptr);
        if (std.mem.eql(u8, path, f.dir)) return tree.fail(a, failure, .unreadable, path, &.{"the listing was refused"});
        return f.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        return of(ptr).inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        return of(ptr).inner.digest(a, path, failure);
    }
};

/// Fails, printing `got`, unless it starts with `start` and ends with `end`.
fn expectStartsEnds(got: []const u8, start: []const u8, end: []const u8) !void {
    if (std.mem.startsWith(u8, got, start) and std.mem.endsWith(u8, got, end)) return;
    std.debug.print("refused with `{s}`, which does not start with `{s}` and end with `{s}`\n", .{ got, start, end });
    return error.TestUnexpectedResult;
}

/// The configuration a refusal says its target is configured as: the text between "is configured as `" and the next backquote.
fn configuredAs(why: []const u8) ![]const u8 {
    const key = "is configured as `";
    if (std.mem.indexOf(u8, why, key)) |at| {
        const rest = why[at + key.len ..];
        if (std.mem.indexOfScalar(u8, rest, '`')) |end| return rest[0..end];
    }
    std.debug.print("`{s}` names no configuration\n", .{why});
    return error.TestUnexpectedResult;
}

/// Plans `patterns` over `fs` with the allocation of each number failing in turn (and, with `list_fails`, the listing of the root
/// directory failing): each failure is out of memory, never a refusal, and the plan made once none fails refuses `refused` patterns.
fn sweep(fs: []const [2][]const u8, list_fails: bool, platform: ?labels.Label, patterns: []const labels.Pattern, refused: usize) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        const a = ar.allocator();
        const co = try kit.Checkout.memory(a, fs);
        var lister: ListFails = .{ .inner = co.tree, .dir = "" };
        const files_tree = if (list_fails) lister.asTree() else co.tree;
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        const m = plan.make(failing.allocator(), files_tree, platform, patterns) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        const p = try planFrom(m);
        var got: usize = 0;
        for (p.patterns) |x| {
            if (x == .refused) got += 1;
        }
        try t.expectEqual(refused, got);
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// The same for a RULES.toml that is refused: the refusal, once no allocation fails, starts with `prefix`.
fn sweepRules(fs: []const [2][]const u8, prefix: []const u8) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        const a = ar.allocator();
        const co = try kit.Checkout.memory(a, fs);
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        const patterns = [_]labels.Pattern{kit.target("p", "a")};
        const m = plan.make(failing.allocator(), co.tree, kit.linux, &patterns) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try expectStartsEnds(try refusedOf(m), prefix, "");
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

test "plan: a dependency two targets share is one entry that each lists once, and closure and dependencies visit it once (defect: a shared dependency planned twice)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planFrom(try made(a, try withExtra(a), kit.linux, &.{ kit.target("d", "top"), kit.target("d", "mid") }));
    try expectEntries(p, 3);
    const base = try indexOfTarget(p, "root//d:base");
    const mid = try indexOfTarget(p, "root//d:mid");
    const top = try indexOfTarget(p, "root//d:top");
    try t.expect(base < mid and mid < top);
    try t.expectEqualSlices(u32, &.{ base, mid }, p.entries[top].deps);
    try t.expectEqualSlices(u32, &.{base}, p.entries[mid].deps);
    try t.expectEqualSlices(u32, &.{ base, mid }, try p.dependencies(a, top));
    try t.expectEqualSlices(u32, &.{base}, try p.dependencies(a, mid));
    // A root asked twice, a root that is another's dependency, and no root at all.
    try t.expectEqualSlices(u32, &.{ base, mid, top }, try p.closure(a, &.{ top, mid, top }));
    try t.expectEqualSlices(u32, &.{ base, mid }, try p.closure(a, &.{ mid, base }));
    try t.expectEqual(@as(usize, 0), (try p.closure(a, &.{})).len);
}

test "plan: closure and dependencies are out of memory when an allocation fails, and give their lists when none does (defect: a failed allocation taken for an empty list)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const p = try planFrom(try made(a, try withExtra(a), kit.linux, &.{kit.target("d", "top")}));
    const top = try indexOfTarget(p, "root//d:top");
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var failing = t.FailingAllocator.init(a, .{ .fail_index = index });
        const fa = failing.allocator();
        const closed = p.closure(fa, &.{top}) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        const under = p.dependencies(fa, top) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqual(@as(usize, 3), closed.len);
        try t.expectEqual(@as(usize, 2), under.len);
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

test "plan: a directory pattern is refused when the directory is missing or a file, or a package under it fails, and its entries are dropped (defect: a refused directory's targets kept)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "zz/RULES", "lib(name = \"x\"\n");
    const patterns = [_]labels.Pattern{
        kit.target("p", "a"),
        kit.below("nowhere"),
        kit.below("p/a.c"),
        kit.below(""),
        kit.target("p", "app"),
    };
    const p = try planFrom(try made(a, fs, kit.linux, &patterns));
    try expectNamed(p, 0, 1);
    const missing = "Error parsing target pattern `root//nowhere/...`: Directory `root//nowhere` does not exist";
    try t.expectEqualStrings(missing, try refusalAt(p, 1));
    const file = "Error parsing target pattern `root//p/a.c/...`: Path `root//p/a.c` is `file`, not a directory";
    try t.expectEqualStrings(file, try refusalAt(p, 2));
    try t.expect((try refusalAt(p, 3)).len != 0);
    // What the refused directory had planned is gone: `b` is planned again for `app`, after `a`.
    try expectNamed(p, 4, 1);
    try expectEntries(p, 3);
    const app = try indexOfTarget(p, "root//p:app");
    const x = try indexOfTarget(p, "root//p:a");
    const y = try indexOfTarget(p, "root//p:b");
    try t.expectEqual(@as(u32, 2), app);
    try t.expectEqualSlices(u32, &.{ x, y }, p.entries[app].deps);
}

test "plan: a directory pattern whose directories cannot be listed is refused with the failure, each time it is asked (defect: a failed listing taken for no packages)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    var lister: ListFails = .{ .inner = co.tree, .dir = "" };
    const patterns = [_]labels.Pattern{ kit.below(""), kit.target("p", "a"), kit.below("q") };
    const p = try planFrom(try plan.make(a, lister.asTree(), kit.linux, &patterns));
    try t.expectEqualStrings("cannot list ``: the listing was refused", try refusalAt(p, 0));
    try expectNamed(p, 1, 1);
    try t.expectEqualStrings("cannot list ``: the listing was refused", try refusalAt(p, 2));
    try expectEntries(p, 1);
}

test "plan: RULES.toml with no root cell, or a platform that names no cell, is refused with the words of the resolver and the graph (defect: a plan over rules that name nothing)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const no_root = try made(a, &.{.{ "RULES.toml", "[cells]\nother = \"other\"\n" }}, kit.linux, &patterns);
    try t.expectEqualStrings("RULES.toml: No cell name for the root path, add an entry for `.`", try refusedOf(no_root));
    // The platform the detector gives is read when a target needs it: that pattern is refused, the plan is made.
    const fs = try kit.filesWith(a, "RULES.toml", rules_bad_platform_src);
    const bad = try planFrom(try made(a, fs, null, &patterns));
    try expectStartsEnds(try refusalAt(bad, 0), "RULES.toml: the platform `linux`: unknown cell alias: `no_cell`", "");
    try expectEntries(bad, 0);
}

test "plan: a package leaves out a target incompatible with the platform, a target named is refused with the reason, and a dependent is refused for its dependency (defect: an incompatible target built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{
        kit.pkg("compat"),
        kit.below("compat"),
        kit.target("compat", "mac_only"),
        kit.pkg("chain"),
        kit.target("chain", "needs_mac"),
        kit.target("p", "a"),
    };
    const p = try planFrom(try made(a, try withExtra(a), kit.linux, &patterns));
    try expectNamed(p, 0, 1);
    try t.expectEqualStrings("root//compat:fine", (try namedAt(p, 0, 0)).label);
    try expectNamed(p, 1, 1);
    try expectStartsEnds(
        try refusalAt(p, 2),
        "root//compat:mac_only\n    is incompatible with root//cfg:linux#",
        " (root//cfg:exec_os unsatisfied), check the target's compatibility attributes",
    );
    // The dependent is refused as a package's target and as a target named, with the same words; its sibling's entry is dropped.
    const why = try refusalAt(p, 3);
    const reason = " (root//cfg:exec_os unsatisfied), check the target's compatibility attributes";
    try expectStartsEnds(why, "root//chain:needs_mac (root//cfg:linux#", reason);
    const because = ") does not pass compatibility check (will be error in future) because its transitive dep root//chain:mac_only\n";
    try kit.expectContains(why, because);
    try t.expectEqualStrings(why, try refusalAt(p, 4));
    try expectNamed(p, 5, 1);
    try expectEntries(p, 2);
}

test "plan: a dependency a transition configured for a configuration its platform does not give refuses the pattern each time it is reached (defect: a job given a platform label for another configuration)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const patterns = [_]labels.Pattern{
        kit.target("tr", "leaf"),
        kit.target("tr", "u1"),
        kit.target("tr", "u2"),
        kit.target("tr", "u3"),
        kit.target("p", "a"),
    };
    const p = try planFrom(try made(a, try withExtra(a), kit.linux, &patterns));
    try expectNamed(p, 0, 1);
    const tail = ", which is not the configuration its platform gives (a transition made it)";
    const first = try refusalAt(p, 1);
    try expectStartsEnds(first, "`root//tr:leaf (root//cfg:linux#", tail);
    // Another target in the same configuration: the check made once is not made again, and says the same.
    const second = try refusalAt(p, 2);
    try expectStartsEnds(second, "`root//tr:leaf2 (root//cfg:linux#", tail);
    try t.expectEqualStrings(first, try refusalAt(p, 3));
    const cfg = try configuredAs(first);
    try t.expectEqualStrings(cfg, try configuredAs(second));
    try t.expect(std.mem.startsWith(u8, cfg, "root//cfg:linux#"));
    // The targets planned are those of the platform's own configuration, which is not the one the transition made.
    try expectNamed(p, 4, 1);
    try expectEntries(p, 2);
    for (p.entries) |e| {
        if (std.mem.indexOf(u8, e.label, cfg) == null) continue;
        std.debug.print("entry {s} is in the configuration the transition made, {s}\n", .{ e.label, cfg });
        return error.TestUnexpectedResult;
    }
}

test "plan: every allocation that fails is out of memory when patterns are refused for their directory, package or compatibility (defect: an allocation failure taken for a refusal)" {
    var ar = arena();
    defer ar.deinit();
    const fs = try withExtra(ar.allocator());
    const patterns = [_]labels.Pattern{
        kit.target("p", "nothing"),
        kit.pkg("nowhere"),
        kit.below("nowhere"),
        kit.below("p/a.c"),
        kit.pkg("compat"),
        kit.pkg("chain"),
        kit.target("compat", "mac_only"),
        kit.target("chain", "needs_mac"),
        kit.target("p", "app"),
    };
    try sweep(fs, false, kit.linux, &patterns, 7);
}

test "plan: every allocation that fails is out of memory when a transition's configuration is refused (defect: an allocation failure taken for a refusal)" {
    var ar = arena();
    defer ar.deinit();
    const fs = try withExtra(ar.allocator());
    try sweep(fs, false, kit.linux, &.{ kit.target("tr", "u1"), kit.target("tr", "u2") }, 2);
}

test "plan: every allocation that fails is out of memory when a listing fails, a platform is missing or names no cell (defect: an allocation failure taken for a refusal)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    try sweep(&kit.files, true, kit.linux, &.{ kit.below(""), kit.target("p", "a") }, 1);
    const none = try kit.filesWith(a, "RULES.toml", kit.rules_no_detector_src);
    try sweep(none, false, null, &.{kit.target("p", "a")}, 1);
    const bad = try kit.filesWith(a, "RULES.toml", rules_bad_platform_src);
    try sweep(bad, false, null, &.{kit.target("p", "a")}, 1);
}

test "plan: every allocation that fails is out of memory when RULES.toml is missing, broken or has no root cell (defect: an allocation failure taken for a refusal)" {
    try sweepRules(&.{.{ "p/RULES", "" }}, "cannot read RULES.toml: ");
    try sweepRules(&.{.{ "RULES.toml", "[cells]\nother = \"other\"\n" }}, "RULES.toml: No cell name for the root path");
    try sweepRules(&.{.{ "RULES.toml", "cells = 3\n" }}, "");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A toolchain dependency refused, and a platform whose label no job can read back, each with allocations that fail.

/// The files of package `x`: `exec_defs_bzl` and `exec_build`.
const exec_files = [_][2][]const u8{
    .{ "x/defs.bzl", exec_defs_bzl },
    .{ "x/RULES", exec_build },
};

/// The repository of most tests and package `x`.
fn withExec(a: Allocator) ![]const [2][]const u8 {
    return std.mem.concat(a, [2][]const u8, &.{ &kit.files, &exec_files });
}

/// The build file of the package `cfg\x`, a directory whose name holds a backslash, which the package path of a label may not hold
/// (labels' `pathFault`). Its platform `bs` is one the graph configures targets for, as `root//cfg\x:bs#<hash>`: a configuration whose
/// label, read again, is refused.
const bs_build =
    \\platform(name = "bs", constraint_values = ["//cfg:linux_os"])
    \\
;

/// The platform `bs` of the package `cfg\x`.
const bs_platform: labels.Label = .{ .cell = "root", .package = "cfg\\x", .name = "bs" };

test "plan: every allocation that fails is out of memory when an execution dependency is planned and a toolchain dependency is refused (defect: an allocation failure taken for a refusal)" {
    var ar = arena();
    defer ar.deinit();
    const fs = try withExec(ar.allocator());
    try sweep(fs, false, kit.linux, &.{ kit.target("x", "user"), kit.target("x", "tc_user"), kit.target("p", "a") }, 1);
}

test "plan: a platform whose label cannot be read back refuses each target configured for it, naming the configuration (defect: a job given a platform label it cannot parse)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "cfg\\x/RULES", bs_build);
    const patterns = [_]labels.Pattern{ kit.target("p", "a"), kit.target("p", "app") };
    const p = try planFrom(try made(a, fs, bs_platform, &patterns));
    const tail = ", which is not the label of a platform";
    const first = try refusalAt(p, 0);
    try expectStartsEnds(first, "`root//p:a (root//cfg\\x:bs#", tail);
    // Another target in the same configuration: the check made once is not made again, and says the same.
    const second = try refusalAt(p, 1);
    try expectStartsEnds(second, "`root//p:app (root//cfg\\x:bs#", tail);
    const cfg = try configuredAs(first);
    try t.expectEqualStrings(cfg, try configuredAs(second));
    try t.expect(std.mem.startsWith(u8, cfg, "root//cfg\\x:bs#"));
    try expectEntries(p, 0);
    // The same patterns, planned for a platform whose label reads back, are planned: it is the label that is refused.
    const readable = try planFrom(try made(a, fs, kit.linux, &patterns));
    try expectNamed(readable, 0, 1);
    try expectNamed(readable, 1, 1);
    try expectEntries(readable, 3);
}

test "plan: every allocation that fails is out of memory when a platform's label cannot be read back (defect: an allocation failure taken for a refusal)" {
    var ar = arena();
    defer ar.deinit();
    const fs = try kit.filesWith(ar.allocator(), "cfg\\x/RULES", bs_build);
    try sweep(fs, false, bs_platform, &.{ kit.target("p", "a"), kit.target("p", "app") }, 2);
}
