//! The failures of the store and of the allocator on the paths of outputs_test.zig: each store call and each allocation of a request
//! that writes the command lines and outputs of run and build, or runs a suite, a test with a dependency, a refused test and a refused
//! selection; and the allocations a sweep of a whole request reaches only by chance: in the refusals told of an output, in what the
//! request keeps of the outputs it wrote, in the refusal of a sub-target the target lacks and of a command line the renderer refuses,
//! and in the arena the request keeps the tests' view in.
//!
//! A test of this file never indexes a result it has not checked: what is not there prints what the request answered and fails the test.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const runner = @import("runner");
const job = @import("job");
const executor = job.executor;
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const store_mod = @import("store");
const tr = store_mod.tr_record;
const ac = store_mod.ac_record;
const tstr = store_mod.tstr;
const kit = @import("local_kit_test.zig");
const plan = @import("plan.zig");
const outputs = @import("outputs.zig");
const request = @import("request.zig");
const tested_mod = @import("tested.zig");
const okit = @import("outputs_kit_test.zig");
const t = std.testing;

const files = okit.files;
const arena = okit.arena;
const open = okit.open;
const expectStatus = okit.expectStatus;
const expectTests = okit.expectTests;
const expectPlaced = okit.expectPlaced;
const outputOf = okit.outputOf;
const refusalOf = okit.refusalOf;
const begun = okit.begun;

// ---------------------------------------------------------------------------------------------------------------------------------
// Failures of the store and of the allocator on those paths.

/// A sandbox that cannot run a process: each run is an error that is not a result.
const Broken = struct {
    runs: usize = 0,

    fn sandbox(b: *Broken) executor.Sandbox {
        return .{ .ctx = b, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(_: *anyopaque, _: Allocator, _: executor.Request) anyerror!executor.Finished {
        return error.SandboxBroke;
    }
};

const out_of_memory = "out of memory";

fn namesOutOfMemory(b: runner.Batch) bool {
    for (b.targets) |x| {
        if (std.mem.indexOf(u8, x.message, out_of_memory) != null) return true;
    }
    return false;
}

const Sweep = struct {
    co: kit.Checkout,
    patterns: []const labels.Pattern,
    verb: runner.Verb,
    /// The sandbox cannot run a process (the test of a pattern is refused, its target built).
    broken: bool = false,

    /// One whole request over `store`, its results allocated from `a`, `gpa` what the runner keeps; whether a target or a test failed
    /// with a message that names running out of memory, or the request's report holds such a message.
    fn run(w: Sweep, a: Allocator, gpa: Allocator, store: graph.ObjectStore) !bool {
        var scratch = arena();
        defer scratch.deinit();
        var s: kit.Setup = undefined;
        try s.init(scratch.allocator(), w.co, .{ .store = store, .gpa = gpa });
        defer s.deinit();
        var b: Broken = .{};
        if (w.broken) s.host.sandbox = b.sandbox();
        const rq = kit.requestOf(w.verb, w.patterns);
        const r = s.rn();
        _ = try r.begin(a, &rq);
        var named = false;
        for (w.patterns) |p| {
            if (w.verb == .@"test") {
                const tested = try r.testPattern(a, p);
                if (namesOutOfMemory(tested.batch)) named = true;
                for (tested.tests) |x| {
                    if (std.mem.indexOf(u8, x.message, out_of_memory) != null) named = true;
                }
            } else {
                if (namesOutOfMemory(try r.build(a, p))) named = true;
            }
        }
        try r.end(a);
        if (std.mem.indexOf(u8, try r.report(a), out_of_memory) != null) named = true;
        return named;
    }
};

fn storeFails(w: Sweep) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        m.fail_at = n;
        _ = w.run(ar.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(m.calls < n + 1);
        return;
    }
}

/// Whether the request ended with no allocation failed. Fails when the allocation `index` failed and neither a result nor the report
/// names it, printing where that allocation was made: the call that swallowed its out-of-memory is on that stack.
fn endedWithAll(failing: *t.FailingAllocator, index: usize, named: bool) !bool {
    if (!failing.has_induced_failure) return true;
    if (named) return false;
    std.debug.print("allocation {d} failed and the request still ended well; it was made at:\n", .{index});
    std.debug.dumpStackTrace(failing.getStackTrace());
    return error.TestUnexpectedResult;
}

fn runnerAllocationFails(w: Sweep) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = index });
        const named = w.run(ar.allocator(), failing.allocator(), m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (try endedWithAll(&failing, index, named)) return;
    }
}

