//! The local runner (local.zig) over fixture repositories in scratch directories, with a fake host and a fake sandbox: what a second build
//! finds, what two checkouts share, what an edit rebuilds, and what the network is asked for.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const runner = @import("runner");
const kit = @import("local_kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

fn expectAll(b: runner.Batch, status: runner.Status) !void {
    try t.expect(b.targets.len != 0);
    for (b.targets) |x| {
        if (x.status != status) std.debug.print("{s}: {s} ({s})\n", .{ x.label, @tagName(x.status), x.message });
        try t.expectEqual(status, x.status);
    }
}

test "local runner: a second build of a three-target fixture runs no process (defect: the local cache unused)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var st = t.tmpDir(.{});
    defer st.cleanup();
    var ds = graph.DirStore.init(a, st.dir);
    const co = try kit.Checkout.onDisk(a, &tmp, &kit.files);
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    const rq = kit.requestOf(.build, &patterns);

    var first: kit.Setup = undefined;
    try first.init(a, co, .{ .store = ds.store() });
    defer first.deinit();
    const one = try kit.buildAll(a, first.rn(), &rq);
    try expectAll(one[0], .ran);
    try t.expectEqual(@as(usize, 3), first.sandbox.runs);
    try t.expectEqual(runner.Summary{ .jobs = 3, .ran = 3 }, one[0].jobs);

    // A second command: a fresh runner over the same store.
    var second: kit.Setup = undefined;
    try second.init(a, co, .{ .store = ds.store(), .request = "req2" });
    defer second.deinit();
    const two = try kit.buildAll(a, second.rn(), &rq);
    try expectAll(two[0], .hit);
    try t.expectEqual(@as(usize, 0), second.sandbox.runs);
    try t.expectEqual(@as(usize, 0), second.host.starts());
    try t.expectEqual(runner.Summary{ .jobs = 3, .cached = 3 }, two[0].jobs);
}

test "local runner: two checkouts at different paths share the store's records (defect: a key that holds the checkout's path)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var one_dir = t.tmpDir(.{ .iterate = true });
    defer one_dir.cleanup();
    var two_dir = t.tmpDir(.{ .iterate = true });
    defer two_dir.cleanup();
    var st = t.tmpDir(.{});
    defer st.cleanup();
    var ds = graph.DirStore.init(a, st.dir);
    const here = try kit.Checkout.onDisk(a, &one_dir, &kit.files);
    const there = try kit.Checkout.onDisk(a, &two_dir, &kit.files);
    try t.expect(!std.mem.eql(u8, here.root, there.root));
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    const rq = kit.requestOf(.build, &patterns);

    var first: kit.Setup = undefined;
    try first.init(a, here, .{ .store = ds.store() });
    defer first.deinit();
    try expectAll((try kit.buildAll(a, first.rn(), &rq))[0], .ran);
    try t.expectEqual(@as(usize, 3), first.sandbox.runs);

    var second: kit.Setup = undefined;
    try second.init(a, there, .{ .store = ds.store(), .request = "req2" });
    defer second.deinit();
    const b = (try kit.buildAll(a, second.rn(), &rq))[0];
    try expectAll(b, .hit);
    try t.expectEqual(@as(usize, 0), second.sandbox.runs);
    try t.expectEqual(runner.Summary{ .jobs = 3, .cached = 3 }, b.jobs);
}

test "local runner: editing a dependency's source builds it and its dependents again, and nothing else (defect: a stale dependent, or every target built again)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var st = t.tmpDir(.{});
    defer st.cleanup();
    var ds = graph.DirStore.init(a, st.dir);
    const co = try kit.Checkout.onDisk(a, &tmp, &kit.files);
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "b") };
    const rq = kit.requestOf(.build, &patterns);

    var first: kit.Setup = undefined;
    try first.init(a, co, .{ .store = ds.store() });
    defer first.deinit();
    _ = try kit.buildAll(a, first.rn(), &rq);

    try kit.put(tmp.dir, "p/a.c", "int a_changed;\n");
    var second: kit.Setup = undefined;
    try second.init(a, co, .{ .store = ds.store(), .request = "req2" });
    defer second.deinit();
    const two = try kit.buildAll(a, second.rn(), &rq);
    // `a` and `app` again; `b` found. The second pattern's `b` was answered by the first one: no job again.
    try t.expectEqual(runner.Summary{ .jobs = 3, .cached = 1, .ran = 2 }, two[0].jobs);
    try t.expectEqual(runner.Summary{}, two[1].jobs);
    try t.expectEqual(runner.Status.hit, try kit.statusOf(two[1], "root//p:b"));
    try t.expectEqual(@as(usize, 2), second.sandbox.runs);
    try t.expectEqualStrings("cc", second.sandbox.words.items[0]);
    try t.expectEqualStrings("ld", second.sandbox.words.items[1]);

    // The same tree again: everything is found.
    var third: kit.Setup = undefined;
    try third.init(a, co, .{ .store = ds.store(), .request = "req3" });
    defer third.deinit();
    const three = try kit.buildAll(a, third.rn(), &rq);
    try expectAll(three[0], .hit);
    try t.expectEqual(@as(usize, 0), third.sandbox.runs);
}

