//! `buildrules job-build`: the target job (engine/job/target_job.zig) as a command. It builds one configured target at a tree into a
//! store, or finds its result there, and says which on stdout; a caller (a runner here, or the farm's job service) runs one per target.
//!
//! The command runs the actions that run in-process (writes, copies, directories of links) itself, and a `run` action not found in the
//! action cache in the sandbox (engine/sandbox, through the bridge of sandbox_bridge.zig, whose scratch directory is `.run` in a directory
//! store; over an S3 front, which keeps none, such an action is refused with exit 1, naming it).
//! It holds no table of providers: it reads the providers of each dependency by analysing the dependency itself, with the key `--dep`
//! gives for it (engine/client/analyses.zig), and a dependency that cannot be analysed so, or whose key is not the one given, is refused
//! with exit 1, naming it.
//!
//! A `download_file` action is fetched by the engine's `fetch` module (engine/fetch/fetch.zig) through its `Client`: its action record found
//! in the store with its blob is the answer and no request is made; else one GET, the bytes checked against every pin and stored as the
//! blob of their SHA-256, then the record written. A download refused (a pin or size that does not match, a status other than 200, a
//! connection the network refuses) stores nothing and is exit 1, naming the action and its URL, then saying what was refused. The command
//! keeps no list of hosts: where the job may connect is the rule of the network it runs on.
//!
//! The store is a directory, or an S3 front over HTTP (job_store.zig, which opens it and says what a failed call of it was).
//!
//! With `--request ID` the job writes its events (engine/events/docs/events.md) to the request's log in the store, under the job id the
//! key's hexadecimal, stamped with this machine's clock; `buildrules log ID` reads them.

const std = @import("std");
const ctxm = @import("ctx.zig");
const local_host = @import("local_host.zig");
const sandbox_bridge = @import("sandbox_bridge.zig");
const client = @import("client");
const job_store = @import("job_store.zig");
const job = @import("job");
const events = @import("events");
const fetch = @import("fetch");
const tree = @import("query").tree;
const target_job = job.target_job;
const Ctx = ctxm.Ctx;

const exit_job = job_store.exit_job;

