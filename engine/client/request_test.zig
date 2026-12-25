//! The local runner's request (request.zig, local.zig): what the other tests of this module leave out. The order patterns are found in, a
//! target with two failed dependencies, a key the rule refuses to make, a sandbox that cannot run a process or ends one by a signal or
//! the clock, a child that finds its result stored by another process, a record the store holds that is no record, dynamic steps that
//! cannot all run, the report of a request not ended, and the failures of the allocator and the store on the paths of a refused request,
//! a request that does not keep going, and each of those failures of a job. Last, the request's own arena is refused each allocation in
//! turn at the places the sweeps over what `Config.gpa` is asked for do not reach, and the outputs' records are refused an allocation.
//!
//! A test of this file never indexes a result it has not checked: it prints each target's label, status and message and fails.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const events = @import("events");
const runner = @import("runner");
const job = @import("job");
const executor = job.executor;
const store_mod = @import("store");
const ac = store_mod.ac_record;
const kit = @import("local_kit_test.zig");
const local = @import("local.zig");
const request = @import("request.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory repository `fs`, a store in memory unless `opts` gives one.
fn open(a: Allocator, s: *kit.Setup, fs: []const [2][]const u8, opts: kit.Setup.Options) !void {
    try s.init(a, try kit.Checkout.memory(a, fs), opts);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository: `kit.files` and package `x`, whose targets fail in the ways a request has to tell apart.

/// `boom` is a rule whose implementation fails, so no key can be made for its targets; `dyn` has a dynamic step that reads a file an
/// action of the target wrote.
const x_defs =
    \\def _boom(ctx):
    \\    fail("boom: this rule refuses its target")
    \\boom = rule(impl = _boom, attrs = {})
    \\def _dyn(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[mid].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [mid], outputs = [out.as_output()], f = f)
    \\    copy = ctx.actions.copy_file("copy.txt", out)
    \\    return [DefaultInfo(default_output = copy)]
    \\dyn = rule(impl = _dyn, attrs = {})
    \\
;

const x_build =
    \\load("//p:defs.bzl", "lib", "app", "bad")
    \\load("//x:defs.bzl", "boom", "dyn")
    \\bad(name = "bad")
    \\bad(name = "bad2")
    \\lib(name = "ok", src = "ok.c")
    \\boom(name = "boom")
    \\dyn(name = "dyn")
    \\app(name = "over_two_bad", deps = [":bad", ":bad2"])
    \\app(name = "over_boom", deps = [":boom"])
    \\app(name = "mixed", deps = [":ok", ":bad"])
    \\
;

const x_files = kit.files ++ [_][2][]const u8{
    .{ "x/defs.bzl", x_defs },
    .{ "x/RULES", x_build },
    .{ "x/ok.c", "int ok;\n" },
};

/// Package `q` of three targets whose command fails.
const q_bad_build =
    \\load("//p:defs.bzl", "bad")
    \\bad(name = "b1")
    \\bad(name = "b2")
    \\bad(name = "b3")
    \\
;

// ---------------------------------------------------------------------------------------------------------------------------------
// What the tests use to stand in for the machine.

/// A sandbox whose every run ends the way it is told to: an error, or a status with a log and no output.
const Scripted = struct {
    status: executor.Status,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    /// Every run is an error that is not a result.
    broken: bool = false,
    runs: usize = 0,

    fn sandbox(x: *Scripted) executor.Sandbox {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const x: *Scripted = @ptrCast(@alignCast(ctx));
        x.runs += 1;
        if (x.broken) return error.SandboxBroke;
        const outs = try a.alloc(executor.Produced, req.outputs.len);
        @memset(outs, .missing);
        return .{ .status = x.status, .stdout = x.stdout, .stderr = x.stderr, .outputs = outs };
    }
};

/// A store that answers no read of a blob: what it was given is not there when a job reads it back.
const Hiding = struct {
    inner: graph.ObjectStore,

    fn store(h: *Hiding) graph.ObjectStore {
        return .{ .ctx = h, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Hiding {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        if (std.mem.startsWith(u8, key, ac.blob_prefix)) return error.NotFound;
        return of(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, buf);
    }

    fn put(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, tag);
    }
};

/// A host over another, where each child the runner starts has already been run, started and ended, by another process: the child the
/// runner waits for finds its result stored.
const Peer = struct {
    inner: *kit.Host,

    fn host(p: *Peer) local.Host {
        return .{ .ctx = p, .vtable = &vtable };
    }

    const vtable = local.Host.VTable{ .open = open_, .place = place, .start = start, .wait = wait };

    fn of(ctx: *anyopaque) *Peer {
        return @ptrCast(@alignCast(ctx));
    }

    fn open_(ctx: *anyopaque, a: Allocator, dir: ?[]const u8) anyerror!local.Opened {
        return of(ctx).inner.host().open(a, dir);
    }

    fn place(ctx: *anyopaque, a: Allocator, path: []const u8, what: local.Placed) anyerror!void {
        return of(ctx).inner.host().place(a, path, what);
    }

    fn start(ctx: *anyopaque, a: Allocator, argv: []const []const u8) anyerror!u32 {
        const h = of(ctx).inner.host();
        _ = try h.start(a, argv);
        _ = try h.wait(a);
        return h.start(a, argv);
    }

    fn wait(ctx: *anyopaque, a: Allocator) anyerror!local.Ended {
        return of(ctx).inner.host().wait(a);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Checks that print what the runner answered.

fn expectMessageStartsWith(b: runner.Batch, i: usize, prefix: []const u8) !void {
    const x = try kit.builtAt(b, i);
    if (std.mem.startsWith(u8, x.message, prefix)) return;
    std.debug.print("target {d} says `{s}`, expected it to start with `{s}`:\n", .{ i, x.message, prefix });
    kit.printBatch(b);
    return error.TestUnexpectedResult;
}

fn expectMessageEndsWith(b: runner.Batch, i: usize, suffix: []const u8) !void {
    const x = try kit.builtAt(b, i);
    if (std.mem.endsWith(u8, x.message, suffix)) return;
    std.debug.print("target {d} says `{s}`, expected it to end with `{s}`:\n", .{ i, x.message, suffix });
    kit.printBatch(b);
    return error.TestUnexpectedResult;
}

fn expectLabelAt(b: runner.Batch, i: usize, label: []const u8) !void {
    const x = try kit.builtAt(b, i);
    if (std.mem.eql(u8, x.label, label)) return;
    std.debug.print("target {d} is `{s}`, expected `{s}`:\n", .{ i, x.label, label });
    kit.printBatch(b);
    return error.TestUnexpectedResult;
}

/// The entry of the plan of `req` whose target is `target`.
fn entryOf(req: *const request.Req, target: []const u8) !u32 {
    for (req.plan.entries, 0..) |e, i| {
        if (std.mem.eql(u8, e.target, target)) {
            const found: u32 = @intCast(i);
            return found;
        }
    }
    std.debug.print("the plan holds no target {s}\n", .{target});
    return error.TestUnexpectedResult;
}

/// The keys of the objects of `m` that hold a result record.
fn resultKeys(a: Allocator, m: *kit.MemStore) ![]const []const u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    for (m.objects.keys()) |k| {
        if (std.mem.startsWith(u8, k, "ns/shared/tr/")) try keys.append(a, k);
    }
    return keys.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Which pattern an answer is for.

test "request: a pattern is found after the last one answered, else from the first, and one the request lacks is refused (defect: the targets of another pattern answered, or a pattern outside the request built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "a"), kit.target("p", "b"), kit.target("p", "app") };
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const first = try r.build(a, patterns[0]);
    // The third pattern is asked for before the second: the search goes past the second.
    const third = try r.build(a, patterns[2]);
    // The second is behind the last answered: the search starts again from the first.
    const second = try r.build(a, patterns[1]);
    // One the request never held is looked for after the last answered and from the first, and found in neither.
    const outside = try r.build(a, kit.target("p", "bad"));
    try r.end(a);
    try kit.expectTargets(first, 1);
    try expectLabelAt(first, 0, "root//p:a");
    try kit.expectStatusAt(first, 0, .ran);
    try kit.expectSummary(first, runner.Summary{ .jobs = 1, .ran = 1 });
    try kit.expectTargets(third, 1);
    try expectLabelAt(third, 0, "root//p:app");
    try kit.expectStatusAt(third, 0, .ran);
    // `a` was found, `b` and `app` were built.
    try kit.expectSummary(third, runner.Summary{ .jobs = 2, .ran = 2 });
    try kit.expectTargets(second, 1);
    try expectLabelAt(second, 0, "root//p:b");
    try kit.expectStatusAt(second, 0, .hit);
    try kit.expectSummary(second, runner.Summary{});
    try kit.expectTargets(outside, 1);
    try expectLabelAt(outside, 0, "root//p:bad");
    try kit.expectStatusAt(outside, 0, .failed);
    try kit.expectMessageAt(outside, 0, "the pattern is not one of the request's");
    try t.expectEqual(@as(usize, 3), s.sandbox.runs);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A target that cannot be built, and what depends on it.

test "request: a target with two failed dependencies says the first failed, and each of them ran (defect: the dependency named is the last, or one of them not built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &x_files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("x", "over_two_bad")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const b = try kit.batchAt(bs, 0);
    try kit.expectTargets(b, 1);
    try kit.expectStatusAt(b, 0, .failed);
    try kit.expectMessageAt(b, 0, "its dependency root//x:bad failed");
    try kit.expectSummary(b, runner.Summary{ .jobs = 2, .failed = 2 });
    try t.expectEqual(@as(usize, 2), s.sandbox.runs);
}

test "request: a target whose rule refuses its analysis fails with the rule's message and runs no job, and what depends on it names it (defect: a key that could not be made counted as a job, or built over)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &x_files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("x", "over_boom"), kit.target("x", "boom"), kit.target("p", "a") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const dependent = try kit.batchAt(bs, 0);
    try kit.expectStatusAt(dependent, 0, .failed);
    try kit.expectMessageAt(dependent, 0, "its dependency root//x:boom failed");
    try kit.expectSummary(dependent, runner.Summary{});
    const refused = try kit.batchAt(bs, 1);
    try expectLabelAt(refused, 0, "root//x:boom");
    try kit.expectStatusAt(refused, 0, .failed);
    try kit.expectContains((try kit.builtAt(refused, 0)).message, "boom");
    try kit.expectSummary(refused, runner.Summary{});
    // The failure does not stop what is asked for next, and the only process that ran is that of the target built.
    const other = try kit.batchAt(bs, 2);
    try kit.expectStatusAt(other, 0, .ran);
    try kit.expectSummary(other, runner.Summary{ .jobs = 1, .ran = 1 });
    try t.expectEqual(@as(usize, 1), s.sandbox.runs);
    try kit.expectContains(try s.rn().report(a), "skipped");
}

test "request: a key that cannot be made stops a request that does not keep going (defect: a target built after a failure that had no job)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &x_files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("x", "boom"), kit.target("p", "a") };
    var rq = kit.requestOf(.build, &patterns);
    rq.keep_going = false;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(try kit.batchAt(bs, 0), 0, .failed);
    const after = try kit.batchAt(bs, 1);
    try kit.expectStatusAt(after, 0, .skipped);
    try kit.expectMessageAt(after, 0, "an earlier target failed, and the request does not keep going");
    try t.expectEqual(@as(usize, 0), s.sandbox.runs);
}

test "request: with --jobs 2 and no keep-going, the target waiting for a free child is skipped when a running one fails, and the running one is still waited for (defect: a keyed target started after a failure, or a child left running)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "q/RULES", q_bad_build);
    var s: kit.Setup = undefined;
    try open(a, &s, fs, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("q")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    rq.keep_going = false;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const b = try kit.batchAt(bs, 0);
    try kit.expectTargets(b, 3);
    try kit.expectStatusAt(b, 0, .failed);
    try kit.expectContains((try kit.builtAt(b, 0)).message, "job-build: action");
    try kit.expectStatusAt(b, 1, .failed);
    try kit.expectStatusAt(b, 2, .skipped);
    try kit.expectMessageAt(b, 2, "an earlier target failed, and the request does not keep going");
    try kit.expectSummary(b, runner.Summary{ .jobs = 2, .failed = 2 });
    try kit.expectStarts(s.host, 2, bs);
    try t.expectEqual(@as(usize, 2), s.host.waits());
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A command that does not end well, and a sandbox that cannot run one.

test "request: a sandbox that cannot run a process fails the target, naming the action, and the request goes on (defect: a sandbox error that ends the request, or a failure that names no action)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    var broken: Scripted = .{ .status = .{ .exited = 0 }, .broken = true };
    s.host.sandbox = broken.sandbox();
    const patterns = [_]labels.Pattern{ kit.target("p", "a"), kit.target("p", "source") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const b = try kit.batchAt(bs, 0);
    try kit.expectStatusAt(b, 0, .failed);
    try kit.expectMessageAt(b, 0, "action `cc a` runs a process, and the sandbox could not run it");
    try kit.expectSummary(b, runner.Summary{ .jobs = 1, .failed = 1 });
    try t.expectEqual(@as(usize, 1), broken.runs);
    // A target with no process to run is built all the same.
    try kit.expectStatusAt(try kit.batchAt(bs, 1), 0, .ran);
}

test "request: a command ended by a signal or by the clock fails its target, saying how and giving the digests of its log (defect: an end that is not an exit read as one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { status: executor.Status, how: []const u8 }{
        .{ .status = .{ .signaled = 9 }, .how = "was killed by signal 9" },
        .{ .status = .timed_out, .how = "ran out of time" },
    };
    for (cases) |c| {
        var s: kit.Setup = undefined;
        try open(a, &s, &kit.files, .{});
        defer s.deinit();
        var scripted: Scripted = .{ .status = c.status, .stdout = "out", .stderr = "err" };
        s.host.sandbox = scripted.sandbox();
        const patterns = [_]labels.Pattern{kit.target("p", "a")};
        const rq = kit.requestOf(.build, &patterns);
        const bs = try kit.buildAll(a, s.rn(), &rq);
        const b = try kit.batchAt(bs, 0);
        try kit.expectStatusAt(b, 0, .failed);
        try expectMessageStartsWith(b, 0, try std.fmt.allocPrint(a, "action `cc a` {s}; its log: stdout ", .{c.how}));
        try kit.expectContains((try kit.builtAt(b, 0)).message, " (3 bytes), stderr ");
        try expectMessageEndsWith(b, 0, " (3 bytes)");
        try kit.expectSummary(b, runner.Summary{ .jobs = 1, .failed = 1 });
    }
}

test "request: a dynamic step that waits for what the store does not hold fails its target, saying how many steps and actions wait (defect: a target that waits for ever, or one built with a step not run)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    var hiding: Hiding = .{ .inner = m.store() };
    var s: kit.Setup = undefined;
    try open(a, &s, &x_files, .{ .store = hiding.store() });
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("x", "dyn")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const b = try kit.batchAt(bs, 0);
    try kit.expectStatusAt(b, 0, .failed);
    const waiting = "its dynamic steps cannot all run: 1 steps wait for what the store does not hold, and 1 actions wait for them";
    try kit.expectMessageAt(b, 0, waiting);
    try kit.expectSummary(b, runner.Summary{ .jobs = 1, .failed = 1 });
    // No result record was written for the target that was not built.
    try t.expectEqual(@as(usize, 0), (try resultKeys(a, &m)).len);
}

