//! The `cquery` module of the build engine (engine/README.md): Buck2's query language evaluated over the configured graph, as
//! `buck2 cquery` evaluates it, and the queries of a target's analysis evaluated over the configured graph its literals reach; and over
//! the unconfigured graph of a tree's build files, as `buck2 uquery` evaluates it, read in memory or through a stored graph.
//!
//! - nodes.zig: a configured target (engine/config's `configured.Node`) as the `query.Node` its query reads: its identity, rule type,
//!   dependencies in Buck2's order and by kind, tests, inputs and attributes.
//! - index.zig: the configured nodes of a closure by configured label, and the answers of `GraphView` that read only them.
//! - universe.zig: `Universe`, a `GraphView` over the closure of configured targets, which a target literal names every configuration of.
//! - command.zig: `cquery EXPR [--target-platforms P] [--target-universe U[,U...]] [--json]`, and `wants`, which says whether a command line
//!   is this command's or engine/config's pattern list.
//! - closure.zig: `queries()`, the `analysis.context.Queries` that evaluates an `attrs.query()` value or a query macro over the closure of
//!   the dependencies of the target being analysed.
//! - unconfigured.zig: a target of an evaluated package (engine/rule's `Node`) as the unconfigured `query.Node` a uquery reads.
//! - tree_graph.zig: `TreeGraph`, a `GraphView` over a tree's unconfigured targets, each package evaluated when first read.
//! - uquery.zig: `uquery QUERY [ARG...]` with Buck2's output flags and multi-query, over `TreeGraph` or over engine/query's `Stored` view
//!   of the same packages written as build graph tables.
//!
//! Upstream: Buck2 at the commit engine/query/query.zig names for the configured graph and the environments
//! (app/buck2_query_impls/src/cquery and analysis, app/buck2_node/src/nodes/configured.rs and configured_universe.rs).

pub const nodes = @import("nodes.zig");
pub const index = @import("index.zig");
pub const universe = @import("universe.zig");
pub const command = @import("command.zig");
pub const closure = @import("closure.zig");
pub const unconfigured = @import("unconfigured.zig");
pub const tree_graph = @import("tree_graph.zig");
pub const uquery = @import("uquery.zig");

pub const Universe = universe.Universe;
pub const queries = closure.queries;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "cquery";
}
