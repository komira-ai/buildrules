//! `TreeGraph`, a `GraphView` over the unconfigured targets of a tree, as `buck2 uquery` reads its graph (app/buck2_query_impls/src/uquery
//! at the commit engine/query/query.zig names): a package is evaluated (engine/config's `Graph.package`, which caches it) the first time
//! the query reads one of its targets, and its targets are converted once (unconfigured.zig). Nothing is configured.
//!
//! - `node`, `deps`: the target's package evaluated, the node of its name; a name the package lacks is ``Unknown target `<name>` from
//!   package `<cell//path>`.`` (class `missing`).
//! - `rdeps`: the targets of the packages evaluated so far whose dependencies name the target, in the order the packages were evaluated.
//!   The query's `rdeps` evaluates its universe's closure first, so every target that can be a parent there has been read.
//! - `owner`: the package of the file is the nearest directory above it in its cell that holds a build file and is not ignored; its
//!   targets whose inputs hold the file, in the order its build file declares them. No package, no owner.
//! - `byPattern`: a target, a package's targets, or for a recursive pattern the targets of each package at or below its directory in its
//!   cell (not ignored, a nested cell's directories left out), the packages sorted by path; a directory that is not there, or not a
//!   directory, is refused with Buck2's text.
//!
//! A package that fails to evaluate fails the read (class `graph`) with engine/config's message, `Error evaluating build file: ...`, and
//! is recorded (`failed`): a stored graph has nothing for it (uquery.zig). `packages` lists what was evaluated, in order, as engine/query's
//! `memory.Package`s: what uquery.zig writes as the build graph tables.

const std = @import("std");
const labels = @import("labels");
const tree = @import("tree");
const config = @import("config");
const query = @import("query");
const command = @import("command.zig");
const unconfigured = @import("unconfigured.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const CellPath = labels.CellPath;
const Failure = graph.Failure;
const Error = graph.Error;

pub const TreeGraph = struct {
    /// What the converted nodes live in: an arena that outlives the view.
    a: Allocator,
    g: *config.Graph,
    tree: tree.Tree,
    /// The packages evaluated so far, in order, each with its converted targets in the order its build file declares them.
    packages: std.ArrayList(query.memory.Package) = .empty,
    /// The directories of the repository that hold a build file, walked once when a pattern or a file first needs them.
    dirs: ?[]const []const u8 = null,
    /// Whether a package failed to evaluate.
    failed: bool = false,

    pub fn init(a: Allocator, g: *config.Graph, t: tree.Tree) TreeGraph {
        return .{ .a = a, .g = g, .tree = t };
    }

    pub fn view(self: *TreeGraph) graph.GraphView {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: graph.GraphView.VTable = .{ .node = node, .deps = deps, .rdeps = rdeps, .owner = owner, .by_pattern = byPattern };

    fn cast(ptr: *anyopaque) *TreeGraph {
        return @ptrCast(@alignCast(ptr));
    }

    /// The targets of the package `dir`, evaluated and converted the first time.
    fn package(self: *TreeGraph, dir: CellPath, failure: *Failure) Error![]const graph.Node {
        for (self.packages.items) |p| {
            if (p.dir.eql(dir)) return p.nodes;
        }
        const p = self.g.package(dir) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                self.failed = true;
                return graph.fail(self.a, failure, .graph, &.{self.g.message});
            },
        };
        const converted = try self.a.alloc(graph.Node, p.nodes.len);
        for (p.nodes, converted) |*n, *c| c.* = try unconfigured.convert(self.a, p, n);
        try self.packages.append(self.a, .{ .dir = dir, .nodes = converted });
        return converted;
    }

    fn find(self: *TreeGraph, label: labels.Label, failure: *Failure) Error!*const graph.Node {
        for (try self.package(label.packagePath(), failure)) |*n| {
            if (std.mem.eql(u8, n.label.name, label.name)) return n;
        }
        return graph.fail(self.a, failure, .missing, &.{ "Unknown target `", label.name, "` from package `", try label.packagePath().text(self.a), "`." });
    }

    fn node(ptr: *anyopaque, _: Allocator, id: Id, failure: *Failure) Error!*const graph.Node {
        return cast(ptr).find(id.label, failure);
    }

    fn deps(ptr: *anyopaque, _: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return (try cast(ptr).find(id.label, failure)).deps;
    }

    fn rdeps(ptr: *anyopaque, a: Allocator, id: Id, _: *Failure) Error![]const Id {
        var out: std.ArrayList(Id) = .empty;
        for (cast(ptr).packages.items) |p| {
            for (p.nodes) |n| {
                for (n.deps) |d| {
                    if (!d.eql(id)) continue;
                    try out.append(a, n.id());
                    break;
                }
            }
        }
        return out.items;
    }

    /// The directories that hold a build file, walked once.
    fn buildDirs(self: *TreeGraph, failure: *Failure) Error![]const []const u8 {
        if (self.dirs) |d| return d;
        var walked: std.ArrayList([]const u8) = .empty;
        var wf: tree.Failure = .{};
        command.walk(self.a, self.tree, self.g.o.resolver, @tagName(self.g.o.rules.build_file_name), "", &walked, &wf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return graph.fail(self.a, failure, .graph, &.{ "cannot list `", wf.input, "`: ", wf.message }),
        };
        self.dirs = walked.items;
        return walked.items;
    }

    fn owner(ptr: *anyopaque, a: Allocator, path: CellPath, failure: *Failure) Error![]const Id {
        const self = cast(ptr);
        var lf: labels.Failure = .{};
        // The evaluator resolved the file with the same resolver, so its cell is one of the resolver's.
        const project = self.g.o.resolver.projectPath(a, path, &lf) catch return error.OutOfMemory;
        var out: std.ArrayList(Id) = .empty;
        const dir = self.g.o.resolver.packageOf(project, try self.buildDirs(failure)) orelse return out.items;
        for (try self.package(dir, failure)) |n| {
            for (n.inputs) |i| {
                if (!i.eql(path)) continue;
                try out.append(a, n.id());
                break;
            }
        }
        return out.items;
    }

    fn byPattern(ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, failure: *Failure) Error![]const Id {
        const self = cast(ptr);
        var out: std.ArrayList(Id) = .empty;
        switch (pattern) {
            .target => |t| try out.append(a, (try self.find(t, failure)).id()),
            .package => |dir| for (try self.package(dir, failure)) |n| try out.append(a, n.id()),
            .recursive => |dir| {
                if (command.notADirectory(a, self.tree, self.g, dir) catch return error.OutOfMemory) |why| return graph.fail(a, failure, .graph, &.{why});
                const under = try self.g.o.resolver.packagesUnder(a, dir, try self.buildDirs(failure));
                const sorted = try a.dupe(CellPath, under);
                std.mem.sort(CellPath, sorted, {}, pathLess);
                for (sorted) |cp| {
                    for (try self.package(cp, failure)) |n| try out.append(a, n.id());
                }
            },
        }
        return out.items;
    }
};

fn pathLess(_: void, x: CellPath, y: CellPath) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}
