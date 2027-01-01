//! Buck2's actions of a target against the engine's, both in the canonical form (canonical.zig): the differences, each its own, and how
//! many of Buck2's actions the engine gives equal.
//!
//! The actions of the two sides are matched by their first output (`Action.key`). Then, for each pair, each field is compared:
//!
//! | field | a difference when |
//! |---|---|
//! | `analysis` | one side analysed the target and the other failed; the texts are the error's first line, or `analysed` |
//! | `action` | an action only one side has; the text of the side that has it is its category, the other's `none` |
//! | `category`, `identifier`, `argv`, `contents` | the two values differ (a missing one is `none`); `argv` word for word and in its order |
//! | `inputs`, `outputs` | the two sets differ; each side's text is what it has and the other has not, a JSON array |
//!
//! A target that both sides fail to analyse has no action and no difference: the two errors are each side's own words. An action is equal
//! when the engine has one with the same first output and no field of the pair differs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const canonical = @import("canonical.zig");

/// What differs. `kind` is not a difference of two targets: it is a rule kind of the repository that the sample of targets has no target
/// of (command.zig's `--sample` and `--kinds`), named in the place of the target.
pub const Field = enum { analysis, action, category, identifier, argv, contents, inputs, outputs, kind };

/// One difference: the target, the action (its first output; empty for the analysis), the field, and each side's text (the file comment).
pub const Difference = struct {
    target: []const u8,
    action: []const u8 = "",
    field: Field,
    buck2: []const u8,
    engine: []const u8,
};

/// What one comparison counted: Buck2's actions, and those of them the engine gives equal.
pub const Counts = struct { actions: usize = 0, equal: usize = 0 };

/// Adds the differences of Buck2's target `want` and the engine's `got` (the same label) to `out`, and answers the counts.
pub fn compare(a: Allocator, want: canonical.Target, got: canonical.Target, out: *std.ArrayList(Difference)) Allocator.Error!Counts {
    if (want.failed != null or got.failed != null) {
        if (want.failed != null and got.failed != null) return .{};
        try out.append(a, .{ .target = want.label, .field = .analysis, .buck2 = want.failed orelse "analysed", .engine = got.failed orelse "analysed" });
        return .{ .actions = want.actions.len };
    }
    var counts: Counts = .{ .actions = want.actions.len };
    var i: usize = 0;
    var j: usize = 0;
    const w = want.actions;
    const g = got.actions;
    while (i < w.len or j < g.len) {
        const order: std.math.Order = if (i >= w.len) .gt else if (j >= g.len) .lt else std.mem.order(u8, w[i].key(), g[j].key());
        switch (order) {
            .lt => {
                try out.append(a, .{ .target = want.label, .action = w[i].key(), .field = .action, .buck2 = w[i].category, .engine = "none" });
                i += 1;
            },
            .gt => {
                try out.append(a, .{ .target = want.label, .action = g[j].key(), .field = .action, .buck2 = "none", .engine = g[j].category });
                j += 1;
            },
            .eq => {
                const before = out.items.len;
                try pair(a, want.label, w[i], g[j], out);
                if (out.items.len == before) counts.equal += 1;
                i += 1;
                j += 1;
            },
        }
    }
    return counts;
}

/// The differences of one pair of matched actions, added to `out`.
fn pair(a: Allocator, target: []const u8, x: canonical.Action, y: canonical.Action, out: *std.ArrayList(Difference)) Allocator.Error!void {
    const values = [_]struct { Field, ?[]const u8, ?[]const u8 }{
        .{ .category, x.category, y.category },
        .{ .identifier, x.identifier, y.identifier },
        .{ .argv, x.argv, y.argv },
        .{ .contents, x.contents, y.contents },
    };
    for (values) |v| {
        if (same(v[1], v[2])) continue;
        try out.append(a, .{ .target = target, .action = x.key(), .field = v[0], .buck2 = v[1] orelse "none", .engine = v[2] orelse "none" });
    }
    for ([_]struct { Field, []const []const u8, []const []const u8 }{ .{ .inputs, x.inputs, y.inputs }, .{ .outputs, x.outputs, y.outputs } }) |s| {
        const only_buck2 = try minus(a, s[1], s[2]);
        const only_engine = try minus(a, s[2], s[1]);
        if (only_buck2.len == 0 and only_engine.len == 0) continue;
        try out.append(a, .{ .target = target, .action = x.key(), .field = s[0], .buck2 = try list(a, only_buck2), .engine = try list(a, only_engine) });
    }
}

/// Whether two values are the same: both none, or the same text.
fn same(x: ?[]const u8, y: ?[]const u8) bool {
    const p = x orelse return y == null;
    const q = y orelse return false;
    return std.mem.eql(u8, p, q);
}

/// The members of the sorted set `xs` that the sorted set `ys` lacks, in order.
fn minus(a: Allocator, xs: []const []const u8, ys: []const []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var j: usize = 0;
    for (xs) |x| {
        while (j < ys.len and std.mem.order(u8, ys[j], x) == .lt) j += 1;
        if (j < ys.len and std.mem.eql(u8, ys[j], x)) continue;
        try out.append(a, x);
    }
    return out.items;
}

/// `xs` as a JSON array of strings, `["a","b"]`; `[]` when there is none.
fn list(a: Allocator, xs: []const []const u8) Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, xs, .{});
}
