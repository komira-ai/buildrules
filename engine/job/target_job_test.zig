//! The target job (target_job.zig) over a repository in memory, the job kit's store and its fake sandbox: a hit, a build, the key it
//! refuses, its dependencies' records, the namespaces it writes, a failed command, and two jobs for one key.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const store = @import("store");
const records = store.records;
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");
const rk = @import("repo_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

test "target job: a hit reads no file of the tree and runs no process (defect: the target analysed again on a hit)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
    const app = try r.build("//p:app", rk.trusted);
    try t.expectEqual(records.Put.written, app.put);
    // The two compilations and the link ran; the note is written in-process.
    try t.expectEqual(@as(usize, 3), r.fake.runs);

    r.forget();
    r.fake.runs = 0;
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, r.inputs("//p:app", rk.trusted, app.record.key), &failure);
    try t.expect(o == .hit);
    try t.expectEqual(@as(usize, 0), r.treeCalls());
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqualSlices(u8, &app.digest, &o.hit.digest);
    try t.expect(o.hit.namespace == .shared);
    try t.expectEqual(@as(?bool, null), o.hit.cutoff);
}

test "target job: a dependent builds from the providers finalKey gives for its dependencies (defect: a runner whose dependencies were hits has no providers to hand their dependents)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    const lib_a = try r.build("//p:a", rk.trusted);
    const lib_b = try r.build("//p:b", rk.trusted);
    // A runner that found both libraries as hits holds no `Built.providers`: it keys each one, and hands its dependents the providers the
    // key's analysis gave.
    r.table.entries.items.len = 0;
    for ([_]target_job.Built{ lib_a, lib_b }, [_][]const u8{ "//p:a", "//p:b" }) |built, target| {
        var failure: target_job.Failure = .{};
        const k = try target_job.finalKey(a, r.inputs(target, rk.trusted, undefined), &failure);
        try t.expectEqualStrings(built.label, k.key.label);
        try t.expectEqualSlices(u8, &built.record.key, &k.key.digest);
        try r.table.entries.append(a, .{ .sha256 = built.record.providers.sha256, .collection = k.key.providers });
    }
    const app = try r.build("//p:app", rk.trusted);
    try t.expectEqual(records.Put.written, app.put);
}

test "target job: a key that is not the target's is refused before anything runs or is written (defect: a stale key's record written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    _ = try r.build("//p:a", rk.trusted);
    _ = try r.build("//p:b", rk.trusted);
    const keyed = try r.keyed("//p:app", rk.trusted);
    const right = keyed.digest;
    var wrong = right;
    wrong[0] ^= 1;
    const objects = r.m.objects.count();
    r.fake.runs = 0;
    var failure: target_job.Failure = .{};
    const o = try target_job.run(a, r.inputs("//p:app", rk.trusted, wrong), &failure);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.key_mismatch, o.refused.kind);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}: its key at this tree is {s}, not the expected {s}", .{
        keyed.label, &rk.hex(right), &rk.hex(wrong),
    }), o.refused.message);
    try rk.expectContains(keyed.label, "root//p:app (");
    try t.expectEqual(@as(usize, 0), r.fake.runs);
    try t.expectEqual(objects, r.m.objects.count());
}

test "target job: a dependency whose record the store lacks is named (defect: analysed without its dependency's providers)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    const lib_a = try r.build("//p:a", rk.trusted);
    // A key for `b` that names no record: the caller handed a key no job built.
    try r.keys.append(a, .{ .label = try std.mem.replaceOwned(u8, a, lib_a.label, "p:a", "p:b"), .key = kit.sha("never built") });
    var failure: target_job.Failure = .{};
    const k = try target_job.finalKey(a, r.inputs("//p:app", rk.trusted, undefined), &failure);
    try t.expect(k == .refused);
    try t.expectEqual(target_job.Refusal.dep_record, k.refused.kind);
    try rk.expectContains(k.refused.message, ": the store holds no result of its dependency `root//p:b (root//cfg:linux#");
    try rk.expectContains(k.refused.message, &rk.hex(kit.sha("never built")));
    try t.expectEqualStrings("dependencies", failure.step);

    // With no key for `b` at all, the job says so.
    r.keys.items.len = 1;
    const o = try target_job.run(a, r.inputs("//p:app", rk.trusted, kit.sha("any")), &failure);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.dep_key, o.refused.kind);
    try rk.expectContains(o.refused.message, ": no key was given for its dependency `root//p:b (root//cfg:linux#");
}

