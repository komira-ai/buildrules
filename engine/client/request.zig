//! One request of the local runner (local.zig): its plan, its keys, and the jobs of each pattern, in this process or as children
//! (docs/design/local-runner.md, sections 2 and 4).
//!
//! **A target's turn.** The plan (plan.zig) lists each configured target once, a dependency before what depends on it. A target is
//! *ready* when each of its dependencies is built: then its key is made (the target job's `finalKey`, which reads the dependencies'
//! result records and takes their providers from the table, analyses.zig), and its job runs: in this process when `jobs` is 1 or the
//! store holds the result under the key (a hit reads no tree), else as a child `PROGRAM job-build`, at most `jobs` of them at once, each
//! started as soon as it is ready. A target whose dependency failed is not built: it fails, naming the dependency, and the client's
//! stream says it skipped it. With `keep_going` false no job starts after the first failure: the targets not built are skipped.
//!
//! **Events.** The client stream (the job `client`) holds `request_start`, a `skip` for each target no job was run for, and
//! `request_end`; each job writes its own stream under the key's hex, in this process or, with `--request`, in its child.
//!
//! **Memory.** Everything the request keeps lives in its arena, freed with the request; what a call returns is made in the caller's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const events = @import("events");
const job = @import("job");
const target_job = job.target_job;
const store_watch = job.store_watch;
const store = @import("store");
const records = store.records;
const tr = store.tr_record;
const ac = store.ac_record;
const test_runner = @import("test").runner;
const runner = @import("runner");
const local = @import("local.zig");
const plan_mod = @import("plan.zig");
const analyses = @import("analyses.zig");
const outputs = @import("outputs.zig");
const tested = @import("tested.zig");

pub const Digest = target_job.Digest;

/// A target built or found.
pub const Done = struct {
    /// Its final key.
    key: Digest,
    /// The digest of its result record: what its dependents' keys take.
    digest: Digest,
    record: tr.Record,
    /// Whether a job built it in this request (false: the record was found).
    ran: bool,
    /// Its providers, as the analysis that made its key gave them.
    providers: *const target_job.Collection,
};

/// A target's key, made once its dependencies were built.
const Keyed = struct { key: Digest, providers: *const target_job.Collection };

/// Where a target of the plan stands.
const Slot = union(enum) {
    /// Not started: a dependency is not built, or it is not its turn.
    pending,
    /// Its key is made; no job started yet, as `jobs` children already run.
    keyed: Keyed,
    /// A child is building it.
    running,
    done: Done,
    /// Why it failed: its job's message, or the dependency that failed.
    failed: []const u8,
    /// Why it was not built.
    skipped: []const u8,
};

/// A child `job-build` started and not yet waited for.
const Child = struct { id: u32, entry: u32, keyed: Keyed };

