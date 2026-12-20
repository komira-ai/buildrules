//! The coverage question of ci/completeness.bxl, asked of a graph in memory (engine/query's json_graph.zig): is every target of the tree
//! built by //ci:all or //ci:mojo, of a kind that only describes a configuration, or excluded with a reason, and is every package read by
//! the scrub and the no-shell lint? `problems` gives the lines the script's `_coverage_problems` gives, in its order, each in its words; the
//! queries are the script's, evaluated by the engine's query module.
//!
//! What the script reads from Starlark (ci/all.bzl, ci/no_shell.bzl) is read here from the `values` of the target `//ci:completeness_data`
//! (tools/guards/defs.bzl `guard_data`), which ci/BUCK makes from the same constants, so the two read one list.

const std = @import("std");
const lines = @import("lines.zig");
const query = @import("query");
const Allocator = std.mem.Allocator;
const Loaded = query.json_graph.Loaded;

/// What the check reads, each a key of the data target's `values`.
pub const Data = struct {
    /// The target expression whose packages must each be read by both lists (`PACKAGE_TREE`).
    package_tree: []const u8,
    /// The target expression whose targets must each be covered (`TREE`).
    tree: []const u8,
    /// The aggregate whose closure covers a target (`//ci:all`).
    aggregate: []const u8,
    /// The second closure that covers a target (`MIRROR_ONLY`).
    mirror_only: []const u8,
    /// The rule kinds that only describe a configuration (`NOT_BUILT_KINDS`, a regex alternation).
    not_built_kinds: []const u8,
    /// The keys of `EXCLUDED`, target expressions, in their order.
    excluded: []const []const u8,
    /// The keys of `NO_SHELL_EXCLUDED`, packages (`cell//path`), in their order.
    no_shell_excluded: []const []const u8,
    /// The lists whose `scrub_files` dependencies name the packages they read, and the build file of each, in their order.
    package_lists: []const []const u8,
    package_list_owners: []const []const u8,
};

/// What a run could not do, with its message: the data target is not in the graph or not of its shape, or a query of the check failed.
pub const Fatal = error{Fatal};
pub const Error = Allocator.Error || Fatal;

/// The message of the last `error.Fatal`.
pub const Why = struct { text: []const u8 = "" };

fn fatal(a: Allocator, why: *Why, parts: []const []const u8) Error {
    why.text = try std.mem.concat(a, u8, parts);
    return error.Fatal;
}

/// The labels `expr` answers over `g`, as Buck2 prints them, in the query's order.
pub fn labelsOf(a: Allocator, g: *const Loaded, expr: []const u8, why: *Why) Error![]const []const u8 {
    var f: query.Failure = .{};
    const result = query.evaluate(a, expr, g.options(), &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return fatal(a, why, &.{ "the query `", expr, "` failed: ", try std.mem.join(a, "\n", f.chain) }),
    };
    const nodes = switch (result) {
        .targets => |n| n,
        .files => return fatal(a, why, &.{ "the query `", expr, "` answers files, not targets" }),
    };
    const out = try a.alloc([]const u8, nodes.len);
    for (nodes, out) |n, *s| s.* = try n.label.text(a);
    return out;
}

/// The data of the check: the `values` of `label` in `g`, every key of `Data` present.
pub fn readData(a: Allocator, g: *const Loaded, label: []const u8, why: *Why) Error!Data {
    var f: query.Failure = .{};
    const result = query.evaluate(a, label, g.options(), &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return fatal(a, why, &.{ "the data target ", label, " is not in the graph: ", f.chain[f.chain.len - 1] }),
    };
    const nodes = switch (result) {
        .targets => |n| n,
        .files => return fatal(a, why, &.{ "the data target ", label, " names files" }),
    };
    if (nodes.len != 1) return fatal(a, why, &.{ "the data target ", label, " names more than one target" });
    const values = nodes[0].attr("values") orelse return fatal(a, why, &.{ "the data target ", label, " has no attribute `values`" });
    if (values != .dict) return fatal(a, why, &.{ "the `values` of ", label, " are not a dict" });
    var d: Data = undefined;
    inline for (@typeInfo(Data).@"struct".fields) |field| {
        const list = try listOf(a, values.dict, label, field.name, why);
        if (field.type == []const u8) {
            if (list.len != 1) return fatal(a, why, &.{ "the `values` of ", label, " hold ", field.name, " not as one string" });
            @field(d, field.name) = list[0];
        } else {
            @field(d, field.name) = list;
        }
    }
    if (d.package_lists.len != d.package_list_owners.len)
        return fatal(a, why, &.{ "the `values` of ", label, " hold package_lists and package_list_owners of different lengths" });
    return d;
}

fn listOf(a: Allocator, dict: []const query.graph.Entry, label: []const u8, name: []const u8, why: *Why) Error![]const []const u8 {
    for (dict) |e| {
        // The keys of a dict read from JSON are strings (json_graph.zig).
        if (!std.mem.eql(u8, e.key.string, name)) continue;
        if (e.value != .list) return fatal(a, why, &.{ "the `values` of ", label, " hold ", name, " not as a list" });
        const out = try a.alloc([]const u8, e.value.list.len);
        for (e.value.list, out) |v, *s| {
            if (v != .string) return fatal(a, why, &.{ "the `values` of ", label, " hold ", name, " with an entry that is not a string" });
            s.* = v.string;
        }
        return out;
    }
    return fatal(a, why, &.{ "the `values` of ", label, " have no key ", name });
}

