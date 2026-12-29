//! The target job: the job that builds one configured target, `run`. Its caller (the `buildrules job-build` command, or a runner in the
//! same process) hands it the repository's tree, the store, the target and its platform, who runs it, the key it expects the target to
//! have, and the key of each dependency, each already built.
//!
//! In order:
//!
//! 1. **Probe.** The target result record `tr/<expected key>` is looked up (engine/store's `get_target_result`) in the namespaces who runs
//!    the job reads. A hit is the answer: nothing of the tree is read (no RULES file is evaluated) and no action runs.
//! 2. **Load.** On a miss, RULES.toml is read, the target's package evaluated and the target configured for the platform (engine/config);
//!    given no platform, as engine/config's `cquery` configures a target given no `--target-platforms`.
//!    The tree may be the inputs of the target alone (`Reads`): a source another target of a build file names, or a branch of a `select()`
//!    that was not chosen, may be missing from it. A source the configured target itself names must be there, else the job is refused
//!    (`Refusal.graph`), naming it.
//! 3. **Dependencies.** The result record of each dependency is read under the key the caller gave for it, and its providers are read
//!    back from their blob (`Providers`). A dependency the caller gave no key for, whose record the store does not hold, or whose providers
//!    cannot be read back, refuses the job, naming the dependency.
//! 4. **Analysis** of the target alone (engine/analyze), its dependencies' providers those of step 3.
//! 5. **Key.** The target's final key is made (engine/key's `of`), each dependency contributing the digest of its record. A key that is
//!    not the expected one refuses the job before anything runs or is written: a caller with a stale key never writes a record under a
//!    key that does not answer it.
//! 6. **Actions.** Each action runs through the executor (executor.zig), in the order action_inputs.zig gives, its inputs made there. A
//!    command that fails ends the job (`Outcome.failed`) and writes no result record. An action that reads an output of a dynamic step is
//!    deferred until the step ran.
//! 7. **Dynamic steps.** The job then runs the target's dynamic steps (engine/dynamic), a second analysis inside the same job, in rounds:
//!    each round runs every action that can run, then, in the order of their numbers, each step not yet run, given the bytes of what it
//!    reads (action_inputs.zig's `content`). A step whose inputs are not made yet waits for a later round; a round counts when a step
//!    ran. The actions a step registers join the target's, and the steps it registers wait for the next round. A step runs its own function, the one the record of the step
//!    (`dynamic.Pending`) holds, from the module this job loaded and analysed the target in, with the values the record captured.
//!    - A step whose analysis fails refuses the job (`Refusal.analysis`), naming the step.
//!    - More than `Inputs.max_rounds` rounds (`--dynamic-max-rounds`) refuses the job (`Refusal.dynamic_rounds`), naming the steps not
//!      run: a step that registers a step that registers a step... never ends otherwise.
//!    - A round in which no action and no step ran ends the job (`Outcome.pending`): each step not run and what it waits for, each
//!      action not run, and no result record. This is a step that reads a file whose bytes the store does not hold, or an action that
//!      reads an output of a dependency's step that the dependency's result lacks.
//! 8. **Result.** The providers are stored as a blob in the provider format, then the result record (engine/store's `tr_record`) under the
//!    key, create-only: when another job wrote one first, its record stays and is the answer. The record lists the outputs and the action
//!    keys of every action that ran, the steps' actions among them.
//!
//! **Namespaces.** A trusted job reads and writes the shared namespace. Any other job writes the private namespace of its principal and
//! reads that namespace, then the shared one (docs/store-layout.md). The class is the caller's to give (the job layer knows who asked);
//! nothing in the tree sets it. The action cache records of its actions go to the same namespace as its result.
//!
//! **Early cutoff.** Given the digest of the record of the same target at the trunk's base (`Inputs.trunk`), the job says whether its result
//! is the same bytes (`cutoff`): when it is, the keys of the targets that depend on it are the same as at the trunk.
//!
//! **Events.** Given a stream (`Inputs.events`, engine/events), the job writes what happens to it: its start, a hit of its result record,
//! each action found in the cache, started (a process asked of the sandbox), ended (with how long it ran and how it ended) or failed (with
//! the digests of its log), the round of dynamic steps in which none could run (a pending job: its number, the steps not run and the
//! actions that wait for them), and how the job finished, with the record's digest and outputs or the reason it was refused. A job that
//! ends in an error writes no finish. An error of the store while an event is written is the store's, as any other.
//!
//! **Errors.** What the job refuses is an outcome (`Outcome.refused`, its kind and a message naming the target and what was refused). An
//! error of a sandbox is `error.SandboxFailed`, the sandbox's own error in `Failure.sandbox` and the action in `Failure.action`; any other
//! error but `error.OutOfMemory` is the store's, unchanged. `Failure.step` names the step an error happened in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const analysis = @import("analysis");
const actions = @import("actions");
const record = actions.record;
const analyze = @import("analyze");
const key = @import("key");
const store = @import("store");
const records = store.records;
const tr = store.tr_record;
const ac = store.ac_record;
const dynamic = @import("dynamic");
const executor = @import("executor.zig");
const action_inputs = @import("action_inputs.zig");
const store_watch = @import("store_watch.zig");
const events = @import("events");
const evt = events.record;

pub const Digest = key.Digest;
pub const Principal = records.Principal;
pub const Namespace = records.Namespace;
pub const ConfiguredLabel = labels.ConfiguredLabel;
pub const Collection = analysis.Collection;

