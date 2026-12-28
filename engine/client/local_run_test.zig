//! The local runner's answers for `build`, `run` and `test`: the outputs it writes and where, the command line of a `RunInfo`, the results
//! of tests and their rerun key, the refusals of an output it cannot write, and the events and the report a request leaves in the store.
//!
//! A test of this file never indexes a result it has not checked: a batch, a target, an output or a placed path that is not there prints
//! each target's label, status and message (or each path placed) and fails the test, so the log says what the runner answered.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const runner = @import("runner");
const job = @import("job");
const executor = job.executor;
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const store_mod = @import("store");
const tr = store_mod.tr_record;
const kit = @import("local_kit_test.zig");
const plan = @import("plan.zig");
const outputs = @import("outputs.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory fixture `kit.files`, a store in memory.
fn open(a: Allocator, s: *kit.Setup, fs: []const [2][]const u8, opts: kit.Setup.Options) !void {
    try s.init(a, try kit.Checkout.memory(a, fs), opts);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a failing test prints, and how a result is picked without a bounds check that panics.

/// Prints every target of every batch: its label, status, message and the number of outputs it gave.
fn show(bs: []const runner.Batch) void {
    for (bs, 0..) |b, i| {
        std.debug.print("batch {d}: {d} targets\n", .{ i, b.targets.len });
        for (b.targets) |x| std.debug.print("  {s}: {s}, {d} outputs, message `{s}`\n", .{ x.label, @tagName(x.status), x.outputs.len, x.message });
    }
}

/// Prints a batch and the result of each test of `got`.
fn showTested(got: runner.Tested) void {
    const one = [_]runner.Batch{got.batch};
    show(&one);
    for (got.tests) |x| std.debug.print("  test {s}: {s}, message `{s}`\n", .{ x.label, @tagName(x.status), x.message });
}

/// The target `at` of the batch `b` of `bs`; when the request answered less, prints what it answered and fails.
fn pick(bs: []const runner.Batch, b: usize, at: usize) !runner.Built {
    if (b < bs.len and at < bs[b].targets.len) return bs[b].targets[at];
    std.debug.print("expected target {d} of batch {d}; the request answered {d} batches\n", .{ at, b, bs.len });
    show(bs);
    return error.TestUnexpectedResult;
}

/// The target `at` of the batch `b`, which must have ended as `want`.
fn expectStatus(bs: []const runner.Batch, b: usize, at: usize, want: runner.Status) !runner.Built {
    const x = try pick(bs, b, at);
    if (x.status != want) {
        std.debug.print("{s}: expected {s}, got {s}\n", .{ x.label, @tagName(want), @tagName(x.status) });
        show(bs);
        return error.TestUnexpectedResult;
    }
    return x;
}

/// The target `at` of the batch `b`, which must have given `n` outputs.
fn withOutputs(bs: []const runner.Batch, b: usize, at: usize, n: usize) !runner.Built {
    const x = try pick(bs, b, at);
    if (x.outputs.len != n) {
        std.debug.print("{s}: expected {d} outputs, got {d}\n", .{ x.label, n, x.outputs.len });
        show(bs);
        return error.TestUnexpectedResult;
    }
    return x;
}

/// The path of the output `at` of `x`; `x` is of the batch `bs` shown when it has no such output.
fn pathAt(bs: []const runner.Batch, x: runner.Built, at: usize) ![]const u8 {
    if (at < x.outputs.len) return x.outputs[at].path;
    std.debug.print("{s}: expected an output {d}, got {d} outputs\n", .{ x.label, at, x.outputs.len });
    show(bs);
    return error.TestUnexpectedResult;
}

/// The command line of the `RunInfo` of `x`.
fn runOf(bs: []const runner.Batch, x: runner.Built) ![]const []const u8 {
    if (x.run) |r| return r;
    std.debug.print("{s}: expected a RunInfo command line, got none\n", .{x.label});
    show(bs);
    return error.TestUnexpectedResult;
}

/// The result `at` of the tests of `got`, which must be `want`.
fn expectTest(got: runner.Tested, at: usize, want: runner.TestStatus) !runner.TestResult {
    if (at < got.tests.len and got.tests[at].status == want) return got.tests[at];
    std.debug.print("expected test {d} to be {s}; {d} tests\n", .{ at, @tagName(want), got.tests.len });
    showTested(got);
    return error.TestUnexpectedResult;
}

/// Fails, printing what was answered, unless every target was built or found and every test passed or skipped.
fn expectOk(got: runner.Tested) !void {
    if (got.ok()) return;
    std.debug.print("the request did not end well\n", .{});
    showTested(got);
    return error.TestUnexpectedResult;
}

/// Fails, printing what was answered, unless every target of `b` was built or found.
fn expectBatchOk(b: runner.Batch) !void {
    if (b.ok()) return;
    std.debug.print("the build did not end well\n", .{});
    const one = [_]runner.Batch{b};
    show(&one);
    return error.TestUnexpectedResult;
}

fn showPlaces(h: *const kit.Host) void {
    for (h.places.items) |p| std.debug.print("  placed {s} ({s})\n", .{ p.path, @tagName(p.what) });
}

/// What the host was asked to write at a path that ends in `suffix`; when nothing, prints each path it was asked to write and fails.
fn placedAt(h: *const kit.Host, suffix: []const u8) !kit.Place {
    if (kit.placedAt(h, suffix)) |p| return p;
    std.debug.print("nothing was placed at a path that ends in `{s}`\n", .{suffix});
    showPlaces(h);
    return error.TestUnexpectedResult;
}

const File = struct { bytes: []const u8, executable: bool };

/// The file placed at a path that ends in `suffix`.
fn fileAt(h: *const kit.Host, suffix: []const u8) !File {
    const p = try placedAt(h, suffix);
    switch (p.what) {
        .file => |f| return .{ .bytes = f.bytes, .executable = f.executable },
        else => {
            std.debug.print("`{s}` was placed as {s}, not as a file\n", .{ p.path, @tagName(p.what) });
            showPlaces(h);
            return error.TestUnexpectedResult;
        },
    }
}

/// Fails unless a directory was placed at a path that ends in `suffix`.
fn expectDirectoryAt(h: *const kit.Host, suffix: []const u8) !void {
    const p = try placedAt(h, suffix);
    if (p.what == .directory) return;
    std.debug.print("`{s}` was placed as {s}, not as a directory\n", .{ p.path, @tagName(p.what) });
    showPlaces(h);
    return error.TestUnexpectedResult;
}

/// The text of the symbolic link placed at a path that ends in `suffix`.
fn linkAt(h: *const kit.Host, suffix: []const u8) ![]const u8 {
    const p = try placedAt(h, suffix);
    switch (p.what) {
        .symlink => |text| return text,
        else => {
            std.debug.print("`{s}` was placed as {s}, not as a link\n", .{ p.path, @tagName(p.what) });
            showPlaces(h);
            return error.TestUnexpectedResult;
        },
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Build.

test "local runner: a build writes each default output once at its path below the project root (defect: an output not written, or written twice)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "app") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const first = try withOutputs(bs, 0, 0, 1);
    const second = try withOutputs(bs, 1, 0, 1);
    const path = try pathAt(bs, first, 0);
    try t.expect(std.mem.endsWith(u8, path, "/app"));
    try t.expectEqualStrings(path, try pathAt(bs, second, 0));
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/app"));
    const p = try placedAt(s.host, "/app");
    try t.expectEqualStrings(path, p.path);
    const f = try fileAt(s.host, "/app");
    try t.expect(!f.executable);
    try kit.expectContains(f.bytes, " ld ");
    // The verb `build` has no command line to give.
    try t.expect(first.run == null);
}

test "local runner: a directory output is written as the directory and each entry of it (defect: a directory output placed as nothing, or as one file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "dirs")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    const dir = try pathAt(bs, x, 0);
    try t.expect(std.mem.endsWith(u8, dir, "/d"));
    try expectDirectoryAt(s.host, "/d");
    try t.expect((try fileAt(s.host, "/d/content")).executable);
    try t.expectEqualStrings("content", try linkAt(s.host, "/d/link"));
    try expectDirectoryAt(s.host, "/d/sub");
    const inner = try fileAt(s.host, "/d/sub/inner");
    try t.expect(!inner.executable);
    try t.expectEqualStrings("inner", inner.bytes);
}

test "local runner: a sub-target gives the output it names, and a name the target lacks is a refusal (defect: the sub-target's output taken for the target's)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.targetSub("p", "dirs", &.{"content"}), kit.targetSub("p", "dirs", &.{"nothing"}) };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    try t.expectEqualStrings("root//p:dirs[content]", x.label);
    try t.expect(std.mem.endsWith(u8, try pathAt(bs, x, 0), "/d/content"));
    // The directory it is in is written whole.
    _ = try placedAt(s.host, "/d/content");
    const y = try expectStatus(bs, 1, 0, .failed);
    try t.expectEqualStrings("root//p:dirs[nothing]", y.label);
    try t.expect(y.message.len != 0);
}

test "local runner: a source is an output that is not written, and a forwarded output is written from the dependency's record (defect: a source looked for in a result record)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "source"), kit.target("p", "fwd"), kit.target("p", "bare") };
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const source = try expectStatus(bs, 0, 0, .ran);
    try t.expect(std.mem.endsWith(u8, try pathAt(bs, source, 0), "p/a.c"));
    try t.expectEqual(@as(usize, 0), kit.placedCount(s.host, "p/a.c"));
    const fwd = try expectStatus(bs, 1, 0, .ran);
    try t.expect(std.mem.endsWith(u8, try pathAt(bs, fwd, 0), "/a.o"));
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/a.o"));
    _ = try withOutputs(bs, 2, 0, 0);
}

