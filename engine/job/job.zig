//! The `job` module of the build engine; engine/README.md says what it owns: the target job (`target_job`, target_job.zig), the job that
//! builds one configured target, the stored result for its key if there is one, else its analysis, its actions, its dynamic steps and its
//! result record; the
//! action executor (`executor`, executor.zig): one action record in, its outputs out, through the cache record of its key when there is
//! one, else by running it (in a sandbox the job hands in, in-process, or for a download by the fetcher the job hands in) and storing what
//! it wrote and then its record; and the stored results of a job's anon targets (`anon_results`, anon_results.zig): found under their key
//! before an analysis, and written once built.
//!
//! | file | what |
//! |---|---|
//! | action_inputs.zig | the order a target's actions run in, and each input of an action as the executor takes it: a source stored from the tree, an output of the target, of one of its dynamic steps' actions or of a dependency; and the bytes of a file a dynamic step reads (`content`) |
//! | anon_results.zig | `AnonResults`: the `results` of a job's anon targets bound to a store, and `put`, an anon target's result written under its key |
//! | executor.zig | `execute`: an action's key, the lookup of its cache record, the run, the hashing and storing of its outputs, and its record |
//! | input_paths.zig | the paths of a target's input tree and its dependencies' output files, for engine/store's `inputTree` |
//! | npm.zig | `unpack`, `tree` and `scripts`: the executor's `npm_unpack` (a tarball unpacked as npm does), `npm_tree` (a node_modules tree laid out from unpacked directories) and `npm_scripts` (one package's install scripts run in the sandbox with node) |
//! | store_watch.zig | a store that passes each call on and remembers a failure of the store, so the job tells the store's errors from the executor's refusals |
//! | target_job.zig | `run`: the probe of the result record under the expected key, else the target loaded, its dependencies' records read, its analysis, its key checked, its actions run, its dynamic steps run in rounds with the actions they register, and its result record written, in the namespace of who runs it |

pub const action_inputs = @import("action_inputs.zig");
pub const anon_results = @import("anon_results.zig");
pub const executor = @import("executor.zig");
pub const input_paths = @import("input_paths.zig");
pub const store_watch = @import("store_watch.zig");
pub const target_job = @import("target_job.zig");

pub const execute = executor.execute;
pub const AnonResults = anon_results.AnonResults;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "job";
}
