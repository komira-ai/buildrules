//! The local runner's request (request.zig, local.zig), its own arena refused each allocation in turn at the places the sweeps of
//! request_test.zig over what `Config.gpa` is asked for do not reach: while the request opens, while a pattern is planned, keyed and
//! answered, while a target fails or is not built, while children start and end; and the records of a target's outputs refused an
//! allocation.
//!
//! What a request keeps is allocated in an arena over `Config.gpa`, which asks its allocator for memory only when the node it holds is
//! full, so the sweeps of request_test.zig, which refuse what `gpa` is asked for, refuse the few allocations that start a node. Here the
//! arena's allocator is a `Gate`: it lends the arena one large buffer and lets the node grow in place each time the arena asks, so the
//! arena asks once for each allocation that does not fit in what it holds, and the gate refuses the ask of one number. What the arena
//! still holds is used up (`burn`) when the gate is armed and each time the runner reads or writes the store, so that the allocation
//! after it asks.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const events = @import("events");
const runner = @import("runner");
const job = @import("job");
const executor = job.executor;
const kit = @import("local_kit_test.zig");
const rkit = @import("request_kit_test.zig");
const local = @import("local.zig");
const request = @import("request.zig");
const t = std.testing;

const x_files = rkit.x_files;
const Scripted = rkit.Scripted;
const Hiding = rkit.Hiding;
const entryOf = rkit.entryOf;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory repository `fs`, a store in memory unless `opts` gives one.
fn open(a: Allocator, s: *kit.Setup, fs: []const [2][]const u8, opts: kit.Setup.Options) !void {
    try s.init(a, try kit.Checkout.memory(a, fs), opts);
}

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

    /// Makes `a` take the memory of its nodes from the gate, and fills its first node, so that every allocation after asks. This and
    /// `burn` read the arena's own fields (`state.buffer_list`, `state.end_index`, `child_allocator`) as std.heap.ArenaAllocator of
    /// zig 0.15.2 lays them out, the zig_next pin of rules/pins this module builds with: a new pin may move them.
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