/// Whether a job's results may be read by every job (`trusted`: a build of the trunk) or only by its principal's (`untrusted`).
pub const Class = enum { trusted, untrusted };

/// Who runs the job.
pub const Who = struct {
    principal: Principal,
    class: Class,

    /// The namespace the job writes to and starts its lookups in.
    pub fn namespace(w: Who) Namespace {
        return switch (w.class) {
            .trusted => .shared,
            .untrusted => .{ .private = w.principal },
        };
    }
};

/// A dependency's key, as the caller gives it: its configured label (`cell//package:name (configuration)`) and its final key.
pub const DepKey = struct { label: []const u8, key: Digest };

/// Where the job reads a dependency's providers back from the bytes of their blob (the provider format, engine/store's
/// `provider_values`). Null when it cannot.
pub const Providers = struct {
    ctx: *anyopaque,
    read: *const fn (ctx: *anyopaque, a: Allocator, dep: ConfiguredLabel, bytes: []const u8) Allocator.Error!?*const Collection,
};

pub const Inputs = struct {
    /// The repository, RULES.toml at its root.
    tree: tree.Tree,
    store: ObjectStore,
    /// The target's label, `cell//package:name` (a cell name may be left out for the root cell).
    target: []const u8,
    /// The label of the platform it is configured for; null configures it as engine/config's `cquery` configures a target given no
    /// `--target-platforms`: for its `default_target_platform` (or RULES.toml's), else `<unspecified>`, then as the root package's
    /// modifiers say.
    platform: ?[]const u8,
    who: Who,
    /// The final key the caller made for the target.
    expected: Digest,
    /// The key of each dependency.
    deps: []const DepKey = &.{},
    /// The digest of the target's result record at the trunk's base, for `cutoff`.
    trunk: ?Digest = null,
    /// The version of the engine, in the key and in the record.
    engine: []const u8,
    /// The absolute path of the project's root, for the actions that write one.
    project_root: []const u8,
    sandbox: executor.Sandbox,
    providers: Providers,
    limits: analyze.Limits = .{},
    executor: executor.Options = .{},
    /// The properties of the execution platform, as its executor reports them: in each action key.
    platform_properties: []const record.Pair = &.{},
    /// The most rounds of dynamic steps the job runs (step 7 of the file comment): what `--dynamic-max-rounds` sets, which takes 1 or
    /// more. With 0 a target with a step is refused.
    max_rounds: u32 = default_max_rounds,
    /// The stream the job writes its events to (the file comment); with none, it writes no event.
    events: ?*events.Writer = null,
};

/// The rounds of dynamic steps a job runs at most when its caller sets none. A round runs each step whose inputs are made, so a target
/// needs as many as its longest chain of steps, each reading what the step before made or registered by it.
pub const default_max_rounds: u32 = 1000;

/// The flag of the `job-build` command that sets `Inputs.max_rounds`.
pub const max_rounds_flag = "--dynamic-max-rounds";

/// A record found under the expected key.
pub const Hit = struct {
    digest: Digest,
    namespace: Namespace,
    record: tr.Record,
    /// Whether the record is the one at the trunk's base: null when no trunk digest was given.
    cutoff: ?bool,
};

/// A target built, its record stored.
pub const Built = struct {
    /// The configured label of the target.
    label: []const u8,
    /// The digest of the record under the key: this job's, or the one another job stored first.
    digest: Digest,
    namespace: Namespace,
    record: tr.Record,
    /// `existed` when another job stored a record under the key first: `record` and `digest` are that one's.
    put: records.Put,
    cutoff: ?bool,
    /// The actions that ran (the others were cache hits).
    ran: usize,
    providers: *const analysis.Collection,
};

/// A dynamic step of the target, not run.
pub const Step = struct {
    index: u32,
    /// The file and the name of its function.
    module: []const u8,
    function: []const u8,
    /// What it waits for: the path of a file it reads (`cell//path` for a source), or `dynamic step <n>` for a step whose providers it
    /// reads.
    waits: []const u8,
};

/// A target whose dynamic steps cannot all run: no result record was written.
pub const Pending = struct {
    /// Each step not run, in the order of their numbers.
    steps: []const Step,
    /// The category and identifier of each action not run.
    deferred: []const []const u8,
    ran: usize,
};

/// A command that failed: no result record was written.
pub const Failed = struct {
    /// The action's category, and its identifier after a space.
    action: []const u8,
    status: executor.Status,
    stdout: executor.Blob,
    stderr: executor.Blob,
};

/// What the job refused, by kind.
pub const Refusal = enum {
    /// RULES.toml cannot be read or is refused.
    rules,
    /// The target's or the platform's label is not one.
    label,
    /// The package's evaluation or the target's configuration failed, or the tree lacks a source of the target.
    graph,
    /// No key was given for a dependency.
    dep_key,
    /// The store holds no result under a dependency's key.
    dep_record,
    /// A dependency's providers cannot be read back.
    dep_providers,
    analysis,
    /// The target's key cannot be made.
    key,
    /// The target's key is not the expected one.
    key_mismatch,
    /// The providers cannot be stored.
    unstorable,
    /// An input of an action, or a file a dynamic step reads, cannot be made; or two actions read from each other.
    input,
    /// The executor refused an action (executor.zig's `Error`, action_key.zig's refusals).
    action,
    /// The dynamic steps did not end within `Inputs.max_rounds` rounds.
    dynamic_rounds,
};

pub const Refused = struct {
    kind: Refusal,
    message: []const u8,
    /// Of a refused analysis of the target: its diagnostic as Buck2 prints one (`error: ...` and the call stack); else empty.
    rendered: []const u8 = "",
};

