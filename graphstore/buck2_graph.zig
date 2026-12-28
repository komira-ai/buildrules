//! The build graph tables from Buck2's graph (docs/build-graph-tables.md): the tables' layouts (`tables`, the `attrs` table's in `attrs`, and
//! the `configured` table's, which a producer that configures its targets writes, in `configured`),
//! the producer (`from_buck2`), the verifier (`verify`) and the `buildrules graph` command (`cmd`). `graph` is the store, manifest, head and
//! reader they are written to and read from, so a user of this module has one copy of each.
pub const graph = @import("graph.zig");
pub const tables = @import("graph_tables.zig");
pub const attrs = @import("attrs_table.zig");
pub const configured = @import("configured_table.zig");
pub const from_buck2 = @import("from_buck2.zig");
pub const verify = @import("verify.zig");
pub const cmd = @import("graph_cmd.zig");