test "local runner: run gives the command line of the RunInfo with the path of the output it names, and writes that output (defect: a command line of a path nothing was written at)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "app"), kit.target("p", "bare") };
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const app = try withOutputs(bs, 0, 0, 1);
    const run = try runOf(bs, app);
    if (run.len != 2) {
        std.debug.print("{s}: expected a command line of 2 words, got {d}\n", .{ app.label, run.len });
        show(bs);
        return error.TestUnexpectedResult;
    }
    try t.expectEqualStrings(try pathAt(bs, app, 0), run[0]);
    try t.expectEqualStrings("--flag", run[1]);
    try t.expectEqual(@as(usize, 1), kit.placedCount(s.host, "/app"));
    // A target with no RunInfo has no command line.
    const bare = try pick(bs, 1, 0);
    try t.expect(bare.run == null);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Test.

test "local runner: test writes no output (defect: a test request that fills the working directory)" {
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
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectOk(got);
    if (s.host.places.items.len != 0) {
        std.debug.print("a test request placed {d} outputs\n", .{s.host.places.items.len});
        showPlaces(s.host);
        return error.TestUnexpectedResult;
    }
    const one = [_]runner.Batch{got.batch};
    _ = try withOutputs(&one, 0, 0, 0);
}

test "local runner: a test passes, fails with its log, runs out of time or skips itself (defect: a verdict taken from the wrong status)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("p", "good_test"), kit.target("p", "bad_test"), kit.target("p", "slow_test"), kit.target("p", "skip_test") };
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const good = try r.testPattern(a, patterns[0]);
    const bad = try r.testPattern(a, patterns[1]);
    const slow = try r.testPattern(a, patterns[2]);
    const skip = try r.testPattern(a, patterns[3]);
    try r.end(a);
    const passed = try expectTest(good, 0, .pass);
    try t.expectEqualStrings("root//p:good_test", passed.label);
    try expectOk(good);
    const failed = try expectTest(bad, 0, .fail);
    try kit.expectContains(failed.message, "stdout ");
    try kit.expectContains(failed.message, "(4 bytes)");
    try t.expect(!bad.ok());
    _ = try expectTest(slow, 0, .timeout);
    _ = try expectTest(skip, 0, .skip);
    try expectOk(skip);
}