pub const usage_text =
    \\usage: buildrules job-build --tree DIR STORE --target LABEL --platform LABEL
    \\                            --principal NAME --class trusted|untrusted --key HEX
    \\                            [--dep 'LABEL=HEX']... [--trunk HEX] [--engine VERSION]
    \\                            [--dynamic-max-rounds N] [--request ID]
    \\STORE is --store DIR, or --endpoint URL --bucket NAME [--credentials-file FILE [--region NAME]]
    \\
    \\Builds the target LABEL, configured for the platform, at the tree DIR (RULES.toml at its root) into the store STORE,
    \\or finds its result there: the result record under the key HEX, which the caller made for it. Prints one line:
    \\  hit HEX NAMESPACE      the record was there: nothing was evaluated or run
    \\  built HEX NAMESPACE written|existed ran N
    \\                         the target was built; HEX is the digest of its record (existed: another job stored
    \\                         the record first, and that one is the answer); N actions ran
    \\and, with --trunk (the digest of the target's record at the trunk's base), `cutoff yes` or `cutoff no`: whether
    \\the record is the same bytes, so the targets that depend on it keep their keys.
    \\
    \\  --tree DIR          the repository at the tree to build
    \\  --store DIR         the store: a directory with the store's layout
    \\  --endpoint URL      the store: an S3 front, http://HOST[:PORT] or https://HOST[:PORT], with the same layout
    \\  --bucket NAME       the bucket of the front the store is in
    \\  --credentials-file FILE
    \\                      the access key that signs the requests to the front: a JSON object with access_key_id and
    \\                      secret_access_key, or two lines, the id and then the secret (without it: anonymous requests)
    \\  --region NAME       the region the requests are signed for (default us-east-1)
    \\  --target LABEL      the target to build, e.g. //pkg:name
    \\  --platform LABEL    the platform it is configured for
    \\  --principal NAME    who asked for the job (lowercase letters, digits, - _ .)
    \\  --class CLASS       trusted: read and write the shared namespace; untrusted: write the principal's private
    \\                      namespace and read it, then the shared one
    \\  --key HEX           the target's key (64 hexadecimal digits); the job refuses another
    \\  --dep 'LABEL=HEX'   the key of a dependency, by its configured label; one for each dependency
    \\  --trunk HEX         the digest of the target's record at the trunk's base
    \\  --engine VERSION    the engine's version in the key (default: this program's)
    \\  --dynamic-max-rounds N
    \\                      the most rounds of dynamic steps the job runs (at least 1; default 1000): a round
    \\                      runs each step whose inputs are made, and more refuse the build
    \\  --request ID        write the job's events to the log of the request ID in the store, under the job id
    \\                      HEX (`buildrules log ID` prints them); ID is lowercase letters, digits, - _ .
    \\
    \\A dynamic step that cannot run (a file it reads has no bytes in the store) stops the build: each step not run
    \\and what it waits for, and each action not run, are printed, and no result is stored.
    \\
    \\Every write to the store is create-only. A blob or folder record already in a front must hold the same bytes, or the
    \\job stops (exit 4), naming it; a result or action record already under its key stays, and is the answer.
    \\
    \\Exit codes: 0 built or found, 1 the build failed (a failed action's log digests are printed) or was refused,
    \\2 usage (a key that is not the target's too), 3 a call of the store failed (retry), 4 any other error, such as an
    \\object the store gave that is not one, or a front that refused the access key or the request (not a retry).
;

/// The flags, as given.
const Flags = struct {
    tree: ?[]const u8 = null,
    store: job_store.Flags = .{},
    target: ?[]const u8 = null,
    platform: ?[]const u8 = null,
    principal: ?[]const u8 = null,
    class: ?[]const u8 = null,
    key: ?[]const u8 = null,
    trunk: ?[]const u8 = null,
    engine: ?[]const u8 = null,
    rounds: ?[]const u8 = null,
    request: ?[]const u8 = null,
    deps: std.ArrayList(target_job.DepKey) = .empty,
};

pub fn run(ctx: *Ctx, argv: []const []const u8, version: []const u8) u8 {
    var network = fetch.Client.init(ctx.a);
    defer network.deinit();
    return runWith(ctx, argv, version, null, local_host.systemClock(), network.interface());
}

/// `run` with the sandbox `sandbox` (null: the bridge to the process sandbox over the store), the clock of the events `clock` and the
/// network of the downloads `http`, which the tests give.
pub fn runWith(ctx: *Ctx, argv: []const []const u8, version: []const u8, sandbox: ?job.executor.Sandbox, clock: events.writer.Clock, http: fetch.Http) u8 {
    var ar = std.heap.ArenaAllocator.init(ctx.a);
    defer ar.deinit();
    const a = ar.allocator();
    var f: Flags = .{};
    const slots = [_]Slot{
        .{ "--tree", &f.tree },           .{ "--target", &f.target }, .{ "--platform", &f.platform },
        .{ "--principal", &f.principal }, .{ "--class", &f.class },   .{ "--key", &f.key },
        .{ "--trunk", &f.trunk },         .{ "--engine", &f.engine },
        .{ "--store", &f.store.dir },
        .{ "--endpoint", &f.store.endpoint },
        .{ "--bucket", &f.store.bucket },
        .{ "--region", &f.store.region },
        .{ "--credentials-file", &f.store.credentials_file },
        .{ target_job.max_rounds_flag, &f.rounds },
        .{ "--request", &f.request },
    };
    var i: usize = 0;
    args: while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        const is_dep = std.mem.eql(u8, arg, "--dep");
        if (!is_dep and !known(&slots, arg)) return usage(ctx, "unknown argument {s}", .{arg});
        if (i + 1 == argv.len) return usage(ctx, "{s} needs a value", .{arg});
        i += 1;
        if (is_dep) {
            const value = argv[i];
            const eq = std.mem.lastIndexOfScalar(u8, value, '=') orelse return usage(ctx, "--dep {s}: give LABEL=HEX", .{value});
            const k = hexKey(value[eq + 1 ..]) orelse return usage(ctx, "--dep {s}: the key is not 64 hexadecimal digits", .{value});
            f.deps.append(a, .{ .label = value[0..eq], .key = k }) catch return outOfMemory(ctx);
            continue :args;
        }
        for (slots) |s| {
            if (!std.mem.eql(u8, arg, s[0])) continue;
            if (s[1].* != null) return usage(ctx, "{s} given twice", .{arg});
            s[1].* = argv[i];
        }
    }
    if (f.store.wrong()) |why| return usage(ctx, "{s}", .{why});
    // The first six are required.
    for (slots[0..6]) |s| if (s[1].* == null) return usage(ctx, "{s} is required", .{s[0]});
    const class = std.meta.stringToEnum(target_job.Class, f.class.?) orelse return usage(ctx, "--class {s}: trusted or untrusted", .{f.class.?});
    const principal = target_job.Principal.init(f.principal.?) catch return usage(ctx, "--principal {s}: lowercase letters, digits, -, _ and ., not first .", .{f.principal.?});
    const expected = hexKey(f.key.?) orelse return usage(ctx, "--key {s}: not 64 hexadecimal digits", .{f.key.?});
    const trunk: ?target_job.Digest = if (f.trunk) |x| hexKey(x) orelse return usage(ctx, "--trunk {s}: not 64 hexadecimal digits", .{x}) else null;
    const rounds: u32 = if (f.rounds) |x| roundsOf(x) orelse return usage(ctx, "{s} {s}: not a number of at least 1", .{ target_job.max_rounds_flag, x }) else target_job.default_max_rounds;
    const request: ?events.writer.Id = if (f.request) |x| events.writer.Id.init(x) catch return usage(ctx, "--request {s}: lowercase letters, digits, -, _ and ., not first .", .{x}) else null;

    var tree_dir = ctx.dir.openDir(f.tree.?, .{}) catch |e| return ctx.fail("job-build: cannot open the tree {s}: {s}", .{ f.tree.?, @errorName(e) });
    defer tree_dir.close();
    const root = tree_dir.realpathAlloc(a, ".") catch |e| return ctx.fail("job-build: cannot resolve the tree {s}: {s}", .{ f.tree.?, @errorName(e) });
    var opened = switch (job_store.open(ctx, a, f.store)) {
        .opened => |o| o,
        .exit => |code| return code,
    };
    defer opened.deinit();
    var files = tree.DirTree.init(tree_dir);
    // The job's store errors are told apart from its other errors by whether a call of the store failed.
    var watch: job.store_watch.StoreWatch = .{ .inner = opened.store() };
    // A directory store keeps the sandbox's scratch directory, `.run` in it; an S3 front keeps none, so over one a process does not run.
    const scratch: ?[]const u8 = switch (opened) {
        .dir => |*d| scratch: {
            // A store whose path cannot be resolved is one that cannot be opened: the store's exit 3, as one that is missing.
            const store_root = d.dir.realpathAlloc(a, ".") catch |e| {
                ctx.err.print("buildrules: job-build: cannot open the store {s}: {s}\n", .{ f.store.dir.?, @errorName(e) }) catch {};
                return job_store.exit_store;
            };
            break :scratch std.fs.path.join(a, &.{ store_root, local_host.scratch_name }) catch return outOfMemory(ctx);
        },
        .front => null,
    };
    var bridge: sandbox_bridge.Bridge = .{ .store = watch.store(), .scratch = scratch orelse "", .project_root = root };
    // The job's id in the request is its key; the events go through the same watch, so a store error writing one is exit 3 too.
    const job_id = std.fmt.bytesToHex(expected, .lower);
    var stream: events.Writer = .{ .store = watch.store(), .request = request orelse .{ .name = "" }, .job = .{ .name = &job_id }, .clock = clock };
    var fetcher: fetch.Fetch = .{ .http = http };
    var in: target_job.Inputs = .{
        .tree = files.tree(),
        .store = watch.store(),
        .target = f.target.?,
        .platform = f.platform.?,
        .who = .{ .principal = principal, .class = class },
        .expected = expected,
        .deps = f.deps.items,
        .trunk = trunk,
        .engine = f.engine orelse version,
        .project_root = root,
        .sandbox = sandbox orelse if (scratch != null) bridge.sandbox() else no_sandbox,
        .providers = undefined,
        .max_rounds = rounds,
        .events = if (request != null) &stream else null,
        .executor = .{ .fetcher = fetcher.fetcher() },
    };
    // The providers of a dependency are those its analysis gives; analysing it takes the same inputs, and the providers of its own.
    var analyses = client.analyses.Analyses.init(a, in);
    analyses.base.providers = analyses.providers();
    in.providers = analyses.providers();
    var failure: target_job.Failure = .{};
    const outcome = target_job.run(a, in, &failure) catch |e| switch (e) {
        error.OutOfMemory => return outOfMemory(ctx),
        error.SandboxFailed => {
            if (sandbox == null and scratch == null)
                return ctx.fail("job-build: action `{s}` runs a process, and over an S3 front there is no scratch directory to run it in (give --store DIR)", .{failure.action});
            const why = bridge.why();
            if (why.len == 0) return ctx.fail("job-build: action `{s}` could not run its process in the sandbox", .{failure.action});
            return ctx.fail("job-build: action `{s}` could not run its process in the sandbox: {s}", .{ failure.action, why });
        },
        else => {
            if (watch.err != null) return opened.failed(ctx, e, failure.step);
            ctx.err.print("buildrules: job-build: the job failed ({s}), at the step {s}\n", .{ @errorName(e), failure.step }) catch {};
            return exit_job;
        },
    };
    switch (outcome) {
        .hit => |h| {
            ctx.say("hit {s} {s}", .{ &std.fmt.bytesToHex(h.digest, .lower), namespaceText(a, h.namespace) });
            sayCutoff(ctx, h.cutoff);
            return ctxm.exit_ok;
        },
        .built => |b| {
            ctx.say("built {s} {s} {s} ran {d}", .{ &std.fmt.bytesToHex(b.digest, .lower), namespaceText(a, b.namespace), @tagName(b.put), b.ran });
            sayCutoff(ctx, b.cutoff);
            return ctxm.exit_ok;
        },
        .failed => |x| {
            const status = switch (x.status) {
                .exited => |c| std.fmt.allocPrint(a, "exited {d}", .{c}),
                .signaled => |s| std.fmt.allocPrint(a, "was killed by signal {d}", .{s}),
                .timed_out => std.fmt.allocPrint(a, "ran out of time", .{}),
            } catch return outOfMemory(ctx);
            return ctx.fail("job-build: action `{s}` {s}; its log: stdout {s} ({d} bytes), stderr {s} ({d} bytes)", .{
                x.action,                                   status,        &std.fmt.bytesToHex(x.stdout.sha256, .lower), x.stdout.size,
                &std.fmt.bytesToHex(x.stderr.sha256, .lower), x.stderr.size,
            });
        },
        .pending => |p| {
            for (p.steps) |s| ctx.err.print("buildrules: job-build: dynamic step {d} ({s} {s}) waits for {s}\n", .{ s.index, s.module, s.function, s.waits }) catch {};
            for (p.deferred) |x| ctx.err.print("buildrules: job-build: action `{s}` has not run\n", .{x}) catch {};
            return ctx.fail("job-build: the target's dynamic steps cannot all run: no result was stored", .{});
        },
        .refused => |r| {
            if (r.kind == .key_mismatch) return ctx.usage("job-build: {s}", .{r.message});
            // A refused download says what it refused (its pin, its size, its status), after the action and its URL.
            if (fetcher.why.len != 0) return ctx.fail("job-build: {s}\nbuildrules: job-build: {s}", .{ r.message, fetcher.why });
            return ctx.fail("job-build: {s}", .{r.message});
        },
    }
}

/// The decimal `text` as a number of rounds: at least 1, and fitting; else null.
fn roundsOf(text: []const u8) ?u32 {
    const n = std.fmt.parseUnsigned(u32, text, 10) catch return null;
    return if (n == 0) null else n;
}

/// A flag that takes one value: its name, and where the value goes.
const Slot = struct { []const u8, *?[]const u8 };

/// The sandbox over an S3 front: none. A `run` action that must run fails with `error.NoSandbox`, which the job gives as
/// `error.SandboxFailed`.
const no_sandbox: job.executor.Sandbox = .{ .ctx = undefined, .vtable = &.{ .run = noRun } };

fn noRun(_: *anyopaque, _: std.mem.Allocator, _: job.executor.Request) anyerror!job.executor.Finished {
    return error.NoSandbox;
}

fn known(slots: []const Slot, arg: []const u8) bool {
    for (slots) |s| if (std.mem.eql(u8, arg, s[0])) return true;
    return false;
}

fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) u8 {
    ctx.err.print("buildrules: job-build: " ++ fmt ++ "\n{s}\n", args ++ .{usage_text}) catch {};
    return ctxm.exit_usage;
}

fn outOfMemory(ctx: *Ctx) u8 {
    return ctx.fail("job-build: out of memory", .{});
}

fn sayCutoff(ctx: *Ctx, cutoff: ?bool) void {
    const c = cutoff orelse return;
    ctx.say("cutoff {s}", .{if (c) "yes" else "no"});
}

/// `shared`, or `private/<principal>`.
fn namespaceText(a: std.mem.Allocator, ns: target_job.Namespace) []const u8 {
    return switch (ns) {
        .shared => "shared",
        .private => |p| std.fmt.allocPrint(a, "private/{s}", .{p.name}) catch "private",
    };
}

/// The 32 bytes of 64 hexadecimal digits, or null.
fn hexKey(text: []const u8) ?target_job.Digest {
    var d: target_job.Digest = undefined;
    if (text.len != 2 * d.len) return null;
    _ = std.fmt.hexToBytes(&d, text) catch return null;
    return d;
}
