//! What outputs.zig gives a request beyond the plain default output, and what tested.zig does with the tests a pattern selects: a command
//! line that hides an output, one that names a sub-target's own, one the renderer refuses, one whose output no record holds, outputs
//! whose paths start alike; a `test_suite`, a test that names a dependency's output, a test whose dependency failed, a test the runner
//! refuses, a selection it refuses, and the failures of the store and of the allocator on those paths.
//!
//! A test of this file never indexes a result it has not checked: a batch, a target, a test or a placed path that is not there prints what
//! the request answered and fails the test, so the log says what the runner did.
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
const kit = @import("local_kit_test.zig");
const plan = @import("plan.zig");
const outputs = @import("outputs.zig");
const t = std.testing;

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository: the kit's, and packages `o` (outputs), `t` (tests), `u` (a test the runner refuses) and `v` (a selection it refuses).

const o_defs =
    \\def _tool(ctx):
    \\    return [
    \\        DefaultInfo(default_output = ctx.attrs.src),
    \\        RunInfo(args = cmd_args("go", ctx.attrs.dep[DefaultInfo].default_outputs)),
    \\    ]
    \\tool = rule(impl = _tool, attrs = {"src": attrs.source(), "dep": attrs.dep()})
    \\def _withextra(ctx):
    \\    main = ctx.actions.declare_output("main")
    \\    extra = ctx.actions.declare_output("extra")
    \\    ctx.actions.run(cmd_args("mk", main.as_output()), category = "main")
    \\    ctx.actions.run(cmd_args("mk", extra.as_output()), category = "extra")
    \\    return [DefaultInfo(default_output = main), RunInfo(args = cmd_args(main, hidden = [extra]))]
    \\withextra = rule(impl = _withextra, attrs = {})
    \\def _unrenderable(ctx):
    \\    out = ctx.actions.declare_output("out")
    \\    ctx.actions.run(cmd_args("mk", out.as_output()), category = "mk")
    \\    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out, parent = 50))]
    \\unrenderable = rule(impl = _unrenderable, attrs = {})
    \\def _twin(ctx):
    \\    x = ctx.actions.declare_output("x")
    \\    xy = ctx.actions.declare_output("xy")
    \\    ctx.actions.run(cmd_args("mk", x.as_output(), xy.as_output()), category = "mk")
    \\    return [DefaultInfo(default_outputs = [x, xy])]
    \\twin = rule(impl = _twin, attrs = {})
    \\def _multi(ctx):
    \\    out = ctx.actions.declare_output("bin")
    \\    ctx.actions.run(cmd_args("mk", out.as_output()), category = "mk")
    \\    go = [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out, "--go"))]
    \\    return [DefaultInfo(default_output = out, sub_targets = {"go": go}), RunInfo(args = cmd_args(out, "--whole"))]
    \\multi = rule(impl = _multi, attrs = {})
    \\
;

const o_build =
    \\load("//o:defs.bzl", "tool", "withextra", "unrenderable", "twin", "multi")
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a", src = "a.c")
    \\tool(name = "tool", src = "a.c", dep = ":a")
    \\withextra(name = "withextra")
    \\unrenderable(name = "unrenderable")
    \\twin(name = "twin")
    \\multi(name = "multi")
    \\
;

/// `testcase` is a test whose command is its verdict, its case file and each default output of its dependencies.
const t_defs =
    \\def _testcase(ctx):
    \\    note = ctx.actions.write(ctx.label.name + ".case", "case " + ctx.label.name)
    \\    args = [ctx.attrs.verdict, note]
    \\    for d in ctx.attrs.deps:
    \\        args.extend(d[DefaultInfo].default_outputs)
    \\    return [
    \\        DefaultInfo(default_output = note),
    \\        ExternalRunnerTestInfo(type = "custom", command = args, labels = []),
    \\    ]
    \\testcase = rule(impl = _testcase, attrs = {"verdict": attrs.string(default = "pass"), "deps": attrs.list(attrs.dep(), default = [])})
    \\
