//! The `runner` module of the build engine (engine/README.md): what the commands `build`, `test` and `run` of the `buildrules` command hand their targets to.
//! A runner that builds here and one that sends each build to the farm both answer this interface, so a command is the same code for
//! either. The command reads the command line and RULES.toml; the runner builds.
//!
//! A command opens a request with `begin` (the verb, the patterns, the target platform, the config keys the command line sets, the tree,
//! whether to keep going past a failure, how many target jobs run at once, and where the runner keeps what it built), then hands each
//! pattern of the command line to `build` or `testPattern`, in the order the command line gives them, closes the request with `end` once
//! every pattern was handed in, and, when the command line asks for a build report, asks `report` for it.

const std = @import("std");
const events = @import("events");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const Allocator = std.mem.Allocator;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "runner";
}

/// What the command line names to build: a target (with its sub-targets), or every target of a package or below a directory.
pub const Pattern = labels.Pattern;

/// The command a request is for.
pub const Verb = enum { build, @"test", run };

/// One `--config KEY=VALUE` of the command line: a key RULES.toml declares, and the value read as the key's declared type.
pub const Setting = struct { key: []const u8, value: rules_toml.ConfigValue };

/// What every pattern of a request is built with.
pub const Request = struct {
    verb: Verb,
    /// Every pattern the command hands in after `begin`, in its order: a runner may plan them all before it sends a job.
    patterns: []const Pattern = &.{},
    /// The target platform (`--platform`); null when the command line names none (RULES.toml's platform detectors decide).
    platform: ?labels.Label = null,
    /// The config keys the command line sets, in its order; a key it does not set keeps RULES.toml's default.
    config: []const Setting = &.{},
    /// The SHA-256 digest of the captured tree to build (`--tree`); null for the working directory.
    tree: ?[32]u8 = null,
    /// Whether a failed target stops the request: false stops it at the first pattern that failed.
    keep_going: bool = true,
    /// How many target jobs run at once (`--jobs N`), at least 1.
    jobs: u32 = 1,
    /// Where the runner keeps what it builds (`--store DIR`); null: the runner's own place.
    store: ?[]const u8 = null,
};

/// How a target ended: its result found (`hit`), built (`ran`), failed or refused (`failed`), or not built because an earlier target
/// failed and the request does not keep going (`skipped`); the statuses of the build report (engine/events/docs/events.md).
pub const Status = events.report.Status;

/// The summary of a request's target jobs, as the line `Jobs: N (cached: N, ran: N, failed: N)` gives it.
pub const Summary = events.log.Summary;

/// One output of a built target, where the runner has put it: a file or a directory, a path relative to the directory the command runs
/// in, or absolute.
pub const Output = struct { path: []const u8 };

/// One target a pattern named, and how its build ended.
pub const Built = struct {
    /// The target, `cell//package:name` and its sub-targets (`[s]`), as `labels.Label.text` prints it.
    label: []const u8,
    status: Status,
    /// The target's default outputs (of a sub-target, the sub-target's), in the target's order; empty unless it was found or built.
    outputs: []const Output = &.{},
    /// The command line of the target's `RunInfo`, its artifacts at the paths of `outputs`; null when the target has none.
    run: ?[]const []const u8 = null,
    /// Why the target failed (the failing action and its log, or the refusal); empty unless `status` is `failed`.
    message: []const u8 = "",
};

/// The targets of one pattern, and the target jobs the runner ran for them (their dependencies' included).
pub const Batch = struct {
    targets: []const Built,
    jobs: Summary = .{},

    /// Whether every target was found or built.
    pub fn ok(b: Batch) bool {
        for (b.targets) |t| if (t.status != .hit and t.status != .ran) return false;
        return true;
    }
};

/// How a test ended (engine/test/docs/test-runner.md): it passed, failed, ran out of time, skipped itself, or its spec was refused
/// before it ran.
pub const TestStatus = enum { pass, fail, timeout, skip, refused };

pub const TestResult = struct {
    label: []const u8,
    status: TestStatus,
    /// The refusal, or the digests of a failed test's log; empty for a test that passed or skipped.
    message: []const u8 = "",
};

/// The tests one pattern selected: the build of the targets they need, and each test's result.
pub const Tested = struct {
    batch: Batch,
    tests: []const TestResult = &.{},

    /// Whether every target was built and every test passed or skipped.
    pub fn ok(t: Tested) bool {
        if (!t.batch.ok()) return false;
        for (t.tests) |r| if (r.status != .pass and r.status != .skip) return false;
        return true;
    }
};

/// A runner: a context and its calls. Each call allocates what it returns from `a`, which outlives the request. An error a call returns
/// is the runner's own (its store or its farm did not answer); a target that fails is a `Built` of status `failed`, not an error.
pub const Runner = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        begin: *const fn (ctx: *anyopaque, a: Allocator, request: *const Request) anyerror![]const u8,
        build: *const fn (ctx: *anyopaque, a: Allocator, pattern: Pattern) anyerror!Batch,
        testPattern: *const fn (ctx: *anyopaque, a: Allocator, pattern: Pattern) anyerror!Tested,
        end: *const fn (ctx: *anyopaque, a: Allocator) anyerror!void,
        report: *const fn (ctx: *anyopaque, a: Allocator) anyerror![]const u8,
    };

    /// Opens the request; returns its id, the name `buildrules log` reads its events by.
    pub fn begin(r: Runner, a: Allocator, request: *const Request) anyerror![]const u8 {
        return r.vtable.begin(r.ctx, a, request);
    }

    /// Builds the targets of `pattern` (a target, with its sub-targets, or every target of a package or below a directory).
    pub fn build(r: Runner, a: Allocator, pattern: Pattern) anyerror!Batch {
        return r.vtable.build(r.ctx, a, pattern);
    }

    /// Builds and runs the tests `pattern` selects.
    pub fn testPattern(r: Runner, a: Allocator, pattern: Pattern) anyerror!Tested {
        return r.vtable.testPattern(r.ctx, a, pattern);
    }

    /// Closes the request: every pattern was handed in. A reader of its events (`buildrules log`) then knows it has ended.
    pub fn end(r: Runner, a: Allocator) anyerror!void {
        return r.vtable.end(r.ctx, a);
    }

    /// The build report of the request (engine/events/docs/events.md): a JSON object with an entry per target.
    pub fn report(r: Runner, a: Allocator) anyerror![]const u8 {
        return r.vtable.report(r.ctx, a);
    }
};

/// The sum of two summaries, field by field.
pub fn add(x: Summary, y: Summary) Summary {
    return .{ .jobs = x.jobs + y.jobs, .cached = x.cached + y.cached, .ran = x.ran + y.ran, .failed = x.failed + y.failed };
}