fn resultAllocationFails(w: Sweep) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var ar = arena();
        defer ar.deinit();
        var m: kit.MemStore = .{ .a = ar.allocator() };
        var failing = t.FailingAllocator.init(ar.allocator(), .{ .fail_index = index });
        const named = w.run(failing.allocator(), t.allocator, m.store()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        if (try endedWithAll(&failing, index, named)) return;
    }
}

test "outputs: every store call that fails is the request's error, unchanged, for the command lines and outputs of run and build (defect: a store error taken for a failed target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const runs = [_]labels.Pattern{
        kit.target("o", "withextra"),
        kit.targetSub("o", "multi", &.{"go"}),
        kit.target("o", "unrenderable"),
        kit.target("o", "twin"),
        kit.target("o", "tool"),
    };
    try storeFails(.{ .co = co, .patterns = &runs, .verb = .run });
    const builds = [_]labels.Pattern{ kit.target("o", "twin"), kit.target("o", "tool") };
    try storeFails(.{ .co = co, .patterns = &builds, .verb = .build });
}

test "outputs: every allocation that fails is out of memory or a result that names it, for the command lines and outputs of run (defect: an allocation failure swallowed, or a leak on the way out)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const runs = [_]labels.Pattern{
        kit.target("o", "withextra"),
        kit.targetSub("o", "multi", &.{"go"}),
        kit.target("o", "unrenderable"),
        kit.target("o", "twin"),
        kit.target("o", "tool"),
    };
    try runnerAllocationFails(.{ .co = co, .patterns = &runs, .verb = .run });
    try resultAllocationFails(.{ .co = co, .patterns = &runs, .verb = .run });
}

test "tested: every store call that fails is the request's error, unchanged, for a suite, a test with a dependency, a refused test and a refused selection (defect: a store error taken for a test result)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const suite = [_]labels.Pattern{ kit.target("p", "suite"), kit.target("t", "dep_test"), kit.target("t", "blocked_test") };
    try storeFails(.{ .co = co, .patterns = &suite, .verb = .@"test" });
    const refused = [_]labels.Pattern{ kit.target("u", "no_command_test"), kit.target("v", "mixed") };
    try storeFails(.{ .co = co, .patterns = &refused, .verb = .@"test" });
    const ok = [_]labels.Pattern{kit.target("t", "ok_test")};
    try storeFails(.{ .co = co, .patterns = &ok, .verb = .@"test", .broken = true });
}

test "tested: every allocation that fails is out of memory or a result that names it, for a suite, a test with a dependency, a refused test and a refused selection (defect: an allocation failure swallowed, or a leak on the way out)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const suite = [_]labels.Pattern{ kit.target("p", "suite"), kit.target("t", "dep_test"), kit.target("t", "blocked_test") };
    try runnerAllocationFails(.{ .co = co, .patterns = &suite, .verb = .@"test" });
    try resultAllocationFails(.{ .co = co, .patterns = &suite, .verb = .@"test" });
    const refused = [_]labels.Pattern{ kit.target("u", "no_command_test"), kit.target("v", "mixed") };
    try runnerAllocationFails(.{ .co = co, .patterns = &refused, .verb = .@"test" });
    try resultAllocationFails(.{ .co = co, .patterns = &refused, .verb = .@"test" });
    const ok = [_]labels.Pattern{kit.target("t", "ok_test")};
    try runnerAllocationFails(.{ .co = co, .patterns = &ok, .verb = .@"test", .broken = true });
    try resultAllocationFails(.{ .co = co, .patterns = &ok, .verb = .@"test", .broken = true });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Failures of the allocator that a sweep of a whole request reaches only by chance: in the refusals told of an output, in what the request
