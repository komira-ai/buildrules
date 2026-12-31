//! The `actions` module of the build engine (engine/README.md): `ctx.actions` and the actions an analysis registers through it, each
//! one record (record.zig) that a store can keep and a key can hash.
//!
//! | file | what |
//! |---|---|
//! | registry.zig | `ctx.actions`, an action's output, the registration of an action and its record once the analysis is done |
//! | write.zig | `write`, `write_json`, and the `write_macros_to_file` a write registers before itself |
//! | copy.zig | `copy_file`, `symlink_file`, `copy_dir`, `copied_dir`, `symlinked_dir` |
//! | download.zig | `download_file`, `cas_artifact` |
//! | run.zig | `run`, every argument Buck2 takes (docs/run-arguments.md: what each does) |
//! | npm.zig | `npm_unpack`, `npm_tree`, `npm_scripts`: the engine's own actions that lay out an npm lockfile's node_modules tree and run the install scripts of a package of it |
//! | json.zig | the bytes `write_json` writes |
//! | record.zig | the record of an action, its encoding, and the uniqueness of the names of the actions of one analysis |
//! | digest_config.zig | `digest_config`, the digest configuration of the engine's store |
//! | dep_file.zig | a run's dep files read: the inputs the action's key keeps (docs/dep-files.md) |
//!
//! Each method but npm.zig's is Buck2's (at the commit analysis.zig names): its parameters, its result, its refusals word for word, and
//! the category and identifier of the action it registers.

pub const registry = @import("registry.zig");
pub const write = @import("write.zig");
pub const copy = @import("copy.zig");
pub const download = @import("download.zig");
pub const run = @import("run.zig");
pub const npm = @import("npm.zig");
pub const json = @import("json.zig");
pub const record = @import("record.zig");
pub const dep_file = @import("dep_file.zig");
pub const digest_config = @import("digest_config.zig");

pub const Actions = registry.Actions;
pub const Options = registry.Options;
pub const Groups = registry.Groups;
pub const Record = record.Record;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "actions";
}
