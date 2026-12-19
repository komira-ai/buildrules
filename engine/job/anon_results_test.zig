//! The stored results of anon targets (anon_results.zig): a job that asks for an anon target whose result another job stored under the
//! same key finds it and does not analyse it; a changed attribute, source or dependency is another key; the anon target's name is in no
//! key; a request among the attributes enters the key by its stored result; and each failure, by its message.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const analysis = @import("analysis");
const anon = @import("anon");
const key = @import("key");
const store = @import("store");
const anon_results = @import("anon_results.zig");
const kit = @import("kit_test.zig");
const ak = @import("anon_kit_test.zig");
const t = std.testing;

/// Targets of rule `r`: `a` and `b` ask for one unit under one name, `c` for a unit of another `v`, `d` for `a`'s unit under another
/// name, `e` for it under no name.
const units =
    \\r(name = "a", v = "x", unit = "//:serde-1.0.0-build-target")
    \\r(name = "b", v = "x", unit = "//:serde-1.0.0-build-target")
    \\r(name = "c", v = "y", unit = "//:serde-1.0.0-build-target")
    \\r(name = "d", v = "x", unit = "//:serde-1.0.0-test-target")
    \\r(name = "e", v = "x")
    \\
;

test "anon results: a second job with the same key finds the stored result and runs no analysis" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const first = try w.job(a, &repo, "//:a", null, &failure);
    try t.expectEqual(@as(usize, 1), first.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 0), first.cache.found.items.len);
    const stored = try first.build(a);
    try t.expectEqual(@as(usize, 1), stored.len);
    try t.expectEqual(store.records.Put.written, stored[0].put);
    try t.expectEqualSlices(u8, &stored[0].digest.?, &first.cache.analysed.items[0].result.?);

    const second = try w.job(a, &repo, "//:b", null, &failure);
    try t.expectEqual(@as(usize, 0), second.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 1), second.cache.found.items.len);
    try t.expectEqualSlices(u8, &stored[0].digest.?, &second.cache.found.items[0].result.?);
    // Its providers are the stored ones, and its action list holds no action of the unit: nothing of it runs in this job.
    try t.expectEqualStrings("x()", second.out());
    try t.expectEqual(@as(usize, 0), second.actions.records.len);
    try t.expect(second.cache.found.items[0].actions == null);
}

test "anon results: a changed attribute digest misses, and the unit is analysed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    _ = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    const other = try w.job(a, &repo, "//:c", null, &failure);
    try t.expectEqual(@as(usize, 1), other.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 0), other.cache.found.items.len);
    try t.expectEqualStrings("y()", other.out());
    try t.expectEqual(@as(usize, 1), other.actions.records.len);
}

test "anon results: the unit's name does not enter the key: another name, or none, finds the result stored under the first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const first = try w.job(a, &repo, "//:a", null, &failure);
    const stored = try first.build(a);
    for ([_][]const u8{ "//:d", "//:e" }) |target| {
        const j = try w.job(a, &repo, target, null, &failure);
        try t.expectEqual(@as(usize, 0), j.cache.analysed.items.len);
        try t.expectEqual(@as(usize, 1), j.cache.found.items.len);
        try t.expectEqualSlices(u8, &stored[0].digest.?, &j.cache.found.items[0].result.?);
        // The two anon targets are two in their jobs: their names differ, so do their keys in the job.
        try t.expect(!std.mem.eql(u8, &first.cache.entries.items[0].digest, &j.cache.entries.items[0].digest));
    }
}

test "anon results: two names of one key in one job are two analyses and one stored result, the second write finding the first" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, "r(name = \"t\", v = \"x\", unit = \"//:one\", twice = True)\n", &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const j = try w.job(a, &repo, "//:t", null, &failure);
    try t.expectEqual(@as(usize, 2), j.cache.analysed.items.len);
    const stored = try j.build(a);
    try t.expectEqual(store.records.Put.written, stored[0].put);
    try t.expectEqual(store.records.Put.existed, stored[1].put);
    // The second takes the digest of the record under the key, which the first wrote: what a dependent's key reads.
    try t.expectEqualSlices(u8, &stored[0].digest.?, &stored[1].digest.?);
    try t.expectEqualSlices(u8, &stored[0].digest.?, &j.cache.analysed.items[1].result.?);
}

