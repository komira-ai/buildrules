//! The farm runner: a `runner.Runner` that sends the build of each target to the farm as one jobscheduler job, and reads its result
//! back by the job's id, the target's key and the namespace of its record. The client holds no state of its own: what a request has built
//! is in the store and in the jobs of the farm, so a client that dies is replaced by one given the same request id, which finds what is
//! done and goes on.
//!
//! A pattern is built in waves (waves.zig): every target it names and every target they depend on, wave 0 first. For each target of a
//! wave, in order:
//!
//! 1. **Skip.** A target with a dependency that failed or was skipped is skipped, `skipped (dependency failed)`. With the request not
//!    keeping going (`--no-keep-going`), once a target failed no later job is sent and the targets not sent are skipped, `skipped (an
//!    earlier target failed)`.
//! 2. **Key.** The target's key is made by the `Keyer` from the keys of its dependencies, each already built or found (`JobKeyer`
//!    analyses the target here, as the job would: engine/job's `finalKey`). With early cutoff, a dependency built again to the same
//!    record leaves the key as it was. A target the keyer refuses fails with the keyer's message.
//! 3. **Probe.** The result record under the key (engine/store's `get_target_result`, in the namespaces who runs the request reads) is
//!    the answer when the store holds it: `hit`, and no job is sent.
//! 4. **Submit.** Otherwise the target's input list is stored: the files its key read (engine/job's `Reads`: its sources, and the build
//!    files, package files and `.bzl` files that loading it reads) and the outputs of its dependencies, no other target's
//!    (engine/job's input_paths.zig, engine/store's `inputTree`). Then one job is sent: its command `buildrules job-build` for the target
//!    at that tree, mounted read-only from the store, with the key and each dependency's key, its cores and memory from the target's
//!    weight when the keyer gives one, else sized by the farm from the history of the target's jobs (`JobKeyer` gives none yet). At most
//!    `Config.width` jobs of a request are on the farm at once. Two requests that build one key in one namespace send one job: the spec
//!    is the same bytes from both, the gateway answers a second submit of the same id and spec with the first job, and a second submit of
//!    the id with another spec (an input list with other bytes, where the key is the same) is answered `job-id-conflict`, which is the
//!    same job too. Only a submit is sent again when the farm does not answer, `Config.submit_tries` times in all. A dependency's output
//!    the list cannot hold (a link, an empty directory) fails the target.
//! 5. **Result.** Each job on the farm is asked for its result every `Config.poll_ms`, until it ended. `job-build`'s line on stdout says
//!    whether it found the record (`hit`) or built it (`ran`); exit 1 or 2 fails the target with the job's stderr. A job that ends in an
//!    error of the store (exit 3), is lost, does not start or is cancelled by another is sent again under the id
//!    `<key>-<namespace>-<tag>-<n>` (the tag from the request id, n the attempt), `Config.attempts` times in all; then the target fails.
//!
//! **Cancel.** The caller's cancel flag (the command's ^C) is read before each target, before each submit and after each pause. Once it
//! is set, each job of the request on the farm is cancelled, no other job is sent, and the call fails with `error.Cancelled`.
//!
//! **Ids.** A target's first job is `<key>-<namespace>`: the key's hexadecimal and the namespace of the record the job writes, `shared`,
//! or `p` and 14 characters of the principal's SHA-256 in URL-safe base64 for the principal's own (a principal's name may be longer than
//! an id has room for). Two principals that build one key in their own namespaces so have a job each, and each reads its own. An id is at
//! most 100 letters, digits, `-` and `_`, what the farm takes. The key alone is 64 bytes, so a job runs with no live log on the farm (the
//! gateway keeps one for an id of 63 bytes at most); its result and the request's log are read as for any job.
//!
//! **Events.** The runner writes the request's log (engine/events): the client's stream (the request's start, each target skipped, the
//! request's end) and, for each target sent or found, a stream under its key (the job's start, a hit, and how it finished), so
//! `buildrules log` and the build report read a farm request as any other. The job itself is not told the request: its spec holds nothing
//! that differs from one request to another.
//!
//! **Errors.** A call that fails with an error is the farm's or the store's own (the runner contract): `error.Farm*` names it and
//! `Farm.message` says what it was. A target that fails is a `Built` of status `failed`, not an error.
//!
//! The farm's services are named here and in farm_http.zig only (engine/README.md, "The farm is named in two places only").

const std = @import("std");
const runner_api = @import("runner");
const events = @import("events");
const query = @import("query");
const job = @import("job");
const engine_store = @import("store");
const graph = @import("buck2_graph").graph;
pub const http = @import("farm_http.zig");
pub const waves = @import("waves.zig");

const Allocator = std.mem.Allocator;
const ObjectStore = graph.ObjectStore;
const target_job = job.target_job;
const records = engine_store.records;
const evt = events.record;

/// A SHA-256 digest: a target's key, or a record's.
pub const Digest = [32]u8;
/// Who runs the request: the principal and whether it is trusted.
pub const Who = target_job.Who;
/// A dependency's configured label and key, as a job is given it.
pub const DepKey = target_job.DepKey;
/// One call of the farm's gateway (farm_http.zig).
pub const Transport = http.Transport;

