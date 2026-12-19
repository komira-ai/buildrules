//! The `job` module of the build engine; engine/README.md says what it owns. So far it holds the action executor (`executor`,
//! executor.zig): one action record in, its outputs out, through the cache record of its key when there is one, else by running it (in a
//! sandbox the job hands in, in-process, or for a download by the fetcher the job hands in) and storing what it wrote and then its record.
//!
//! | file | what |
//! |---|---|
//! | executor.zig | `execute`: an action's key, the lookup of its cache record, the run, the hashing and storing of its outputs, and its record |

pub const executor = @import("executor.zig");

pub const execute = executor.execute;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "job";
}
