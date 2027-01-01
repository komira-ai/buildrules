//! The build graph tables (docs/build-graph-tables.md): the tables' layouts (`tables`, the `attrs` table's in `attrs`, the `configured` table's,
//! which a producer that configures its targets writes, in `configured`, and the `validity` table's, which a producer that records what each
//! package's evaluation depended on writes, in `validity`), the producer from Buck2's graph and the one builder of rows every producer uses
//! (`from_buck2`), the comparison of two spaces' tables (`diff`), the verifier (`verify`) and the `buildrules graph` command (`cmd`). `graph` is
//! the store, manifest, head and reader they are written to and read from, so a user of this module has one copy of each.
pub const graph = @import("graph.zig");
pub const tables = @import("graph_tables.zig");
pub const attrs = @import("attrs_table.zig");
pub const configured = @import("configured_table.zig");
pub const diff = @import("graph_diff.zig");
pub const from_buck2 = @import("from_buck2.zig");
pub const validity = @import("validity_table.zig");
pub const verify = @import("verify.zig");
pub const cmd = @import("graph_cmd.zig");