/// The rule of the package `d`: `ask` has one output, a download of its `url` pinned by the SHA-256 `sha`.
const ask_bzl =
    \\def _ask(ctx):
    \\    out = ctx.actions.download_file("pinned.bin", ctx.attrs.url, sha256 = ctx.attrs.sha)
    \\    return [DefaultInfo(default_output = out)]
    \\ask = rule(impl = _ask, attrs = {"url": attrs.string(), "sha": attrs.string()})
    \\
;

/// `kit.files` and the package `d` with one target that downloads `body`, pinned by its SHA-256, from `url`.
fn downloadFiles(a: Allocator, url: []const u8, body: []const u8) ![]const [2][]const u8 {
    const pin = try std.fmt.allocPrint(a, "{s}", .{&kit.hex(kit.sha(body))});
    const build = try std.fmt.allocPrint(a, "load(\"//d:defs.bzl\", \"ask\")\nask(name = \"ask\", url = \"{s}\", sha = \"{s}\")\n", .{ url, pin });
    var out: std.ArrayList([2][]const u8) = .empty;
    try out.appendSlice(a, &kit.files);
    try out.append(a, .{ "d/defs.bzl", ask_bzl });
    try out.append(a, .{ "d/RULES", build });
    return out.items;
}

test "local runner: no request is made but the fetch of a pinned file (defect: a network call the rules did not pin)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const url = "https://pinned.example.invalid/pinned.bin";
    const body = "pinned bytes\n";
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var st = t.tmpDir(.{});
    defer st.cleanup();
    var ds = graph.DirStore.init(a, st.dir);
    const co = try kit.Checkout.onDisk(a, &tmp, try downloadFiles(a, url, body));
    var net: kit.Net = .{ .a = a, .known = url, .body = body };
    const patterns = [_]labels.Pattern{kit.target("d", "ask")};
    const rq = kit.requestOf(.build, &patterns);

    var first: kit.Setup = undefined;
    try first.init(a, co, .{ .store = ds.store(), .fetcher = net.fetcher() });
    defer first.deinit();
    try expectAll((try kit.buildAll(a, first.rn(), &rq))[0], .ran);
    try t.expectEqual(@as(usize, 1), net.urls.items.len);
    try t.expectEqualStrings(url, net.urls.items[0]);

    // A second command finds the result: no request.
    var second: kit.Setup = undefined;
    try second.init(a, co, .{ .store = ds.store(), .fetcher = net.fetcher(), .request = "req2" });
    defer second.deinit();
    try expectAll((try kit.buildAll(a, second.rn(), &rq))[0], .hit);
    try t.expectEqual(@as(usize, 1), net.urls.items.len);

    // Targets with no download ask for nothing, in a store that holds nothing yet.
    var empty = t.tmpDir(.{});
    defer empty.cleanup();
    var fresh = graph.DirStore.init(a, empty.dir);
    var third: kit.Setup = undefined;
    try third.init(a, co, .{ .store = fresh.store(), .fetcher = net.fetcher(), .request = "req3" });
    defer third.deinit();
    const others = [_]labels.Pattern{ kit.target("p", "app"), kit.pkg("q") };
    const rq2 = kit.requestOf(.build, &others);
    const b = try kit.buildAll(a, third.rn(), &rq2);
    try expectAll(b[0], .ran);
    try expectAll(b[1], .ran);
    try t.expectEqual(@as(usize, 1), net.urls.items.len);
}

test "local runner: a download no pin names is refused by the fetch, not made (defect: any other URL fetched)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const body = "pinned bytes\n";
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const co = try kit.Checkout.onDisk(a, &tmp, try downloadFiles(a, "https://elsewhere.example.invalid/x.bin", body));
    // The network knows another URL: the one the rule names is asked for, refused, and the target fails.
    var net: kit.Net = .{ .a = a, .known = "https://pinned.example.invalid/pinned.bin", .body = body };
    const patterns = [_]labels.Pattern{kit.target("d", "ask")};
    const rq = kit.requestOf(.build, &patterns);
    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .fetcher = net.fetcher() });
    defer s.deinit();
    const b = (try kit.buildAll(a, s.rn(), &rq))[0];
    try t.expectEqual(runner.Status.failed, b.targets[0].status);
    try t.expectEqual(@as(usize, 1), net.urls.items.len);
    try t.expectEqualStrings("https://elsewhere.example.invalid/x.bin", net.urls.items[0]);
    try t.expectEqual(runner.Summary{ .jobs = 1, .failed = 1 }, b.jobs);
}
