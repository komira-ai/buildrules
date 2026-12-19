//! `Memory`, a `GraphView` over packages held in memory: what the tests of this module evaluate queries on, and what a caller with a
//! small graph at hand may use. Each package lists its targets in the order its build file declares them. A configured graph lists a
//! target once for each configuration it has (nodes with the same label and different `cfg` or `exec`); a pattern names all of them.

const std = @import("std");
const labels = @import("labels");
const graph = @import("graph.zig");
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const CellPath = labels.CellPath;
const Node = graph.Node;
const Failure = graph.Failure;
const Error = graph.Error;

/// A package: its directory in its cell and its targets, in the order its build file declares them. Each node's label names this
/// cell and package.
pub const Package = struct {
    dir: CellPath,
    nodes: []const Node = &.{},
};

pub const Memory = struct {
    packages: []const Package,

    pub fn view(self: *const Memory) graph.GraphView {
        return .{ .ptr = @constCast(self), .vtable = &vtable };
    }

    const vtable: graph.GraphView.VTable = .{ .node = node, .deps = deps, .rdeps = rdeps, .owner = owner, .by_pattern = byPattern };

    fn cast(ptr: *anyopaque) *const Memory {
        return @ptrCast(@alignCast(ptr));
    }

    fn package(self: *const Memory, dir: CellPath) ?*const Package {
        for (self.packages) |*p| {
            if (p.dir.eql(dir)) return p;
        }
        return null;
    }

    fn find(self: *const Memory, a: Allocator, id: Id, failure: *Failure) Error!*const Node {
        const p = self.package(id.label.packagePath()) orelse return missingPackage(a, id.label.packagePath(), failure);
        for (p.nodes) |*n| {
            if (std.mem.eql(u8, n.label.name, id.label.name) and n.id().eql(id)) return n;
        }
        return unknownTarget(a, p, id.label.name, failure);
    }

    fn unknownTarget(a: Allocator, p: *const Package, name: []const u8, failure: *Failure) Error {
        const dir = try p.dir.text(a);
        return graph.fail(a, failure, .missing, &.{ "Unknown target `", name, "` from package `", dir, "`." });
    }

    fn node(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error!*const Node {
        return cast(ptr).find(a, id, failure);
    }

    fn deps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return (try cast(ptr).find(a, id, failure)).deps;
    }

    fn rdeps(ptr: *anyopaque, a: Allocator, id: Id, _: *Failure) Error![]const Id {
        const self = cast(ptr);
        var out: std.ArrayList(Id) = .empty;
        for (self.packages) |p| {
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

    /// The package of `path` is the deepest package of its cell above it; its targets whose inputs hold the path own it.
    fn owner(ptr: *anyopaque, a: Allocator, path: CellPath, _: *Failure) Error![]const Id {
        const self = cast(ptr);
        var best: ?*const Package = null;
        var depth: usize = 0;
        for (self.packages) |*p| {
            if (!path.startsWith(p.dir) or path.path.len == p.dir.path.len) continue;
            if (best != null and p.dir.path.len <= depth) continue;
            best = p;
            depth = p.dir.path.len;
        }
        var out: std.ArrayList(Id) = .empty;
        const p = best orelse return out.items;
        for (p.nodes) |n| {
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
            .target => |t| {
                const p = self.package(t.packagePath()) orelse return missingPackage(a, t.packagePath(), failure);
                for (p.nodes) |n| {
                    if (std.mem.eql(u8, n.label.name, t.name)) try out.append(a, n.id());
                }
                if (out.items.len == 0) return unknownTarget(a, p, t.name, failure);
            },
            .package => |dir| {
                const p = self.package(dir) orelse return missingPackage(a, dir, failure);
                for (p.nodes) |n| try out.append(a, n.id());
            },
            .recursive => |dir| {
                var under: std.ArrayList(*const Package) = .empty;
                for (self.packages) |*p| {
                    if (p.dir.startsWith(dir)) try under.append(a, p);
                }
                std.mem.sort(*const Package, under.items, {}, byDir);
                for (under.items) |p| {
                    for (p.nodes) |n| try out.append(a, n.id());
                }
            },
        }
        return out.items;
    }
};

fn byDir(_: void, x: *const Package, y: *const Package) bool {
    return switch (std.mem.order(u8, x.dir.cell, y.dir.cell)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, x.dir.path, y.dir.path),
    };
}

fn missingPackage(a: Allocator, dir: CellPath, failure: *Failure) Error {
    const text = dir.text(a) catch return error.OutOfMemory;
    return graph.fail(a, failure, .missing, &.{ "No package `", text, "`: no build file in its directory." });
}
