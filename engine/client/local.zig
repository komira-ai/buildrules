//! The local runner: a `runner.Runner` (engine/runner) that builds and tests on this machine, with nothing but a store directory and the
//! sandbox. It is what the `buildrules` commands `build`, `test` and `run` hand their targets to when no other runner is named.
//!
//! For a request (`begin`):
//!
//! 1. **Plan.** RULES.toml is read from the tree and every pattern of the request resolved and configured (plan.zig): each target its
//!    command line names, configured for `--platform` or, with none, the platform RULES.toml's detectors or its `default_target_platform`
//!    give, with its dependencies, each once, in an order where a dependency comes before what depends on it. Only the packages those
//!    targets are in are evaluated. The request's `request_start` names how many targets the plan holds.
//! 2. **Key.** In that order, each target's final key is made by the target job (engine/job's `finalKey`) from the keys of its dependencies:
//!    the analysis of the target alone, its dependencies' providers those the earlier keys gave (analyses.zig), so a dependency found in
//!    the store is never built again to give them.
//! 3. **Job.** The target's result record found under its key is the answer (`hit`); else the target job builds it: in this process
//!    (`Request.jobs` 1, the default) or as a child `buildrules job-build` process, at most `Request.jobs` of them at once, each started as
//!    soon as every target it depends on is built. Each job writes its events under the request (engine/events).
//! 4. **Outputs.** The default outputs of each target a pattern names are placed below the project's root at the path their record names
//!    (place.zig), the paths `runner.Built.outputs` gives; a target's `RunInfo` is its command line at those paths.
//!
//! A target whose dependency failed is not built: it fails, naming the dependency, and the client's stream says it skipped it. With
//! `keep_going` false, no job starts after the first failure; the targets not built are skipped.
//!
//! **One principal.** Every job runs as the principal `local`, trusted: it reads and writes the shared namespace of the store only. A
//! local store has one principal; two checkouts of a repository at different paths share its records, since no key holds the path of a
//! checkout.
//!
//! **What the runner reads and writes.** The tree through `Config.tree`, and the store, the outputs and the child processes through
//! `Host`, which the command gives: this module opens no file itself (engine/README.md, "Files are read through `tree`").

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const tree = @import("tree");
const runner_mod = @import("runner");
const events = @import("events");
const job = @import("job");
const executor = job.executor;
const target_job = job.target_job;
const request = @import("request.zig");

/// The principal every job of a local runner runs as.
pub const principal = "local";

/// Who runs the jobs of a local runner: one principal, trusted, so the shared namespace alone is read and written.
pub const who: target_job.Who = .{ .principal = .{ .name = principal }, .class = .trusted };

/// A store the host opened: the store, the absolute path of its directory, which a child `buildrules job-build` is given, and the sandbox
/// `run` actions and tests run in, which lays their inputs out from that store. `why`, when the sandbox has one, is where it says why its
/// last run failed (empty when it says nothing): a target whose action the sandbox could not run fails with it after the action's name.
pub const Opened = struct {
    store: ObjectStore,
    path: []const u8,
    sandbox: executor.Sandbox,
    why: ?*const []const u8 = null,
};

/// One thing `Host.place` writes at a path below the project's root.
pub const Placed = union(enum) {
    /// A file with these bytes; executable or not.
    file: struct { bytes: []const u8, executable: bool },
    /// A directory (made with every directory leading to it).
    directory,
    /// A symbolic link with this text.
    symlink: []const u8,
};

/// A child process that ended: the handle `Host.start` gave, its exit code (null when a signal ended it), and what it wrote.
pub const Ended = struct {
    id: u32,
    code: ?u8,
    stdout: []const u8,
    stderr: []const u8,
};

