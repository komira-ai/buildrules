//! The `audit_actions` module of the build engine (engine/README.md): the actions the engine gives targets of a checkout in one canonical
//! form, and their comparison with Buck2's actions of the same targets: the program `audit-actions` (`:audit-actions`,
//! docs/action-differences.md), for the developers of the engine.
//!
//! | file | what |
//! |---|---|
//! | canonical.zig | the canonical form of an action: its category, identifier, command line, contents, inputs and outputs, paths of either layout written one way; from Buck2's listing (`fromBuck2`) and from the engine's records (`fromEngine`), and its lines (`write`) |
//! | compare.zig | `compare`: Buck2's actions of a target against the engine's, one difference per field of each pair, and how many are equal |
//! | listed.zig | the page of listed differences (docs/action-differences.md): its rows, and a difference written as the first cells of one |
//! | bxl.zig | the BXL script that prints Buck2's side, over the targets of a sample or every target of the root cell |
//! | command.zig | `audit-actions TARGET...`, `audit-actions --bxl` and `audit-actions --against FILE`: the canonical lines, the script, or the report and its summary |
//! | program.zig | the program: the directories and files the arguments name opened and read, and handed to the command |

pub const bxl = @import("bxl.zig");
pub const canonical = @import("canonical.zig");
pub const command = @import("command.zig");
pub const compare = @import("compare.zig");
pub const listed = @import("listed.zig");
pub const program = @import("program.zig");

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "audit_actions";
}