test "request: a result record the store holds that is no record fails the target, naming the error and the step (defect: a damaged store read as a miss, or ending the request)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const rq = kit.requestOf(.build, &patterns);
    {
        var seed: kit.Setup = undefined;
        try seed.init(a, co, .{ .store = m.store() });
        defer seed.deinit();
        const first = try kit.batchAt(try kit.buildAll(a, seed.rn(), &rq), 0);
        try kit.expectStatusAt(first, 0, .ran);
    }
    const keys = try resultKeys(a, &m);
    if (keys.len != 1) {
        std.debug.print("expected one result record, the store holds {d}:\n", .{keys.len});
        for (m.objects.keys()) |k| std.debug.print("  {s}\n", .{k});
        return error.TestUnexpectedResult;
    }
    m.remove(keys[0]);
    try m.store().put_create_only(keys[0], "not a record");
    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const b = try kit.batchAt(try kit.buildAll(a, s.rn(), &rq), 0);
    try kit.expectStatusAt(b, 0, .failed);
    try expectMessageStartsWith(b, 0, "the job failed (");
    try expectMessageEndsWith(b, 0, "), at the step probe");
    try kit.expectSummary(b, runner.Summary{ .jobs = 1, .failed = 1 });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Children.

test "request: a child that finds the result another process stored is a hit, counted as cached (defect: a hit a child reported counted as a build)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    var peer: Peer = .{ .inner = s.host };
    s.l.config.host = peer.host();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    var rq = kit.requestOf(.build, &patterns);
    rq.jobs = 2;
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const b = try kit.batchAt(bs, 0);
    try kit.expectStatusAt(b, 0, .hit);
    try kit.expectSummary(b, runner.Summary{ .jobs = 1, .cached = 1 });
    // The other process's child and the runner's.
    try kit.expectStarts(s.host, 2, bs);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a call answers beyond a build.