// keeps of the outputs it wrote, in the refusal of a sub-target and of a command line, and in the arena that keeps the tests' view.

/// What a request holds of one target it built, as `outputs.collect` is given it: its providers, the result records of it and of what it
/// depends on, the store they are read from, and the host and the resolver of the request.
const Held = struct {
    s: *kit.Setup,
    providers: *const analysis.Collection,
    resolver: *const labels.Resolver,
    records: []const []const ac.Output,
    store: graph.ObjectStore,
    label: []const u8,

    /// The environment of a call: what the call makes is made in `a`, and what the request keeps in `kept`.
    fn env(h: Held, a: Allocator, kept: Allocator, placed: *std.StringHashMapUnmanaged(void)) outputs.Env {
        return .{
            .a = a,
            .request = kept,
            .store = h.store,
            .host = h.s.host.host(),
            .resolver = h.resolver,
            .placed = placed,
            .records = h.records,
        };
    }
};

/// Builds `pattern` in the request `req` of `s`, and gives what the request holds of the first target the pattern named; when it holds
/// none, prints why and fails.
fn heldOf(a: Allocator, s: *kit.Setup, req: *request.Req, pattern: labels.Pattern) !Held {
    _ = try req.build(a, pattern, false);
    const named = try kit.some([]const plan.Named, req.last, "the targets the pattern named");
    if (named.len == 0) {
        std.debug.print("the pattern named no target\n", .{});
        return error.TestUnexpectedResult;
    }
    const done = switch (req.slots[named[0].entry]) {
        .done => |d| d,
        else => {
            std.debug.print("{s} was not built\n", .{named[0].label});
            return error.TestUnexpectedResult;
        },
    };
    return .{
        .s = s,
        .providers = done.providers,
        .resolver = req.plan.resolver,
        .records = try req.recordsOf(a, named[0].entry),
        .store = s.host.store,
        .label = named[0].label,
    };
}

/// Puts bytes that are no folder record in `m` under the key of each directory output of `records`; gives how many directories there are.
fn damage(m: *kit.MemStore, records: []const []const ac.Output) !usize {
    var n: usize = 0;
    for (records) |outs| {
        for (outs) |o| {
            switch (o.what) {
                .directory => |digest| {
                    const key = tstr.keyOf(digest);
                    try m.store().put_create_only(&key, "other bytes");
                    n += 1;
                },
                else => {},
            }
        }
    }
    return n;
}

/// `outputs.collect` of `h` at the sub-target `sub` (with the command line too when `want_run`), each allocation of what it makes failing
/// in turn: each failure is out of memory, and the first call that fails none is the refusal `want`. What the call makes is made in memory
/// that cannot be made larger in place, so that what needs more room than the evaluation has left takes new memory, which can fail.
fn refusalAllocationFails(h: Held, sub: []const []const u8, want_run: bool, want: []const u8) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var scratch = arena();
        defer scratch.deinit();
        var fixed: Gate = .{ .backing = scratch.allocator(), .grows = false };
        var failing = t.FailingAllocator.init(fixed.allocator(), .{ .fail_index = index });
        var placed: std.StringHashMapUnmanaged(void) = .empty;
        const env = h.env(failing.allocator(), scratch.allocator(), &placed);
        const got = outputs.collect(env, h.providers, sub, h.label, want_run) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        try t.expectEqualStrings(want, try refusalOf(got));
        return;
    }
}