/// A target's key, as the keyer made it.
pub const Key = struct {
    /// The configured label of the target: what its dependents name it by (`DepKey.label`).
    label: []const u8,
    digest: Digest,
    /// The cores its heaviest action asks for (its `weight`); null when the keyer does not know, and the farm sizes the job from the
    /// history of the target's jobs (its `historyKey`).
    cores: ?u32 = null,
    /// What the target's job reads: its input tree is made from it. Read only for a target whose job is sent.
    reads: target_job.Reads = .{},
};

/// A target's key, or why it cannot be made.
pub const Keyed = union(enum) { key: Key, refused: []const u8 };

/// Makes the key of a target (`cell//package:name`) from the keys of its dependencies.
pub const Keyer = struct {
    ctx: *anyopaque,
    key_fn: *const fn (ctx: *anyopaque, a: Allocator, target: []const u8, deps: []const DepKey) anyerror!Keyed,

    /// The key of `target`, made in `a`; an error is the keyer's own (its store's), not the target's.
    pub fn key(k: Keyer, a: Allocator, target: []const u8, deps: []const DepKey) anyerror!Keyed {
        return k.key_fn(k.ctx, a, target, deps);
    }
};

/// The keyer that analyses a target here as its job would (engine/job's `finalKey`): `inputs` holds the tree, the store, the platform,
/// who runs the request and the engine; the target and its dependencies' keys are each call's.
pub const JobKeyer = struct {
    inputs: target_job.Inputs,

    /// This keyer, as the runner takes it.
    pub fn keyer(k: *JobKeyer) Keyer {
        return .{ .ctx = k, .key_fn = keyOf };
    }

    fn keyOf(ctx: *anyopaque, a: Allocator, target: []const u8, deps: []const DepKey) anyerror!Keyed {
        const k: *JobKeyer = @ptrCast(@alignCast(ctx));
        var in = k.inputs;
        in.target = target;
        in.deps = deps;
        var failure: target_job.Failure = .{};
        return switch (try target_job.finalKey(a, in, &failure)) {
            .key => |x| .{ .key = .{ .label = x.label, .digest = x.digest, .reads = x.reads } },
            .refused => |r| .{ .refused = r.message },
        };
    }
};

/// Waits between two rounds of asking the farm.
pub const Pause = struct {
    ctx: *anyopaque,
    wait_fn: *const fn (ctx: *anyopaque, ms: u32) void,

    /// Waits about `ms` milliseconds.
    pub fn wait(p: Pause, ms: u32) void {
        p.wait_fn(p.ctx, ms);
    }
};

var no_ctx: u8 = 0;

/// The pause of a program: the thread sleeps.
pub fn sleeping() Pause {
    return .{ .ctx = &no_ctx, .wait_fn = sleep };
}

fn sleep(_: *anyopaque, ms: u32) void {
    std.Thread.sleep(@as(u64, ms) * std.time.ns_per_ms);
}

/// How the farm runs the jobs of a request: the caller's, from its command line.
pub const Config = struct {
    /// Who runs the request: the job's `--principal` and `--class` (trusted reads and writes the shared namespace).
    who: Who,
    /// The image the job runs in, pinned by digest (`NAME@sha256:<hex>`).
    image: []const u8,
    /// The absolute path of `buildrules` in the image.
    program: []const u8,
    /// The node-local provider that mounts the tree from the store (the farm's `mount-provider.<name>`).
    provider: []const u8,
    /// Where the job sees the tree.
    tree_path: []const u8 = "/work/tree",
    /// The store the job reads and writes (`job-build --store`).
    store_path: []const u8,
    /// A directory of the host mounted read-write at `store_path`; none when the image has the store there.
    store_host: ?[]const u8 = null,
    /// The engine's version (`job-build --engine`), the keyer's.
    engine: []const u8,
    /// The platform when the request names none.
    platform: ?[]const u8 = null,
    /// The hosts a job may run on: their operating system, `arch`, and the ISA level at least (none: any).
    system: []const u8 = "linux",
    arch: []const u8 = "x86_64",
    isa_level: ?[]const u8 = null,
    /// The memory a job asks for each core it asks for.
    memory_per_core: u64 = 2 << 30,
    /// The longest a job runs.
    wall_seconds: u64 = 3600,
    /// The most jobs of the request on the farm at once (0 is taken as 1).
    width: u32 = 64,
    /// The pause between two rounds of asking for results, and between two tries of a submit.
    poll_ms: u32 = 2000,
    /// How many times a submit is sent when the farm does not answer it (a failed connection, 500 or 503).
    submit_tries: u32 = 3,
    /// How many jobs a target is sent as when its job ends in an error of the store (exit 3), is lost, fails to start or is cancelled
    /// by another.
    attempts: u32 = 3,
    /// The id of the request to continue; none: a new request, its id made from the tree and the clock.
    request: ?[]const u8 = null,
};

/// What the runner reads and writes through: the farm's gateway, the store, the build graph at the tree, the keyer, the clock events
/// are stamped with, the pause, and the flag the caller sets to cancel.
pub const Seams = struct {
    transport: Transport,
    store: ObjectStore,
    view: query.GraphView,
    keyer: Keyer,
    clock: events.writer.Clock,
    pause: Pause,
    cancel: ?*const std.atomic.Value(bool) = null,
};