;

const t_build =
    \\load("//t:defs.bzl", "testcase")
    \\load("//p:defs.bzl", "lib", "bad")
    \\lib(name = "lib_a", src = "a.c")
    \\bad(name = "bad")
    \\testcase(name = "ok_test")
    \\testcase(name = "dep_test", deps = [":lib_a"])
    \\testcase(name = "blocked_test", deps = [":bad"])
    \\
;

/// `nocommand` is a test with no command to run.
const u_defs =
    \\def _nocommand(ctx):
    \\    return [DefaultInfo(), ExternalRunnerTestInfo(type = "custom")]
    \\nocommand = rule(impl = _nocommand, attrs = {})
    \\
;

const u_build =
    \\load("//u:defs.bzl", "nocommand")
    \\load("//t:defs.bzl", "testcase")
    \\nocommand(name = "no_command_test")
    \\testcase(name = "ok_test")
    \\
;

/// A `test_suite` one of whose members is no test.
const v_build =
    \\load("//t:defs.bzl", "testcase")
    \\load("//p:defs.bzl", "test_suite", "bare")
    \\testcase(name = "ok_test")
    \\bare(name = "plain")
    \\test_suite(name = "mixed", deps = [":ok_test", ":plain"])
    \\
;

const files = kit.files ++ [_][2][]const u8{
    .{ "o/defs.bzl", o_defs },
    .{ "o/RULES", o_build },
    .{ "o/a.c", "int oa;\n" },
    .{ "t/defs.bzl", t_defs },
    .{ "t/RULES", t_build },
    .{ "t/a.c", "int ta;\n" },
    .{ "u/defs.bzl", u_defs },
    .{ "u/RULES", u_build },
    .{ "v/RULES", v_build },
};

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory fixture `files`, a store in memory.
fn open(a: Allocator, s: *kit.Setup) !void {
    try s.init(a, try kit.Checkout.memory(a, &files), .{});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a failing test prints, and how a result is picked without a bounds check that panics.

/// Prints every target of every batch: its label, status, message and the number of outputs it gave.
fn show(bs: []const runner.Batch) void {
    for (bs, 0..) |b, i| {
        std.debug.print("batch {d}: {d} targets\n", .{ i, b.targets.len });
        for (b.targets) |x| {
            std.debug.print("  {s}: {s}, {d} outputs, message `{s}`\n", .{ x.label, @tagName(x.status), x.outputs.len, x.message });
        }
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

/// Fails, printing both, unless `hay` ends with `suffix`.
fn expectEndsWith(hay: []const u8, suffix: []const u8) !void {
    if (std.mem.endsWith(u8, hay, suffix)) return;
    std.debug.print("`{s}` does not end with `{s}`\n", .{ hay, suffix });
    return error.TestUnexpectedResult;
}

/// The path of the output `at` of `x`; `x` is of the batch `bs` shown when it has no such output.
fn pathAt(bs: []const runner.Batch, x: runner.Built, at: usize) ![]const u8 {
    if (at < x.outputs.len) return x.outputs[at].path;
    std.debug.print("{s}: expected an output {d}, got {d} outputs\n", .{ x.label, at, x.outputs.len });
    show(bs);
    return error.TestUnexpectedResult;
}

/// The command line of the `RunInfo` of `x`, which must hold `n` words.
fn runWords(bs: []const runner.Batch, x: runner.Built, n: usize) ![]const []const u8 {
    const r = x.run orelse {
        std.debug.print("{s}: expected a RunInfo command line, got none\n", .{x.label});
        show(bs);
        return error.TestUnexpectedResult;
    };
    if (r.len != n) {
        std.debug.print("{s}: expected a command line of {d} words, got {d}\n", .{ x.label, n, r.len });
        show(bs);
        return error.TestUnexpectedResult;
    }
    return r;
}

/// The test `label` of `got`, which must have ended as `want`.
fn testNamed(got: runner.Tested, label: []const u8, want: runner.TestStatus) !runner.TestResult {
    for (got.tests) |x| {
        if (!std.mem.eql(u8, x.label, label)) continue;
        if (x.status == want) return x;
        std.debug.print("test {s}: expected {s}, got {s}\n", .{ label, @tagName(want), @tagName(x.status) });
        showTested(got);
        return error.TestUnexpectedResult;
    }
    std.debug.print("no test {s} among {d} tests\n", .{ label, got.tests.len });
    showTested(got);
    return error.TestUnexpectedResult;
}

/// Fails, printing what was answered, unless `got` holds `n` test results.
fn expectTests(got: runner.Tested, n: usize) !void {
    if (got.tests.len == n) return;
    std.debug.print("expected {d} test results, got {d}\n", .{ n, got.tests.len });
    showTested(got);
    return error.TestUnexpectedResult;
}

fn showPlaces(h: *const kit.Host) void {
    for (h.places.items) |p| std.debug.print("  placed {s} ({s})\n", .{ p.path, @tagName(p.what) });
}

/// Fails, printing each path the host was asked to write, unless it was asked to write `n` paths that end in `suffix`.
fn expectPlaced(h: *const kit.Host, suffix: []const u8, n: usize) !void {
    if (kit.placedCount(h, suffix) == n) return;
    std.debug.print("expected {d} writes at a path that ends in `{s}`, got {d}:\n", .{ n, suffix, kit.placedCount(h, suffix) });
    showPlaces(h);
    return error.TestUnexpectedResult;
}

/// How many times the sandbox ran a command whose first word is `word`.
fn countWord(s: *const kit.Sandbox, word: []const u8) usize {
    var n: usize = 0;
    for (s.words.items) |x| {
        if (std.mem.eql(u8, x, word)) n += 1;
    }
    return n;
}

/// The path the first output of `package:name` is written at, from a build of it alone in a store of its own.
fn outputOf(a: Allocator, co: kit.Checkout, package_path: []const u8, name: []const u8) ![]const u8 {
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target(package_path, name)};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try pick(bs, 0, 0);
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

// ---------------------------------------------------------------------------------------------------------------------------------
// Outputs.

test "outputs: run writes an output its command line hides, as well as the one the command line names (defect: a hidden input of the command not written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "withextra")};
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    // Only the output the target names by default is its output; the hidden one is no word of the command line.
    try t.expectEqual(@as(usize, 1), x.outputs.len);
    const main = try pathAt(bs, x, 0);
    try expectEndsWith(main, "/main");
    const words = try runWords(bs, x, 1);
    try t.expectEqualStrings(main, words[0]);
    try expectPlaced(s.host, "/main", 1);
    try expectPlaced(s.host, "/extra", 1);
}

test "outputs: run of a sub-target gives the command line of the sub-target's RunInfo, and the target's gives its own (defect: a sub-target's command line taken from the target)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{ kit.targetSub("o", "multi", &.{"go"}), kit.target("o", "multi") };
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const go = try pick(bs, 0, 0);
    try t.expectEqualStrings("root//o:multi[go]", go.label);
    const go_words = try runWords(bs, go, 2);
    try t.expectEqualStrings(try pathAt(bs, go, 0), go_words[0]);
    try t.expectEqualStrings("--go", go_words[1]);
    const whole = try pick(bs, 1, 0);
    const whole_words = try runWords(bs, whole, 2);
    try t.expectEqualStrings(try pathAt(bs, whole, 0), whole_words[0]);
    try t.expectEqualStrings("--whole", whole_words[1]);
    try expectPlaced(s.host, "/bin", 1);
}

test "outputs: a command line the renderer refuses fails the target with the renderer's message and gives no command line (defect: a refused command line taken for a crash or for rendered)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    // The path the command line writes is the path of the output, which a build of the target alone gives.
    const path = try outputOf(a, co, "o", "unrenderable");
    var s: kit.Setup = undefined;
    try s.init(a, co, .{});
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "unrenderable")};
    const rq = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:unrenderable", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "Path `{s}` does not have 50 parent(s)", .{path}), x.message);
    try t.expect(x.run == null);
    try t.expectEqual(@as(usize, 0), x.outputs.len);
}