/// The same with each allocation of what the request keeps failing in turn: the first call that fails none finds the target with `n`
/// outputs, each of them kept as written.
fn placedAllocationFails(h: Held, n: usize) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.saturateCounters();
        var scratch = arena();
        defer scratch.deinit();
        var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
        var placed: std.StringHashMapUnmanaged(void) = .empty;
        const env = h.env(scratch.allocator(), failing.allocator(), &placed);
        const got = outputs.collect(env, h.providers, &.{}, h.label, false) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        switch (got) {
            .found => |f| {
                try t.expectEqual(n, f.outputs.len);
                try t.expectEqual(n, @as(usize, placed.count()));
            },
            .refused => |why| {
                std.debug.print("expected the target found, it was refused: {s}\n", .{why});
                return error.TestUnexpectedResult;
            },
        }
        return;
    }
}

test "outputs: an allocation that fails while a refusal is told is out of memory, for an output no record holds, one the store lacks and a directory it holds wrong (defect: a refusal told over an allocation that failed)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const x_path = try outputOf(a, co, "o", "twin");
    const d_path = try outputOf(a, co, "p", "dirs");
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("o", "twin"), kit.target("p", "dirs") };
    const rq = kit.requestOf(.build, &patterns);
    const req = try begun(a, &s, &rq);
    const twin = try heldOf(a, &s, req, patterns[0]);
    const dirs = try heldOf(a, &s, req, patterns[1]);
    // No record holds the output the target names.
    var unrecorded = twin;
    unrecorded.records = &.{};
    try refusalAllocationFails(unrecorded, &.{}, false, try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{x_path}));
    // A store that holds none of the bytes the records name.
    var empty: kit.MemStore = .{ .a = a };
    var lacking = twin;
    lacking.store = empty.store();
    const missing_object = try std.fmt.allocPrint(a, "cannot write `{s}`: the store does not hold it", .{x_path});
    try refusalAllocationFails(lacking, &.{}, false, missing_object);
    // A store that holds bytes that are no folder record under the key of the directory the target names.
    var damaged: kit.MemStore = .{ .a = a };
    const directories = try damage(&damaged, dirs.records);
    try t.expect(directories != 0);
    var wrong = dirs;
    wrong.store = damaged.store();
    const bad = "cannot write `{s}`: the store holds a directory record that is not the one its digest names";
    try refusalAllocationFails(wrong, &.{}, false, try std.fmt.allocPrint(a, bad, .{d_path}));
}

test "outputs: an allocation of what the request keeps that fails while outputs are written is out of memory, and a call that fails none keeps each output as written (defect: an output taken for written whose path was not kept)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "twin")};
    const rq = kit.requestOf(.build, &patterns);
    const req = try begun(a, &s, &rq);
    try placedAllocationFails(try heldOf(a, &s, req, patterns[0]), 2);
}

/// What a request answers for the sub-target `name` of `target` when the target has the sub-target `go` alone.
const lacking_sub = "requested sub target named `{s}` of target `{s}` is not available. Available subtargets are: `[\"go\"]`";

test "outputs: a sub-target the target lacks is a failed target that names the sub-target, the target and the names it has, and writes nothing (defect: a missing sub-target taken for the target's own outputs)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.targetSub("o", "multi", &.{"nothing"})};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:multi[nothing]", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, lacking_sub, .{ "nothing", x.label }), x.message);
    try t.expectEqual(@as(usize, 0), x.outputs.len);
    try expectPlaced(s.host, "/bin", 0);
}

test "outputs: every allocation that fails while a sub-target the target lacks is refused is out of memory, and a call that fails none refuses it (defect: an allocation failure taken for the refusal of a sub-target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "multi")};
    const rq = kit.requestOf(.build, &patterns);
    const req = try begun(a, &s, &rq);
    const multi = try heldOf(a, &s, req, patterns[0]);
    // A name so long that the message naming it needs more memory than the evaluation has left: an allocation the refusal makes fails.
    const long = try a.alloc(u8, 8 * 1024);
    @memset(long, 'n');
    const names = [_][]const u8{long};
    try refusalAllocationFails(multi, &names, false, try std.fmt.allocPrint(a, lacking_sub, .{ long, multi.label }));
}