test "local runner: a test runs again only when its rerun key changes (defect: a stale test result, or a test run at every request)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fs = try kit.filesWith(a, "RULES.toml", kit.rules_rerun_src);
    const co = try kit.Checkout.memory(a, fs);
    var st: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const same = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r1" } }};
    const other = [_]runner.Setting{.{ .key = "rerun", .value = .{ .string = "r2" } }};
    var runs: [3]usize = undefined;
    for ([_][]const runner.Setting{ &same, &same, &other }, 0..) |cfg, i| {
        var s: kit.Setup = undefined;
        try s.init(a, co, .{ .store = st.store(), .request = try std.fmt.allocPrint(a, "req{d}", .{i}) });
        defer s.deinit();
        var rq = kit.requestOf(.@"test", &patterns);
        rq.config = cfg;
        const r = s.rn();
        _ = try r.begin(a, &rq);
        const got = try r.testPattern(a, patterns[0]);
        try r.end(a);
        try expectOk(got);
        runs[i] = s.sandbox.runs;
    }
    // The first request builds the case file (no process: a write) and runs the test; the same key again runs nothing; a new one runs it.
    try t.expectEqual(@as(usize, 1), runs[0]);
    try t.expectEqual(@as(usize, 0), runs[1]);
    try t.expectEqual(@as(usize, 1), runs[2]);
}