test "request: a test pattern the request does not hold is answered by its refused build and no test (defect: tests run for a pattern that was refused)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, kit.target("p", "a"));
    try r.end(a);
    try kit.expectTargets(got.batch, 1);
    try kit.expectStatusAt(got.batch, 0, .failed);
    try kit.expectMessageAt(got.batch, 0, "the pattern is not one of the request's");
    try t.expectEqual(@as(usize, 0), got.tests.len);
    try t.expect(!got.ok());
    try t.expectEqual(@as(usize, 0), s.sandbox.runs);
}

test "request: the report of a request not yet ended holds the targets built so far, and the same targets once it ended (defect: a report that waits for an end, or loses what was built)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    try kit.expectStatusAt(try r.build(a, patterns[0]), 0, .ran);
    try kit.expectContains(try r.report(a), "root//p:a");
    try r.end(a);
    try kit.expectContains(try r.report(a), "root//p:a");
}

test "request: targetOf gives the target of a configured label and any other text as it is, and recordsOf the outputs of the targets built below one (defect: a label of the wrong target, or the outputs of a target that failed)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &x_files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("x", "mixed"), kit.target("p", "app") };
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    try kit.expectStatusAt(try r.build(a, patterns[0]), 0, .failed);
    try kit.expectStatusAt(try r.build(a, patterns[1]), 0, .ran);
    try r.end(a);
    const req = try kit.some(*request.Req, s.l.req, "the request");
    const mixed = try entryOf(req, "root//x:mixed");
    try t.expectEqualStrings("root//x:mixed", req.targetOf(req.plan.entries[mixed].label));
    try t.expectEqualStrings("root//x:nothing (not a configured label)", req.targetOf("root//x:nothing (not a configured label)"));
    // `mixed` failed over `bad`, which failed, and `ok`, which was built: only the outputs of `ok` are there.
    try t.expectEqual(@as(usize, 1), (try req.recordsOf(a, mixed)).len);
    // `app` and the two targets it was linked from were built.
    try t.expectEqual(@as(usize, 3), (try req.recordsOf(a, try entryOf(req, "root//p:app"))).len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Failures of the allocator and of the store on the paths the sweeps of local_job_test.zig do not walk: a request that is refused, one
// that does not keep going, and a job that ends in each way a target can fail.

const Case = struct {
    files: []const [2][]const u8 = &kit.files,
    verb: runner.Verb = .build,
    jobs: u32 = 1,
    keep_going: bool = true,
    tree: ?[32]u8 = null,
    config: []const runner.Setting = &.{},
    /// Whether the request names the platform `//cfg:linux`.
    platform: bool = true,
    /// The patterns of the request, and those asked for, the request's when null.
    patterns: []const labels.Pattern,
    asked: ?[]const labels.Pattern = null,
    forced: ?kit.Forced = null,
    sandbox: ?executor.Sandbox = null,
    hide_blobs: bool = false,
    report: bool = true,
};

/// One whole request of `c` over `store`, its results allocated from `a`, `gpa` what the runner keeps.
fn once(c: Case, a: Allocator, gpa: Allocator, store: graph.ObjectStore) !void {
    var scratch = arena();
    defer scratch.deinit();
    var hiding: Hiding = .{ .inner = store };
    var s: kit.Setup = undefined;
    try s.init(scratch.allocator(), try kit.Checkout.memory(scratch.allocator(), c.files), .{
        .store = if (c.hide_blobs) hiding.store() else store,
        .gpa = gpa,
    });
    defer s.deinit();
    if (c.sandbox) |sb| s.host.sandbox = sb;
    s.host.forced = c.forced;
    var rq = kit.requestOf(c.verb, c.patterns);
    rq.jobs = c.jobs;
    rq.keep_going = c.keep_going;
    rq.tree = c.tree;
    rq.config = c.config;
    if (!c.platform) rq.platform = null;
    const r = s.rn();
    _ = try r.begin(a, &rq);
    for (c.asked orelse c.patterns) |p| {
        if (c.verb == .@"test") {
            _ = try r.testPattern(a, p);
        } else {
            _ = try r.build(a, p);
        }
    }
    try r.end(a);
    if (c.report) _ = try r.report(a);
}

/// Fails each allocation of the runner in turn, one request each, until a request fails none: each ends in `error.OutOfMemory`, or
/// ends well, and the runner frees what it kept (the testing allocator holds the runner's, and fails the test on a leak).
fn runnerAllocationFails(c: Case) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = index });
        once(c, ar.allocator(), failing.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (!failing.has_induced_failure) return;
    }
}