test "outputs: every allocation that fails while a command line is refused is out of memory, and a call that fails none gives the renderer's refusal (defect: an allocation failure taken for the renderer's refusal)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    // The path the command line writes is the path of the output, which a build of the target alone gives. It is so long that the message
    // naming it needs more memory than the evaluation has left, so that an allocation the refusal makes fails.
    const path = try outputOf(a, co, "o", "longpath");
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "longpath")};
    const rq = kit.requestOf(.build, &patterns);
    const req = try begun(a, &s, &rq);
    const held = try heldOf(a, &s, req, patterns[0]);
    try refusalAllocationFails(held, &.{}, true, try std.fmt.allocPrint(a, "Path `{s}` does not have 50 parent(s)", .{path}));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The arena of a request: the room it has left when the tests' view is made.

/// An allocator that serves what its backing allocator does until it is told to refuse, and then serves nothing new, counting what it
/// refused. An arena over it takes a node from it only when what it holds is full: refusing leaves the arena the room it has. One that
/// does not `grows` never makes what it served larger in place, so that an arena over it takes a new node whenever it is full.
const Gate = struct {
    backing: Allocator,
    grows: bool = true,
    refusing: bool = false,
    refused: usize = 0,

    fn allocator(g: *Gate) Allocator {
        return .{ .ptr = g, .vtable = &vtable };
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        if (g.refusing) {
            g.refused += 1;
            return null;
        }
        return g.backing.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        if (g.refusing or !g.grows) return false;
        return g.backing.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        if (g.refusing or !g.grows) return null;
        return g.backing.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const g: *Gate = @ptrCast(@alignCast(ctx));
        g.backing.rawFree(memory, alignment, ret_addr);
    }
};

/// An arena over `gate` with one node that has exactly `x` bytes free, and `gate` refusing every other: the first allocation that does
/// not fit in those `x` bytes is the one that runs out of memory.
fn roomFor(gate: *Gate, x: usize) !std.heap.ArenaAllocator {
    var made = std.heap.ArenaAllocator.init(gate.allocator());
    errdefer made.deinit();
    const ma = made.allocator();
    // The arena takes one node for this, and has all of it free again.
    ma.free(try ma.alloc(u8, x + 64));
    const capacity = made.queryCapacity();
    try t.expect(capacity >= x);
    // What is taken from it now leaves `x` bytes.
    _ = try ma.alloc(u8, capacity - x);
    gate.refusing = true;
    return made;
}

/// The most bytes of room the sweep below gives the arena: the view `tested.run` makes of one test and its dependency takes less.
const room_max = 3072;

test "tested: every allocation of the request's arena that fails while the tests' view is made is out of memory, for a test with a dependency (defect: an allocation of the view taken for made)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "dep_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const req = try begun(a, &s, &rq);
    const batch = try req.build(a, patterns[0], false);
    const named = try kit.some([]const plan.Named, req.last, "the targets the pattern named");
    var x: usize = 0;
    while (x < room_max) : (x += 1) {
        defer kit.saturateCounters();
        var gate: Gate = .{ .backing = t.allocator };
        var room = try roomFor(&gate, x);
        defer room.deinit();
        // The request's arena is this one while the tests are viewed, and is the request's again before anything else is asked of it.
        const kept = req.arena;
        req.arena = room;
        const outcome = tested_mod.run(req, a, patterns[0], batch, named);
        room = req.arena;
        req.arena = kept;
        const got = outcome catch |e| {
            if (e == error.OutOfMemory and gate.refused != 0) continue;
            std.debug.print("{d} bytes of room: the call ended in {s}, and the arena refused {d}\n", .{ x, @errorName(e), gate.refused });
            return error.TestUnexpectedResult;
        };
        // A call that ended well asked for no more than the room it had.
        if (gate.refused != 0) {
            std.debug.print("{d} bytes of room: the arena refused {d}, and the call ended well\n", .{ x, gate.refused });
            return error.TestUnexpectedResult;
        }
        try expectTests(got, 1);
        break;
    }
    try s.rn().end(a);
}
