//! completeness.zig on the graph of kit_test.zig: none of the problems on the green tree, each defect ci/completeness.bxl reports as the
//! line it reports, and each data target or graph the check cannot read refused with its message.

const std = @import("std");
const query = @import("query");
const completeness = @import("completeness.zig");
const kit = @import("kit_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The problems of the graph `json` read with the data of `//ci:completeness_data`.
fn problemsOf(a: Allocator, json: []const u8) ![]const []const u8 {
    const g = try kit.load(a, json);
    var why: completeness.Why = .{};
    const d = try completeness.readData(a, &g, "//ci:completeness_data", &why);
    try completeness.checkHolds(a, &g, d, &why);
    return completeness.problems(a, &g, d, &why);
}

fn expectProblems(json: []const u8, want: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const got = try problemsOf(arena.allocator(), json);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "the green tree has no problem" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try kit.graphWith(arena.allocator(), .{}), &.{});
}

test "a target neither closure builds is named, as uncovered" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const json = try std.mem.replaceOwned(u8, a, try kit.graphWith(a, .{}), "\"buildrules//lib:a\", ", "");
    try expectProblems(json, &.{"buildrules//lib:a is built by neither //ci:all nor //ci:mojo and is not excluded"});
}

test "uncovered targets are named in sorted order" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var json = try kit.graphWith(a, .{});
    json = try std.mem.replaceOwned(u8, a, json, "\"buildrules//lib:a\", \"crates//c:c\", ", "");
    try expectProblems(json, &.{
        "buildrules//lib:a is built by neither //ci:all nor //ci:mojo and is not excluded",
        "crates//c:c is built by neither //ci:all nor //ci:mojo and is not excluded",
    });
}

test "an excluded target the aggregate builds is named" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try kit.graphWith(arena.allocator(), .{ .all = "\"buildrules//lib:red\", " }), &.{
        "buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all",
    });
}

test "an exclusion that matches no target is named" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try kit.graphWith(arena.allocator(), .{ .excluded = ", \"kind(nothing, //lib:)\"" }), &.{
        "the exclusion kind(nothing, //lib:) matches no target (remove it)",
    });
}

test "a package one list does not read is named for that list" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try kit.graphWith(arena.allocator(), .{ .no_shell_crates = "" }), &.{
        "the package crates//c is not in the packages of //ci:no_shell (ci/BUCK): add `scrub_files()` to its BUCK file and its label to the list, or list it in NO_SHELL_EXCLUDED in ci/no_shell.bzl with a reason",
    });
}

test "a package NO_SHELL_EXCLUDED lists is not asked of the lists, and an entry that is no package or is read by a list is named" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try kit.graphWith(arena.allocator(), .{ .no_shell_crates = "", .no_shell_excluded = "\"crates//c\", \"crates//gone\"" }), &.{
        "NO_SHELL_EXCLUDED lists crates//c, which a list reads (remove the entry)",
        "NO_SHELL_EXCLUDED lists crates//gone, which is no package (remove it)",
    });
}

/// The green graph with every defect the check reports, one of each: a package one list does not read, a NO_SHELL_EXCLUDED entry that
/// is no package and one a list reads, an exclusion that matches nothing, an excluded target the aggregate builds, an uncovered target.
fn everyDefect(a: Allocator) ![]const u8 {
    const json = try kit.graphWith(a, .{
        .all = "\"buildrules//lib:red\", ",
        .excluded = ", \"kind(nothing, //lib:)\"",
        .no_shell_crates = "",
        .no_shell_excluded = "\"crates//gone\", \"buildrules//lib\"",
    });
    return std.mem.replaceOwned(u8, a, json, "\"buildrules//lib:a\", ", "");
}

const every_defect = [_][]const u8{
    "the package crates//c is not in the packages of //ci:no_shell (ci/BUCK): add `scrub_files()` to its BUCK file and its label to the list, or list it in NO_SHELL_EXCLUDED in ci/no_shell.bzl with a reason",
    "NO_SHELL_EXCLUDED lists crates//gone, which is no package (remove it)",
    "NO_SHELL_EXCLUDED lists buildrules//lib, which a list reads (remove the entry)",
    "the exclusion kind(nothing, //lib:) matches no target (remove it)",
    "buildrules//lib:red is excluded in ci/all.bzl and is built by //ci:all",
    "buildrules//lib:a is built by neither //ci:all nor //ci:mojo and is not excluded",
};

test "every defect at once, in the script's order" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try expectProblems(try everyDefect(arena.allocator()), &every_defect);
}

test "each step of the check, with each allocation failing in turn, is OutOfMemory, on every line it adds" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const json = try everyDefect(arena.allocator());
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const got = problemsOf(failing.allocator(), json) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            continue;
        };
        try t.expectEqual(every_defect.len, got.len);
        break;
    }
}

/// A step of the check over `g` given one argument, which ends in `error.Fatal` on the graph it is given.
const Step = *const fn (a: Allocator, g: *const query.json_graph.Loaded, arg: []const u8, why: *completeness.Why) completeness.Error!void;

fn readStep(a: Allocator, g: *const query.json_graph.Loaded, label: []const u8, why: *completeness.Why) completeness.Error!void {
    _ = try completeness.readData(a, g, label, why);
}

fn holdsStep(a: Allocator, g: *const query.json_graph.Loaded, label: []const u8, why: *completeness.Why) completeness.Error!void {
    try completeness.checkHolds(a, g, try completeness.readData(a, g, label, why), why);
}

fn labelsStep(a: Allocator, g: *const query.json_graph.Loaded, expr: []const u8, why: *completeness.Why) completeness.Error!void {
    _ = try completeness.labelsOf(a, g, expr, why);
}

