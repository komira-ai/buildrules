//! The `query` module of the build engine (engine/README.md): Buck2's query language, the functions and operators of `buck2 uquery`,
//! evaluated over a graph of target nodes read through `GraphView`, and its results written as `buck2 uquery` prints them.
//!
//! - graph.zig: `Node` and `Value`, what a query reads of a target, and `Id`, what names a node (a label, with its configuration in a
//!   configured graph); `GraphView`, the interface a graph is read through; `Failure`.
//! - memory.zig: `Memory`, a `GraphView` over packages held in memory.
//! - stored_graph.zig: `Stored`, a `GraphView` over the build graph tables of an object store at one trunk (graphstore's `buck2_graph`).
//! - json_graph.zig: `load`, the graph `buck2 uquery --output-all-attributes --json` prints, read into a `Memory` view and its resolver.
//! - write_graph.zig: packages of `Node`s written as those tables through graphstore's producer, and `MemoryStore`, an object store in memory.
//! - command.zig: the commands `buildrules deps`, `rdeps`, `owners`, `targets` and `uquery`, each a query over a `Stored` view, and
//!   `buildrules affected`.
//! - affected.zig: the targets an edit of a set of paths affects on a `Stored` view, in dependency waves with their tests.
//! - the `query_syntax` module (engine/query_syntax), re-exported here as `syntax` for its grammar: the query read into an `Expr` with the
//!   span of every expression; it holds the signatures of the functions and `Failure` too.
//! - eval.zig: values, sets, literals, operators, the check before evaluation and the error chain.
//! - functions.zig: the functions. traverse.zig: the traversals of `deps`, `rdeps`, `allpaths` and `somepath`.
//! - the `regex` module (engine/regex), re-exported here as `regex`: the regular expressions of `kind`, `filter`, `attrregexfilter` and the attribute options, Rust's syntax.
//! - output.zig: the formats `lines`, `json`, `dot` and `dot_compact`, with attributes.
//!
//! Upstream: the grammar, the functions, the orders and every message quoted as Buck2's are those of facebook/buck2 at commit
//! 6507dd157a6f81a810c48583edf1758dd0c337c5 (app/buck2_query_parser, app/buck2_query, app/buck2_cmd_query_server). What this does not
//! do as Buck2 does, it refuses by name: the module comment of each file says what. What is particular to the configured graph and to the
//! environments (`Options.environment`) is Buck2's at commit 5b3b13d3eacefe325bf971369197e33c5f4b3968 (app/buck2_node/src/nodes/configured.rs,
//! app/buck2_query_impls/src/cquery and analysis).
//!
//! Everything a query allocates is allocated from the allocator it is handed, meant to be an arena freed as a whole.

const std = @import("std");
const labels = @import("labels");
const Allocator = std.mem.Allocator;

pub const graph = @import("graph.zig");
pub const memory = @import("memory.zig");
pub const stored_graph = @import("stored_graph.zig");
pub const json_graph = @import("json_graph.zig");
pub const write_graph = @import("write_graph.zig");
pub const command = @import("command.zig");
pub const affected = @import("affected.zig");
/// The engine's file tree (engine/tree), which `affected` asks whether each edited path is there; the program opens a `DirTree` of it.
pub const tree = @import("tree");
/// The grammar, the function signatures and the failure types (engine/query_syntax), which this module reads.
pub const query_syntax = @import("query_syntax");
pub const syntax = query_syntax.syntax;
pub const eval = @import("eval.zig");
pub const functions = @import("functions.zig");
pub const traverse = @import("traverse.zig");
pub const regex = @import("regex");
pub const output = @import("output.zig");

pub const Id = graph.Id;
pub const Node = graph.Node;
pub const Value = graph.Value;
pub const GraphView = graph.GraphView;
pub const Failure = graph.Failure;
pub const Class = graph.Class;
pub const Error = graph.Error;
pub const Memory = memory.Memory;
pub const Stored = stored_graph.Stored;
pub const Result = output.Result;

/// Where a query is evaluated.
pub const Options = struct {
    view: GraphView,
    resolver: *const labels.Resolver,
    /// The working directory, relative to the root of the project: a relative target literal is read in its package, a relative file
    /// literal is a path below it.
    working_dir: []const u8 = "",
    /// The absolute path of the root of the project, which an absolute file literal is relative to.
    project_root: []const u8 = "/",
    /// The environment the query is evaluated in; see `eval.Environment`.
    environment: eval.Environment = .uquery,
    /// The cell and package a relative target literal is read in; when null, those of `working_dir`.
    context: ?labels.cells.Context = null,
};

/// Evaluates `query`: the check of its function names and argument counts, then the expression, whose value must be a set of targets
/// (or a string, read as a target literal) or a set of files. A failure fills `failure` and answers `error.QueryFailed`.
pub fn evaluate(a: Allocator, query: []const u8, options: Options, failure: *Failure) Error!Result {
    const top = try syntax.parse(a, query, failure);
    var e: eval.Evaluator = .{
        .a = a,
        .query = query,
        .view = options.view,
        .resolver = options.resolver,
        .ctx = options.context orelse blk: {
            const at = options.resolver.locate(options.working_dir);
            break :blk .{ .cell = at.cell, .package = at.path };
        },
        .working_dir = options.working_dir,
        .project_root = options.project_root,
        .failure = failure,
        .environment = options.environment,
    };
    try e.check(&top);
    const v = try e.eval(&top);
    return switch (v) {
        .files => |f| .{ .files = f.paths() },
        else => .{ .targets = (try e.toTargets(&top, v, "targets")).nodes() },
    };
}