/// The same for each allocation of what the calls return.
fn resultAllocationFails(c: Case) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(ar.allocator(), .{ .fail_index = index });
        once(c, failing.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (!failing.has_induced_failure) return;
    }
}

/// Fails each call of the store, and every one after it, in turn: the request ends in the store's error, unchanged.
fn storeFails(c: Case) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        m.fail_at = n;
        once(c, ar.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}

test "request: every allocation that fails on the way to a refusal is out of memory, and the runner frees what it kept (defect: a refusal that leaks or swallows a failed allocation)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const one = [_]labels.Pattern{kit.target("p", "a")};
    const other = [_]labels.Pattern{kit.target("p", "b")};
    const tests = [_]labels.Pattern{kit.target("p", "good_test")};
    const flavor = [_]runner.Setting{.{ .key = "flavor", .value = .{ .string = "x" } }};
    const rerun_int = [_]runner.Setting{.{ .key = "rerun", .value = .{ .int = 3 } }};
    const rerun_string = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r2" } }};
    const declared_int = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_int_src);
    const declared_string = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_src);
    const no_detector = try kit.filesWith(a, "RULES.toml", kit.rules_no_detector_src);
    const no_rules = [_][2][]const u8{.{ "p/RULES", "" }};
    const cases = [_]Case{
        // --tree, and a config key that is not rerun.
        .{ .patterns = &one, .tree = [_]u8{7} ** 32 },
        .{ .patterns = &one, .config = &flavor },
        // The value of rerun is no string, RULES.toml declares no rerun, and it declares one that is no string.
        .{ .patterns = &tests, .verb = .@"test", .files = declared_string, .config = &rerun_int },
        .{ .patterns = &tests, .verb = .@"test", .config = &rerun_string },
        .{ .patterns = &tests, .verb = .@"test", .files = declared_int },
        // No platform, no RULES.toml, a pattern the request does not hold, for a build and for a test.
        .{ .patterns = &one, .files = no_detector, .platform = false },
        .{ .patterns = &one, .files = &no_rules },
        .{ .patterns = &one, .asked = &other },
        .{ .patterns = &tests, .verb = .@"test", .asked = &other },
    };
    for (cases) |c| {
        try runnerAllocationFails(c);
        try resultAllocationFails(c);
    }
}