pub const Outcome = union(enum) {
    hit: Hit,
    built: Built,
    pending: Pending,
    failed: Failed,
    refused: Refused,
};

/// The step an error happened in, and for `error.SandboxFailed` the action and the sandbox's own error.
pub const Failure = struct {
    step: []const u8 = "",
    action: []const u8 = "",
    /// For `error.SandboxFailed`: the error the sandbox answered.
    sandbox: ?anyerror = null,
};

/// Runs the job (the file comment). Everything is made in `a`, which must be an arena that outlives the outcome: the packages the job
/// evaluates are kept in it.
pub fn run(a: Allocator, in: Inputs, failure: *Failure) anyerror!Outcome {
    const ns = in.who.namespace();
    failure.* = .{ .step = "probe" };
    try emit(a, in.events, .{ .job_start = .{
        .target = in.target,
        .platform = in.platform orelse "",
        .key = in.expected,
        .principal = in.who.principal.name,
        .trusted = in.who.class == .trusted,
    } });
    if (try records.get_target_result(a, in.store, ns, .{ .digest = in.expected, .final = true })) |h| {
        try emit(a, in.events, .{ .target_hit = .{ .result = h.digest, .namespace = try namespaceText(a, h.namespace) } });
        try emit(a, in.events, .{ .finish = .{ .outcome = .hit, .label = in.target, .result = h.digest, .outputs = h.record.outputs } });
        return .{ .hit = .{
            .digest = h.digest,
            .namespace = h.namespace,
            .record = h.record,
            .cutoff = cutoffOf(in.trunk, h.digest),
        } };
    }
    var j: Job = .{ .a = a, .in = in, .ns = ns, .failure = failure, .missing_sources = true };
    return j.build() catch |e| switch (e) {
        error.JobRefused => {
            try emit(a, in.events, .{ .finish = .{ .outcome = .refused, .label = j.target, .message = j.refused.message } });
            return .{ .refused = j.refused };
        },
        else => return e,
    };
}

/// Writes `b` to `w`, when the job has a stream.
fn emit(a: Allocator, w: ?*events.Writer, b: evt.Body) anyerror!void {
    const x = w orelse return;
    try x.emit(a, b);
}

/// `shared`, or `private/<principal>`.
fn namespaceText(a: Allocator, ns: Namespace) Allocator.Error![]const u8 {
    return switch (ns) {
        .shared => "shared",
        .private => |p| std.fmt.allocPrint(a, "private/{s}", .{p.name}),
    };
}

/// The action of `r`, as an event names it.
fn eventAction(r: record.Record) evt.Action {
    return .{ .category = r.category, .identifier = r.identifier orelse "" };
}

/// The target's final key at the tree, as the job makes it (steps 2 to 5 of the file comment): what a caller hands the job as
/// `Inputs.expected`, the providers of the analysis that made it, which a caller that keys the target's dependents hands back to their
/// jobs (`Providers`), and what it read (`Reads`). Nothing runs and nothing is written; `Inputs.expected` and `Inputs.trunk` are not read,
/// nor the sandbox. The tree is the whole repository: a source any target of an evaluated build file names must be in it.
pub fn finalKey(a: Allocator, in: Inputs, failure: *Failure) anyerror!Keyed {
    var j: Job = .{ .a = a, .in = in, .ns = in.who.namespace(), .failure = failure };
    failure.* = .{};
    const p = j.prepare() catch |e| switch (e) {
        error.JobRefused => return .{ .refused = j.refused },
        else => return e,
    };
    return .{ .key = .{ .label = j.target, .digest = p.gathered.key.digest, .providers = p.res.providers, .reads = try j.keyReads(p.gathered.validity) } };
}

/// What the job of a target reads of the tree and of its dependencies: input_paths.zig makes the paths of its input tree from it, and in
/// that tree the job makes the same key.
pub const Reads = struct {
    /// The calls each package the job evaluates made of the tree (the target's, its dependencies', the platforms' and the root's package
    /// files), and the build file of each directory above a file read, so a directory that is a package is one there too; and the reads
    /// of the key.
    validity: key.Validity = .{ .package = &.{}, .reads = &.{} },
    /// The outputs of each dependency's result record.
    outputs: []const []const ac.Output = &.{},
};

/// A target's final key, or why it cannot be made.
pub const Keyed = union(enum) {
    key: struct {
        /// The configured label of the target: the label its dependents name it by (`DepKey.label`).
        label: []const u8,
        digest: Digest,
        /// The target's providers, as its analysis at the tree gave them: those a job that builds it gives (`Built.providers`).
        providers: *const analysis.Collection,
        reads: Reads,
    },
    refused: Refused,
};

fn cutoffOf(trunk: ?Digest, digest: Digest) ?bool {
    const t = trunk orelse return null;
    return std.mem.eql(u8, &t, &digest);
}

/// The build files of the directories above the paths added, each directory looked at once.
const Above = struct {
    a: Allocator,
    tree: tree.Tree,
    build_file: []const u8,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    found: std.ArrayList(tree.Recording.Record) = .empty,

    fn add(x: *Above, path: []const u8) Allocator.Error!void {
        var rest = path;
        while (std.mem.lastIndexOfScalar(u8, rest, '/')) |slash| {
            rest = rest[0..slash];
            if ((try x.seen.getOrPut(x.a, rest)).found_existing) return;
            const at = try std.fmt.allocPrint(x.a, "{s}/{s}", .{ rest, x.build_file });
            switch (try key.validity.see(x.a, x.tree, at)) {
                .file => |d| try x.found.append(x.a, .{ .op = .read, .path = at, .seen = .{ .digest = d } }),
                else => {},
            }
        }
    }
};

