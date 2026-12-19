//! The `job` module of the build engine; engine/README.md says what it owns: the target job (`target_job`, target_job.zig), the job that
//! builds one configured target, the stored result for its key if there is one, else its analysis, its actions and its result record; and
//! the action executor (`executor`, executor.zig): one action record in, its outputs out, through the cache record of its key when there
//! is one, else by running it (in a sandbox the job hands in, in-process, or for a download by the fetcher the job hands in) and storing
//! what it wrote and then its record.
//!
//! | file | what |
//! |---|---|
//! | action_inputs.zig | the order a target's actions run in, and each input of an action as the executor takes it: a source stored from the tree, an output of the target or of a dependency |
//! | executor.zig | `execute`: an action's key, the lookup of its cache record, the run, the hashing and storing of its outputs, and its record |
//! | input_paths.zig | the paths of a target's input tree and its dependencies' output files, for engine/store's `inputTree` |
//! | store_watch.zig | a store that passes each call on and remembers a failure of the store, so the job tells the store's errors from the executor's refusals |
//! | target_job.zig | `run`: the probe of the result record under the expected key, else the target loaded, its dependencies' records read, its analysis, its key checked, its actions run and its result record written, in the namespace of who runs it |

pub const action_inputs = @import("action_inputs.zig");
pub const executor = @import("executor.zig");
pub const input_paths = @import("input_paths.zig");
pub const target_job = @import("target_job.zig");

pub const execute = executor.execute;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "job";
}