test "request: every allocation or store call that fails in a request that does not keep going is the request's error, for targets built here and by children (defect: a skip that swallows a failure, or leaks)" {
    const patterns = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "a"), kit.target("p", "app"), kit.target("p", "fwd") };
    const here: Case = .{ .patterns = &patterns, .keep_going = false };
    const children: Case = .{ .patterns = &patterns, .keep_going = false, .jobs = 2 };
    try runnerAllocationFails(here);
    try resultAllocationFails(here);
    try storeFails(here);
    try runnerAllocationFails(children);
    try storeFails(children);
}

test "request: every allocation or store call that fails while a key is refused is the request's error (defect: a refusal that swallows a failure, or leaks)" {
    const patterns = [_]labels.Pattern{ kit.target("x", "over_boom"), kit.target("x", "boom") };
    const c: Case = .{ .patterns = &patterns, .files = &x_files };
    try runnerAllocationFails(c);
    try resultAllocationFails(c);
    try storeFails(c);
}

test "request: every allocation that fails while a job ends badly is out of memory, and the runner frees what it kept (defect: a failed job that swallows a failed allocation, or leaks)" {
    const one = [_]labels.Pattern{kit.target("p", "a")};
    var broken: Scripted = .{ .status = .{ .exited = 0 }, .broken = true };
    try runnerAllocationFails(.{ .patterns = &one, .sandbox = broken.sandbox() });
    var signaled: Scripted = .{ .status = .{ .signaled = 9 }, .stdout = "out", .stderr = "err" };
    try runnerAllocationFails(.{ .patterns = &one, .sandbox = signaled.sandbox() });
    // A child that exits with no word, and one whose answer is not read.
    try runnerAllocationFails(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = 3 } });
    try runnerAllocationFails(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = 0, .stdout = "done\n" } });
    // A child that was ended by a signal, and one that ended well with nothing in the store.
    try runnerAllocationFails(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = null } });
    try runnerAllocationFails(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = 0, .stdout = "hit 00 shared\n" } });
    // Dynamic steps that cannot run: the report is not asked for, which would read a blob the store does not give.
    const dyn = [_]labels.Pattern{kit.target("x", "dyn")};
    try runnerAllocationFails(.{ .patterns = &dyn, .files = &x_files, .hide_blobs = true, .report = false });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The request's arena, refused each allocation in turn.
//
// What a request keeps is allocated in an arena over `Config.gpa`, which asks its allocator for memory only when the node it holds is
// full, so the sweeps above, which refuse what `gpa` is asked for, refuse the few allocations that start a node. Here the arena's
// allocator is a `Gate`: it lends the arena one large buffer and lets the node grow in place each time the arena asks, so the arena asks
// once for each allocation that does not fit in what it holds, and the gate refuses the ask of one number. What the arena still holds is
// used up (`burn`) when the gate is armed and each time the runner reads or writes the store, so that the allocation after it asks.

/// Where a sweep counts the asks it refuses from.
const Anchor = enum {
    /// The first ask of the call the gate is armed for.
    call,
    /// The end of that call.
    end,
    /// The first reading of the clock after the gate was armed.
    clock,
    /// The last time since then that the host was asked to start a child.
    start,
    /// The last time since then that it was asked to wait for one.
    wait,
};

/// What one run of a scenario came to: how many times the arena asked from the arming on, how many had been asked at the anchor (null
/// where the call never reached it), and whether the armed call ended in out of memory.
const Played = struct { asks: usize, mark: ?usize, oom: bool };