/// The reason a target with a dependency that failed or was skipped is skipped.
pub const reason_dependency = "skipped (dependency failed)";
/// The reason a target is skipped when the request does not keep going and a target failed.
pub const reason_stopped = "skipped (an earlier target failed)";

/// The runner: `init` it with the config and the seams, and hand `runner()` to the command.
pub const Farm = struct {
    config: Config,
    seams: Seams,
    /// What the last error of the farm's own was about, allocated from the request's allocator.
    message: []const u8 = "",
    a: Allocator = undefined,
    begun: ?Begun = null,
    /// Each target answered in the request, by label, so a later pattern does not build it again.
    known: std.StringHashMapUnmanaged(Answer) = .empty,
    client: events.Writer = undefined,
    started: bool = false,
    ended: bool = false,
    /// A target of the request failed and the request does not keep going: no later target, of any pattern, is sent.
    stopped: bool = false,

    const Begun = struct {
        id: events.writer.Id,
        platform: []const u8,
        keep_going: bool,
        /// The digest of the root record of the tree the request builds.
        tree: Digest,
        /// The namespace of the records the request's jobs write, as a part of their ids.
        space: []const u8,
        /// The tag of the ids of a target's second and later jobs.
        tag: [8]u8,
    };

    /// A runner of no request yet.
    pub fn init(config: Config, seams: Seams) Farm {
        return .{ .config = config, .seams = seams };
    }

    /// The runner interface of `f`, which must not move while it is used.
    pub fn runner(f: *Farm) runner_api.Runner {
        return .{ .ctx = f, .vtable = &vtable };
    }

    const vtable = runner_api.Runner.VTable{ .begin = begin, .build = build, .testPattern = testPattern, .end = endOf, .report = report };

    fn cast(ctx: *anyopaque) *Farm {
        return @ptrCast(@alignCast(ctx));
    }

    /// Fails with `e`, `message` saying why.
    fn refuse(f: *Farm, e: anyerror, comptime fmt: []const u8, args: anytype) anyerror {
        return f.said(e, std.fmt.allocPrint(f.a, fmt, args));
    }

    /// Fails with `e`, `message` the text made for it; or with `error.OutOfMemory` when it could not be made. One function for every
    /// message `refuse` formats.
    fn said(f: *Farm, e: anyerror, text: Allocator.Error![]u8) anyerror {
        f.message = try text;
        return e;
    }

    fn begin(ctx: *anyopaque, a: Allocator, request: *const runner_api.Request) anyerror![]const u8 {
        const f = cast(ctx);
        f.a = a;
        if (request.verb == .@"test") return f.refuse(error.FarmVerbUnsupported, "the farm runs no tests yet", .{});
        if (request.config.len != 0)
            return f.refuse(error.FarmConfigUnsupported, "the farm's job takes no config keys yet: --config {s}", .{request.config[0].key});
        const root = request.tree orelse return f.refuse(error.FarmNeedsTree, "the farm builds a captured tree: give --tree", .{});
        const platform = if (request.platform) |p| try p.text(a) else f.config.platform orelse
            return f.refuse(error.FarmNeedsPlatform, "the farm needs the target platform: give --platform", .{});
        const name = f.config.request orelse try std.fmt.allocPrint(a, "{s}-{d}", .{ hex(root)[0..16], f.seams.clock.now() });
        const id = events.writer.Id.init(name) catch
            return f.refuse(error.FarmBadRequest, "the request id {s} is not lowercase letters, digits, - _ and ., not first .", .{name});
        try f.checkTree(a, root);
        var tag_digest: Digest = undefined;
        std.crypto.hash.sha2.Sha256.hash(id.name, &tag_digest, .{});
        f.client = .{ .store = f.seams.store, .request = id, .job = .{ .name = events.writer.client_job }, .clock = f.seams.clock };
        f.begun = .{ .id = id, .platform = platform, .keep_going = request.keep_going, .tree = root, .space = try idSpace(a, f.config.who.namespace()), .tag = hex(tag_digest)[0..8].* };
        return id.name;
    }

    /// Refuses a tree whose root record `root` the store lacks or holds damaged.
    fn checkTree(f: *Farm, a: Allocator, root: Digest) anyerror!void {
        const store = f.seams.store;
        const key = engine_store.tstr.keyOf(root);
        const bytes = store.get(a, &key) catch |e| {
            if (e == error.NotFound) return f.refuse(error.FarmTreeMissing, "the store holds no tree {s}", .{&hex(root)});
            return e;
        };
        _ = engine_store.tstr.parse(a, bytes) catch |e| {
            if (e == error.OutOfMemory) return e;
            return f.refuse(error.FarmTreeUnreadable, "the root record of the tree {s} cannot be read: {s}", .{ &hex(root), @errorName(e) });
        };
    }

    fn build(ctx: *anyopaque, a: Allocator, pattern: runner_api.Pattern) anyerror!runner_api.Batch {
        const f = cast(ctx);
        const b = f.begun orelse return error.FarmNotBegun;
        var failure: query.graph.Failure = .{};
        const p = waves.plan(a, f.seams.view, pattern, &failure) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.QueryFailed => {
                const built = try a.alloc(runner_api.Built, 1);
                built[0] = .{ .label = try pattern.text(a), .status = .failed, .message = try std.mem.join(a, ": ", failure.chain) };
                return .{ .targets = built };
            },
        };
        if (!f.started) {
            try f.client.emit(a, .{ .request_start = .{ .targets = p.targets.len } });
            f.started = true;
        }
        var r: Run = .{
            .f = f,
            .a = a,
            .b = b,
            .plan = p,
            .answers = try a.alloc(?Answer, p.targets.len),
        };
        @memset(r.answers, null);
        try f.known.ensureUnusedCapacity(f.a, @intCast(p.targets.len));
        r.all() catch |e| {
            if (e == error.Cancelled) try f.end(a);
            return e;
        };
        const built = try a.alloc(runner_api.Built, p.named.len);
        for (p.named, built) |i, *x| {
            const ans = r.answers[i].?;
            const label = switch (pattern) {
                .target => |l| try l.text(a),
                else => p.targets[i].label,
            };
            x.* = .{ .label = label, .status = ans.status, .message = ans.message };
        }
        return .{ .targets = built, .jobs = r.jobs };
    }

    fn testPattern(ctx: *anyopaque, a: Allocator, _: runner_api.Pattern) anyerror!runner_api.Tested {
        const f = cast(ctx);
        f.a = a;
        return f.refuse(error.FarmVerbUnsupported, "the farm runs no tests yet", .{});
    }

    fn report(ctx: *anyopaque, a: Allocator) anyerror![]const u8 {
        const f = cast(ctx);
        const b = f.begun orelse return error.FarmNotBegun;
        try f.end(a);
        var fo = events.Follower.init(a, f.seams.store, b.id);
        _ = try fo.poll();
        return events.report.render(a, f.seams.store, &fo);
    }

    /// The runner interface's `end`: the command calls it once every pattern was handed in.
    fn endOf(ctx: *anyopaque, a: Allocator) anyerror!void {
        return cast(ctx).end(a);
    }

    /// Writes the request's end to its log, once: what `report` does first, and what the runner interface's `end` does.
    pub fn end(f: *Farm, a: Allocator) anyerror!void {
        if (f.begun == null or f.ended) return;
        try f.client.emit(a, .request_end);
        f.ended = true;
    }
};

