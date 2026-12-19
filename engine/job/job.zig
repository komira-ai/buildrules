//! The `job` module of the build engine; engine/README.md says what it owns. So far it holds the action executor (`executor`,
//! executor.zig): one action record in, its outputs out, through the cache record of its key when there is one, else by running it (in a
//! sandbox the job hands in, in-process, or for a download by the fetcher the job hands in) and storing what it wrote and then its record;
//! and the stored results of a job's anon targets (`anon_results`, anon_results.zig): found under their key before an analysis, and
//! written once built.
//!
//! | file | what |
//! |---|---|
//! | executor.zig | `execute`: an action's key, the lookup of its cache record, the run, the hashing and storing of its outputs, and its record |
//! | npm.zig | `unpack` and `tree`: the executor's `npm_unpack` (a tarball unpacked as npm does) and `npm_tree` (a node_modules tree laid out from unpacked directories) |
//! | anon_results.zig | `AnonResults`: the `results` of a job's anon targets bound to a store, and `put`, an anon target's result written under its key |

pub const executor = @import("executor.zig");
pub const anon_results = @import("anon_results.zig");

pub const execute = executor.execute;
pub const AnonResults = anon_results.AnonResults;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "job";
}