/// The allocator of a request's arena (the comment above).
const Gate = struct {
    anchor: Anchor = .end,
    /// Whether the asks of the arena are counted and the one of number `fail_at` refused.
    armed: bool = false,
    fail_at: ?usize = null,
    /// How many times the arena asked since the arming.
    calls: usize = 0,
    /// Whether an ask was refused: from then on every one is.
    failed: bool = false,
    /// What `calls` was at the anchor.
    mark: ?usize = null,
    lent_to: ?*std.heap.ArenaAllocator = null,
    /// The buffer lent to the arena, until the arena gives it back.
    buf: ?[]u8 = null,

    /// The size of the buffer: the memory the arena does not write to is never used.
    const capacity = 256 * 1024 * 1024;

    const vtable = Allocator.VTable{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn allocator(g: *Gate) Allocator {
        return .{ .ptr = g, .vtable = &vtable };
    }

    fn of(ctx: *anyopaque) *Gate {
        return @ptrCast(@alignCast(ctx));
    }

    /// The first node the arena asks for is the whole buffer; it is given no other.
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const g = of(ctx);
        if (g.failed or g.buf != null or len > capacity) return null;
        const p = std.heap.page_allocator.rawAlloc(capacity, alignment, ret_addr) orelse return null;
        const whole: []u8 = p[0..capacity];
        g.buf = whole;
        return p;
    }

    /// The node grows in place, unless this is the ask that is refused.
    fn resize(ctx: *anyopaque, _: []u8, _: std.mem.Alignment, new_len: usize, _: usize) bool {
        const g = of(ctx);
        if (g.failed) return false;
        if (g.armed) {
            const n = g.calls;
            g.calls += 1;
            if (g.fail_at == n) {
                g.failed = true;
                return false;
            }
        }
        return new_len <= capacity;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const g = of(ctx);
        const lent = g.buf orelse return;
        if (memory.ptr != lent.ptr) return;
        std.heap.page_allocator.rawFree(lent, alignment, ret_addr);
        g.buf = null;
    }

    /// Makes `a` take the memory of its nodes from the gate, and fills its first node, so that every allocation after asks.
    fn install(g: *Gate, a: *std.heap.ArenaAllocator) anyerror!void {
        if (a.state.buffer_list.first != null) {
            std.debug.print("the arena held memory before the gate was given it\n", .{});
            return error.TestUnexpectedResult;
        }
        a.child_allocator = g.allocator();
        g.lent_to = a;
        // One byte makes the arena take its first node from the gate; the rest of the node is then used up.
        _ = try a.allocator().alloc(u8, 1);
        g.burn();
    }

    /// Uses up what the arena still holds, so that its next allocation asks.
    fn burn(g: *Gate) void {
        const a = g.lent_to orelse return;
        const room = a.queryCapacity() - a.state.end_index;
        if (room == 0) return;
        _ = a.allocator().alloc(u8, room) catch return;
    }

    /// Counts the asks from here on, and refuses the one of number `fail_at` (null: none).
    fn arm(g: *Gate, fail_at: ?usize) void {
        g.burn();
        g.calls = 0;
        g.mark = null;
        g.fail_at = fail_at;
        g.armed = true;
    }

    /// The anchor `kind` was reached: notes how many times the arena asked so far (of the clock, the first reading counts).
    fn at(g: *Gate, kind: Anchor) void {
        if (!g.armed or g.anchor != kind) return;
        if (kind == .clock and g.mark != null) return;
        g.mark = g.calls;
    }

    /// The armed call ended well.
    fn finished(g: *Gate) Played {
        g.armed = false;
        return .{ .asks = g.calls, .mark = g.mark, .oom = false };
    }

    /// The armed call ended in `e`, which must be out of memory, and the gate must have refused an ask.
    fn ended(g: *Gate, e: anyerror) anyerror!Played {
        g.armed = false;
        if (e != error.OutOfMemory) {
            std.debug.print("a call ended in {s}, not in out of memory\n", .{@errorName(e)});
            return e;
        }
        if (!g.failed) {
            std.debug.print("a call ended in out of memory, though the gate refused no ask\n", .{});
            return error.TestUnexpectedResult;
        }
        return .{ .asks = g.calls, .mark = g.mark, .oom = true };
    }
};