test "outputs: an output the command line names that no result record holds is a failed target that names it (defect: an output of the command line looked for nowhere and taken for written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const path = try outputOf(a, co, "o", "a");
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("o", "tool")};
    {
        var built_once: kit.Setup = undefined;
        try built_once.init(a, co, .{ .store = m.store() });
        defer built_once.deinit();
        const rq_build = kit.requestOf(.build, &patterns);
        const bs_build = try kit.buildAll(a, built_once.rn(), &rq_build);
        _ = try expectStatus(bs_build, 0, 0, .ran);
    }
    // The record of the dependency, as a store that lost what it recorded would hold it: the same key, no outputs.
    var emptied: usize = 0;
    for (try keysWith(a, &m, "ns/shared/tr/")) |k| {
        const record = try tr.decode(a, m.objects.get(k) orelse return error.TestUnexpectedResult);
        if (record.outputs.len == 0) continue;
        var lost = record;
        lost.outputs = &.{};
        const bytes = try tr.encode(a, lost);
        m.remove(k);
        try m.store().put_create_only(k, bytes);
        emptied += 1;
    }
    try t.expect(emptied != 0);

    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const rq_run = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq_run);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:tool", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{path}), x.message);
    try t.expect(x.run == null);
    try expectPlaced(s.host, "/a.o", 0);
}

