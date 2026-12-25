//! The `check_load` module of the build engine (engine/README.md): every `.bzl` file of a cell loaded through the engine's loader, what
//! each gave, and the rules they define.
//!
//! | file | what |
//! |---|---|
//! | corpus.zig | `check`: the `.bzl` files of one cell, each loaded with the globals of a package whose targets are analysed, and the rules they define |
//! | command.zig | `check-load --cell CELL`: one line per file, then the count loaded, the stubs and the rules |

const std = @import("std");

pub const corpus = @import("corpus.zig");
pub const command = @import("command.zig");
/// engine/tree, for the command line, which opens the directories the command reads.
pub const tree = @import("tree");
/// The machine `host_info()` describes (engine/rule's), which the command line names.
pub const Machine = @import("rule").load_natives.Machine;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "check_load";
}