/// A store that uses up what the arena holds before each call, and is the store it wraps in every other way.
const Burning = struct {
    inner: graph.ObjectStore,
    gate: *Gate,

    fn store(b: *Burning) graph.ObjectStore {
        return .{ .ctx = b, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Burning {
        const b: *Burning = @ptrCast(@alignCast(ctx));
        if (b.gate.armed) b.gate.burn();
        return b;
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        return of(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, buf);
    }

    fn put(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, tag);
    }
};

/// A host over another that gives the arena of the request to the gate when the store is opened, which is before the arena holds
/// anything, and tells the gate when a child is started and waited for.
const Gated = struct {
    inner: *kit.Host,
    gate: *Gate,

    fn host(g: *Gated) local.Host {
        return .{ .ctx = g, .vtable = &vtable };
    }

    const vtable = local.Host.VTable{ .open = open_, .place = place, .start = start, .wait = wait };

    fn of(ctx: *anyopaque) *Gated {
        return @ptrCast(@alignCast(ctx));
    }

    fn open_(ctx: *anyopaque, a: Allocator, dir: ?[]const u8) anyerror!local.Opened {
        const g = of(ctx);
        const request_arena: *std.heap.ArenaAllocator = @ptrCast(@alignCast(a.ptr));
        try g.gate.install(request_arena);
        return g.inner.host().open(a, dir);
    }

    fn place(ctx: *anyopaque, a: Allocator, path: []const u8, what: local.Placed) anyerror!void {
        return of(ctx).inner.host().place(a, path, what);
    }

    fn start(ctx: *anyopaque, a: Allocator, argv: []const []const u8) anyerror!u32 {
        const g = of(ctx);
        g.gate.at(.start);
        return g.inner.host().start(a, argv);
    }

    fn wait(ctx: *anyopaque, a: Allocator) anyerror!local.Ended {
        const g = of(ctx);
        g.gate.at(.wait);
        return g.inner.host().wait(a);
    }
};

/// The counter clock of the kit, which tells the gate when it is read.
const Watch = struct {
    inner: *kit.Clock,
    gate: *Gate,

    fn clock(w: *Watch) events.writer.Clock {
        return .{ .ctx = w, .now_us = now };
    }

    fn now(ctx: *anyopaque) u64 {
        const w: *Watch = @ptrCast(@alignCast(ctx));
        w.gate.at(.clock);
        return w.inner.clock().now();
    }
};

/// One request, and the call of it that the gate is armed for.
const Scenario = struct {
    files: []const [2][]const u8 = &kit.files,
    verb: runner.Verb = .build,
    jobs: u32 = 1,
    keep_going: bool = true,
    config: []const runner.Setting = &.{},
    patterns: []const labels.Pattern,
    forced: ?kit.Forced = null,
    sandbox: ?executor.Sandbox = null,
    hide_blobs: bool = false,
    /// The pattern (from 0) whose call the gate is armed for; null: the opening of the request.
    call: ?usize = null,
    anchor: Anchor,
};

fn askBuild(r: runner.Runner, a: Allocator, p: labels.Pattern) anyerror!void {
    _ = try r.build(a, p);
}

fn askTest(r: runner.Runner, a: Allocator, p: labels.Pattern) anyerror!void {
    _ = try r.testPattern(a, p);
}

/// The request of `sc` up to the call the gate is armed for, and that call, which refuses the ask of number `fail_at` (null: none).
fn playOn(sc: Scenario, s: *kit.Setup, g: *Gate, fail_at: ?usize) anyerror!Played {
    var rq = kit.requestOf(sc.verb, sc.patterns);
    rq.jobs = sc.jobs;
    rq.keep_going = sc.keep_going;
    rq.config = sc.config;
    const r = s.rn();
    const a = s.a;
    if (sc.call == null) g.arm(fail_at);
    _ = r.begin(a, &rq) catch |e| return g.ended(e);
    if (sc.call == null) return g.finished();
    for (sc.patterns, 0..) |p, n| {
        if (sc.call == n) g.arm(fail_at);
        const asked: anyerror!void = if (sc.verb == .@"test") askTest(r, a, p) else askBuild(r, a, p);
        asked catch |e| return g.ended(e);
        if (sc.call == n) return g.finished();
    }
    std.debug.print("the scenario arms a call of a pattern after the {d} the request holds\n", .{sc.patterns.len});
    return error.TestUnexpectedResult;
}

/// One run of `sc`, whose armed call refuses the ask of number `fail_at` (null: none); the runner frees what it kept, and the arena
/// gives back the buffer the gate lent it.
fn play(sc: Scenario, fail_at: ?usize) !Played {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var gate: Gate = .{ .anchor = sc.anchor };
    var m: kit.MemStore = .{ .a = a };
    var burning: Burning = .{ .inner = m.store(), .gate = &gate };
    var hiding: Hiding = .{ .inner = burning.store() };
    var s: kit.Setup = undefined;
    try s.init(a, try kit.Checkout.memory(a, sc.files), .{ .store = if (sc.hide_blobs) hiding.store() else burning.store() });
    var gated: Gated = .{ .inner = s.host, .gate = &gate };
    var watch: Watch = .{ .inner = s.clock, .gate = &gate };
    s.l.config.host = gated.host();
    s.l.config.clock = watch.clock();
    if (sc.sandbox) |sb| s.host.sandbox = sb;
    s.host.forced = sc.forced;
    const played = playOn(sc, &s, &gate, fail_at);
    s.deinit();
    if (gate.buf != null) {
        std.debug.print("the arena of the request kept the buffer the gate lent it\n", .{});
        return error.TestUnexpectedResult;
    }
    return played;
}

/// Runs `sc` with no ask refused, to learn where its anchor is, then once for each number of ask from `back` before the anchor to `fwd`
/// after it: each ends in out of memory or well, and one at least ends in out of memory.
fn sweep(sc: Scenario, back: usize, fwd: usize) !void {
    const plain = try play(sc, null);
    if (plain.asks == 0) {
        std.debug.print("the arena asked for nothing: the gate was not given it\n", .{});
        return error.TestUnexpectedResult;
    }
    const anchor: usize = switch (sc.anchor) {
        .call => 0,
        .end => plain.asks,
        .clock, .start, .wait => plain.mark orelse {
            std.debug.print("the call never reached {s}, where the asks to refuse are counted from\n", .{@tagName(sc.anchor)});
            return error.TestUnexpectedResult;
        },
    };
    var refused: usize = 0;
    var k = anchor -| back;
    while (k <= anchor + fwd) : (k += 1) {
        defer kit.saturateCounters();
        if ((try play(sc, k)).oom) refused += 1;
    }
    if (refused == 0) {
        std.debug.print("no ask from {d} to {d} (of {d}) ended a call in out of memory\n", .{ anchor -| back, anchor + fwd, plain.asks });
        return error.TestUnexpectedResult;
    }
}

test "request: every allocation the request's arena is asked for while the request opens is refused in turn, and the open ends in out of memory and frees what it took (defect: an allocation of the arena that is not checked, or a refusal that leaks)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const one = [_]labels.Pattern{kit.target("p", "a")};
    const two = [_]labels.Pattern{ kit.target("p", "a"), kit.target("p", "b") };
    const linked = [_]labels.Pattern{kit.target("p", "app")};
    const package = [_]labels.Pattern{kit.pkg("p")};
    const tests = [_]labels.Pattern{kit.target("p", "good_test")};
    const flavor = [_]runner.Setting{.{ .key = "flavor", .value = .{ .string = "x" } }};
    const rerun_int = [_]runner.Setting{.{ .key = "rerun", .value = .{ .int = 3 } }};
    const rerun_string = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r2" } }};
    const declared_int = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_int_src);
    const declared_string = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_src);
    // A request that is refused plans nothing: each ask of its opening is refused, from the texts of its patterns to its first event.
    try sweep(.{ .patterns = &two, .config = &flavor, .anchor = .end }, 64, 1);
    // The first asks of any request: the texts of its patterns.
    try sweep(.{ .patterns = &two, .anchor = .call }, 0, 5);
    // The last asks before the first event, whatever is planned: the state and the key of each target of the plan.
    try sweep(.{ .patterns = &one, .anchor = .clock }, 8, 1);
    try sweep(.{ .patterns = &linked, .anchor = .clock }, 8, 1);
    try sweep(.{ .patterns = &package, .anchor = .clock }, 8, 1);
    // A test's rerun: a value that is no string, a key RULES.toml does not declare, and one it declares as no string.
    try sweep(.{ .patterns = &tests, .verb = .@"test", .files = declared_string, .config = &rerun_int, .anchor = .clock }, 8, 1);
    try sweep(.{ .patterns = &tests, .verb = .@"test", .config = &rerun_string, .anchor = .clock }, 8, 1);
    try sweep(.{ .patterns = &tests, .verb = .@"test", .files = declared_int, .anchor = .clock }, 8, 1);
}