/// How a target of the request ended.
const Answer = struct {
    status: runner_api.Status,
    /// Its key, when it was found or built.
    key: ?Key = null,
    message: []const u8 = "",
};

/// A job of the farm for one target.
const Pending = struct {
    index: u32,
    key: Key,
    deps: []const DepKey,
    /// The key of its input list in the store, the ref of its job's mount.
    tree_ref: []const u8,
    /// The target's stream of events, under its key.
    stream: events.Writer,
    attempt: u32 = 1,
    /// The id of its current job.
    id: []const u8 = "",
    /// Whether its stream has the job's start.
    started: bool = false,
};

/// What the farm answers for a job.
const Poll = enum { running, retry, done };

/// One pattern's build.
const Run = struct {
    f: *Farm,
    a: Allocator,
    b: Farm.Begun,
    plan: waves.Plan,
    answers: []?Answer,
    jobs: runner_api.Summary = .{},

    fn all(r: *Run) anyerror!void {
        const targets = r.plan.targets;
        var at: usize = 0;
        var wave: u32 = 0;
        while (wave < r.plan.waves) : (wave += 1) {
            var queue: std.ArrayList(Pending) = .empty;
            while (at < targets.len and targets[at].wave == wave) : (at += 1) {
                const i: u32 = @intCast(at);
                try r.checkCancel(queue.items[0..0]);
                if (r.f.known.get(targets[i].label)) |ans| {
                    r.answers[i] = ans;
                } else if (r.dependencyFailed(i)) {
                    try r.skip(i, reason_dependency);
                } else if (r.f.stopped) {
                    try r.skip(i, reason_stopped);
                } else if (try r.prepare(i)) |pending| {
                    try queue.append(r.a, pending);
                }
            }
            try r.drain(queue.items);
        }
    }

    fn dependencyFailed(r: *const Run, i: u32) bool {
        for (r.plan.targets[i].deps) |d| {
            const s = r.answers[d].?.status;
            if (s == .failed or s == .skipped) return true;
        }
        return false;
    }

    /// Records how target `i` ended; `build` made room in `known` for each target of the plan.
    fn answer(r: *Run, i: u32, ans: Answer) void {
        r.answers[i] = ans;
        r.f.known.putAssumeCapacity(r.plan.targets[i].label, ans);
        if (ans.status == .failed and !r.b.keep_going) r.f.stopped = true;
    }

    fn skip(r: *Run, i: u32, reason: []const u8) anyerror!void {
        try r.f.client.emit(r.a, .{ .skip = .{ .target = r.plan.targets[i].label, .reason = reason } });
        r.answer(i, .{ .status = .skipped });
    }

    /// Makes the key of target `i` and probes the store: the job to send, or null when the target is answered.
    fn prepare(r: *Run, i: u32) anyerror!?Pending {
        const f = r.f;
        const a = r.a;
        const t = r.plan.targets[i];
        const deps = try a.alloc(DepKey, t.deps.len);
        for (t.deps, deps) |d, *x| {
            const k = r.answers[d].?.key.?;
            x.* = .{ .label = k.label, .key = k.digest };
        }
        const keyed = f.seams.keyer.key(a, t.label, deps) catch |e| {
            if (e == error.OutOfMemory) return e;
            return f.refuse(e, "the key of {s} cannot be made: {s}", .{ t.label, @errorName(e) });
        };
        const k = switch (keyed) {
            .key => |k| k,
            .refused => |m| {
                // A target with no key has no stream of its own: the client's stream says why.
                try f.client.emit(a, .{ .skip = .{ .target = t.label, .reason = m } });
                r.answer(i, .{ .status = .failed, .message = m });
                return null;
            },
        };
        const name = try a.dupe(u8, &hex(k.digest));
        var pending: Pending = .{
            .index = i,
            .key = k,
            .deps = deps,
            .tree_ref = "",
            .stream = .{ .store = f.seams.store, .request = r.b.id, .job = .{ .name = name }, .clock = f.seams.clock },
        };
        const hit = try records.get_target_result(a, f.seams.store, f.config.who.namespace(), .{ .digest = k.digest, .final = true }) orelse {
            pending.tree_ref = try r.inputList(i, k) orelse return null;
            return pending;
        };
        try r.start(&pending);
        try pending.stream.emit(a, .{ .target_hit = .{ .result = hit.digest, .namespace = try namespaceText(a, hit.namespace) } });
        try pending.stream.emit(a, .{ .finish = .{ .outcome = .hit, .label = t.label, .result = hit.digest } });
        r.jobs.jobs += 1;
        r.jobs.cached += 1;
        r.answer(i, .{ .status = .hit, .key = k });
        return null;
    }

    /// The input list of the job of target `i`, whose key is `k`, stored create-only; its key. Null when the target's dependencies have an
    /// output the list cannot hold: the target failed.
    fn inputList(r: *Run, i: u32, k: Key) anyerror!?[]const u8 {
        const f = r.f;
        const a = r.a;
        const store = f.seams.store;
        const label = r.plan.targets[i].label;
        var why: job.input_paths.Refusal = .{};
        const x = job.input_paths.of(a, store, k.reads.validity, k.reads.outputs, &why) catch |e| {
            if (e != error.ExtraRefused) return e;
            const message = try std.fmt.allocPrint(a, "{s}: {s}", .{ label, why.message });
            try f.client.emit(a, .{ .skip = .{ .target = label, .reason = message } });
            r.answer(i, .{ .status = .failed, .message = message });
            return null;
        };
        var refusal: engine_store.input_tree.Refusal = .{};
        const list = engine_store.inputTree(a, store, r.b.tree, x.paths, x.extras, &refusal) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.StoreFailed => return refusal.store,
            else => {
                const what: []const u8 = switch (e) {
                    error.RecordMissing, error.RecordWrongDigest, error.RecordUnreadable => &refusal.key,
                    else => refusal.path,
                };
                return f.refuse(error.FarmTreeUnreadable, "the input list of {s} at the tree {s} cannot be made: {s} {s}", .{ label, &hex(r.b.tree), @errorName(e), what });
            },
        };
        _ = try records.put_blob(store, list.bytes);
        return try a.dupe(u8, &list.key);
    }

    /// Writes the job's start to the stream of `p`, once.
    fn start(r: *Run, p: *Pending) anyerror!void {
        if (p.started) return;
        const who = r.f.config.who;
        try p.stream.emit(r.a, .{ .job_start = .{
            .target = r.plan.targets[p.index].label,
            .platform = r.b.platform,
            .key = p.key.digest,
            .principal = who.principal.name,
            .trusted = who.class == .trusted,
        } });
        p.started = true;
    }

    /// Sends the jobs of `queue`, at most `Config.width` on the farm at once, and asks for their results until each ended.
    fn drain(r: *Run, queue: []Pending) anyerror!void {
        const f = r.f;
        var flight: std.ArrayList(Pending) = .empty;
        var next: usize = 0;
        while (true) {
            while (flight.items.len < @max(f.config.width, 1) and next < queue.len) : (next += 1) {
                const p = &queue[next];
                if (r.f.stopped) {
                    try r.skip(p.index, reason_stopped);
                    continue;
                }
                try r.checkCancel(flight.items);
                if (try r.submit(p)) try flight.append(r.a, p.*);
            }
            if (flight.items.len == 0) return;
            f.seams.pause.wait(f.config.poll_ms);
            try r.checkCancel(flight.items);
            var k: usize = 0;
            while (k < flight.items.len) {
                const p = &flight.items[k];
                switch (try r.poll(p)) {
                    .running => k += 1,
                    .retry => if (try r.submit(p)) {
                        k += 1;
                    } else {
                        _ = flight.orderedRemove(k);
                    },
                    .done => _ = flight.orderedRemove(k),
                }
            }
        }
    }

    /// Ends the stream of `p` with `fin` and records the target's answer, a job's.
    fn finish(r: *Run, p: *Pending, ans: Answer, fin: evt.Finish) anyerror!void {
        try p.stream.emit(r.a, .{ .finish = fin });
        r.jobs.jobs += 1;
        switch (ans.status) {
            .hit => r.jobs.cached += 1,
            .ran => r.jobs.ran += 1,
            else => r.jobs.failed += 1,
        }
        r.answer(p.index, ans);
    }

    fn fail(r: *Run, p: *Pending, message: []const u8, outcome: evt.Outcome) anyerror!void {
        try r.finish(p, .{ .status = .failed, .message = message }, .{ .outcome = outcome, .label = p.key.label, .message = message });
    }

    /// When the caller asked to cancel: cancels each job of `flight` and fails with `error.Cancelled`.
    fn checkCancel(r: *Run, flight: []Pending) anyerror!void {
        const flag = r.f.seams.cancel orelse return;
        if (!flag.load(.acquire)) return;
        const f = r.f;
        var refused: usize = 0;
        for (flight) |*p| {
            const path = try std.fmt.allocPrint(r.a, "/v1/jobs/{s}:cancel", .{p.id});
            const ok = if (f.seams.transport.call(r.a, .POST, path, "{}")) |resp| resp.status == 200 else |e| if (e == error.OutOfMemory) return e else false;
            if (!ok) refused += 1;
            try r.fail(p, "cancelled", .failed);
        }
        return f.refuse(error.Cancelled, "cancelled: {d} jobs on the farm were asked to stop, {d} of them did not answer", .{ flight.len, refused });
    }

    /// The id of the current job of `p`: `<key>-<namespace>`, then `<key>-<namespace>-<tag>-<attempt>`.
    fn jobId(r: *const Run, p: *const Pending) anyerror![]const u8 {
        if (p.attempt == 1) return std.fmt.allocPrint(r.a, "{s}-{s}", .{ p.stream.job.name, r.b.space });
        return std.fmt.allocPrint(r.a, "{s}-{s}-{s}-{d}", .{ p.stream.job.name, r.b.space, &r.b.tag, p.attempt });
    }

    /// Sends the job of `p`: true when it is on the farm, false when the farm refused it (the target failed).
    fn submit(r: *Run, p: *Pending) anyerror!bool {
        const f = r.f;
        try r.start(p);
        p.id = try r.jobId(p);
        const body = try r.spec(p);
        var tries: u32 = 0;
        while (true) {
            tries += 1;
            const again = tries < f.config.submit_tries;
            const resp = f.seams.transport.call(r.a, .POST, "/v1/jobs", body) catch |e| {
                if (e == error.OutOfMemory) return e;
                if (again) {
                    f.seams.pause.wait(f.config.poll_ms);
                    continue;
                }
                return f.refuse(error.FarmUnavailable, "the farm did not answer the submit of the job {s}: {s}", .{ p.id, @errorName(e) });
            };
            const code = try errorCode(r.a, resp.body);
            switch (resp.status) {
                200, 201 => return true,
                // The id is held by a job of another spec: the key and the namespace are the same, so it is the same build.
                409 => if (std.mem.eql(u8, code, "job-id-conflict")) return true,
                422 => {
                    try r.fail(p, try std.fmt.allocPrint(r.a, "the farm has no host for the job {s}: {s}", .{ p.id, code }), .refused);
                    return false;
                },
                500, 503 => {
                    if (again) {
                        f.seams.pause.wait(f.config.poll_ms);
                        continue;
                    }
                    return f.refuse(error.FarmUnavailable, "the farm answered {d} {s} to the submit of the job {s}", .{ resp.status, code, p.id });
                },
                else => {},
            }
            return f.refuse(error.FarmRefused, "the farm answered {d} {s} to the submit of the job {s}", .{ resp.status, code, p.id });
        }
    }

    /// Asks the farm for the result of the job of `p`.
    fn poll(r: *Run, p: *Pending) anyerror!Poll {
        const f = r.f;
        const a = r.a;
        const path = try std.fmt.allocPrint(a, "/v1/jobs/{s}/result", .{p.id});
        const resp = f.seams.transport.call(a, .GET, path, null) catch |e| {
            if (e == error.OutOfMemory) return e;
            return f.refuse(error.FarmUnavailable, "the farm did not answer for the job {s}: {s}", .{ p.id, @errorName(e) });
        };
        const code = try errorCode(a, resp.body);
        switch (resp.status) {
            200 => {},
            409 => if (std.mem.eql(u8, code, "not-finished")) return .running,
            // The id is held by a job this client cannot read (another client's, after a job-id-conflict), or the job was swept.
            404 => {
                try r.fail(p, try std.fmt.allocPrint(a, "the farm has no job {s} this client can read: {s}", .{ p.id, code }), .refused);
                return .done;
            },
            else => {},
        }
        if (resp.status != 200) return f.refuse(error.FarmRefused, "the farm answered {d} {s} for the job {s}", .{ resp.status, code, p.id });
        const res = parseResult(a, resp.body) catch |e| {
            if (e == error.OutOfMemory) return e;
            return f.refuse(error.FarmBadAnswer, "the farm's answer for the job {s} is not a job result: {s}", .{ p.id, @errorName(e) });
        };
        return r.settle(p, res);
    }

    /// What the result `res` of the job of `p` says.
    fn settle(r: *Run, p: *Pending, res: Result) anyerror!Poll {
        const a = r.a;
        const exit = res.exit_code;
        const retry: []const u8 = switch (res.state) {
            .succeeded, .failed => blk: {
                if (exit == null) {
                    if (res.state == .succeeded) return r.answerOf(p, res.stdout);
                    const why = try std.fmt.allocPrint(a, "the job {s} ended: {s} {s}", .{ p.id, res.reason, res.input_failure });
                    try r.fail(p, std.mem.trim(u8, why, " "), .failed);
                    return .done;
                }
                const code = exit.?;
                if (code == 0 and res.state == .succeeded) return r.answerOf(p, res.stdout);
                if (code == 3) break :blk "an error of the store";
                const err = std.mem.trim(u8, res.stderr, " \n");
                try r.fail(p, try std.fmt.allocPrint(a, "the job {s} exited {d}: {s}", .{ p.id, code, err }), .failed);
                return .done;
            },
            .lost => "lost",
            .failed_to_start => "not started",
            .cancelled => "cancelled",
        };
        if (p.attempt < r.f.config.attempts) {
            p.attempt += 1;
            return .retry;
        }
        try r.fail(p, try std.fmt.allocPrint(a, "the job {s} ended {s}, the last of {d} attempts", .{ p.id, retry, p.attempt }), .failed);
        return .done;
    }

    /// The answer `job-build` printed on stdout: `hit HEX NAMESPACE` or `built HEX NAMESPACE written|existed ran N`.
    fn answerOf(r: *Run, p: *Pending, stdout: []const u8) anyerror!Poll {
        const line = std.mem.trim(u8, std.mem.sliceTo(stdout, '\n'), " \r");
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const verb = words.next() orelse "";
        const digest = digestOf(words.next() orelse "");
        const hit = std.mem.eql(u8, verb, "hit");
        if (digest == null or (!hit and !std.mem.eql(u8, verb, "built"))) {
            try r.fail(p, try std.fmt.allocPrint(r.a, "the job {s} printed no answer of job-build: {s}", .{ p.id, line }), .failed);
            return .done;
        }
        var ran: u64 = 0;
        if (!hit) {
            _ = words.next();
            _ = words.next();
            if (words.next()) |w| if (std.mem.eql(u8, w, "ran")) {
                ran = std.fmt.parseInt(u64, words.next() orelse "", 10) catch 0;
            };
        }
        const ans: Answer = .{ .status = if (hit) .hit else .ran, .key = p.key };
        const outcome: evt.Outcome = if (hit) .hit else .built;
        const label = if (hit) r.plan.targets[p.index].label else p.key.label;
        try r.finish(p, ans, .{ .outcome = outcome, .label = label, .result = digest, .ran = ran });
        return .done;
    }

    /// The spec of the job of `p` (the gateway's `SubmitJobRequest`): the same bytes for the same key, input list, platform and config.
    fn spec(r: *const Run, p: *const Pending) Allocator.Error![]const u8 {
        const c = r.f.config;
        const a = r.a;
        const label = r.plan.targets[p.index].label;
        const head = [_][]const u8{
            "job-build",   "--tree",             c.tree_path, "--store",                 c.store_path, "--target", label, "--platform", r.b.platform,
            "--principal", c.who.principal.name, "--class",   @tagName(c.who.class), "--key",      p.stream.job.name,
        };
        const args = try a.alloc([]const u8, head.len + 2 * p.deps.len + 2);
        @memcpy(args[0..head.len], &head);
        for (p.deps, 0..) |d, i| {
            args[head.len + 2 * i] = "--dep";
            args[head.len + 2 * i + 1] = try std.fmt.allocPrint(a, "{s}={s}", .{ d.label, &hex(d.key) });
        }
        args[args.len - 2] = "--engine";
        args[args.len - 1] = c.engine;
        const mounts: [2]Mount = .{
            .{ .provider = .{ .provider = c.provider, .ref = p.tree_ref }, .target = c.tree_path, .mode = "MOUNT_MODE_READ_ONLY" },
            .{ .hostPath = c.store_host, .target = c.store_path, .mode = "MOUNT_MODE_READ_WRITE" },
        };
        const needs: ?Needs = if (p.key.cores) |cores| .{
            .cpuMillis = try std.fmt.allocPrint(a, "{d}", .{@as(u64, cores) * 1000}),
            .memoryBytes = try std.fmt.allocPrint(a, "{d}", .{@as(u64, cores) * c.memory_per_core}),
        } else null;
        // The hosts the job may run on, by the gateway's names, in this order.
        var constraints: std.json.ArrayHashMap([]const u8) = .{};
        try constraints.map.ensureTotalCapacity(a, 3);
        constraints.map.putAssumeCapacity("os", c.system);
        constraints.map.putAssumeCapacity("arch", c.arch);
        if (c.isa_level) |isa| constraints.map.putAssumeCapacity("isaLevel", isa);
        const body: Spec = .{
            .jobId = p.id,
            .image = c.image,
            .command = c.program,
            .args = args,
            .needs = needs,
            .constraints = constraints,
            .wallLimitSeconds = try std.fmt.allocPrint(a, "{d}", .{c.wall_seconds}),
            .historyKey = try std.fmt.allocPrint(a, "{s} job-build", .{label}),
            .mounts = mounts[0..if (c.store_host == null) 1 else 2],
        };
        return std.json.Stringify.valueAlloc(a, .{ .spec = body }, .{ .emit_null_optional_fields = false });
    }
};