/// A sandbox that cannot run a process: each run is an error that is not a result.
const Broken = struct {
    runs: usize = 0,

    fn sandbox(b: *Broken) executor.Sandbox {
        return .{ .ctx = b, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, _: Allocator, _: executor.Request) anyerror!executor.Finished {
        const b: *Broken = @ptrCast(@alignCast(ctx));
        b.runs += 1;
        return error.SandboxBroke;
    }
};

test "local runner: a test the sandbox cannot run is refused with the sandbox's own words, under the label of its target (defect: a sandbox error that ends the request, or a refusal with another label)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    var broken: Broken = .{};
    s.host.sandbox = broken.sandbox();
    const patterns = [_]labels.Pattern{kit.target("p", "good_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    // The case file is a write, not a process: the target is built, and only the test needs the sandbox.
    const one = [_]runner.Batch{got.batch};
    _ = try expectStatus(&one, 0, 0, .ran);
    const refused = try expectTest(got, 0, .refused);
    try t.expectEqual(@as(usize, 1), got.tests.len);
    try t.expectEqualStrings("root//p:good_test", refused.label);
    try t.expectEqualStrings("the sandbox could not run the test", refused.message);
    try t.expectEqual(@as(usize, 1), broken.runs);
    try t.expect(!got.ok());
}

// ---------------------------------------------------------------------------------------------------------------------------------
// An output that cannot be written.

const after_bzl =
    \\def _after(ctx):
    \\    out = ctx.actions.declare_output(ctx.label.name + ".done")
    \\    ctx.actions.run(cmd_args("ld", out.as_output()), category = "after")
    \\    return [DefaultInfo(default_output = out)]
    \\after = rule(impl = _after, attrs = {"deps": attrs.list(attrs.dep())})
    \\
;

const r_build =
    \\load("//r:after.bzl", "after")
    \\after(name = "after_a", deps = ["//p:a"])
    \\after(name = "after_dirs", deps = ["//p:dirs"])
    \\
;

/// `kit.files` and package `r`, whose targets depend on `p:a` and `p:dirs` and give an output of their own: building one builds its
/// dependency without writing the dependency's output.
fn filesWithAfter(a: Allocator) ![]const [2][]const u8 {
    // Package `r` depends on `p:a` and `p:dirs`, which are private to `p` unless made visible.
    const visible_a = try std.mem.replaceOwned(u8, a, kit.p_build, "lib(name = \"a\", src = \"a.c\")", "lib(name = \"a\", src = \"a.c\", visibility = [\"PUBLIC\"])");
    const visible = try std.mem.replaceOwned(u8, a, visible_a, "dirs(name = \"dirs\")", "dirs(name = \"dirs\", visibility = [\"PUBLIC\"])");
    if (std.mem.eql(u8, visible, kit.p_build) or std.mem.eql(u8, visible, visible_a)) {
        std.debug.print("kit.p_build no longer holds the targets `a` and `dirs` this test makes visible\n", .{});
        return error.TestUnexpectedResult;
    }
    var out: std.ArrayList([2][]const u8) = .empty;
    for (kit.files) |f| try out.append(a, if (std.mem.eql(u8, f[0], "p/RULES")) .{ f[0], visible } else f);
    try out.appendSlice(a, &.{ .{ "r/after.bzl", after_bzl }, .{ "r/RULES", r_build } });
    return out.items;
}

/// The path the first output of `package:name` is written at, from a build of it alone in a store of its own.
fn outputOf(a: Allocator, co: kit.Checkout, package_path: []const u8, name: []const u8) ![]const u8 {
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target(package_path, name)};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try withOutputs(bs, 0, 0, 1);
    return pathAt(bs, x, 0);
}

/// The keys of the objects of `m` that start with `prefix`.
fn keysWith(a: Allocator, m: *kit.MemStore, prefix: []const u8) ![]const []const u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    for (m.objects.keys()) |k| {
        if (std.mem.startsWith(u8, k, prefix)) try keys.append(a, k);
    }
    return keys.items;
}