test "anon results: a request among the attributes enters the key by its stored result: unstored, the key is predicted and not looked up; stored first, a later job finds both" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a,
        \\r(name = "a", v = "top", chain = "dep")
        \\r(name = "b", v = "top", chain = "dep", unit = "//:top")
        \\
    , &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const first = try w.job(a, &repo, "//:a", null, &failure);
    // The request `dep` was looked up (one read of the store, a miss); `top`, whose key it is in, was not: its key is predicted.
    try t.expectEqual(@as(usize, 1), w.mem.calls);
    try t.expectEqual(@as(usize, 2), first.cache.analysed.items.len);
    const dep = first.cache.analysed.items[0];
    const top = first.cache.analysed.items[1];

    // Stored before its request, the anon target's key is still predicted.
    var f: anon_results.Failure = .{};
    try t.expectError(error.PredictedKey, first.results.put(a, top, &.{}, &.{}, &f));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "anon target `{s}`: its key is predicted: a reference among its attributes has no stored result", .{top.text}), f.message);

    _ = try first.buildOne(a, dep);
    _ = try first.buildOne(a, top);
    const second = try w.job(a, &repo, "//:b", null, &failure);
    try t.expectEqual(@as(usize, 0), second.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 2), second.cache.found.items.len);
    try t.expectEqualStrings("top(dep())", second.out());
}

test "anon results: a promise artifact among the attributes enters the key by the stored result of the anon target that promised it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a,
        \\r(name = "a", v = "top", chain = "promise")
        \\r(name = "b", v = "top", chain = "promise")
        \\
    , &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const first = try w.job(a, &repo, "//:a", null, &failure);
    try t.expectEqual(@as(usize, 2), first.cache.analysed.items.len);
    _ = try first.build(a);
    const second = try w.job(a, &repo, "//:b", null, &failure);
    try t.expectEqual(@as(usize, 0), second.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 2), second.cache.found.items.len);
}

test "anon results: a source among the attributes enters the key by its content: an edit misses, the same bytes at another checkout find" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};
    const build = "r(name = \"s\", v = \"x\", src = \"a.txt\")\n";
    var checkouts: [3]ak.Repo = undefined;
    for (&checkouts, [_][]const u8{ "one", "two", "one" }) |*repo, content| try repo.init(a, build, &.{.{ "a.txt", content }});
    defer for (&checkouts) |*repo| repo.deinit();

    _ = try (try w.job(a, &checkouts[0], "//:s", null, &failure)).build(a);
    const edited = try w.job(a, &checkouts[1], "//:s", null, &failure);
    try t.expectEqual(@as(usize, 1), edited.cache.analysed.items.len);
    const same = try w.job(a, &checkouts[2], "//:s", null, &failure);
    try t.expectEqual(@as(usize, 1), same.cache.found.items.len);
}

test "anon results: a dependency among the attributes enters the key by the digest of its stored record; without one the key is predicted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a,
        \\tool(name = "tool")
        \\r(name = "g", v = "x", tool = ":tool")
        \\
    , &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    w.deps = &.{.{ .name = "tool", .digest = [_]u8{1} ** 32 }};
    _ = try (try w.job(a, &repo, "//:g", null, &failure)).build(a);
    try t.expectEqual(@as(usize, 1), (try w.job(a, &repo, "//:g", null, &failure)).cache.found.items.len);

    w.deps = &.{.{ .name = "tool", .digest = [_]u8{2} ** 32 }};
    try t.expectEqual(@as(usize, 1), (try w.job(a, &repo, "//:g", null, &failure)).cache.analysed.items.len);

    w.deps = &.{};
    const calls = w.mem.calls;
    const unkeyed = try w.job(a, &repo, "//:g", null, &failure);
    try t.expectEqual(calls, w.mem.calls);
    try t.expectEqual(@as(usize, 1), unkeyed.cache.analysed.items.len);
    try t.expectError(error.PredictedKey, unkeyed.buildOne(a, unkeyed.cache.analysed.items[0]));
}

test "anon results: a result stored in a principal's namespace is found by that principal and not by a shared lookup" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    w.namespace = .{ .private = try store.records.Principal.init("dev-1") };
    _ = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    w.namespace = .shared;
    try t.expectEqual(@as(usize, 1), (try w.job(a, &repo, "//:b", null, &failure)).cache.analysed.items.len);
    w.namespace = .{ .private = try store.records.Principal.init("dev-1") };
    try t.expectEqual(@as(usize, 1), (try w.job(a, &repo, "//:b", null, &failure)).cache.found.items.len);
}

