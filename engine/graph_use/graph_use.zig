//! The `graph_use` module of the build engine (engine/README.md): the build graph tables (graphstore/docs/build-graph-tables.md) of a
//! checkout, produced by the engine itself, and, from the graph of an earlier trunk and the paths edited since, by evaluating again only the
//! packages those edits touch.
//!
//! | file | what |
//! |---|---|
//! | produce.zig | `full`: every package of a checkout's root cell evaluated, its rows and its `validity` row made, the rows of the tables built by graphstore's one builder |
//! | delta.zig | `delta`: the same graph from a base graph and the edited paths, the packages no edit touches taking their rows from the base |
//! | overlay.zig | `overlay`: the graph of a tree as a delta on a stored trunk graph, read through an overlay manifest, only the packages the edits touch evaluated |
//! | overlay_rows.zig | the rows of an overlay, made from point reads and prefix scans of the base graph |
//! | analysis.zig | one package's analysis as bytes: what `job-analyze` writes and what an overlay reads of each package it evaluates |
//! | job.zig | `job-analyze --tree DIR --out FILE PACKAGE`: one package's analysis, written to a file |
//! | checkout.zig | the options a checkout's packages are evaluated with: RULES.toml, its cells and the external cells' trees |
//! | configured.zig | the rows of table `configured`: each target's configured node and the parts of its key |
//! | reconfigure.zig | the rows of table `configured` of a delta: the base's where they hold, the targets an edit can have changed made again |
//! | calls.zig | the calls of a package's evaluation as the `validity` table keeps them, and whether those an edit affects still see what they saw |
//! | edits.zig | the set of edited paths, and whether it can have altered a read of a path |
//! | paths.zig | the state of each source path, read from the tree or, in a delta, from the base graph's `files` row |
//! | base.zig | the base graph of a delta, its tables read whole |
//! | command.zig | `graph build --tree DIR --trunk N --out DIR`: the graph written to a store, and the report |

pub const analysis = @import("analysis.zig");
pub const base = @import("base.zig");
pub const calls = @import("calls.zig");
pub const checkout = @import("checkout.zig");
pub const command = @import("command.zig");
pub const configured = @import("configured.zig");
pub const delta = @import("delta.zig");
pub const edits = @import("edits.zig");
pub const job = @import("job.zig");
pub const overlay = @import("overlay.zig");
pub const overlay_rows = @import("overlay_rows.zig");
pub const paths = @import("paths.zig");
pub const produce = @import("produce.zig");
pub const reconfigure = @import("reconfigure.zig");
/// engine/tree, for the command line, which opens the directories the command reads.
pub const tree = @import("tree");
/// The machine `host_info()` describes (engine/rule's), which the command line names.
pub const Machine = @import("rule").load_natives.Machine;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "graph_use";
}