/// Fails, printing each key of the store, unless the store holds `n` objects whose key starts with `prefix`.
fn expectObjects(a: Allocator, m: *kit.MemStore, prefix: []const u8, n: usize) ![]const []const u8 {
    const keys = try keysWith(a, m, prefix);
    if (keys.len != n) {
        std.debug.print("expected {d} objects under `{s}`, got {d}; the store holds:\n", .{ n, prefix, keys.len });
        for (m.objects.keys()) |k| std.debug.print("  {s}\n", .{k});
        return error.TestUnexpectedResult;
    }
    return keys;
}

test "local runner: an output no result record holds is a failed target that names the output (defect: an output looked for in a record that lacks it taken for a crash or for written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("p", "a")};
    const rq = kit.requestOf(.build, &patterns);
    var path: []const u8 = undefined;
    {
        var built_once: kit.Setup = undefined;
        try built_once.init(a, co, .{ .store = m.store() });
        defer built_once.deinit();
        const first = try kit.buildAll(a, built_once.rn(), &rq);
        path = try pathAt(first, try withOutputs(first, 0, 0, 1), 0);
    }
    // The record of the target, as a store that lost what it recorded would hold it: the same key, no outputs.
    const keys = try expectObjects(a, &m, "ns/shared/tr/", 1);
    const record = try tr.decode(a, m.objects.get(keys[0]) orelse return error.TestUnexpectedResult);
    var emptied = record;
    emptied.outputs = &.{};
    const bytes = try tr.encode(a, emptied);
    m.remove(keys[0]);
    try m.store().put_create_only(keys[0], bytes);

    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//p:a", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{path}), x.message);
    try t.expectEqual(@as(usize, 0), kit.placedCount(s.host, "/a.o"));
}

test "local runner: an output whose blob the store lost after it was built is a failed target that names the output (defect: a missing blob taken for a written file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, try filesWithAfter(a));
    const path = try outputOf(a, co, "p", "a");
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store() });
    defer s.deinit();
    // The first pattern builds `p:a` for its dependent and writes the dependent's output, not `p:a`'s; the second asks for it.
    const patterns = [_]labels.Pattern{ kit.target("r", "after_a"), kit.target("p", "a") };
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const first = try r.build(a, patterns[0]);
    try expectBatchOk(first);
    for (try keysWith(a, &m, "cas/l/")) |k| m.remove(k);
    const second = try r.build(a, patterns[1]);
    try r.end(a);
    const bs = [_]runner.Batch{ first, second };
    const x = try expectStatus(&bs, 1, 0, .failed);
    try t.expectEqualStrings("root//p:a", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "cannot write `{s}`: the store does not hold it", .{path}), x.message);
    try t.expectEqual(@as(usize, 0), kit.placedCount(s.host, "/a.o"));
}