/// The message of the `error.Fatal` `step` ends in over the graph `json`; with each allocation the step makes failing in turn, it ends in
/// `error.OutOfMemory` until it needs no more, then in the same message.
fn fatalText(a: Allocator, json: []const u8, arg: []const u8, step: Step) ![]const u8 {
    const g = try kit.load(a, json);
    var why: completeness.Why = .{};
    try t.expectError(error.Fatal, step(a, &g, arg, &why));
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var again: completeness.Why = .{};
        const r = step(failing.allocator(), &g, arg, &again);
        if (failing.has_induced_failure) {
            try t.expectError(error.OutOfMemory, r);
            continue;
        }
        try t.expectError(error.Fatal, r);
        try t.expectEqualStrings(why.text, again.text);
        return why.text;
    }
}

/// The message of the `error.Fatal` reading the data target `label` of the graph `json` fails with (and OutOfMemory before it, with each
/// allocation failing in turn).
fn dataRefusal(a: Allocator, json: []const u8, label: []const u8) ![]const u8 {
    return fatalText(a, json, label, readStep);
}

/// The green graph with the `values` of the data target replaced by `values`.
fn withValues(a: Allocator, values: []const u8) ![]const u8 {
    const green = try kit.graphWith(a, .{});
    const start = std.mem.indexOf(u8, green, "\"values\": {").?;
    const end = std.mem.indexOf(u8, green, "  }},\n").? + 3;
    return std.mem.concat(a, u8, &.{ green[0..start], "\"values\": ", values, green[end..] });
}

test "a data target the check cannot read is refused, naming what is wrong" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const green = try kit.graphWith(a, .{});
    try t.expectEqualStrings("the data target //ci:missing is not in the graph: Unknown target `missing` from package `buildrules//ci`.", try dataRefusal(a, green, "//ci:missing"));
    try t.expectEqualStrings("the data target //ci: names more than one target", try dataRefusal(a, green, "//ci:"));
    try t.expectEqualStrings("the data target inputs(//ci:all) names files", try dataRefusal(a, green, "inputs(//ci:all)"));
    try t.expectEqualStrings("the data target //ci:all has no attribute `values`", try dataRefusal(a, green, "//ci:all"));
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "[]", "the `values` of //ci:completeness_data are not a dict" },
        .{ "{}", "the `values` of //ci:completeness_data have no key package_tree" },
        .{ "{\"package_tree\": \"//...\"}", "the `values` of //ci:completeness_data hold package_tree not as a list" },
        .{ "{\"package_tree\": [1]}", "the `values` of //ci:completeness_data hold package_tree with an entry that is not a string" },
        .{ "{\"package_tree\": [\"a\", \"b\"]}", "the `values` of //ci:completeness_data hold package_tree not as one string" },
        .{ "{\"package_tree\": [\"p\"], \"tree\": []}", "the `values` of //ci:completeness_data hold tree not as one string" },
        .{ "{\"package_tree\": [\"p\"], \"tree\": [\"t\"], \"aggregate\": [\"a\", \"b\"]}", "the `values` of //ci:completeness_data hold aggregate not as one string" },
        .{ "{\"package_tree\": [\"p\"], \"tree\": [\"t\"], \"aggregate\": [\"a\"], \"mirror_only\": []}", "the `values` of //ci:completeness_data hold mirror_only not as one string" },
        .{ "{\"package_tree\": [\"p\"], \"tree\": [\"t\"], \"aggregate\": [\"a\"], \"mirror_only\": [\"m\"], \"not_built_kinds\": [\"k\", \"l\"]}", "the `values` of //ci:completeness_data hold not_built_kinds not as one string" },
        .{
            "{\"package_tree\": [\"p\"], \"tree\": [\"t\"], \"aggregate\": [\"a\"], \"mirror_only\": [\"m\"], \"not_built_kinds\": [\"k\"], \"excluded\": [], \"no_shell_excluded\": [], \"package_lists\": [\"//ci:no_shell\"], \"package_list_owners\": []}",
            "the `values` of //ci:completeness_data hold package_lists and package_list_owners of different lengths",
        },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try dataRefusal(a, try withValues(a, c[0]), "//ci:completeness_data"));
}

test "a graph dumped from less than the package tree is refused, naming the term it lacks (a cell it lacks is an unknown alias, refused by the query)" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const json = try std.mem.replaceOwned(u8, a, try kit.graphWith(a, .{}), "\"package_tree\": [\"//... + crates//...\"]", "\"package_tree\": [\"//... + crates//none/...\"]");
    try t.expectEqualStrings(
        "the graph holds no target of `crates//none/...`: dump the query output of deps(//... + crates//none/...)",
        try fatalText(a, json, "//ci:completeness_data", holdsStep),
    );
}

test "a query of the check that fails, or answers files, ends the check with its message" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const green = try kit.graphWith(a, .{});
    try t.expect(std.mem.startsWith(u8, try fatalText(a, green, "nope(", labelsStep), "the query `nope(` failed: "));
    try t.expectEqualStrings("the query `inputs(//ci:all)` answers files, not targets", try fatalText(a, green, "inputs(//ci:all)", labelsStep));
    const g = try kit.load(a, green);
    var why: completeness.Why = .{};
    var d = try completeness.readData(a, &g, "//ci:completeness_data", &why);
    d.excluded = &.{"//lib:gone"};
    try t.expectError(error.Fatal, completeness.problems(a, &g, d, &why));
    try t.expect(std.mem.startsWith(u8, why.text, "the query `//lib:gone` failed: "));
}
