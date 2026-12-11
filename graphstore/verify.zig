//! The verifier of the build graph tables (docs/build-graph-tables.md, "Verifying"): reads of the tables against Buck2's own answers.
//!
//! For each target of a sample, `deps` read from `edges` must equal Buck2's `deps(X, 1)` without X, and `rdeps` read from `edges_rev` must equal
//! `rdeps(//..., X, 1)` without X and without the targets of other cells, which the tables do not hold; for each path of a sample, the owners
//! read from `files` must equal `owner(path)`. Buck2's answers are the output of one multi-query each (`buck2 uquery 'deps(%s, 1)' --json X1
//! X2 ...`): a JSON object from each argument to the labels of its answer. Every difference is written out, naming what is missing and what
//! is extra.
const std = @import("std");
const Allocator = std.mem.Allocator;
const keys = @import("keys.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const Bulk = @import("bulk.zig").Bulk;

/// `BadAnswers`: the multi-query output is not an object whose values are lists of strings. `QueryFailed`: Buck2 answered one argument with
/// an error (`{"$error": ...}`).
pub const Error = error{ BadAnswers, QueryFailed };

/// Buck2's answers to one multi-query: argument -> labels, in the arena.
pub const Answers = struct {
    arena: Bulk,
    map: std.StringArrayHashMapUnmanaged([]const []const u8),

    pub fn deinit(x: *Answers) void {
        x.arena.deinit();
    }

    pub fn get(x: *const Answers, arg: []const u8) ?[]const []const u8 {
        return x.map.get(arg);
    }
};

pub fn parseAnswers(gpa: Allocator, json: []const u8) anyerror!Answers {
    var arena = Bulk.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch |e|
        return if (e == error.OutOfMemory) error.OutOfMemory else error.BadAnswers;
    if (root != .object) return error.BadAnswers;
    var map: std.StringArrayHashMapUnmanaged([]const []const u8) = .empty;
    for (root.object.keys(), root.object.values()) |arg, v| {
        if (v == .object and v.object.contains("$error")) return error.QueryFailed;
        if (v != .array) return error.BadAnswers;
        const labels = try a.alloc([]const u8, v.array.items.len);
        for (v.array.items, labels) |x, *l| {
            if (x != .string) return error.BadAnswers;
            l.* = x.string;
        }
        try map.put(a, arg, labels);
    }
    return .{ .arena = arena, .map = map };
}

/// What a verification compared and how much of it agreed.
pub const Report = struct {
    targets: usize = 0,
    deps_equal: usize = 0,
    rdeps_equal: usize = 0,
    paths: usize = 0,
    owners_equal: usize = 0,

    pub fn mismatches(r: Report) usize {
        return 2 * r.targets - r.deps_equal - r.rdeps_equal + r.paths - r.owners_equal;
    }
};

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Sorted, each once, without `self`; allocated with `a`.
fn normal(a: Allocator, items: []const []const u8, self: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (items) |s| {
        if (!std.mem.eql(u8, s, self)) try out.append(a, s);
    }
    std.mem.sort([]const u8, out.items, {}, lessStr);
    var n: usize = 0;
    for (out.items) |s| {
        if (n > 0 and std.mem.eql(u8, out.items[n - 1], s)) continue;
        out.items[n] = s;
        n += 1;
    }
    return out.items[0..n];
}

/// Whether `want` and `got` (both normal) are equal; when not, one line to `log` naming what `got` lacks and what it has too many of.
fn compare(want: []const []const u8, got: []const []const u8, what: []const u8, of: []const u8, log: *std.Io.Writer) std.Io.Writer.Error!bool {
    if (equalLists(want, got)) return true;
    try log.print("{s} {s}: missing", .{ what, of });
    try list(log, want, got);
    try log.writeAll("; extra");
    try list(log, got, want);
    try log.writeAll("\n");
    return false;
}

fn equalLists(xs: []const []const u8, ys: []const []const u8) bool {
    if (xs.len != ys.len) return false;
    for (xs, ys) |x, y| {
        if (!std.mem.eql(u8, x, y)) return false;
    }
    return true;
}

/// The items of `xs` that `ys` lacks (both sorted), each after a space; ` (none)` when there is none.
fn list(log: *std.Io.Writer, xs: []const []const u8, ys: []const []const u8) std.Io.Writer.Error!void {
    var j: usize = 0;
    var any = false;
    for (xs) |x| {
        while (j < ys.len and std.mem.lessThan(u8, ys[j], x)) j += 1;
        if (j < ys.len and std.mem.eql(u8, ys[j], x)) continue;
        try log.print(" {s}", .{x});
        any = true;
    }
    if (!any) try log.writeAll(" (none)");
}

/// The labels of the other ends of the edges of `label` in table `name` (`edges` or `edges_rev`), allocated with `a`.
fn edgeLabels(a: Allocator, r: *R.GraphReader, name: []const u8, hash: gt.HashFn, label: []const u8) anyerror![]const []const u8 {
    const prefix = gt.edgePrefix(gt.edge_dep, hash(label));
    var end_buf: [gt.edge_prefix_len]u8 = undefined;
    var s = try r.scan(name, &prefix, gt.prefixEnd(&end_buf, &prefix));
    defer s.deinit();
    var out: std.ArrayList([]const u8) = .empty;
    while (try s.next()) |e| try out.append(a, try a.dupe(u8, try gt.decodeEdge(e.value)));
    return out.items;
}

/// The owners of `path` read from `files`, allocated with `a`; none when there is no row, or the row is of another path.
fn owners(a: Allocator, r: *R.GraphReader, hash: gt.HashFn, path: []const u8) anyerror![]const []const u8 {
    const v = (try r.get("files", &hash(path))) orelse return &.{};
    const f = try gt.decodeFile(a, v);
    if (!std.mem.eql(u8, f.path, path)) return &.{};
    const out = try a.alloc([]const u8, f.owners.len);
    for (f.owners, out) |o, *x| x.* = try a.dupe(u8, o);
    return out;
}

/// The answer of `x` to `arg`, normal; a missing answer is an empty one (and so a difference wherever the tables have a row).
fn answer(a: Allocator, x: *const Answers, arg: []const u8, self: []const u8) Allocator.Error![]const []const u8 {
    return normal(a, x.get(arg) orelse &.{}, self);
}

/// The labels of `items` in the cell of `label`, in their order, allocated with `a`. Buck2's `rdeps(//..., X, 1)` reaches targets of other
/// cells through the universe's dependencies; the tables hold the targets of one cell, the cell of X.
fn sameCell(a: Allocator, items: []const []const u8, label: []const u8) Allocator.Error![]const []const u8 {
    var parts = std.mem.splitSequence(u8, label, "//");
    const cell = parts.first();
    var out: std.ArrayList([]const u8) = .empty;
    for (items) |s| {
        if (std.mem.startsWith(u8, s, cell) and std.mem.startsWith(u8, s[cell.len..], "//")) try out.append(a, s);
    }
    return out.items;
}

pub const Inputs = struct {
    labels: []const []const u8,
    paths: []const []const u8,
    deps: *const Answers,
    rdeps: *const Answers,
    owner: *const Answers,
    hash: gt.HashFn = keys.h64,
};

/// Compares the reads of `r` with Buck2's answers for every label and path of `in`; every difference is a line on `log`.
pub fn verify(gpa: Allocator, r: *R.GraphReader, in: Inputs, log: *std.Io.Writer) anyerror!Report {
    var rep = Report{};
    for (in.labels) |l| {
        var arena = Bulk.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        rep.targets += 1;
        if (try compare(try answer(a, in.deps, l, l), try normal(a, try edgeLabels(a, r, "edges", in.hash, l), l), "deps", l, log)) rep.deps_equal += 1;
        if (try compare(try sameCell(a, try answer(a, in.rdeps, l, l), l), try normal(a, try edgeLabels(a, r, "edges_rev", in.hash, l), l), "rdeps", l, log)) rep.rdeps_equal += 1;
    }
    for (in.paths) |p| {
        var arena = Bulk.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        rep.paths += 1;
        if (try compare(try answer(a, in.owner, p, ""), try normal(a, try owners(a, r, in.hash, p), ""), "owner", p, log)) rep.owners_equal += 1;
    }
    return rep;
}

/// The first `n` labels of the `targets` rows and the first `n` paths of the `files` rows of `g` (in key order, so in h64 order: a fixed
/// sample spread over the graph), allocated with `a`.
pub fn sample(a: Allocator, g: anytype, n: usize) anyerror!struct { labels: []const []const u8, paths: []const []const u8 } {
    const ts = g.of(.targets);
    const fs = g.of(.files);
    const labels = try a.alloc([]const u8, @min(n, ts.len));
    for (labels, ts[0..labels.len]) |*l, row| {
        const t = try gt.decodeTarget(a, row.value);
        l.* = t.label;
    }
    const paths = try a.alloc([]const u8, @min(n, fs.len));
    for (paths, fs[0..paths.len]) |*p, row| {
        const f = try gt.decodeFile(a, row.value);
        p.* = f.path;
    }
    return .{ .labels = labels, .paths = paths };
}