test "target job: an untrusted job writes only its principal's namespace, and a shared lookup misses (defect: an untrusted result shared)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    const b = try r.build("//p:a", rk.alice);
    try t.expect(b.namespace == .private);
    try t.expectEqualStrings("alice", b.namespace.private.name);
    try t.expectEqual(@as(usize, 1), r.count("ns/private/alice/tr/"));
    try t.expectEqual(@as(usize, 1), r.count("ns/private/alice/ac/"));
    try t.expectEqual(@as(usize, 0), r.count("ns/shared/"));

    const k: @import("key").target_key.Key = .{ .digest = b.record.key, .final = true };
    try t.expect(try records.get_target_result(a, r.m.store(), .shared, k) == null);
    // Its principal finds it.
    try t.expect(try records.get_target_result(a, r.m.store(), .{ .private = rk.alice.principal }, k) != null);

    // The key does not depend on who builds: a trusted job under the same key misses, runs the action again and writes the shared namespace.
    try t.expectEqualSlices(u8, &b.record.key, &try r.keyOf("//p:a", rk.trusted));
    r.fake.runs = 0;
    const shared = try r.run("//p:a", rk.trusted);
    try t.expect(shared == .built);
    try t.expect(shared.built.namespace == .shared);
    try t.expectEqual(@as(usize, 1), r.fake.runs);
}

test "target job: a command that fails leaves no result record, and names its log (defect: a failed build stored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    r.fake.behave = kit.fails;
    const o = try r.run("//p:a", rk.trusted);
    try t.expect(o == .failed);
    try t.expectEqualStrings("cc a", o.failed.action);
    try t.expectEqual(executorStatus(3), o.failed.status);
    try t.expectEqual(kit.blobOf("boom\n"), o.failed.stderr);
    try t.expectEqual(kit.blobOf("partial\n"), o.failed.stdout);
    try t.expectEqual(@as(usize, 0), r.count("/tr/"));
    try t.expectEqual(@as(usize, 0), r.count("/ac/"));
}

fn executorStatus(code: u8) @import("executor.zig").Status {
    return .{ .exited = code };
}

/// A store that runs `then` once, before the first record of a namespace (an `ns/` object) is written through it, then answers as `m`.
const Racing = struct {
    m: *kit.MemStore,
    then: *const fn (ctx: *anyopaque) anyerror!void,
    ctx: *anyopaque,
    fired: bool = false,

    fn store(x: *Racing) graph.ObjectStore {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Racing {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, k: []const u8) anyerror![]u8 {
        return of(ctx).m.store().get(gpa, k);
    }

    fn getRange(ctx: *anyopaque, k: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).m.store().get_range(k, offset, buf);
    }

    fn put(ctx: *anyopaque, k: []const u8, bytes: []const u8) anyerror!void {
        const x = of(ctx);
        if (!x.fired and std.mem.startsWith(u8, k, "ns/")) {
            x.fired = true;
            try x.then(x.ctx);
        }
        return x.m.store().put_create_only(k, bytes);
    }

    fn putReplace(ctx: *anyopaque, k: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).m.store().put_replace(k, bytes, tag);
    }
};

/// The job that wins the race: run in full while the other job is between its run and its first record.
const First = struct {
    r: *rk.Repo,
    fake: kit.Fake,
    key: rk.Digest,
    outcome: ?target_job.Outcome = null,

    fn go(ctx: *anyopaque) anyerror!void {
        const f: *First = @ptrCast(@alignCast(ctx));
        var in = f.r.inputs("//p:a", rk.trusted, f.key);
        in.sandbox = f.fake.sandbox();
        var failure: target_job.Failure = .{};
        f.outcome = try target_job.run(f.r.a, in, &failure);
    }
};

