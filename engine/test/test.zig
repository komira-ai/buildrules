//! The `test` module of the build engine; engine/README.md says what it owns: the test runner (`runner`, runner.zig), which runs the tests
//! a request selects, each as an action of its own under a test key, or finds its result; docs/test-runner.md says what it keeps.
//!
//! | file | what |
//! |---|---|
//! | runner.zig | `run`: for each test selected, its command read and laid out, its test key, the lookup of its record, the run in the sandbox and the record written; `rerunOf`, the value of the config key `rerun` |
//! | selection.zig | `select`: the tests a request's targets give: a test, the members of a `test_suite`, a target's `tests`; the labels that keep a test or leave it out |
//! | spec.zig | `read`: a test's `ExternalRunnerTestInfo` read into the record of the action it runs, its timeout, and what the runner refuses |
//! | test_record.zig | the test result record (`TST` version 1): a test key, a status, how the command ended, its duration and its log |

pub const runner = @import("runner.zig");
pub const selection = @import("selection.zig");
pub const spec = @import("spec.zig");
pub const test_record = @import("test_record.zig");

pub const run = runner.run;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "test";
}