/// What the runner needs of this machine, which the command gives it.
pub const Host = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Opens the store directory `dir` (null: the default), making it and the directories leading to it when it is missing.
        open: *const fn (ctx: *anyopaque, a: Allocator, dir: ?[]const u8) anyerror!Opened,
        /// Writes `what` at `path` (relative to the project's root), replacing what is there, and makes the directories leading to it.
        place: *const fn (ctx: *anyopaque, a: Allocator, path: []const u8, what: Placed) anyerror!void,
        /// Starts `argv` as a child process in the project's root, its standard output and error kept; gives its handle.
        start: *const fn (ctx: *anyopaque, a: Allocator, argv: []const []const u8) anyerror!u32,
        /// Waits until one child started and not yet waited for ends, and gives it.
        wait: *const fn (ctx: *anyopaque, a: Allocator) anyerror!Ended,
    };

    pub fn open(h: Host, a: Allocator, dir: ?[]const u8) anyerror!Opened {
        return h.vtable.open(h.ctx, a, dir);
    }

    pub fn place(h: Host, a: Allocator, path: []const u8, what: Placed) anyerror!void {
        return h.vtable.place(h.ctx, a, path, what);
    }

    pub fn start(h: Host, a: Allocator, argv: []const []const u8) anyerror!u32 {
        return h.vtable.start(h.ctx, a, argv);
    }

    pub fn wait(h: Host, a: Allocator) anyerror!Ended {
        return h.vtable.wait(h.ctx, a);
    }
};

/// What a local runner is made with: the same for every request.
pub const Config = struct {
    /// Where the runner allocates what lives as long as it does: its requests' plans, keys and providers.
    gpa: Allocator,
    /// The working directory, RULES.toml at its root.
    tree: tree.Tree,
    /// The absolute path of that directory: the project's root.
    project_root: []const u8,
    host: Host,
    /// What fetches a `download_file` the store does not hold; null: such an action is refused.
    fetcher: ?executor.Fetcher = null,
    /// The clock of the events.
    clock: events.writer.Clock,
    /// The version of the engine, in every key.
    engine: []const u8,
    /// The path of this `buildrules`, which a child job runs as `PROGRAM job-build ...`.
    program: []const u8,
    /// The id the request's events go under (`buildrules log ID`): one per request.
    request: events.writer.Id,
};

/// A local runner. `init` it with its config, then hand `runner()` to a command; it lives as long as the command. `deinit` frees what the
/// last request kept.
pub const Local = struct {
    config: Config,
    /// The request `begin` opened; null before the first and after `deinit`.
    req: ?*request.Req = null,

    pub fn init(config: Config) Local {
        return .{ .config = config };
    }

    /// Frees what the last request kept: its plan, its keys and its providers. What a call returned is the caller's.
    pub fn deinit(l: *Local) void {
        if (l.req) |r| r.destroy();
        l.req = null;
    }

    pub fn runner(l: *Local) runner_mod.Runner {
        return .{ .ctx = l, .vtable = &vtable };
    }

    const vtable = runner_mod.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .end = end, .report = report };

    fn of(ctx: *anyopaque) *Local {
        return @ptrCast(@alignCast(ctx));
    }

    /// The request `begin` opened, or `error.NoRequest`.
    fn open(l: *Local) error{NoRequest}!*request.Req {
        return l.req orelse error.NoRequest;
    }

    fn begin(ctx: *anyopaque, a: Allocator, rq: *const runner_mod.Request) anyerror![]const u8 {
        const l = of(ctx);
        l.deinit();
        l.req = try request.Req.create(&l.config, rq);
        return a.dupe(u8, l.config.request.name);
    }

    fn build(ctx: *anyopaque, a: Allocator, pattern: runner_mod.Pattern) anyerror!runner_mod.Batch {
        const r = try of(ctx).open();
        return r.build(a, pattern, r.verb != .@"test");
    }

    fn testPattern(ctx: *anyopaque, a: Allocator, pattern: runner_mod.Pattern) anyerror!runner_mod.Tested {
        return (try of(ctx).open()).testPattern(a, pattern);
    }

    fn end(ctx: *anyopaque, _: Allocator) anyerror!void {
        return (try of(ctx).open()).end();
    }

    fn report(ctx: *anyopaque, a: Allocator) anyerror![]const u8 {
        return (try of(ctx).open()).report(a);
    }
};
