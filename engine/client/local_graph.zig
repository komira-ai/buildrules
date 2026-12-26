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

/// `Refused`: the tree cannot give a graph; the reason is in the text `load` filled.
pub const Error = error{ OutOfMemory, Refused };

/// Evaluates every package of the root cell of `files` (RULES.toml at its root) and writes the graph to a store in memory. Everything
/// that lives as long as the result is allocated from `a`, which the caller frees after the last read of the store; the sessions of the
/// packages are `gpa`'s, and are freed before `load` returns. A refusal sets `why` to its reason: RULES.toml that cannot be read or is
/// invalid, a package that fails to evaluate, or a graph that cannot be written.
pub fn load(a: Allocator, gpa: Allocator, files: tree.Tree, why: *[]const u8) Error!Loaded {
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
    const memory = try a.create(query.write_graph.MemoryStore);
    memory.* = .{ .a = a };
    // The store in memory refuses nothing a graph of evaluated packages makes it; the one fault left is memory, which comes out as this
    // error's name.
    _ = query.write_graph.write(gpa, memory.store(), space, tg.packages.items, resolver, 1, null) catch |e|
        return refuse(a, why, &.{ "cannot write the graph: ", @errorName(e) });
    return .{ .memory = memory, .cell = resolver.root };
}

/// Sets `why` to `parts` joined, and answers `error.Refused`.
fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    return error.Refused;
}
