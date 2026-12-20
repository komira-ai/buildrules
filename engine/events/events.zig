//! The `events` module of the build engine; engine/README.md says what it owns: the event log of a request (docs/events.md). A target job
//! and the client write what happens as event records (`record`, the `EVT` format, version 1), each one object of the store, create-only,
//! under the request and the job (`writer`); `log` reads a request's streams back, merges them by time, renders a line for each event
//! and counts the summary line `Jobs: N (cached: N, ran: N, failed: N)`; and `report` makes the build report, a JSON object of each
//! target's status, key, result, outputs, failing action and log digests.
//!
//! | file | what |
//! |---|---|
//! | record.zig | the event record: its kinds and fields, `encode` and `decode` |
//! | writer.zig | `Writer`: a stream's events written create-only under `requests/<request>/<job>/<seq>`, its slot taken in `requests/<request>/jobs/` |
//! | log.zig | `Follower`: a request's streams read, polled again for what was written since, merged by time, rendered, and the summary line |
//! | report.zig | `render`: the build report of a request, with Buck2's `--build-report` field names where a reader reads them |

pub const record = @import("record.zig");
pub const writer = @import("writer.zig");
pub const log = @import("log.zig");
pub const report = @import("report.zig");

pub const Writer = writer.Writer;
pub const Follower = log.Follower;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "events";
}