/// The gateway's `JobSpec`, in its JSON names, its fields in the order they are written; a null field is left out.
const Spec = struct {
    jobId: []const u8,
    image: []const u8,
    command: []const u8,
    args: []const []const u8,
    /// Cores and memory, when the target's weight gives them; with none the farm sizes the job by `historyKey`. Numbers of 64 bits are
    /// strings in the gateway's JSON.
    needs: ?Needs,
    /// The operating system, `arch` and the ISA level at least (left out when the config names none).
    constraints: std.json.ArrayHashMap([]const u8),
    wallLimitSeconds: []const u8,
    labels: struct { class: []const u8 = "target" } = .{},
    historyKey: []const u8,
    mounts: []const Mount,
};

const Needs = struct { cpuMillis: []const u8, memoryBytes: []const u8 };

/// A mount of the job: the tree from the store's provider, read-only, or the store's directory on the host, read-write.
const Mount = struct {
    provider: ?struct { provider: []const u8, ref: []const u8 } = null,
    hostPath: ?[]const u8 = null,
    target: []const u8,
    mode: []const u8,
};

/// The terminal states of a job.
const State = enum { succeeded, failed, cancelled, lost, failed_to_start };

/// A job's result, as the gateway answers it.
const Result = struct {
    state: State,
    exit_code: ?i32,
    reason: []const u8,
    input_failure: []const u8,
    stdout: []const u8,
    stderr: []const u8,
};

