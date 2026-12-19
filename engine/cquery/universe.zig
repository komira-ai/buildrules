//! The graph `buck2 cquery` evaluates an expression over: a universe of configured targets, read through `GraphView`.
//!
//! The universe is the closure of the targets it is given (`add`): each of them and each target it reaches through its dependencies
//! (Buck2's `CqueryUniverse::build`, app/buck2_node/src/configured_universe.rs at the commit engine/query/query.zig names). A target
//! literal names every configuration of the target the universe holds (Buck2's `resolve_literals_in_universe`), so `//pkg:a` is each
//! configuration of `a` the closure has, an exec dependency's too; a package or recursive pattern names those of each target of the
//! packages it covers. They come in Buck2's order: by cell, package path and name, then configured label.
//!
//! A node outside the universe is read when a query asks for it (`testsof`: Buck2's `get_node`, which configures any configured label and
//! requires it compatible): the target configured for the id's configuration, with its dependencies, and added to the universe. An
//! incompatible one is refused with the reason it is incompatible; so is one whose configuration the universe does not hold, as a
//! transition's. `owner` answers over the universe's files.

const std = @import("std");
const labels = @import("labels");
const config = @import("config");
const query = @import("query");
const nodes = @import("nodes.zig");
const index = @import("index.zig");
const configured = config.configured;
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const Failure = graph.Failure;
const Error = graph.Error;

pub const Universe = struct {
    ix: index.Index,
    g: *config.Graph,
    targets: *configured.Targets,
    /// The configurations the targets added were configured for, by the text of each; the execution platforms of the targets held are
    /// found among them (`configurationOf`).
    roots: std.StringHashMapUnmanaged(*const config.Configuration) = .empty,

    /// An empty universe over `g`, whose results and the index are made in `a`.
    pub fn init(a: Allocator, g: *config.Graph, targets: *configured.Targets) Universe {
        return .{ .ix = index.Index.init(a), .g = g, .targets = targets };
    }

    /// Adds `c`, a target configured for `cfg`, and its closure.
    pub fn add(u: *Universe, c: *const configured.Node, cfg: *const config.Configuration) Allocator.Error!void {
        try u.roots.put(u.ix.a, try cfg.text(u.ix.a), cfg);
        try u.ix.add(c);
    }

    pub fn view(u: *Universe) graph.GraphView {
        return .{ .ptr = u, .vtable = &vtable };
    }

    const vtable: graph.GraphView.VTable = .{ .node = node, .deps = deps, .rdeps = rdeps, .owner = owner, .by_pattern = byPattern };

    fn cast(ptr: *anyopaque) *Universe {
        return @ptrCast(@alignCast(ptr));
    }

    fn node(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error!*const graph.Node {
        const u = cast(ptr);
        return u.ix.node(try u.entry(a, id, failure));
    }

    fn deps(ptr: *anyopaque, a: Allocator, id: Id, failure: *Failure) Error![]const Id {
        return (try node(ptr, a, id, failure)).deps;
    }

    fn rdeps(ptr: *anyopaque, a: Allocator, id: Id, _: *Failure) Error![]const Id {
        return cast(ptr).ix.rdeps(a, id);
    }

    fn owner(ptr: *anyopaque, a: Allocator, path: labels.CellPath, _: *Failure) Error![]const Id {
        return cast(ptr).ix.owner(a, path);
    }

    /// A literal the universe lacks is the empty set: Buck2 does not check it exists.
    fn byPattern(ptr: *anyopaque, a: Allocator, pattern: labels.Pattern, _: *Failure) Error![]const Id {
        const found = try cast(ptr).ix.matching(a, pattern);
        const out = try a.alloc(Id, found.len);
        for (found, out) |e, *o| o.* = e.id();
        return out;
    }

    /// The entry of `id`: the universe's, else the target configured for its configuration (the file comment).
    fn entry(u: *Universe, a: Allocator, id: Id, failure: *Failure) Error!*index.Entry {
        if (try u.ix.find(a, id)) |e| return e;
        const cfg = try u.configurationOf(a, id) orelse
            return graph.fail(a, failure, .missing, &.{ "The configured target `", try id.text(a), "` is not in the universe, and cannot be configured: its configuration is not one the universe holds" });
        const c = u.configure(id.label, cfg) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return graph.fail(a, failure, .graph, &.{u.g.message}),
        };
        try u.ix.add(c);
        return u.ix.entries.get(try nodes.idOf(c).text(a)).?;
    }

    /// The configuration `id` names, when it is one a target can be configured for: that of a target added, or of the execution platform
    /// of a target held; null for an id with no configuration or with an execution configuration (a toolchain's).
    fn configurationOf(u: *Universe, a: Allocator, id: Id) Allocator.Error!?*const config.Configuration {
        const text = try (id.cfg orelse return null).text(a);
        if (id.exec != null) return null;
        if (u.roots.get(text)) |cfg| return cfg;
        for (u.ix.entries.values()) |e| {
            const x = e.configured.execution orelse continue;
            if (std.mem.eql(u8, try x.configuration.text(a), text)) return &x.configuration;
        }
        return null;
    }

    fn configure(u: *Universe, l: labels.Label, cfg: *const config.Configuration) config.graph.Error!*const configured.Node {
        const n = try u.g.node(l);
        // Asked for by name, the target is required compatible: an incompatible one is refused with its reason.
        return (try u.targets.requested(n, cfg, .named)).?;
    }
};