pub const Req = struct {
    config: *const local.Config,
    arena: std.heap.ArenaAllocator,
    verb: runner.Verb,
    keep_going: bool,
    jobs: u32,
    /// The value of the config key `rerun` a test key holds.
    rerun: []const u8 = "",
    opened: local.Opened = undefined,
    watch: store_watch.StoreWatch = undefined,
    client: events.Writer = undefined,
    /// Why the whole request is refused (empty: it is not): each pattern answers with it.
    refusal: []const u8 = "",
    plan: plan_mod.Plan = undefined,
    /// The text of each pattern of the request, and the next one a call is for.
    texts: []const []const u8 = &.{},
    next: usize = 0,
    /// The targets the last pattern built named; null when it was refused.
    last: ?[]const plan_mod.Named = null,
    analyses: analyses.Analyses = undefined,
    /// The key of each target keyed, which a job is given for its dependencies.
    keys: std.ArrayList(target_job.DepKey) = .empty,
    slots: []Slot = &.{},
    /// The key of each target of the plan, set when it is keyed, which is before anything that depends on it starts.
    digests: []Digest = &.{},
    children: std.ArrayList(Child) = .empty,
    /// Whether a failure stopped the request (`keep_going` false).
    stopped: bool = false,
    /// The outputs written below the project's root so far.
    placed: std.StringHashMapUnmanaged(void) = .empty,

    /// Opens the request: the store, the plan, the client's `request_start`. A request that cannot be built (`--tree`, a `--config` key)
    /// is made all the same, with `refusal` set, so that each pattern answers it. An error is the host's or the store's.
    pub fn create(config: *const local.Config, request: *const runner.Request) anyerror!*Req {
        const r = try config.gpa.create(Req);
        errdefer config.gpa.destroy(r);
        r.* = .{ .config = config, .arena = .init(config.gpa), .verb = request.verb, .keep_going = request.keep_going, .jobs = @max(request.jobs, 1) };
        errdefer r.arena.deinit();
        const ra = r.arena.allocator();
        r.opened = try config.host.open(ra, request.store);
        r.watch = .{ .inner = r.opened.store };
        r.client = .{ .store = r.watch.store(), .request = config.request, .job = .{ .name = events.writer.client_job }, .clock = config.clock };
        r.analyses = analyses.Analyses.init(ra, .{
            .tree = config.tree,
            .store = r.watch.store(),
            .target = "",
            .platform = "",
            .who = local.who,
            .expected = @splat(0),
            .engine = config.engine,
            .project_root = config.project_root,
            .sandbox = r.opened.sandbox,
            .providers = undefined,
            .executor = .{ .fetcher = config.fetcher },
        });
        const texts = try ra.alloc([]const u8, request.patterns.len);
        for (request.patterns, texts) |p, *t| t.* = try p.text(ra);
        r.texts = texts;
        if (try refusalOf(ra, request)) |why| {
            r.refusal = why;
        } else switch (try plan_mod.make(ra, config.tree, request.platform, request.patterns)) {
            .refused => |why| r.refusal = why,
            .plan => |p| {
                r.plan = p;
                r.slots = try ra.alloc(Slot, p.entries.len);
                @memset(r.slots, .pending);
                r.digests = try ra.alloc(Digest, p.entries.len);
                @memset(r.digests, @as(Digest, @splat(0)));
                if (request.verb == .@"test") r.rerun = try rerunOf(ra, p, request, &r.refusal);
            },
        }
        try r.client.emit(ra, .{ .request_start = .{ .targets = r.slots.len } });
        return r;
    }

    pub fn destroy(r: *Req) void {
        const gpa = r.config.gpa;
        r.arena.deinit();
        gpa.destroy(r);
    }

    /// Why the request cannot be built here, or null.
    fn refusalOf(a: Allocator, request: *const runner.Request) Allocator.Error!?[]const u8 {
        if (request.tree != null) return "--tree: a local runner builds the working directory, not a captured tree";
        for (request.config) |s| {
            if (std.mem.eql(u8, s.key, test_runner.rerun_key)) continue;
            return try std.fmt.allocPrint(a, "--config {s}: a local runner builds with RULES.toml's defaults, and a key it did not hold would give another answer under the same key; only `{s}` can be set", .{ s.key, test_runner.rerun_key });
        }
        return null;
    }

    /// The value of `rerun` the request gives its tests; a refusal's text goes to `why`.
    fn rerunOf(a: Allocator, p: plan_mod.Plan, request: *const runner.Request, why: *[]const u8) Allocator.Error![]const u8 {
        var given: ?[]const u8 = null;
        // `refusalOf` refused the request over any other key, so each key here is `rerun`.
        for (request.config) |s| {
            std.debug.assert(std.mem.eql(u8, s.key, test_runner.rerun_key));
            if (s.value != .string) {
                why.* = try std.fmt.allocPrint(a, "--config {s}: the value is a string", .{s.key});
                return "";
            }
            given = s.value.string;
        }
        return test_runner.rerunOf(p.rules, given) catch |e| {
            why.* = switch (e) {
                error.Undeclared => try std.fmt.allocPrint(a, "--config {s}: RULES.toml declares no such key", .{test_runner.rerun_key}),
                error.NotAString => try std.fmt.allocPrint(a, "--config {s}: RULES.toml declares it, and it is not a string", .{test_runner.rerun_key}),
            };
            return "";
        };
    }

    /// Ends the request: the client's `request_end`.
    pub fn end(r: *Req) anyerror!void {
        try r.client.emit(r.arena.allocator(), .request_end);
    }

    /// The build report of the request, from its events.
    pub fn report(r: *Req, a: Allocator) anyerror![]const u8 {
        var f = events.Follower.init(a, r.watch.store(), r.config.request);
        // Everything is written before a call is made: what the first poll reads is all there is, unless the request has not ended.
        while ((try f.poll()).len != 0 and !f.done()) {}
        return events.report.render(a, r.watch.store(), &f);
    }

    /// The index of the plan's pattern `pattern` is, from the one after the last answered, else from the first; null when the request
    /// does not hold it.
    fn indexOf(r: *Req, a: Allocator, pattern: labels.Pattern) Allocator.Error!?usize {
        const text = try pattern.text(a);
        var i = r.next;
        while (i < r.texts.len) : (i += 1) if (std.mem.eql(u8, r.texts[i], text)) return i;
        i = 0;
        while (i < r.next) : (i += 1) if (std.mem.eql(u8, r.texts[i], text)) return i;
        return null;
    }

    /// The batch of one pattern that was refused: one target, named as the pattern, failed.
    fn refused(a: Allocator, text: []const u8, why: []const u8) Allocator.Error!runner.Batch {
        const t = try a.alloc(runner.Built, 1);
        t[0] = .{ .label = try a.dupe(u8, text), .status = .failed, .message = try a.dupe(u8, why) };
        return .{ .targets = t };
    }

    /// Builds the targets of `pattern` (the file comment); `with_outputs` gives their outputs (and `RunInfo`, for `run`) too.
    pub fn build(r: *Req, a: Allocator, pattern: labels.Pattern, with_outputs: bool) anyerror!runner.Batch {
        const text = try pattern.text(a);
        r.last = null;
        const at = try r.indexOf(a, pattern) orelse return refused(a, text, "the pattern is not one of the request's");
        r.next = at + 1;
        if (r.refusal.len != 0) return refused(a, text, r.refusal);
        const named = switch (r.plan.patterns[at]) {
            .refused => |why| return refused(a, text, why),
            .named => |n| n,
        };
        const ra = r.arena.allocator();
        r.last = named;
        const roots = try ra.alloc(u32, named.len);
        for (named, roots) |n, *o| o.* = n.entry;
        var summary: runner.Summary = .{};
        const closure = try r.plan.closure(ra, roots);
        try r.schedule(closure, &summary);
        const results = try a.alloc(runner.Built, named.len);
        for (named, results) |n, *o| o.* = try r.built(a, n, with_outputs);
        // What this pattern built is found, not built, for a pattern that names it later.
        for (closure) |i| switch (r.slots[i]) {
            .done => |*d| d.ran = false,
            else => {},
        };
        return .{ .targets = results, .jobs = summary };
    }

    /// How the target `n` a pattern named ended.
    fn built(r: *Req, a: Allocator, n: plan_mod.Named, with_outputs: bool) anyerror!runner.Built {
        const label = try a.dupe(u8, n.label);
        const d = switch (r.slots[n.entry]) {
            .done => |d| d,
            .skipped => |why| return .{ .label = label, .status = .skipped, .message = try a.dupe(u8, why) },
            .failed => |why| return .{ .label = label, .status = .failed, .message = try a.dupe(u8, why) },
            // `schedule` ends only when no target of the closure is undecided (a pass changes nothing, and no child runs), so these three
            // are not reached; they are named, not left to `else`, so that a new state is decided here.
            .pending, .keyed, .running => unreachable,
        };
        const status: runner.Status = if (d.ran) .ran else .hit;
        if (!with_outputs) return .{ .label = label, .status = status };
        const ra = r.arena.allocator();
        const got = try outputs.collect(.{
            .a = a,
            .request = ra,
            .store = r.watch.store(),
            .host = r.config.host,
            .resolver = r.plan.resolver,
            .placed = &r.placed,
            .records = try r.recordsOf(ra, n.entry),
        }, d.providers, n.sub, label, r.verb == .run);
        return switch (got) {
            .refused => |why| .{ .label = label, .status = .failed, .message = why },
            .found => |f| .{ .label = label, .status = status, .outputs = f.outputs, .run = f.run },
        };
    }

    /// The label of the target of the configured label `configured`; the label itself when the plan holds no such target.
    pub fn targetOf(r: *const Req, configured: []const u8) []const u8 {
        for (r.plan.entries) |e| if (std.mem.eql(u8, e.label, configured)) return e.target;
        return configured;
    }

    /// The outputs of the result records of the target `i` and of everything it depends on.
    pub fn recordsOf(r: *Req, a: Allocator, i: u32) Allocator.Error![]const []const ac.Output {
        const all = try r.plan.closure(a, &.{i});
        const out = try a.alloc([]const ac.Output, all.len);
        var n: usize = 0;
        for (all) |j| switch (r.slots[j]) {
            .done => |d| {
                out[n] = d.record.outputs;
                n += 1;
            },
            else => {},
        };
        return out[0..n];
    }

    // ------------------------------------------------------------------------------------------------------------------------------
    // Jobs.

    /// Runs the entries of `closure` that are not built (the file comment) until each is built, failed or skipped.
    fn schedule(r: *Req, closure: []const u32, summary: *runner.Summary) anyerror!void {
        while (true) {
            const changed = try r.pass(closure, summary);
            if (r.children.items.len != 0) {
                try r.reap(summary);
                continue;
            }
            if (!changed) return;
        }
    }

    /// One pass over `closure`: what can be decided or started is. Gives whether anything was.
    fn pass(r: *Req, closure: []const u32, summary: *runner.Summary) anyerror!bool {
        var changed = false;
        for (closure) |i| {
            switch (r.slots[i]) {
                .pending, .keyed => {},
                else => continue,
            }
            var blocked = false;
            var bad: ?u32 = null;
            for (r.plan.entries[i].deps) |d| switch (r.slots[d]) {
                .done => {},
                .failed, .skipped => bad = bad orelse d,
                else => blocked = true,
            };
            if (bad) |d| {
                try r.inherit(i, d);
                changed = true;
                continue;
            }
            if (blocked) continue;
            if (r.stopped) {
                try r.skip(i, null, "an earlier target failed, and the request does not keep going");
                r.slots[i] = .{ .skipped = "an earlier target failed, and the request does not keep going" };
                changed = true;
                continue;
            }
            const k: Keyed = switch (r.slots[i]) {
                .keyed => |x| x,
                else => switch (try r.keyOf(i)) {
                    .keyed => |x| x,
                    .failed => |why| {
                        try r.skip(i, null, why);
                        r.fail(i, why);
                        changed = true;
                        continue;
                    },
                },
            };
            if (r.jobs <= 1 or try r.held(k.key)) {
                try r.runHere(i, k, summary);
                changed = true;
            } else if (r.children.items.len < r.jobs) {
                try r.start(i, k);
                changed = true;
            } else r.slots[i] = .{ .keyed = k };
        }
        return changed;
    }

    /// Records that the target `i` failed with `why`.
    fn fail(r: *Req, i: u32, why: []const u8) void {
        r.slots[i] = .{ .failed = why };
        if (!r.keep_going) r.stopped = true;
    }

    /// The target `i`, whose dependency `d` did not end well: it is not built either.
    fn inherit(r: *Req, i: u32, d: u32) anyerror!void {
        const name = r.plan.entries[d].target;
        if (r.slots[d] == .skipped) {
            const why = try std.fmt.allocPrint(r.arena.allocator(), "its dependency {s} was not built", .{name});
            try r.skip(i, null, why);
            r.slots[i] = .{ .skipped = why };
            return;
        }
        const why = try std.fmt.allocPrint(r.arena.allocator(), "its dependency {s} failed", .{name});
        try r.skip(i, null, why);
        r.fail(i, why);
    }

    /// The client's `skip` event for the target `i`.
    fn skip(r: *Req, i: u32, key: ?Digest, reason: []const u8) anyerror!void {
        try r.client.emit(r.arena.allocator(), .{ .skip = .{ .target = r.plan.entries[i].target, .key = key, .reason = reason } });
    }

    const Keying = union(enum) { keyed: Keyed, failed: []const u8 };

    /// The inputs of the job of the target `i`, expecting `expected`, writing its events to `stream`.
    fn inputs(r: *Req, i: u32, expected: Digest, stream: ?*events.Writer) target_job.Inputs {
        const e = r.plan.entries[i];
        var in = r.analyses.base;
        in.target = e.target;
        in.platform = e.platform;
        in.expected = expected;
        in.providers = r.analyses.providers();
        in.events = stream;
        return in;
    }

    /// Makes the key of the target `i`, which keeps it and its providers for what depends on it.
    fn keyOf(r: *Req, i: u32) anyerror!Keying {
        const ra = r.arena.allocator();
        const e = r.plan.entries[i];
        var failure: target_job.Failure = .{};
        r.watch.err = null;
        const keyed = target_job.finalKey(ra, r.inputs(i, @splat(0), null), &failure) catch |err| return .{ .failed = try r.errorText(err, failure) };
        const k = switch (keyed) {
            .key => |x| x,
            .refused => |x| return .{ .failed = x.message },
        };
        if (!std.mem.eql(u8, k.label, e.label)) return .{ .failed = try std.fmt.allocPrint(ra, "the plan names this target `{s}`, and its job `{s}`", .{ e.label, k.label }) };
        try r.keys.append(ra, .{ .label = k.label, .key = k.digest });
        r.digests[i] = k.digest;
        r.analyses.base.deps = r.keys.items;
        try r.analyses.keep(k.label, k.providers);
        return .{ .keyed = .{ .key = k.digest, .providers = k.providers } };
    }

    /// What an error of a job is to the request: the store's and running out of memory are the runner's own; any other fails the target.
    fn errorText(r: *Req, err: anyerror, failure: target_job.Failure) anyerror![]const u8 {
        if (err == error.OutOfMemory or r.watch.err != null) return err;
        if (err == error.SandboxFailed) {
            const says = if (r.opened.why) |w| w.* else "";
            if (says.len == 0) return std.fmt.allocPrint(r.arena.allocator(), "action `{s}` runs a process, and the sandbox could not run it", .{failure.action});
            return std.fmt.allocPrint(r.arena.allocator(), "action `{s}` runs a process, and the sandbox could not run it: {s}", .{ failure.action, says });
        }
        return std.fmt.allocPrint(r.arena.allocator(), "the job failed ({s}), at the step {s}", .{ @errorName(err), failure.step });
    }

    /// Whether the store holds the result under `key`.
    fn held(r: *Req, key: Digest) anyerror!bool {
        return try records.get_target_result(r.arena.allocator(), r.watch.store(), local.who.namespace(), .{ .digest = key, .final = true }) != null;
    }

    /// Runs the job of the target `i` in this process.
    fn runHere(r: *Req, i: u32, k: Keyed, summary: *runner.Summary) anyerror!void {
        const ra = r.arena.allocator();
        const hex = std.fmt.bytesToHex(k.key, .lower);
        var stream: events.Writer = .{ .store = r.watch.store(), .request = r.config.request, .job = .{ .name = &hex }, .clock = r.config.clock };
        var failure: target_job.Failure = .{};
        r.watch.err = null;
        summary.jobs += 1;
        const outcome = target_job.run(ra, r.inputs(i, k.key, &stream), &failure) catch |err| {
            summary.failed += 1;
            return r.fail(i, try r.errorText(err, failure));
        };
        switch (outcome) {
            .hit => |h| {
                summary.cached += 1;
                r.slots[i] = .{ .done = .{ .key = k.key, .digest = h.digest, .record = h.record, .ran = false, .providers = k.providers } };
            },
            .built => |b| {
                summary.ran += 1;
                r.slots[i] = .{ .done = .{ .key = k.key, .digest = b.digest, .record = b.record, .ran = true, .providers = k.providers } };
            },
            .failed => |f| {
                summary.failed += 1;
                r.fail(i, try failedText(ra, f));
            },
            .pending => |p| {
                summary.failed += 1;
                r.fail(i, try std.fmt.allocPrint(ra, "its dynamic steps cannot all run: {d} steps wait for what the store does not hold, and {d} actions wait for them", .{ p.steps.len, p.deferred.len }));
            },
            .refused => |x| {
                summary.failed += 1;
                r.fail(i, x.message);
            },
        }
    }

    /// Starts the child `job-build` of the target `i`.
    fn start(r: *Req, i: u32, k: Keyed) anyerror!void {
        const ra = r.arena.allocator();
        const e = r.plan.entries[i];
        const c = r.config;
        var argv: std.ArrayList([]const u8) = .empty;
        const hex = std.fmt.bytesToHex(k.key, .lower);
        try argv.appendSlice(ra, &.{
            c.program,                 "job-build",
            "--tree",                  c.project_root,
            "--store",                 r.opened.path,
            "--target",                e.target,
            "--platform",              e.platform,
            "--principal",             local.principal,
            "--class",                 "trusted",
            "--key",                   &hex,
            "--engine",                c.engine,
            "--request",               c.request.name,
        });
        // The key of each target it may read: the closure of its dependencies, all built. The child matches them by label.
        for (try r.plan.dependencies(ra, i)) |d| {
            const dep_hex = std.fmt.bytesToHex(r.digests[d], .lower);
            try argv.appendSlice(ra, &.{ "--dep", try std.fmt.allocPrint(ra, "{s}={s}", .{ r.plan.entries[d].label, &dep_hex }) });
        }
        const id = try c.host.start(ra, argv.items);
        try r.children.append(ra, .{ .id = id, .entry = i, .keyed = k });
        r.slots[i] = .running;
    }

    /// Waits for one child to end and takes its answer.
    fn reap(r: *Req, summary: *runner.Summary) anyerror!void {
        const ra = r.arena.allocator();
        const ended = try r.config.host.wait(ra);
        const at = for (r.children.items, 0..) |c, n| {
            if (c.id == ended.id) break n;
        } else return error.UnknownChild;
        const c = r.children.orderedRemove(at);
        summary.jobs += 1;
        const code = ended.code orelse 255;
        if (code != 0) {
            summary.failed += 1;
            return r.fail(c.entry, try childFailure(ra, ended));
        }
        const line = firstLine(ended.stdout);
        const ran = std.mem.startsWith(u8, line, "built ");
        if (!ran and !std.mem.startsWith(u8, line, "hit ")) {
            summary.failed += 1;
            return r.fail(c.entry, try std.fmt.allocPrint(ra, "job-build gave an answer this runner does not read: `{s}`", .{line}));
        }
        r.watch.err = null;
        const h = try records.get_target_result(ra, r.watch.store(), local.who.namespace(), .{ .digest = c.keyed.key, .final = true }) orelse {
            summary.failed += 1;
            return r.fail(c.entry, "job-build ended well, and the store holds no result under the target's key");
        };
        if (ran) summary.ran += 1 else summary.cached += 1;
        r.slots[c.entry] = .{ .done = .{ .key = c.keyed.key, .digest = h.digest, .record = h.record, .ran = ran, .providers = c.keyed.providers } };
    }

    /// Runs the tests `pattern` selects (tested.zig), after building it.
    pub fn testPattern(r: *Req, a: Allocator, pattern: labels.Pattern) anyerror!runner.Tested {
        const batch = try r.build(a, pattern, false);
        const named = r.last orelse return .{ .batch = batch };
        return tested.run(r, a, pattern, batch, named);
    }
};