/// `cell//package` of a label `cell//package:name`.
fn packageOf(label: []const u8) []const u8 {
    return label[0..std.mem.lastIndexOfScalar(u8, label, ':').?];
}

fn nameOf(label: []const u8) []const u8 {
    return label[std.mem.lastIndexOfScalar(u8, label, ':').? + 1 ..];
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn contains(set: []const []const u8, s: []const u8) bool {
    for (set) |x| {
        if (std.mem.eql(u8, x, s)) return true;
    }
    return false;
}

/// `items` sorted, each once.
fn sortedSet(a: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.dupe([]const u8, items);
    std.mem.sort([]const u8, out, {}, lessStr);
    var n: usize = 0;
    for (out) |s| {
        if (n > 0 and std.mem.eql(u8, out[n - 1], s)) continue;
        out[n] = s;
        n += 1;
    }
    return out[0..n];
}

/// Fails when a term of the package tree has no target in `g`: the graph was dumped from less than the check reads, and a cell it lacks
/// would pass for one with nothing in it.
pub fn checkHolds(a: Allocator, g: *const Loaded, d: Data, why: *Why) Error!void {
    var terms = std.mem.splitSequence(u8, d.package_tree, " + ");
    while (terms.next()) |term| {
        if ((try labelsOf(a, g, term, why)).len == 0)
            return fatal(a, why, &.{ "the graph holds no target of `", term, "`: dump the query output of deps(", d.package_tree, ")" });
    }
}

/// The problems of ci/completeness.bxl's `_coverage_problems`, in its order and words.
pub fn problems(a: Allocator, g: *const Loaded, d: Data, why: *Why) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;

    // Every package of the tree is read by both lists, or is in NO_SHELL_EXCLUDED.
    var all_packages: std.ArrayList([]const u8) = .empty;
    for (try labelsOf(a, g, d.package_tree, why)) |l| try all_packages.append(a, packageOf(l));
    const packages = try sortedSet(a, all_packages.items);
    var both: std.ArrayList([]const u8) = .empty;
    for (d.package_lists, d.package_list_owners) |name, owner| {
        var listed: std.ArrayList([]const u8) = .empty;
        for (try labelsOf(a, g, try std.mem.concat(a, u8, &.{ "deps(", name, ", 1)" }), why)) |l| {
            if (!std.mem.eql(u8, nameOf(l), "scrub_files")) continue;
            try listed.append(a, packageOf(l));
            try both.append(a, packageOf(l));
        }
        for (packages) |p| {
            if (contains(listed.items, p) or contains(d.no_shell_excluded, p)) continue;
            try lines.push(a, &out, try std.fmt.allocPrint(a, "the package {s} is not in the packages of {s} ({s}): add `scrub_files()` to its BUCK file and its label to the list, or list it in NO_SHELL_EXCLUDED in ci/no_shell.bzl with a reason", .{ p, name, owner }));
        }
    }
    for (d.no_shell_excluded) |p| {
        if (!contains(packages, p)) try lines.push(a, &out, try std.fmt.allocPrint(a, "NO_SHELL_EXCLUDED lists {s}, which is no package (remove it)", .{p}));
        if (contains(both.items, p)) try lines.push(a, &out, try std.fmt.allocPrint(a, "NO_SHELL_EXCLUDED lists {s}, which a list reads (remove the entry)", .{p}));
    }

    // Each exclusion matches a target.
    for (d.excluded) |pattern| {
        if ((try labelsOf(a, g, pattern, why)).len == 0)
            try lines.push(a, &out, try std.fmt.allocPrint(a, "the exclusion {s} matches no target (remove it)", .{pattern}));
    }
    const excluded = try std.mem.concat(a, u8, &.{ "(", try std.mem.join(a, " + ", d.excluded), ")" });

    // No excluded target is built by the aggregate.
    for (try labelsOf(a, g, try std.mem.concat(a, u8, &.{ "deps(", d.aggregate, ") ^ ", excluded }), why)) |l|
        try lines.push(a, &out, try std.fmt.allocPrint(a, "{s} is excluded in ci/all.bzl and is built by {s}", .{ l, d.aggregate }));

    // Every target of the tree is covered.
    const uncovered = try std.fmt.allocPrint(a, "{s} - deps({s} + {s}) - kind('^({s})$', {s}) - {s}", .{ d.tree, d.aggregate, d.mirror_only, d.not_built_kinds, d.tree, excluded });
    for (try sortedSet(a, try labelsOf(a, g, uncovered, why))) |l|
        try lines.push(a, &out, try std.fmt.allocPrint(a, "{s} is built by neither {s} nor {s} and is not excluded", .{ l, d.aggregate, d.mirror_only }));
    return out.items;
}
