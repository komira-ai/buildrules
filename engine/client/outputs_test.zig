//! What outputs.zig gives a request beyond the plain default output, and what tested.zig does with the tests a pattern selects: a command
//! line that hides an output, one that names a sub-target's own, one the renderer refuses, one whose output or hidden input no record
//! holds, outputs whose paths start alike, a provider with no list of default outputs; a `test_suite`, a test that names a dependency's
//! output, a test whose dependency failed or was not built, a test the runner refuses, a selection it refuses, and the failures of the
//! store and of the allocator on those paths: the allocator's in the refusals told, in what the request keeps of the outputs it wrote,
//! in the refusal of a sub-target the target lacks and of a command line the renderer refuses, and in the arena the request keeps the
//! tests' view in.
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
const ac = store_mod.ac_record;
const tstr = store_mod.tstr;
const kit = @import("local_kit_test.zig");
const plan = @import("plan.zig");
const outputs = @import("outputs.zig");
const request = @import("request.zig");
const tested_mod = @import("tested.zig");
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
    \\def _longpath(ctx):
    \\    out = ctx.actions.declare_output(("n" * 200 + "/") * 12 + "out")
    \\    ctx.actions.run(cmd_args("mk", out.as_output()), category = "mk")
    \\    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out, parent = 50))]
    \\longpath = rule(impl = _longpath, attrs = {})
    \\
;

const o_build =
    \\load("//o:defs.bzl", "tool", "withextra", "unrenderable", "twin", "multi", "longpath")
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "a", src = "a.c")
    \\tool(name = "tool", src = "a.c", dep = ":a")
    \\withextra(name = "withextra")
    \\unrenderable(name = "unrenderable")
    \\twin(name = "twin")
    \\multi(name = "multi")
    \\longpath(name = "longpath")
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

test "outputs: run refuses a hidden input of the command line that no result record holds, naming it, once it wrote the output the command line names (defect: a hidden input looked for nowhere and taken for written)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const co = try kit.Checkout.memory(a, &files);
    var m: kit.MemStore = .{ .a = a };
    const patterns = [_]labels.Pattern{kit.target("o", "withextra")};
    // The path the hidden output is written at, from a run that wrote it.
    var hidden: []const u8 = "";
    {
        var built_once: kit.Setup = undefined;
        try built_once.init(a, co, .{ .store = m.store() });
        defer built_once.deinit();
        const rq_first = kit.requestOf(.run, &patterns);
        const bs_first = try kit.buildAll(a, built_once.rn(), &rq_first);
        _ = try expectStatus(bs_first, 0, 0, .ran);
        hidden = (try kit.some(kit.Place, kit.placedAt(built_once.host, "/extra"), "the write of the hidden output")).path;
    }
    // The record of the target, as a store that lost what it recorded of that output would hold it: the same key, without the output.
    var edited: usize = 0;
    for (try keysWith(a, &m, "ns/shared/tr/")) |k| {
        const record = try tr.decode(a, m.objects.get(k) orelse return error.TestUnexpectedResult);
        var kept: std.ArrayList(ac.Output) = .empty;
        for (record.outputs) |o| {
            if (!std.mem.eql(u8, o.path, hidden)) try kept.append(a, o);
        }
        if (kept.items.len == record.outputs.len) continue;
        var lost = record;
        lost.outputs = kept.items;
        const bytes = try tr.encode(a, lost);
        m.remove(k);
        try m.store().put_create_only(k, bytes);
        edited += 1;
    }
    try t.expect(edited != 0);

    var s: kit.Setup = undefined;
    try s.init(a, co, .{ .store = m.store(), .request = "req2" });
    defer s.deinit();
    const rq_run = kit.requestOf(.run, &patterns);
    const bs = try kit.buildAll(a, s.rn(), &rq_run);
    const x = try expectStatus(bs, 0, 0, .failed);
    try t.expectEqualStrings("root//o:withextra", x.label);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the output `{s}` is in no result record", .{hidden}), x.message);
    try t.expect(x.run == null);
    try t.expectEqual(@as(usize, 0), x.outputs.len);
    // What the command line names was written before the hidden input was looked for; the hidden output was not.
    try expectPlaced(s.host, "/main", 1);
    try expectPlaced(s.host, "/extra", 0);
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

test "outputs: a DefaultInfo whose provider has no field for default outputs is refused as one with no list is, and nothing is written (defect: an unchecked optional on a provider with fewer fields than DefaultInfo has)" {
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
    // A provider the collection finds as DefaultInfo (the same name, the same file), and which has no field at all.
    const bare = try a.create(analysis.Provider);
    bare.* = .{ .name = "DefaultInfo", .file = "", .fields = &.{} };
    const info = try a.create(analysis.Instance);
    info.* = .{ .provider = bare, .values = &.{} };
    const providers = [_]*analysis.Instance{info};
    const c: analysis.Collection = .{ .providers = &providers };
    for ([_]bool{ false, true }) |want_run| {
        const got = try outputs.collect(env, &c, &.{}, "root//o:x", want_run);
        try t.expectEqualStrings("its DefaultInfo has no list of default outputs", try refusalOf(got));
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

test "tested: a dependency the request did not build is left out of what the runner is shown, and the test that reads its output is refused for that input (defect: a dependency that was not built shown to the runner as built)" {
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
    // The test was built; its dependency, as the request's table has it now, was not.
    const dep = try entryOf(req, "root//t:lib_a");
    req.slots[dep] = .{ .failed = "its build failed" };
    const got = try tested_mod.run(req, a, patterns[0], batch, named);
    try s.rn().end(a);
    try expectTests(got, 1);
    const refused = try testNamed(got, "root//t:dep_test", .refused);
    try kit.expectContains(refused.message, ": an input of its command: ");
    try expectEndsWith(refused.message, " is an output of neither this target nor its dependencies' results");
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

/// Opens the request `rq` on `s`, and gives it.
fn begun(a: Allocator, s: *kit.Setup, rq: *const runner.Request) !*request.Req {
    _ = try s.rn().begin(a, rq);
    return kit.some(*request.Req, s.l.req, "the request");
}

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