/// The one object of `m` whose key starts with `prefix`.
fn objectAt(m: *kit.MemStore, prefix: []const u8) []const u8 {
    var found: ?[]const u8 = null;
    for (m.objects.keys()) |k| if (std.mem.startsWith(u8, k, prefix)) {
        std.debug.assert(found == null);
        found = k;
    };
    return found.?;
}

test "anon results: a stored record that is not one fails the analysis that finds it, naming the anon target, the key and the refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const first = try w.job(a, &repo, "//:a", null, &failure);
    _ = try first.build(a);
    const object = objectAt(&w.mem, "ns/shared/tr/");
    try w.mem.objects.put(a, object, "not a record");
    try t.expectError(error.AnalysisFailed, w.job(a, &repo, "//:b", null, &failure));
    const hex = object["ns/shared/tr/".len..];
    // //:b asks for the unit //:a asked for, so the anon target is the one the first job analysed.
    const named = try std.fmt.allocPrint(a, "anon target `{s}`: its stored result `{s}` could not be read: BadMagic", .{ first.cache.analysed.items[0].text, hex });
    try t.expect(std.mem.indexOf(u8, failure.message, named) != null);
}

test "anon results: a stored result whose providers' blob the store lost is a miss, and the unit is analysed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const stored = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    w.mem.remove(&store.ac_record.blobKey(stored[0].providers.sha256));
    const again = try w.job(a, &repo, "//:b", null, &failure);
    try t.expectEqual(@as(usize, 1), again.cache.analysed.items.len);
    try t.expectEqual(@as(usize, 0), again.cache.found.items.len);
}

test "anon results: a providers' blob the store loses between the lookup and its read is a miss, and the unit is analysed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    _ = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    w.forget_blobs = true;
    const again = try w.job(a, &repo, "//:b", null, &failure);
    try t.expectEqual(@as(usize, 1), again.cache.analysed.items.len);
}

test "anon results: a write that finds a record under the key whose blobs are gone keeps it, and gives no digest, so no key is made from a record the store does not give" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    // The unit under the name of `//:a` writes a blob that holds that name; lost, its record is a miss.
    const first = try w.job(a, &repo, "//:a", null, &failure);
    const stored = try first.build(a);
    const written = first.cache.analysed.items[0].actions.?.records[0].payload.write.content;
    w.mem.remove(&store.ac_record.blobKey(kit.sha(written)));

    // Under another name, the unit is analysed again and writes another blob; the record under the key stays, a miss still.
    const second = try w.job(a, &repo, "//:d", null, &failure);
    try t.expectEqual(@as(usize, 1), second.cache.analysed.items.len);
    const again = try second.build(a);
    try t.expectEqual(store.records.Put.existed, again[0].put);
    try t.expect(stored[0].digest != null);
    try t.expect(again[0].digest == null);
    try t.expect(second.cache.analysed.items[0].result == null);
}

test "anon results: providers that cannot be read back fail the analysis, naming the anon target and the error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    _ = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    w.unreadable = true;
    try t.expectError(error.AnalysisFailed, w.job(a, &repo, "//:b", null, &failure));
    try t.expect(std.mem.indexOf(u8, failure.message, "could not be read: Unreadable") != null);
}

test "anon results: providers a store cannot keep are refused by put with provider_values.zig's message, and nothing is stored" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, "r(name = \"t\", v = \"x\", bad = True)\n", &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const j = try w.job(a, &repo, "//:t", null, &failure);
    const before = w.mem.objects.count();
    var f: anon_results.Failure = .{};
    try t.expectError(error.Unstorable, j.results.put(a, j.cache.analysed.items[0], &.{}, &.{}, &f));
    try t.expectEqualStrings("the rule `u` of `root//defs.bzl` returned providers a store cannot keep: `providers[P].x` holds a lambda of `root//defs.bzl`. Change `u` so that its providers hold data, or a function defined at the top level of a module, in its place", f.message);
    try t.expectEqual(before, w.mem.objects.count());
}

test "anon results: put refuses an anon target whose result was found: it has no analysis to store" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    _ = try (try w.job(a, &repo, "//:a", null, &failure)).build(a);
    const j = try w.job(a, &repo, "//:b", null, &failure);
    var f: anon_results.Failure = .{};
    try t.expectError(error.NotAnalysed, j.results.put(a, j.cache.found.items[0], &.{}, &.{}, &f));
}