/// A dependency as the job read it.
const Dep = struct {
    label: labels.ConfiguredLabel,
    key: Digest,
    hit: records.TargetHit,
    collection: *const analysis.Collection,
};

/// One run of the job past the probe.
const Job = struct {
    a: Allocator,
    in: Inputs,
    ns: Namespace,
    failure: *Failure,
    target: []const u8 = "",
    refused: Refused = .{ .kind = .rules, .message = "" },
    rules: *rules_toml.Rules = undefined,
    resolver: *labels.Resolver = undefined,
    /// Whether the tree may be the inputs of the target alone (step 2 of the file comment).
    missing_sources: bool = false,
    graph: *config.Graph = undefined,
    deps: []const Dep = &.{},
    /// How long the last action that ran a process ran, as its sandbox measured it.
    duration_us: u64 = 0,

    fn refuse(j: *Job, kind: Refusal, comptime fmt: []const u8, args: anytype) (Allocator.Error || error{JobRefused}) {
        return j.said(kind, std.fmt.allocPrint(j.a, fmt, args));
    }

    /// Refuses with the text made for it, or with `error.OutOfMemory` when it could not be made. One function for every message `refuse`
    /// formats.
    fn said(j: *Job, kind: Refusal, text: Allocator.Error![]const u8) (Allocator.Error || error{JobRefused}) {
        j.refused = .{ .kind = kind, .message = try text };
        return error.JobRefused;
    }

    /// What steps 2 to 5 make: the target, its analysis and its key.
    const Prepared = struct {
        node: *const config.configured.Node,
        res: analyze.Result,
        gathered: key.Gathered,
    };

    /// Loads the target, reads its dependencies, analyses it and makes its key (steps 2 to 5 of the file comment, the key unchecked).
    fn prepare(j: *Job) anyerror!Prepared {
        const a = j.a;
        j.target = j.in.target;
        j.failure.step = "load";
        const node = try j.load();
        j.target = try node.label.text(a);
        if (j.missing_sources) try j.checkSources(node);
        j.failure.step = "dependencies";
        j.deps = try j.readDeps(node);

        j.failure.step = "analysis";
        var af: analyze.Failure = .{};
        const res = analyze.analyze(a, .{
            .node = node,
            .deps = .{ .ctx = j, .get = providersOf },
            .actions = .{ .resolver = .{ .ctx = j.resolver, .artifact = artifactPath, .cell = cellPath }, .project_root = j.in.project_root },
            .limits = j.in.limits,
        }, &af) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.AnalysisFailed => {
                j.refused = .{ .kind = .analysis, .message = af.message, .rendered = af.rendered };
                return error.JobRefused;
            },
        };

        j.failure.step = "key";
        var kf: key.Failure = .{};
        const ctx: key.Context = .{ .tree = j.in.tree, .resolver = j.resolver, .config_keys = rules_toml.configKeysDigest(j.rules), .engine = j.in.engine };
        const g = key.of(a, ctx, node, &res, .{ .ctx = j, .get = keyOf }, &kf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.KeyFailed => return j.refuse(.key, "{s}", .{kf.message}),
        };
        return .{ .node = node, .res = res, .gathered = g };
    }

    fn build(j: *Job) anyerror!Outcome {
        const a = j.a;
        const prepared = try j.prepare();
        const node = prepared.node;
        const res = prepared.res;
        const g = prepared.gathered;
        if (!std.mem.eql(u8, &g.key.digest, &j.in.expected)) return j.refuse(.key_mismatch, "{s}: its key at this tree is {s}, not the expected {s}", .{
            j.target, &std.fmt.bytesToHex(g.key.digest, .lower), &std.fmt.bytesToHex(j.in.expected, .lower),
        });

        j.failure.step = "actions";
        var w: Work = .{};
        try w.all.appendSlice(a, res.actions);
        w.done = try widened(a, w.done, w.all.items.len);
        const dep_outputs = try a.alloc([]const ac.Output, j.deps.len);
        for (j.deps, dep_outputs) |d, *o| o.* = d.hit.record.outputs;
        w.deps = dep_outputs;
        try w.queue.ensureTotalCapacity(a, res.pending.len);
        for (res.pending) |p| w.queue.appendAssumeCapacity(.{ .step = p });
        var rounds: u32 = 0;
        while (true) {
            const before = w.executed;
            j.failure.step = "actions";
            const p = switch (try j.runReady(&w)) {
                .failed => |f| return .{ .failed = f },
                .plan => |x| x,
            };
            if (w.queue.items.len == 0 and p.deferred.len == 0) break;
            var stepped = false;
            if (w.queue.items.len != 0) {
                if (rounds == j.in.max_rounds) return j.refuse(.dynamic_rounds, "{s}: its dynamic steps did not end within {d} rounds ({s}); not run: {s}", .{
                    j.target, j.in.max_rounds, max_rounds_flag, try j.namesOf(w.queue.items),
                });
                j.failure.step = "dynamic";
                stepped = try j.runSteps(&w);
                rounds += @intFromBool(stepped);
            }
            // Nothing ran: no later round runs anything either.
            if (!stepped and w.executed == before) {
                const pend = try j.pendingOf(&w, p);
                try emit(a, j.in.events, .{ .dynamic_round = .{ .round = rounds + 1, .steps = pend.steps.len, .deferred = pend.deferred.len } });
                try emit(a, j.in.events, .{ .finish = .{
                    .outcome = .pending,
                    .label = j.target,
                    .ran = w.ran,
                    .message = try std.fmt.allocPrint(a, "{d} dynamic steps have not run; {d} actions wait for them", .{ pend.steps.len, pend.deferred.len }),
                } });
                return .{ .pending = pend };
            }
        }

        j.failure.step = "result";
        const rl = node.node.rule;
        var pr: store.provider_values.Refusal = .{};
        const bytes = store.provider_values.write(a, .{ .providers = res.providers, .actions = res.actions, .rule = .{ .module = rl.path, .name = rl.name.? } }, &pr) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            // `Unstorable` names the value in `pr.message`; an action record that cannot be encoded leaves it empty.
            else => return j.refuse(.unstorable, "{s}: {s} ({s})", .{ j.target, pr.message, @errorName(e) }),
        };
        const rec: tr.Record = .{
            .key = g.key.digest,
            .providers = try records.put_blob(j.in.store, bytes),
            .outputs = try outputsOf(a, w.done),
            .actions = try sorted(a, w.keys.items),
            .tests = &.{},
            .validity = g.validity,
            .engine = j.in.engine,
        };
        const put = try records.put_target_result(a, j.in.store, j.ns, g.key, rec);
        var built: Built = .{
            .label = j.target,
            .digest = tr.digestOf(try tr.encode(a, rec)),
            .namespace = j.ns,
            .record = rec,
            .put = put,
            .cutoff = null,
            .ran = w.ran,
            .providers = res.providers,
        };
        if (put == .existed) {
            // Another job stored a record under the key first: it is the answer, whatever this job's bytes are.
            if (try records.get_target_result(a, j.in.store, j.ns, g.key)) |h| {
                built.digest = h.digest;
                built.record = h.record;
                built.namespace = h.namespace;
            }
        }
        built.cutoff = cutoffOf(j.in.trunk, built.digest);
        try emit(a, j.in.events, .{ .finish = .{ .outcome = .built, .label = built.label, .result = built.digest, .ran = w.ran, .outputs = built.record.outputs } });
        return .{ .built = built };
    }

    /// Where action_inputs.zig finds what the actions of `w` read.
    fn sources(j: *const Job, w: *const Work) action_inputs.Sources {
        return .{ .tree = j.in.tree, .resolver = j.resolver, .store = j.in.store, .actions = w.all.items, .done = w.done, .deps = w.deps };
    }

    const Ready = union(enum) { plan: action_inputs.Plan, failed: Failed };

    /// Runs every action of `w` that has not run and whose inputs are made (step 6 of the file comment); gives the plan they ran by, or the
    /// command that failed.
    fn runReady(j: *Job, w: *Work) anyerror!Ready {
        const a = j.a;
        var ir: action_inputs.Refusal = .{};
        const p = action_inputs.plan(a, w.all.items, w.deps, &ir) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Cycle => return j.refuse(.input, "{s}: {s}", .{ j.target, ir.message }),
        };
        for (p.order) |i| {
            if (w.done[i] != null) continue;
            const r = w.all.items[i];
            const ins = action_inputs.resolve(a, j.sources(w), r, &ir) catch |e| switch (e) {
                error.InputRefused => return j.refuse(.input, "{s}: action `{s}`: {s}", .{ j.target, try nameOf(a, r), ir.message }),
                else => return e,
            };
            w.executed += 1;
            const act = eventAction(r);
            switch (try j.execute(.{ .record = r, .inputs = ins, .platform = j.in.platform_properties })) {
                .hit => |h| {
                    w.done[i] = h.outputs;
                    try w.keys.append(a, h.key.digest);
                    try emit(a, j.in.events, .{ .action_hit = .{ .action = act, .key = h.key.digest } });
                },
                .ran => |x| {
                    w.done[i] = x.outputs;
                    try w.keys.append(a, x.key.digest);
                    w.ran += 1;
                    try emit(a, j.in.events, .{ .action_end = .{ .action = act, .key = x.key.digest, .duration_us = j.duration_us, .status = .{ .exited = 0 } } });
                },
                .failed => |f| {
                    const st = statusOf(f.status);
                    try emit(a, j.in.events, .{ .action_end = .{ .action = act, .key = f.key.digest, .duration_us = j.duration_us, .status = st } });
                    try emit(a, j.in.events, .{ .failure = .{ .action = act, .status = st, .stdout = f.stdout, .stderr = f.stderr } });
                    try emit(a, j.in.events, .{ .finish = .{ .outcome = .failed, .label = j.target, .ran = w.ran } });
                    return .{ .failed = .{ .action = try nameOf(a, r), .status = f.status, .stdout = f.stdout, .stderr = f.stderr } };
                },
            }
        }
        return .{ .plan = p };
    }

    /// Runs, in the order of their numbers, each step of `w` that was queued before this round (step 7 of the file comment): a step that
    /// ran adds its actions and its steps to `w`, a step that waits stays queued with what it waits for. Gives whether a step ran.
    fn runSteps(j: *Job, w: *Work) anyerror!bool {
        const a = j.a;
        // The steps queued for the next round: a list of its own, as a step's are added while the steps of this one run.
        var next: std.ArrayList(Queued) = .empty;
        var stepped = false;
        for (w.queue.items) |q| {
            var reads: StepReads = .{ .bytes = try j.readsOf(w, q.step) };
            var af: analysis.Failure = .{};
            const o = dynamic.step(a, q.step, reads.contents(), &af) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.AnalysisFailed => return j.refuse(.analysis, "{s}: dynamic step {d} ({s} {s}): {s}", .{ j.target, q.step.index, q.step.module(), q.step.name(), af.message }),
            };
            switch (o) {
                .waiting => |x| try next.append(a, .{ .step = q.step, .waits = try waitsOf(a, x) }),
                .done => |d| {
                    stepped = true;
                    try w.all.appendSlice(a, d.records);
                    // A later step of this round may read what these actions write: it waits for them.
                    w.done = try widened(a, w.done, w.all.items.len);
                    for (d.pending) |p| try next.append(a, .{ .step = p });
                },
            }
        }
        std.mem.sort(Queued, next.items, {}, Queued.before);
        w.queue = next;
        return stepped;
    }

    /// The bytes of each file the step `p` reads, in the order of `p.inputs`: null for one that has none yet.
    fn readsOf(j: *Job, w: *const Work, p: *const dynamic.Pending) anyerror![]const ?[]const u8 {
        const a = j.a;
        const out = try a.alloc(?[]const u8, p.inputs.len);
        for (p.inputs, out) |x, *o| {
            var ir: action_inputs.Refusal = .{};
            o.* = action_inputs.content(a, j.sources(w), try actions.registry.inputOf(a, x), &ir) catch |e| switch (e) {
                error.InputRefused => return j.refuse(.input, "{s}: dynamic step {d} ({s} {s}): {s}", .{ j.target, p.index, p.module(), p.name(), ir.message }),
                else => return e,
            };
        }
        return out;
    }

    /// What the job gives when a round ran nothing (step 7 of the file comment): each step queued and each action not run.
    fn pendingOf(j: *Job, w: *const Work, p: action_inputs.Plan) Allocator.Error!Pending {
        const a = j.a;
        const steps = try a.alloc(Step, w.queue.items.len);
        for (w.queue.items, steps) |q, *o| o.* = .{ .index = q.step.index, .module = q.step.module(), .function = q.step.name(), .waits = q.waits };
        const deferred = try a.alloc([]const u8, p.deferred.len);
        for (p.deferred, deferred) |i, *o| o.* = try nameOf(a, w.all.items[i]);
        return .{ .steps = steps, .deferred = deferred, .ran = w.ran };
    }

    /// `dynamic step <n> (<module> <function>)` for each step of `qs`, separated by a comma.
    fn namesOf(j: *Job, qs: []const Queued) Allocator.Error![]const u8 {
        var out: std.Io.Writer.Allocating = .init(j.a);
        for (qs, 0..) |q, i| out.writer.print("{s}dynamic step {d} ({s} {s})", .{ if (i == 0) "" else ", ", q.step.index, q.step.module(), q.step.name() }) catch return error.OutOfMemory;
        return out.written();
    }

    /// The target, configured for the platform, after reading RULES.toml and evaluating its package.
    fn load(j: *Job) anyerror!*const config.configured.Node {
        const a = j.a;
        var tf: tree.Failure = .{};
        const src = j.in.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return j.refuse(.rules, "RULES.toml: {s}", .{tf.message}),
        };
        var rf: rules_toml.Refusal = .{};
        j.rules = try a.create(rules_toml.Rules);
        j.rules.* = rules_toml.load(a, "RULES.toml", src, &rf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidRules => return j.refuse(.rules, "{s}", .{rf.message}),
        };
        var lf: labels.Failure = .{};
        j.resolver = try a.create(labels.Resolver);
        j.resolver.* = labels.Resolver.init(a, j.rules, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return j.refuse(.rules, "RULES.toml: {s}", .{lf.message}),
        };
        const target = try j.label(j.in.target);
        const platform = if (j.in.platform) |p| try j.label(p) else null;
        const g = try a.create(config.Graph);
        g.* = config.Graph.init(a, .{ .gpa = a, .rules = j.rules, .resolver = j.resolver, .repository = j.in.tree, .natives = try analyze.natives(a), .missing_sources = j.missing_sources });
        j.graph = g;
        const targets = try a.create(config.configured.Targets);
        targets.* = config.configured.Targets.init(g);
        const n = g.node(target) catch |e| return j.graphError(e, g);
        const cfg = try a.create(config.Configuration);
        cfg.* = j.configuration(g, n, platform) catch |e| return j.graphError(e, g);
        // `.named` refuses an incompatible target rather than giving null.
        return (targets.requested(n, cfg, .named) catch |e| return j.graphError(e, g)).?;
    }

    /// The configuration of `n`: that of `platform`, or with none, as engine/config's `cquery` configures a target given no
    /// `--target-platforms` (`Inputs.platform`).
    fn configuration(_: *Job, g: *config.Graph, n: *const rule.Node, platform: ?labels.Label) config.graph.Error!config.Configuration {
        if (platform) |p| return config.platform.configurationOf(g, p);
        const own = try g.a.create(config.Configuration);
        own.* = try config.platform.targetConfiguration(g, n, null);
        return (try config.modifier.targetConfiguration(g, n, own)).*;
    }

    /// Refuses the job when the tree lacks a source the values of `node` name.
    fn checkSources(j: *Job, node: *const config.configured.Node) (Allocator.Error || error{JobRefused})!void {
        const a = j.a;
        var named: std.ArrayList(labels.CellPath) = .empty;
        for (node.values) |v| try key.gather.sourcesOf(a, &named, v);
        for (named.items) |cp| {
            var lf: labels.Failure = .{};
            // The package's evaluation resolved the source with the same resolver, so its cell is one of the resolver's.
            const path = j.resolver.projectPath(a, cp, &lf) catch return error.OutOfMemory;
            var tf: tree.Failure = .{};
            _ = j.in.tree.stat(a, path, &tf) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TreeFailed => return j.refuse(.graph, "{s}: its source file `{s}` cannot be read: {s}", .{ j.target, try cp.text(a), tf.message }),
            };
        }
    }

    /// What the target's key, whose validity set is `v`, and the evaluations it took read (`Reads`).
    fn keyReads(j: *Job, v: key.Validity) Allocator.Error!Reads {
        const a = j.a;
        var calls: std.ArrayList(tree.Recording.Record) = .empty;
        if (j.graph.root_files) |p| try calls.appendSlice(a, p.validity);
        for (j.graph.packages.items) |p| try calls.appendSlice(a, p.validity);
        var above: Above = .{ .a = a, .tree = j.in.tree, .build_file = @tagName(j.rules.build_file_name) };
        for (calls.items) |c| if (c.op == .read and c.seen == .digest) try above.add(c.path);
        for (v.reads) |r| try above.add(r.path);
        try calls.appendSlice(a, above.found.items);
        const outputs = try a.alloc([]const ac.Output, j.deps.len);
        for (j.deps, outputs) |d, *o| o.* = d.hit.record.outputs;
        return .{ .validity = .{ .package = calls.items, .reads = v.reads }, .outputs = outputs };
    }

    fn graphError(j: *Job, e: config.graph.Error, g: *const config.Graph) (Allocator.Error || error{JobRefused}) {
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Refused => j.refuse(.graph, "{s}: {s}", .{ j.target, g.message }),
        };
    }

    fn label(j: *Job, text: []const u8) (Allocator.Error || error{JobRefused})!labels.Label {
        var lf: labels.Failure = .{};
        return j.resolver.label(j.a, text, .absolute, .{ .cell = j.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidLabel => j.refuse(.label, "`{s}`: {s}", .{ text, lf.message }),
        };
    }

    /// Each dependency of `node`: the record under the key the caller gave, and its providers read back.
    fn readDeps(j: *Job, node: *const config.configured.Node) anyerror![]const Dep {
        const a = j.a;
        const out = try a.alloc(Dep, node.deps.len);
        for (node.deps, out) |d, *o| {
            const text = try d.label.text(a);
            const k = for (j.in.deps) |x| {
                if (std.mem.eql(u8, x.label, text)) break x.key;
            } else return j.refuse(.dep_key, "{s}: no key was given for its dependency `{s}`", .{ j.target, text });
            const h = try records.get_target_result(a, j.in.store, j.ns, .{ .digest = k, .final = true }) orelse
                return j.refuse(.dep_record, "{s}: the store holds no result of its dependency `{s}` under the key {s}", .{ j.target, text, &std.fmt.bytesToHex(k, .lower) });
            // The lookup found the blob held; a store that lost it since answers as a missing record.
            const bytes = try records.get_blob(a, j.in.store, h.record.providers) orelse
                return j.refuse(.dep_record, "{s}: the store lost the providers of its dependency `{s}`", .{ j.target, text });
            const c = try j.in.providers.read(j.in.providers.ctx, a, d.label, bytes) orelse
                return j.refuse(.dep_providers, "{s}: the stored providers of its dependency `{s}` cannot be read back", .{ j.target, text });
            o.* = .{ .label = d.label, .key = k, .hit = h, .collection = c };
        }
        return out;
    }

    fn find(j: *const Job, l: labels.ConfiguredLabel) Allocator.Error!?Dep {
        const text = try l.text(j.a);
        for (j.deps) |d| if (std.mem.eql(u8, try d.label.text(j.a), text)) return d;
        return null;
    }

    fn providersOf(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?analyze.Stored {
        const j: *Job = @ptrCast(@alignCast(ctx));
        const d = try j.find(l) orelse return null;
        return .{ .collection = d.collection, .digest = d.hit.digest };
    }

    fn keyOf(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?key.DepKey {
        const j: *Job = @ptrCast(@alignCast(ctx));
        const d = try j.find(l) orelse return null;
        return .{ .key = d.key, .result = d.hit.digest };
    }

    /// Runs `act` through the executor in the job's sandbox and namespace. An error of the sandbox is `error.SandboxFailed`; an error of
    /// the store is given unchanged; any other error is the executor's refusal of the action, which refuses the job.
    fn execute(j: *Job, act: executor.Action) anyerror!executor.Outcome {
        var sandbox: Watch = .{ .inner = j.in.sandbox, .a = j.a, .events = j.in.events, .action = eventAction(act.record) };
        var s: store_watch.StoreWatch = .{ .inner = j.in.store };
        var ef: executor.Failure = .{};
        defer j.duration_us = sandbox.duration_us;
        return executor.execute(j.a, act, s.store(), j.ns, sandbox.sandbox(), j.in.executor, &ef) catch |e| {
            if (e == error.OutOfMemory) return e;
            // The event of the action's start was not written: the store's error, unchanged.
            if (sandbox.event_failed) return e;
            if (sandbox.err) |cause| {
                j.failure.action = ef.action;
                j.failure.sandbox = cause;
                return error.SandboxFailed;
            }
            if (s.err != null) return e;
            return j.refuse(.action, "{s}: action `{s}`: {s} `{s}`", .{ j.target, ef.action, @errorName(e), ef.path });
        };
    }
};

/// The actions of a job and the steps it has still to run (steps 6 and 7 of the file comment).
const Work = struct {
    /// The target's actions, then those of each step in the order the steps ran.
    all: std.ArrayList(record.Record) = .empty,
    /// What each action of `all` gave, by its index: null for one that has not run.
    done: []?[]const ac.Output = &.{},
    /// The outputs of each dependency's result record.
    deps: []const []const ac.Output = &.{},
    /// The steps not run, in the order of their numbers.
    queue: std.ArrayList(Queued) = .empty,
    /// The key of each action that ran or was found, in the order of that.
    keys: std.ArrayList(Digest) = .empty,
    /// The actions run through the executor, and of those the ones that ran (the others were cache hits).
    executed: usize = 0,
    ran: usize = 0,
};

/// `done` with a null for each action past its end, up to `n` actions: a new slice.
fn widened(a: Allocator, done: []const ?[]const ac.Output, n: usize) Allocator.Error![]?[]const ac.Output {
    const out = try a.alloc(?[]const ac.Output, n);
    @memcpy(out[0..done.len], done);
    @memset(out[done.len..], null);
    return out;
}

/// A step not run, and what it waited for in the last round it was tried in (empty before that).
const Queued = struct {
    step: *dynamic.Pending,
    waits: []const u8 = "",

    fn before(_: void, x: Queued, y: Queued) bool {
        return x.step.index < y.step.index;
    }
};

/// The bytes of the files a step reads (`dynamic.Contents`), by the order the step asks for them: engine/dynamic's `step` asks once for
/// each of `Pending.inputs`, in order, and stops at the first with none.
const StepReads = struct {
    bytes: []const ?[]const u8,
    next: usize = 0,

    fn contents(r: *StepReads) dynamic.Contents {
        return .{ .ctx = r, .get = get };
    }

    fn get(ctx: *anyopaque, _: Allocator, _: record.Input) Allocator.Error!?[]const u8 {
        const r: *StepReads = @ptrCast(@alignCast(ctx));
        defer r.next += 1;
        return r.bytes[r.next];
    }
};

/// What a step waits for, as `Step.waits` says it.
fn waitsOf(a: Allocator, x: dynamic.steps.Waiting) Allocator.Error![]const u8 {
    return switch (x) {
        .step => |p| std.fmt.allocPrint(a, "dynamic step {d}", .{p.index}),
        .artifact => |in| switch (in.base) {
            .source => |s| std.fmt.allocPrint(a, "{s}//{s}", .{ s.cell, s.path }),
            .output => |o| o.path,
            .dynamic => |o| o.path,
        },
    };
}

/// A sandbox that remembers the error its inner sandbox gave and how long its first run took, and writes the event of the action's start
/// before its first run.
const Watch = struct {
    inner: executor.Sandbox,
    a: Allocator,
    events: ?*events.Writer,
    action: evt.Action,
    err: ?anyerror = null,
    /// Whether writing the event of the start failed: that error is the store's, not the sandbox's.
    event_failed: bool = false,
    runs: usize = 0,
    duration_us: u64 = 0,

    fn sandbox(w: *Watch) executor.Sandbox {
        return .{ .ctx = w, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = runIn };

    fn runIn(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const w: *Watch = @ptrCast(@alignCast(ctx));
        const first = w.runs == 0;
        w.runs += 1;
        if (first) emit(w.a, w.events, .{ .action_start = w.action }) catch |e| {
            w.event_failed = true;
            return e;
        };
        const done = w.inner.run(a, req) catch |e| {
            w.err = e;
            return e;
        };
        if (first) w.duration_us = done.duration_us;
        return done;
    }
};

/// The executor's status as an event has it.
fn statusOf(s: executor.Status) evt.Status {
    return switch (s) {
        .exited => |c| .{ .exited = c },
        .signaled => |c| .{ .signaled = c },
        .timed_out => .timed_out,
    };
}

/// The category of `r`, and its identifier after a space when it has one.
fn nameOf(a: Allocator, r: record.Record) Allocator.Error![]const u8 {
    const id = r.identifier orelse return r.category;
    return std.fmt.allocPrint(a, "{s} {s}", .{ r.category, id });
}

/// Where the analysis's artifacts are: a source below its cell's directory, an output at its path below the project's root.
fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

/// The directory of the cell `cell` below the project's root. The analysis names only cells RULES.toml declares.
fn cellPath(ctx: *anyopaque, cell: []const u8) []const u8 {
    const r: *const labels.Resolver = @ptrCast(@alignCast(ctx));
    for (r.cells) |c| if (std.mem.eql(u8, c.name, cell)) return c.path;
    return cell;
}

/// Every output of the actions that ran, sorted by path.
fn outputsOf(a: Allocator, done: []const ?[]const ac.Output) Allocator.Error![]const ac.Output {
    var all: std.ArrayList(ac.Output) = .empty;
    for (done) |d| try all.appendSlice(a, d.?);
    std.mem.sort(ac.Output, all.items, {}, struct {
        fn less(_: void, x: ac.Output, y: ac.Output) bool {
            return std.mem.order(u8, x.path, y.path) == .lt;
        }
    }.less);
    return all.items;
}

/// `ds` sorted bytewise. An action's key covers the paths of its outputs and no two actions of a target write one path, so no key is
/// there twice.
fn sorted(a: Allocator, ds: []const Digest) Allocator.Error![]const Digest {
    const out = try a.dupe(Digest, ds);
    std.mem.sort(Digest, out, {}, struct {
        fn less(_: void, x: Digest, y: Digest) bool {
            return std.mem.order(u8, &x, &y) == .lt;
        }
    }.less);
    return out;
}
