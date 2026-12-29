//! Which tests a request runs (`select`): the targets it names, each already built, read through a `Graph` the caller hands in; each
//! test once, in the order it was first reached.
//!
//! | target named | what it gives |
//! |---|---|
//! | a test: it gives `ExternalRunnerTestInfo` | itself |
//! | a `test_suite` (a target of a rule named `test_suite` that gives no `ExternalRunnerTestInfo`) | each of its dependencies, in order: a test, or a `test_suite` expanded in turn |
//! | any other target | nothing; with `Filter.include_tests`, each target of its `tests` attribute, a test or a `test_suite` |
//!
//! A target reached through a `test_suite` or a `tests` attribute that is neither a test nor a `test_suite`, and a target the graph has no
//! result for, are refused by name. A test reached twice (named, and a member of a suite) is selected once.
//!
//! Then the labels (`Filter`): a test with a label of `exclude` is left out; when `labels` is not empty, a test with none of them is left
//! out too. The filter applies to every test, named or reached.

const std = @import("std");
const Allocator = std.mem.Allocator;
const analysis = @import("analysis");
const ac = @import("store").ac_record;
const spec = @import("spec.zig");

pub const Digest = ac.Digest;

/// The name of the rule whose targets group tests.
pub const suite_rule = "test_suite";

/// A built target, as the caller knows it.
pub const Node = struct {
    /// Its configured label.
    label: []const u8,
    /// The name of its rule (the global that names it in its file).
    rule: []const u8,
    /// Its final target key.
    key: Digest,
    providers: *const analysis.Collection,
    /// The configured labels of its dependencies: the members of a `test_suite`.
    deps: []const []const u8 = &.{},
    /// The configured labels of the targets of its `tests` attribute.
    tests: []const []const u8 = &.{},
    /// The outputs of its result record, and of the records of its dependencies: what its test's command may read.
    outputs: []const []const ac.Output = &.{},

    /// Its `ExternalRunnerTestInfo`, or null when it is not a test.
    pub fn testInfo(n: Node) ?*const analysis.Instance {
        return spec.testInfo(n.providers);
    }
};

/// The built targets of a request, by their configured label. `get` gives null for a target that was not built.
pub const Graph = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, label: []const u8) ?Node,
};

/// Which tests run, by their labels (`--labels`, `--exclude`), and whether a target's `tests` are followed (`--include-tests`).
pub const Filter = struct {
    labels: []const []const u8 = &.{},
    exclude: []const []const u8 = &.{},
    include_tests: bool = false,

    /// Whether a test with the labels `ls` runs.
    pub fn keeps(f: Filter, ls: []const []const u8) bool {
        for (ls) |l| if (has(f.exclude, l)) return false;
        if (f.labels.len == 0) return true;
        for (ls) |l| if (has(f.labels, l)) return true;
        return false;
    }
};

fn has(xs: []const []const u8, x: []const u8) bool {
    for (xs) |y| if (std.mem.eql(u8, x, y)) return true;
    return false;
}

/// Why the selection was refused: the message names the target.
pub const Refusal = struct { message: []const u8 = "" };

/// The tests `requested` give (the file comment), each once, made in `a`.
pub fn select(a: Allocator, g: Graph, requested: []const []const u8, f: Filter, refusal: *Refusal) (Allocator.Error || error{Refused})![]const Node {
    var s: Selection = .{ .a = a, .g = g, .f = f, .refusal = refusal };
    for (requested) |l| {
        const n = try s.get(l, "", "");
        if (n.testInfo() != null) {
            try s.add(n);
        } else if (std.mem.eql(u8, n.rule, suite_rule)) {
            try s.expand(n);
        } else if (f.include_tests) {
            for (n.tests) |x| try s.reach(try s.get(x, "named in the `tests` of ", l), "named in the `tests` of ", l);
        }
    }
    return s.out.items;
}

const Selection = struct {
    a: Allocator,
    g: Graph,
    f: Filter,
    refusal: *Refusal,
    out: std.ArrayList(Node) = .empty,

    /// The node of `label`, or a refusal naming it and, when it was reached, from where.
    fn get(s: *Selection, label: []const u8, how: []const u8, from: []const u8) (Allocator.Error || error{Refused})!Node {
        if (s.g.get(s.g.ctx, label)) |n| return n;
        const where = if (from.len == 0) "" else try std.fmt.allocPrint(s.a, ", {s}`{s}`,", .{ how, from });
        return s.refuse("`{s}`{s} has no result: the runner tests only targets that were built", .{ label, where });
    }

    /// A test or a `test_suite` reached from `from`: the test, or the suite's members; anything else is refused.
    fn reach(s: *Selection, n: Node, how: []const u8, from: []const u8) (Allocator.Error || error{Refused})!void {
        if (n.testInfo() != null) return s.add(n);
        if (std.mem.eql(u8, n.rule, suite_rule)) return s.expand(n);
        return s.refuse("`{s}`, {s}`{s}`, is not a test: it gives no {s}", .{ n.label, how, from, spec.provider_name });
    }

    fn expand(s: *Selection, suite: Node) (Allocator.Error || error{Refused})!void {
        for (suite.deps) |d| try s.reach(try s.get(d, "a member of the test_suite ", suite.label), "a member of the test_suite ", suite.label);
    }

    /// Selects the test `n`, unless it is selected already or its labels leave it out.
    fn add(s: *Selection, n: Node) Allocator.Error!void {
        for (s.out.items) |x| if (std.mem.eql(u8, x.label, n.label)) return;
        if (!s.f.keeps(try spec.labelsOf(s.a, n.testInfo().?))) return;
        try s.out.append(s.a, n);
    }

    fn refuse(s: *Selection, comptime fmt: []const u8, args: anytype) (Allocator.Error || error{Refused}) {
        s.refusal.message = try std.fmt.allocPrint(s.a, fmt, args);
        return error.Refused;
    }
};