/// A key context over the tree of `repo` whose resolver declares no cell `root`: every path of the repository is refused.
fn cellless(a: Allocator, repo: *ak.Repo) !key.Context {
    const src = "[cells]\nother = \".\"\n";
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = try rules_toml.load(a, "RULES.toml", src, &refusal);
    const r = try a.create(labels.Resolver);
    var lf: labels.Failure = .{};
    r.* = try labels.Resolver.init(a, rules, &lf);
    return .{ .tree = repo.mem.tree(), .resolver = r, .config_keys = [_]u8{6} ** 32, .engine = "engine 1" };
}

test "anon results: a key that cannot be made fails the analysis, and put, with the key's message naming the anon target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};
    const bad = try cellless(a, &repo);

    try t.expectError(error.AnalysisFailed, w.job(a, &repo, "//:a", bad, &failure));
    try t.expect(std.mem.indexOf(u8, failure.message, "//:serde-1.0.0-build-target (anon: ") != null);

    const j = try w.job(a, &repo, "//:a", null, &failure);
    j.results.context = bad;
    var f: anon_results.Failure = .{};
    const e = j.cache.analysed.items[0];
    try t.expectError(error.KeyFailed, j.results.put(a, e, &.{}, &.{}, &f));
    try t.expect(std.mem.startsWith(u8, f.message, try std.fmt.allocPrint(a, "{s}: ", .{e.text})));
}

test "anon results: action keys given twice are stored once, and outputs in any order sorted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo: ak.Repo = undefined;
    try repo.init(a, units, &.{});
    defer repo.deinit();
    var w = ak.World.init(a);
    var failure: analysis.Failure = .{};

    const j = try w.job(a, &repo, "//:a", null, &failure);
    const e = j.cache.analysed.items[0];
    const blob = try store.records.put_blob(w.mem.store(), "b");
    const outs = [_]anon_results.Output{
        .{ .path = "out/z", .what = .{ .file = .{ .mode = 0o644, .blob = blob } } },
        .{ .path = "out/a", .what = .{ .file = .{ .mode = 0o644, .blob = blob } } },
    };
    const keys = [_]key.Digest{ [_]u8{9} ** 32, [_]u8{3} ** 32, [_]u8{9} ** 32 };
    var f: anon_results.Failure = .{};
    _ = try j.results.put(a, e, &outs, &keys, &f);
    const bytes = w.mem.objects.get(objectAt(&w.mem, "ns/shared/tr/")).?;
    const rec = try store.tr_record.decode(a, bytes);
    try t.expectEqual(@as(usize, 2), rec.actions.len);
    try t.expectEqualStrings("out/a", rec.outputs[0].path);
    try t.expectEqualStrings("out/z", rec.outputs[1].path);
}

/// The scenario the sweeps run: a job stores a chain of two units, and a second job finds both; then a third job asks for a unit of
/// another `v` and stores it.
fn scenario(a: Allocator, w: *ak.World, repo: *ak.Repo, failure: *analysis.Failure) !void {
    _ = try (try w.job(a, repo, "//:a", null, failure)).build(a);
    const found = try w.job(a, repo, "//:b", null, failure);
    try t.expectEqual(@as(usize, 2), found.cache.found.items.len);
    _ = try (try w.job(a, repo, "//:c", null, failure)).build(a);
}

const sweep_build =
    \\r(name = "a", v = "top", chain = "dep")
    \\r(name = "b", v = "top", chain = "dep")
    \\r(name = "c", v = "y")
    \\
;

test "anon results: with each allocation refused in turn, the scenario fails with OutOfMemory or as it would" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            var repo: ak.Repo = undefined;
            try repo.init(a, sweep_build, &.{});
            defer repo.deinit();
            var w = ak.World.init(a);
            var failure: analysis.Failure = .{};
            scenario(a, &w, &repo, &failure) catch |e| {
                if (refused and e == error.AnalysisFailed) return error.OutOfMemory;
                return e;
            };
        }
    };
    try ak.sweepRuns({}, Run.run);
}

test "anon results: with the store failing from each call on, a lookup fails the analysis naming the store's error, and a write gives it unchanged" {
    var n: usize = 0;
    while (true) : (n += 1) {
        defer kit.saturateCounters();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var repo: ak.Repo = undefined;
        try repo.init(a, sweep_build, &.{});
        defer repo.deinit();
        var w = ak.World.init(a);
        w.mem.fail_at = n;
        var failure: analysis.Failure = .{};
        scenario(a, &w, &repo, &failure) catch |e| {
            if (e == error.AnalysisFailed) {
                try t.expect(std.mem.indexOf(u8, failure.message, "could not be read: Transport") != null);
            } else try t.expectEqual(error.Transport, e);
            continue;
        };
        try t.expect(w.mem.calls <= n);
        break;
    }
}