test "target job: two jobs for one key leave one result, the first written (defect: a second job replaced the first's record)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    // Each run writes the fake clock, so the two jobs' outputs differ: the first's run at 100, the second's at 0.
    r.fake.behave = kit.stamp;
    const k = try r.keyOf("//p:a", rk.trusted);
    var first: First = .{ .r = &r, .fake = .{ .behave = kit.stamp, .clock = 100 }, .key = k };
    var racing: Racing = .{ .m = r.m, .then = First.go, .ctx = &first };
    var in = r.inputs("//p:a", rk.trusted, k);
    in.store = racing.store();
    var failure: target_job.Failure = .{};
    const second = try target_job.run(a, in, &failure);

    try t.expect(first.outcome.? == .built);
    const won = first.outcome.?.built;
    try t.expectEqual(records.Put.written, won.put);
    try t.expect(second == .built);
    try t.expectEqual(records.Put.existed, second.built.put);
    try t.expectEqualSlices(u8, &won.digest, &second.built.digest);
    try t.expectEqualDeep(won.record.outputs, second.built.record.outputs);
    try t.expectEqual(@as(usize, 1), r.count("ns/shared/tr/"));
    const stored = (try records.get_target_result(a, r.m.store(), .shared, .{ .digest = k, .final = true })).?;
    try t.expectEqualSlices(u8, &won.digest, &stored.digest);
    // Both ran their command; the second's output is not the one stored.
    try t.expectEqual(@as(usize, 1), r.fake.runs);
    try t.expectEqual(@as(usize, 1), first.fake.runs);
}

test "target job: with no platform the target is configured as cquery configures one, and its dependents name it so (defect: a job with no platform refused)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var r: rk.Repo = undefined;
    try r.init(a, &rk.files);
    var failure: target_job.Failure = .{};
    for ([_][]const u8{ "//p:a", "//p:b", "//p:app" }) |target| {
        var in = r.inputs(target, rk.trusted, undefined);
        in.platform = null;
        const k = try target_job.finalKey(a, in, &failure);
        try t.expect(k == .key);
        // RULES.toml names no default platform and the target none: `<unspecified>`, as `buck2 cquery` gives it.
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "root{s} (<unspecified>)", .{target}), k.key.label);
        in.expected = k.key.digest;
        const o = try target_job.run(a, in, &failure);
        try t.expect(o == .built);
        try r.keep(o.built);
    }
    // The compilations and the link ran.
    try t.expectEqual(@as(usize, 3), r.fake.runs);
}

test "target job: with no platform, a default platform that is no platform refuses the job, and every allocation's failure is out of memory, never another answer" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var fs: [rk.files.len][2][]const u8 = rk.files;
    for (&fs) |*f| {
        if (std.mem.eql(u8, f[0], "p/RULES")) f[1] = rk.p_build ++ "lib(name = \"x\", src = \"a.c\", default_target_platform = \"//cfg:nope\")\n";
    }
    var r: rk.Repo = undefined;
    try r.init(a, &fs);
    var failure: target_job.Failure = .{};
    var in = r.inputs("//p:x", rk.trusted, undefined);
    in.platform = null;
    const refused = try target_job.finalKey(a, in, &failure);
    try t.expectEqual(target_job.Refusal.graph, refused.refused.kind);
    try t.expectStringStartsWith(refused.refused.message, "//p:x: ");
    // The same refusal under each allocation's failure in turn: out of memory, until a run with memory enough refuses as the first.
    var r_i: usize = 0;
    while (r_i < 100_000) : (r_i += 1) {
        var each = arena();
        defer each.deinit();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = r_i });
        const k = target_job.finalKey(failing.allocator(), in, &failure) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings(refused.refused.message, k.refused.message);
        break;
    } else return error.TestNeverHadMemoryEnough;
    // The key of a target with no default platform whose dependencies were built (each looked up among them), each allocation failing
    // in turn until one run has memory enough.
    for ([_][]const u8{ "//p:a", "//p:b" }) |dep| {
        var d = r.inputs(dep, rk.trusted, undefined);
        d.platform = null;
        d.expected = (try target_job.finalKey(a, d, &failure)).key.digest;
        try r.keep((try target_job.run(a, d, &failure)).built);
    }
    in.deps = r.keys.items;
    const want = (try target_job.finalKey(a, blk: {
        var x = in;
        x.target = "//p:app";
        break :blk x;
    }, &failure)).key;
    var i: usize = 0;
    while (i < 100_000) : (i += 1) {
        var each = arena();
        defer each.deinit();
        var failing = std.testing.FailingAllocator.init(each.allocator(), .{ .fail_index = i });
        var plain = in;
        plain.target = "//p:app";
        const k = target_job.finalKey(failing.allocator(), plain, &failure) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings(want.label, k.key.label);
        try t.expectEqualSlices(u8, &want.digest, &k.key.digest);
        break;
    } else return error.TestNeverHadMemoryEnough;
}