test "outputs: an output whose path starts the path of another is written as itself, and each once (defect: an output found in the record of its namesake with a longer name)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("o", "twin")};
    const rq = kit.requestOf(.build, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq);
    const x = try expectStatus(bs, 0, 0, .ran);
    try t.expectEqual(@as(usize, 2), x.outputs.len);
    try expectEndsWith(try pathAt(bs, x, 0), "/x");
    try expectEndsWith(try pathAt(bs, x, 1), "/xy");
    try expectPlaced(s.host, "/x", 1);
    try expectPlaced(s.host, "/xy", 1);
}

/// The resolver of the cells of the memory fixture; when the plan is refused, prints why and fails.
fn resolverOf(a: Allocator, co: kit.Checkout) !*const labels.Resolver {
    const made = try plan.make(a, co.tree, kit.linux, &.{});
    switch (made) {
        .plan => |p| return p.resolver,
        .refused => |why| {
            std.debug.print("the plan was refused: {s}\n", .{why});
            return error.TestUnexpectedResult;
        },
    }
}

test "outputs: a default output that is no artifact is left out, not trusted (defect: a value that is no artifact read as one)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    const resolver = try resolverOf(a, co);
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
    // A DefaultInfo whose list of default outputs holds a string and a None.
    const provider = analysis.builtin.named("DefaultInfo");
    const values = try a.alloc(eval.value.Value, provider.fields.len);
    @memset(values, .none);
    var at: ?usize = null;
    for (provider.fields, 0..) |f, i| {
        if (std.mem.eql(u8, f.name, "default_outputs")) at = i;
    }
    const k = at orelse {
        std.debug.print("the provider DefaultInfo has no field default_outputs\n", .{});
        return error.TestUnexpectedResult;
    };
    const list = try a.create(eval.value.List);
    list.* = .{};
    try list.items.append(a, .{ .string = "not an artifact" });
    try list.items.append(a, .none);
    values[k] = .{ .list = list };
    const info = try a.create(analysis.Instance);
    info.* = .{ .provider = provider, .values = values };
    const providers = [_]*analysis.Instance{info};
    const c: analysis.Collection = .{ .providers = &providers };
    for ([_]bool{ false, true }) |want_run| {
        const got = try outputs.collect(env, &c, &.{}, "root//o:x", want_run);
        switch (got) {
            .found => |f| {
                try t.expectEqual(@as(usize, 0), f.outputs.len);
                try t.expect(f.run == null);
            },
            .refused => |why| {
                std.debug.print("expected the target found with no output, it was refused: {s}\n", .{why});
                return error.TestUnexpectedResult;
            },
        }
    }
    try t.expectEqual(@as(usize, 0), s.host.places.items.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Tests.

test "tested: a test_suite runs each of its members in its order, and a failing member fails the request (defect: a suite that runs no member, or one that stops at a failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("p", "suite")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    try t.expectEqualStrings("root//p:good_test", got.tests[0].label);
    try t.expectEqualStrings("root//p:bad_test", got.tests[1].label);
    _ = try testNamed(got, "root//p:good_test", .pass);
    const failed = try testNamed(got, "root//p:bad_test", .fail);
    try kit.expectContains(failed.message, "stdout ");
    try t.expect(!got.ok());
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "fail"));
}