const ResultAnswer = struct {
    result: struct {
        state: []const u8 = "",
        exitCode: ?i32 = null,
        reason: []const u8 = "",
        inputFailure: []const u8 = "",
        stdoutTail: []const u8 = "",
        stderrTail: []const u8 = "",
    },
};

/// The result of a job in the gateway's answer `body` (`{"result": {...}}`, the tails base64), allocated from `a`.
fn parseResult(a: Allocator, body: []const u8) !Result {
    const x = (try std.json.parseFromSliceLeaky(ResultAnswer, a, body, .{ .ignore_unknown_fields = true })).result;
    const states = [_]struct { []const u8, State }{
        .{ "JOB_STATE_SUCCEEDED", .succeeded },     .{ "JOB_STATE_FAILED", .failed }, .{ "JOB_STATE_CANCELLED", .cancelled },
        .{ "JOB_STATE_LOST", .lost },               .{ "JOB_STATE_FAILED_TO_START", .failed_to_start },
    };
    const state = for (states) |s| {
        if (std.mem.eql(u8, s[0], x.state)) break s[1];
    } else return error.NotTerminal;
    return .{
        .state = state,
        .exit_code = x.exitCode,
        .reason = x.reason,
        .input_failure = x.inputFailure,
        .stdout = try base64(a, x.stdoutTail),
        .stderr = try base64(a, x.stderrTail),
    };
}