/// The first line of `text`, without its end.
fn firstLine(text: []const u8) []const u8 {
    return std.mem.sliceTo(text, '\n');
}

/// Why a target failed, from how its child ended: what it wrote to its standard error, else how it ended.
fn childFailure(a: Allocator, ended: local.Ended) Allocator.Error![]const u8 {
    const said = std.mem.trim(u8, ended.stderr, " \t\r\n");
    if (said.len != 0) return a.dupe(u8, said);
    const code = ended.code orelse return "job-build was ended by a signal";
    return std.fmt.allocPrint(a, "job-build exited {d}", .{code});
}

/// A failed action as the user reads it: how it ended and the digests of its log.
fn failedText(a: Allocator, f: target_job.Failed) Allocator.Error![]const u8 {
    const how = switch (f.status) {
        .exited => |c| try std.fmt.allocPrint(a, "exited {d}", .{c}),
        .signaled => |s| try std.fmt.allocPrint(a, "was killed by signal {d}", .{s}),
        .timed_out => "ran out of time",
    };
    return std.fmt.allocPrint(a, "action `{s}` {s}; its log: stdout {s} ({d} bytes), stderr {s} ({d} bytes)", .{
        f.action,                                   how,           &std.fmt.bytesToHex(f.stdout.sha256, .lower), f.stdout.size,
        &std.fmt.bytesToHex(f.stderr.sha256, .lower), f.stderr.size,
    });
}