test "tested: a test whose command names a dependency's output runs with that output laid out (defect: a dependency's output missing from the test's inputs)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "dep_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 1);
    const passed = try testNamed(got, "root//t:dep_test", .pass);
    try t.expectEqualStrings("", passed.message);
    try t.expect(got.ok());
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "cc"));
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
}

test "tested: a test whose dependency failed is not run and has no result, and the other tests of the pattern are run (defect: a test run over a failed dependency, or the pattern's other tests dropped)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("t")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    _ = try testNamed(got, "root//t:ok_test", .pass);
    _ = try testNamed(got, "root//t:dep_test", .pass);
    try t.expectEqual(@as(runner.Status, .failed), try kit.statusOf(got.batch, "root//t:blocked_test"));
    try t.expectEqual(@as(runner.Status, .failed), try kit.statusOf(got.batch, "root//t:bad"));
    try t.expectEqual(@as(usize, 2), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a pattern whose every test's dependency failed answers its build alone, with no test result (defect: a test run over a failed dependency, or a test result made up)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("t", "blocked_test")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 0);
    const one = [_]runner.Batch{got.batch};
    const x = try expectStatus(&one, 0, 0, .failed);
    try t.expectEqualStrings("root//t:blocked_test", x.label);
    try t.expectEqualStrings("its dependency root//t:bad failed", x.message);
    try t.expectEqual(@as(usize, 0), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a test the runner refuses is a refused result under its own label, and the other tests of the pattern are run (defect: one refused test ending the request or hiding the others)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.pkg("u")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 2);
    _ = try testNamed(got, "root//u:ok_test", .pass);
    const refused = try testNamed(got, "root//u:no_command_test", .refused);
    try kit.expectContains(refused.message, "root//u:no_command_test");
    try expectEndsWith(refused.message, ": its ExternalRunnerTestInfo gives no command");
    try t.expectEqual(@as(usize, 1), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

test "tested: a selection the runner refuses is one refused result under the pattern's own text, and no test runs (defect: a refused selection run in part, or its reason lost)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var s: kit.Setup = undefined;
    try open(a, &s);
    defer s.deinit();
    const patterns = [_]labels.Pattern{kit.target("v", "mixed")};
    const rq = kit.requestOf(.@"test", &patterns);
    const r = s.rn();
    _ = try r.begin(a, &rq);
    const got = try r.testPattern(a, patterns[0]);
    try r.end(a);
    try expectTests(got, 1);
    const refused = try testNamed(got, "root//v:mixed", .refused);
    try kit.expectContains(refused.message, "root//v:plain");
    try kit.expectContains(refused.message, "root//v:mixed");
    try expectEndsWith(refused.message, " is not a test: it gives no ExternalRunnerTestInfo");
    // What the pattern built is built: only its selection was refused.
    const one = [_]runner.Batch{got.batch};
    _ = try expectStatus(&one, 0, 0, .ran);
    try t.expectEqual(@as(usize, 0), countWord(s.sandbox, "pass"));
    try t.expect(!got.ok());
}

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
