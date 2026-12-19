//! The queries of one target's analysis (`attrs.query()` and the `$(query_*)` macros), evaluated over the configured graph its literals
//! reach: `queries()` is the `analysis.context.Queries` an analysis is given.
//!
//! The graph is the configured nodes reachable from the analysed node's dependencies (`configured.Node.deps`, transitively), the node
//! itself left out: Buck2 evaluates an analysis query over the graph of the nodes its literals resolve to, which follows the configured
//! dependencies alone (app/buck2_query_impls/src/analysis/environment.rs and configured_graph.rs, at the commit engine/query/query.zig
//! names). The query is evaluated in the environment `analysis` (engine/query's `Options.environment`), in the package of the node.
//!
//! A literal is looked up among the node's configured dependencies, through the literals of the query value: the label a literal reads
//! as is a dependency the node was configured with, else ``Literal `x` not found in `deps` ``, Buck2's message when a literal is no
//! dependency. The result is the configured label of each target of the result, in the order of the result.
//!
//! The limit (the engine's, not Buck2's): a target's analysis reads the records of its dependencies, not a graph. A query that needs a
//! node outside the closure (`testsof()`, whose tests are not dependencies) is refused, naming the query, the target and the node: the
//! refusal is that message alone, not the chain of the evaluator.

const std = @import("std");
const labels = @import("labels");
const attrs = @import("attrs");
const config = @import("config");
const analysis = @import("analysis");
const query = @import("query");
const nodes = @import("nodes.zig");
const index = @import("index.zig");
const configured = config.configured;
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const Failure = graph.Failure;
const Error = graph.Error;

/// What an analysis evaluates its queries through.
pub fn queries() analysis.context.Queries {
    return .{ .ctx = @constCast(&marker), .resolve = resolve };
}

/// `Queries` holds a context, which this evaluation does not need.
const marker: u8 = 0;

/// The configured label of each target of the result of `q`, the query of `root`.
fn resolve(_: *anyopaque, a: Allocator, root: *const configured.Node, q: *const attrs.node_value.Query, refusal: *[]const u8) error{ OutOfMemory, Refused }![]const labels.ConfiguredLabel {
    var c = try Closure.init(a, root, q);
    const host = root.node.rule.host;
    const options: query.Options = .{
        .view = c.view(),
        .resolver = host.resolver,
        .environment = .analysis,
        .context = .{ .cell = root.label.label.cell, .package = root.label.label.package },
    };
    var failure: Failure = .{};
    const result = query.evaluate(a, q.text, options, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => {
            refusal.* = c.limit orelse try std.mem.join(a, "\n", failure.chain);
            return error.Refused;
        },
    };
    const found = switch (result) {
        .targets => |ts| ts,
        .files => {
            refusal.* = "expected value of type `targets`, got `FileSet`";
            return error.Refused;
        },
    };
    const out = try a.alloc(labels.ConfiguredLabel, found.len);
    for (found, out) |n, *o| o.* = .{ .label = n.label, .cfg = n.cfg.?, .exec = n.exec };
    return out;
}

/// The configured graph a query of `root` reads: the nodes reachable from the dependencies of `root`, as a `GraphView`.
pub const Closure = struct {
    ix: index.Index,
    root: *const configured.Node,
    query: *const attrs.node_value.Query,
    /// The message of the limit, once a query reached it.
    limit: ?[]const u8 = null,

    /// The closure of `root`'s dependencies, its index and the answers made in `a`.
    pub fn init(a: Allocator, root: *const configured.Node, q: *const attrs.node_value.Query) Allocator.Error!Closure {
        var c: Closure = .{ .ix = index.Index.init(a), .root = root, .query = q };
        for (root.deps) |d| try c.ix.add(d);
        return c;
    }

    pub fn view(c: *Closure) graph.GraphView {
        return .{ .ptr = c, .vtable = &vtable };
    }

    const vtable: graph.GraphView.VTable = .{ .node = node, .deps = deps, .rdeps = rdeps, .owner = owner, .by_pattern = byPattern };

    fn cast(ptr: *anyopaque) *Closure {
        return @ptrCast(@alignCast(ptr));
    }

    fn node(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error!*const graph.Node {
        const c = cast(ptr);
        return c.ix.node(try c.entry(a, id, failure));
    }

    fn deps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return (try node(ptr, a, id, failure)).deps;
    }

    fn rdeps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        const c = cast(ptr);
        _ = try c.entry(a, id, failure);
        return c.ix.rdeps(a, id);
    }

    fn owner(ptr: *anyopaque, a: Allocator, path: labels.CellPath, _: *Failure) Error![]const Id {
        return cast(ptr).ix.owner(a, path);
    }

    /// A literal: the dependency of the root its label names, found through the literals of the query. Any other pattern is no literal
    /// of the query.
    fn byPattern(ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Id {
        const c = cast(ptr);
        const lit = c.literal(pattern) orelse return notFound(a, failure, try pattern.text(a));
        for (c.root.deps) |d| {
            const id = nodes.idOf(d);
            if (!pattern.matches(id.label) or !id.eql(.{ .label = id.label, .cfg = c.root.label.cfg })) continue;
            const out = try a.alloc(Id, 1);
            out[0] = id;
            return out;
        }
        return notFound(a, failure, c.query.text[lit.start..lit.end]);
    }

    /// The literal of the query that reads as the label of `pattern`, a target.
    fn literal(c: *const Closure, pattern: labels.Pattern) ?attrs.node_value.QueryLiteral {
        if (pattern != .target) return null;
        for (c.query.literals) |l| {
            if (pattern.matches(l.target.label)) return l;
        }
        return null;
    }

    fn entry(c: *Closure, a: Allocator, id: Id, failure: *Failure) Error!*index.Entry {
        if (try c.ix.find(a, id)) |e| return e;
        const target = try c.root.label.text(a);
        const needs = try id.text(a);
        const message = try std.mem.concat(a, u8, &.{ "Query `", c.query.text, "` of `", target, "` needs `", needs, "`, which is not in the configured graph its literals reach: a target's analysis reads only its dependencies. `cquery` evaluates the query over the whole configured graph." });
        c.limit = message;
        return graph.fail(a, failure, .graph, &.{message});
    }
};

fn notFound(a: Allocator, failure: *Failure, text: []const u8) Error {
    return graph.fail(a, failure, .missing, &.{ "Literal `", text, "` not found in `deps`" });
}