test "request: every allocation the request's arena is asked for while a pattern is planned, keyed and answered is refused in turn (defect: a call that swallows a refused allocation, or leaks)" {
    const one = [_]labels.Pattern{kit.target("p", "a")};
    // The roots and the closure of the pattern: the first asks of the call.
    try sweep(.{ .patterns = &one, .call = 0, .anchor = .call }, 0, 6);
    // The key of a target and its providers, kept just before its job starts, for rules that give different providers.
    for ([_][]const u8{ "a", "source", "bare", "dirs", "bad" }) |name| {
        const target = [_]labels.Pattern{kit.target("p", name)};
        try sweep(.{ .patterns = &target, .call = 0, .anchor = .clock }, 8, 1);
    }
    // The records of the outputs of a target built, and the places its outputs are written at.
    try sweep(.{ .patterns = &one, .call = 0, .anchor = .end }, 14, 1);
}

test "request: every allocation the request's arena is asked for while a target fails or is not built is refused in turn (defect: a failure's text that swallows a refused allocation, or leaks)" {
    const bad = [_]labels.Pattern{kit.target("p", "bad")};
    const one = [_]labels.Pattern{kit.target("p", "a")};
    const dyn = [_]labels.Pattern{kit.target("x", "dyn")};
    const over = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "over_bad") };
    const stopped = [_]labels.Pattern{ kit.target("p", "bad"), kit.target("p", "a"), kit.target("p", "fwd") };
    // A command that exits, one that a signal ends, and dynamic steps that cannot run.
    try sweep(.{ .patterns = &bad, .call = 0, .anchor = .end }, 6, 1);
    var signaled: Scripted = .{ .status = .{ .signaled = 9 }, .stdout = "out", .stderr = "err" };
    try sweep(.{ .patterns = &one, .sandbox = signaled.sandbox(), .call = 0, .anchor = .end }, 6, 1);
    try sweep(.{ .patterns = &dyn, .files = &x_files, .hide_blobs = true, .call = 0, .anchor = .end }, 6, 1);
    // A target whose dependency failed, and one whose dependency was not built because the request does not keep going.
    try sweep(.{ .patterns = &over, .call = 1, .anchor = .clock }, 6, 2);
    try sweep(.{ .patterns = &stopped, .keep_going = false, .call = 2, .anchor = .clock }, 6, 2);
}

test "request: every allocation the request's arena is asked for while children start and end is refused in turn (defect: a child's command line or answer that swallows a refused allocation, or leaks)" {
    const one = [_]labels.Pattern{kit.target("p", "a")};
    const linked = [_]labels.Pattern{kit.target("p", "app")};
    // A child with no dependency, and one linked from two, whose command line holds a key for each.
    try sweep(.{ .patterns = &one, .jobs = 2, .call = 0, .anchor = .start }, 4, 2);
    try sweep(.{ .patterns = &linked, .jobs = 2, .call = 0, .anchor = .start }, 14, 1);
    // A child that ends with no word, and one whose word is not one the runner reads.
    try sweep(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = 3 }, .call = 0, .anchor = .wait }, 0, 6);
    try sweep(.{ .patterns = &one, .jobs = 2, .forced = .{ .code = 0, .stdout = "done\n" }, .call = 0, .anchor = .wait }, 0, 6);
}

test "request: every allocation refused to the records of a target's outputs is out of memory, whichever of the three is asked (defect: the outputs of a target recorded from an allocation that failed)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    try kit.expectStatusAt(try kit.batchAt(bs, 0), 0, .ran);
    const req = try kit.some(*request.Req, s.l.req, "the request");
    const app = try entryOf(req, "root//p:app");
    var refused: usize = 0;
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var scratch = arena();
        defer scratch.deinit();
        var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
        const got = req.recordsOf(failing.allocator(), app) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            refused += 1;
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        // `app` and the two targets it was linked from.
        try t.expectEqual(@as(usize, 3), got.len);
        break;
    }
    // The set of the targets below `app` is made in two allocations, and the list of their records in one.
    try t.expect(refused >= 3);
}
