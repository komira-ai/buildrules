//! The `check_corpus` module of the build engine (engine/README.md): every package of a checkout evaluated through the engine and its
//! targets compared with those `buck2 uquery //... --output-all-attributes --json` printed for the same checkout.
//!
//! | file | what |
//! |---|---|
//! | evaluate.zig | `evaluate`: the packages of a checkout's root cell, each evaluated as Buck2 reads it, their targets printed as uquery prints them |
//! | compare.zig | `compare`: Buck2's targets against the engine's, as differences of each kind (a failed package, a missing node, an extra node, an attribute) |
//! | listed.zig | the page of listed differences (docs/corpus-differences.md): its rows, and a difference written as one |
//! | command.zig | `check-corpus --repo DIR --against FILE`: the report, one line per difference, and the counts |
//! | summary.zig | the report as Markdown for the page of a CI check (`--summary FILE`): a row per difference with its repository, package, target and attribute |

pub const compare = @import("compare.zig");
pub const evaluate = @import("evaluate.zig");
pub const listed = @import("listed.zig");
pub const command = @import("command.zig");
pub const summary = @import("summary.zig");
/// engine/tree, for the command line, which opens the directories the command reads.
pub const tree = @import("tree");
/// The machine `host_info()` describes (engine/rule's), which the command line names.
pub const Machine = @import("rule").load_natives.Machine;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "check_corpus";
}
