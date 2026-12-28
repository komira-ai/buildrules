//! The build graph of a working directory, for the query commands (`deps`, `rdeps`, `owners`, `targets`, `uquery`, `affected`) when no graph
//! store is named: RULES.toml read from the tree, every package of the root cell evaluated, and the targets written as the build graph
//! tables of an object store held in memory (engine/query's write_graph.zig), the tables a stored graph is read from. The command then
//! answers from that store as it answers from any other, so a query gives the same answer over a directory as over the store of a graph
//! written from it.
//!
//! A package is found by its build file (`BUCK` or `RULES`, as RULES.toml's `build_file_name` says), in every directory of the root cell that
//! RULES.toml's `ignore` does not name and that no other cell holds. Each is evaluated once, in the order of its path. A package that fails
//! to evaluate refuses the whole load with engine/config's message (`Error evaluating build file: ...`): a graph with a package missing would
//! answer `rdeps` and `affected` wrongly, and says nothing of it.
//!
//! Evaluating every package is slow in a big repository; a graph stored once (`buildrules graph from-buck2`) is read, not evaluated.
//!
//! `write` writes the same tables to any object store, as a base set or a delta on one; given `Configure`, it also writes table
//! `configured` (configured_rows.zig): each target configured as the target job configures it, and what its predicted key is made from.
//! `load` writes no table `configured`.
//!
//! The tree is read through `tree.Tree` alone: this module opens no file.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const query = @import("query");
const cquery = @import("cquery");
const configured_rows = @import("configured_rows.zig");

/// The space of the object store the graph is written to.
pub const space = "main";

/// The graph of a tree, written to an object store in memory.
pub const Loaded = struct {
    /// The store's objects; its memory is the allocator `load` was given.
    memory: *query.write_graph.MemoryStore,
    /// The root cell of RULES.toml: the cell the targets of the graph are in.
    cell: []const u8,

    /// The store the graph is read from: the head of `space`.
    pub fn store(l: Loaded) bg.graph.ObjectStore {
        return l.memory.store();
    }
};

/// `Refused`: the tree cannot give a graph; the reason is in the text `load` or `write` filled.
pub const Error = error{ OutOfMemory, Refused };

/// Evaluates every package of the root cell of `files` (RULES.toml at its root) and writes the graph to a store in memory. Everything
/// that lives as long as the result is allocated from `a`, which the caller frees after the last read of the store; the sessions of the
/// packages are `gpa`'s, and are freed before `load` returns. A refusal sets `why` to its reason: RULES.toml that cannot be read or is
/// invalid, a package that fails to evaluate, or a graph that cannot be written.
pub fn load(a: Allocator, gpa: Allocator, files: tree.Tree, why: *[]const u8) Error!Loaded {
    const memory = try a.create(query.write_graph.MemoryStore);
    memory.* = .{ .a = a };
    // The store in memory refuses nothing a graph of evaluated packages makes it; the one fault left is memory, which comes out as this
    // error's name.
    const w = try write(a, gpa, files, memory.store(), .{}, why);
    return .{ .memory = memory, .cell = w.cell };
}

/// How the graph is written: its space, the trunk, the manifest it is a delta on (null: a base set), and, to write table `configured`, how
/// its targets are configured (null: no such table).
pub const Where = struct {
    space: []const u8 = space,
    trunk: u64 = 1,
    base: ?bg.graph.Digest = null,
    configure: ?configured_rows.Options = null,
};

/// What `write` wrote: the manifest's digest, and the root cell of RULES.toml, the cell of the graph's targets.
pub const Written = struct { digest: bg.graph.Digest, cell: []const u8 };

/// Evaluates every package of the root cell of `files` and writes the graph to `store` as `where` says, then moves the head of its space.
/// Allocations as for `load`. A refusal sets `why` to its reason: as for `load`, a platform `where.configure` names that is not one, or a
/// write the store or graphstore's producer refused (its error's name).
pub fn write(a: Allocator, gpa: Allocator, files: tree.Tree, store: bg.graph.ObjectStore, where: Where, why: *[]const u8) Error!Written {
    var tf: tree.Failure = .{};
    const text = files.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return refuse(a, why, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return refuse(a, why, &.{refusal.message}),
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, why, &.{lf.message}),
    };
    var g = config.Graph.init(a, .{ .gpa = gpa, .rules = rules, .resolver = resolver, .repository = files, .natives = try cquery.command.buildFileNatives(a) });
    defer g.deinit();
    var tg = cquery.tree_graph.TreeGraph.init(a, &g, files);
    var failure: query.Failure = .{};
    _ = tg.view().byPattern(a, .{ .recursive = .{ .cell = resolver.root, .path = "" } }, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return refuse(a, why, &.{try std.mem.join(a, "\n", failure.chain)}),
    };
    var configured: ?[]const bg.graph.table.Entry = null;
    if (where.configure) |options| {
        const dirs = try a.alloc(labels.CellPath, tg.packages.items.len);
        for (tg.packages.items, dirs) |p, *d| d.* = p.dir;
        const repo: configured_rows.Repository = .{ .files = files, .rules = rules, .resolver = resolver, .packages = dirs };
        configured = configured_rows.rows(a, gpa, repo, options, why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return error.Refused,
        };
    }
    const digest = query.write_graph.write(gpa, store, where.space, tg.packages.items, resolver, where.trunk, where.base, configured) catch |e|
        return refuse(a, why, &.{ "cannot write the graph: ", @errorName(e) });
    return .{ .digest = digest, .cell = resolver.root };
}

/// Sets `why` to `parts` joined, and answers `error.Refused`.
fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    return error.Refused;
}