fn base64(a: Allocator, text: []const u8) ![]const u8 {
    const d = std.base64.standard.Decoder;
    const out = try a.alloc(u8, try d.calcSizeForSlice(text));
    try d.decode(out, text);
    return out;
}

/// The `error` of the gateway's answer `body` (`{"error": "<code>"}`), or empty.
fn errorCode(a: Allocator, body: []const u8) Allocator.Error![]const u8 {
    const E = struct { @"error": []const u8 = "" };
    const e = std.json.parseFromSliceLeaky(E, a, body, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return "",
    };
    return e.@"error";
}

fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

/// The digest of 64 hexadecimal digits, or null.
fn digestOf(text: []const u8) ?Digest {
    if (text.len != 64) return null;
    var d: Digest = undefined;
    _ = std.fmt.hexToBytes(&d, text) catch return null;
    return d;
}

/// The namespace `ns` as a part of a job's id (the file comment, "Ids"). A principal's part has one length whatever its name, so an id
/// says which namespace it is of with no doubt; 84 bits of the digest tell the principals of a farm apart.
fn idSpace(a: Allocator, ns: records.Namespace) Allocator.Error![]const u8 {
    const p = switch (ns) {
        .shared => return "shared",
        .private => |p| p,
    };
    var digest: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(p.name, &digest, .{});
    var text: [43]u8 = undefined;
    _ = std.base64.url_safe_no_pad.Encoder.encode(&text, &digest);
    return std.fmt.allocPrint(a, "p{s}", .{text[0..14]});
}

/// `shared`, or `private/<principal>`.
fn namespaceText(a: Allocator, ns: records.Namespace) Allocator.Error![]const u8 {
    return switch (ns) {
        .shared => "shared",
        .private => |p| std.fmt.allocPrint(a, "private/{s}", .{p.name}),
    };
}