test "local runner: a directory output whose folder record is not the one its digest names is a failed target that names the output (defect: a damaged directory written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, try filesWithAfter(a));
    const path = try outputOf(a, co, "p", "dirs");
    var m: kit.MemStore = .{ .a = a };
    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store() });
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.target("r", "after_dirs"), kit.target("p", "dirs") };
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const first = try r.build(a, patterns[0]);
    try expectBatchOk(first);
    // Other bytes under the key of each folder record.
    const keys = try keysWith(a, &m, "trees/");
    if (keys.len == 0) {
        std.debug.print("the build of `r:after_dirs` stored no folder record\n", .{});
        return error.TestUnexpectedResult;
    }
    for (keys) |k| {
        m.remove(k);
        try m.store().put_create_only(k, "other bytes");
    }
    const second = try r.build(a, patterns[1]);
    try r.end(a);
    const bs = [_]runner.Batch{ first, second };
    const x = try expectStatus(&bs, 1, 0, .failed);
    try t.expectEqualStrings("root//p:dirs", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "cannot write `{s}`: the store holds a directory record that is not the one its digest names", .{path}), x.message);
    try t.expectEqual(@as(usize, 0), kit.placedCount(s.host, "/d"));
}

test "outputs: a target whose providers hold no DefaultInfo, or one with no list of default outputs, is refused and does not crash (defect: an unchecked optional or union access on a provider that is not what the analysis gives)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &kit.files);
    const made = try plan.make(a, co.tree, kit.linux, &.{});
    const resolver = switch (made) {
        .plan => |p| p.resolver,
        .refused => |why| {
            std.debug.print("the plan was refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    };
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    var placed: std.StringHashMapUnmanaged(void) = .empty;
    const env: outputs.Env = .{
        .a = a,
        .request = a,
        .store = s.host.store,
        .host = s.host.host(),
        .resolver = resolver,
        .placed = &placed,
        .records = &.{},
    };
    // No provider at all.
    const empty: analysis.Collection = .{ .providers = &.{} };
    const none = try outputs.collect(env, &empty, &.{}, "root//p:x", false);
    try t.expectEqualStrings("the target gives no DefaultInfo", try refusalOf(none));
    // A DefaultInfo whose every field is None.
    const provider = analysis.builtin.named("DefaultInfo");
    const values = try a.alloc(eval.value.Value, provider.fields.len);
    @memset(values, .none);
    const info = try a.create(analysis.Instance);
    info.* = .{ .provider = provider, .values = values };
    const providers = [_]*analysis.Instance{info};
    const bare: analysis.Collection = .{ .providers = &providers };
    const unlisted = try outputs.collect(env, &bare, &.{}, "root//p:x", false);
    try t.expectEqualStrings("its DefaultInfo has no list of default outputs", try refusalOf(unlisted));
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
}

/// The reason `got` is a refusal; when it is not one, prints that and fails.
fn refusalOf(got: outputs.Result) ![]const u8 {
    switch (got) {
        .refused => |why| return why,
        .found => |f| {
            std.debug.print("expected a refusal, got {d} outputs\n", .{f.outputs.len});
            return error.TestUnexpectedResult;
        },
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Events and the report.

test "local runner: the events of a request are in the store, and the report names each target (defect: a request that leaves no log)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s, &kit.files, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "app")};
    const rq = kit.requestOf(.build, &patterns);
    const r = s.rn();
    const id = try r.begin(a, &rq);
    try t.expectEqualStrings("req1", id);
    try expectBatchOk(try r.build(a, patterns[0]));
    try r.end(a);
    const log = try kit.logOf(a, s.host.store, "req1");
    try kit.expectContains(log, "root//p:app");
    try kit.expectContains(log, "Jobs: 3 (cached: 0, ran: 3, failed: 0) (ended)");
    const report = try r.report(a);
    try kit.expectContains(report, "root//p:app");
    try kit.expectContains(report, "root//p:a");
    try kit.expectContains(report, "root//p:b");
}
