//! What the tests of what outputs.zig gives a request and of what tested.zig does with a pattern's tests share (outputs_test.zig and
//! outputs_fail_test.zig): packages `o` (outputs), `t` (tests), `u` (a test the runner refuses) and `v` (a selection it refuses) beside
//! the kit's, and the checks that print what the request answered and fail, so that no result is indexed unchecked.
const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const runner = @import("runner");
const kit = @import("local_kit_test.zig");
const outputs = @import("outputs.zig");
const request = @import("request.zig");
const t = std.testing;

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository: the kit's, and packages `o` (outputs), `t` (tests), `u` (a test the runner refuses) and `v` (a selection it refuses).

pub const o_defs =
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

pub const o_build =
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
pub const t_defs =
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

pub const t_build =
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
pub const u_defs =
    \\def _nocommand(ctx):
    \\    return [DefaultInfo(), ExternalRunnerTestInfo(type = "custom")]
    \\nocommand = rule(impl = _nocommand, attrs = {})
    \\
;

pub const u_build =
    \\load("//u:defs.bzl", "nocommand")
    \\load("//t:defs.bzl", "testcase")
    \\nocommand(name = "no_command_test")
    \\testcase(name = "ok_test")
    \\
;

/// A `test_suite` one of whose members is no test.
pub const v_build =
    \\load("//t:defs.bzl", "testcase")
    \\load("//p:defs.bzl", "test_suite", "bare")
    \\testcase(name = "ok_test")
    \\bare(name = "plain")
    \\test_suite(name = "mixed", deps = [":ok_test", ":plain"])
    \\
;

pub const files = kit.files ++ [_][2][]const u8{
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

pub fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

/// A runner over the memory fixture `files`, a store in memory.
pub fn open(a: Allocator, s: *kit.Setup) !void {
    try s.init(a, try kit.Checkout.memory(a, &files), .{});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// What a failing test prints, and how a result is picked without a bounds check that panics.

/// Prints every target of every batch: its label, status, message and the number of outputs it gave.
pub fn show(bs: []const runner.Batch) void {
    for (bs, 0..) |b, i| {
        std.debug.print("batch {d}: {d} targets\n", .{ i, b.targets.len });
        for (b.targets) |x| {
            std.debug.print("  {s}: {s}, {d} outputs, message `{s}`\n", .{ x.label, @tagName(x.status), x.outputs.len, x.message });
        }
    }
}

/// Prints a batch and the result of each test of `got`.
pub fn showTested(got: runner.Tested) void {
    const one = [_]runner.Batch{got.batch};
    show(&one);
    for (got.tests) |x| std.debug.print("  test {s}: {s}, message `{s}`\n", .{ x.label, @tagName(x.status), x.message });
}

/// The target `at` of the batch `b` of `bs`; when the request answered less, prints what it answered and fails.
pub fn pick(bs: []const runner.Batch, b: usize, at: usize) !runner.Built {
    if (b < bs.len and at < bs[b].targets.len) return bs[b].targets[at];
    std.debug.print("expected target {d} of batch {d}; the request answered {d} batches\n", .{ at, b, bs.len });
    show(bs);
    return error.TestUnexpectedResult;
}

/// The target `at` of the batch `b`, which must have ended as `want`.
pub fn expectStatus(bs: []const runner.Batch, b: usize, at: usize, want: runner.Status) !runner.Built {
    const x = try pick(bs, b, at);
    if (x.status != want) {
        std.debug.print("{s}: expected {s}, got {s}\n", .{ x.label, @tagName(want), @tagName(x.status) });
        show(bs);
        return error.TestUnexpectedResult;
    }
    return x;
}

/// Fails, printing both, unless `hay` ends with `suffix`.
pub fn expectEndsWith(hay: []const u8, suffix: []const u8) !void {
    if (std.mem.endsWith(u8, hay, suffix)) return;
    std.debug.print("`{s}` does not end with `{s}`\n", .{ hay, suffix });
    return error.TestUnexpectedResult;
}

/// The path of the output `at` of `x`; `x` is of the batch `bs` shown when it has no such output.
pub fn pathAt(bs: []const runner.Batch, x: runner.Built, at: usize) ![]const u8 {
    if (at < x.outputs.len) return x.outputs[at].path;
    std.debug.print("{s}: expected an output {d}, got {d} outputs\n", .{ x.label, at, x.outputs.len });
    show(bs);
    return error.TestUnexpectedResult;
}

/// The command line of the `RunInfo` of `x`, which must hold `n` words.
pub fn runWords(bs: []const runner.Batch, x: runner.Built, n: usize) ![]const []const u8 {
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
pub fn testNamed(got: runner.Tested, label: []const u8, want: runner.TestStatus) !runner.TestResult {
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
pub fn expectTests(got: runner.Tested, n: usize) !void {
    if (got.tests.len == n) return;
    std.debug.print("expected {d} test results, got {d}\n", .{ n, got.tests.len });
    showTested(got);
    return error.TestUnexpectedResult;
}

pub fn showPlaces(h: *const kit.Host) void {
    for (h.places.items) |p| std.debug.print("  placed {s} ({s})\n", .{ p.path, @tagName(p.what) });
}

/// Fails, printing each path the host was asked to write, unless it was asked to write `n` paths that end in `suffix`.
pub fn expectPlaced(h: *const kit.Host, suffix: []const u8, n: usize) !void {
    if (kit.placedCount(h, suffix) == n) return;
    std.debug.print("expected {d} writes at a path that ends in `{s}`, got {d}:\n", .{ n, suffix, kit.placedCount(h, suffix) });
    showPlaces(h);
    return error.TestUnexpectedResult;
}

/// How many times the sandbox ran a command whose first word is `word`.
pub fn countWord(s: *const kit.Sandbox, word: []const u8) usize {
    var n: usize = 0;
    for (s.words.items) |x| {
        if (std.mem.eql(u8, x, word)) n += 1;
    }
    return n;
}

/// The path the first output of `package:name` is written at, from a build of it alone in a store of its own.
pub fn outputOf(a: Allocator, co: kit.Checkout, package_path: []const u8, name: []const u8) ![]const u8 {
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
pub fn keysWith(a: Allocator, m: *kit.MemStore, prefix: []const u8) ![]const []const u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    for (m.objects.keys()) |k| {
        if (std.mem.startsWith(u8, k, prefix)) try keys.append(a, k);
    }
    return keys.items;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A refusal, and a request opened.

/// The reason `got` is a refusal; when it is not one, prints that and fails.
pub fn refusalOf(got: outputs.Result) ![]const u8 {
    switch (got) {
        .refused => |why| return why,
        .found => |f| {
            std.debug.print("expected a refusal, got {d} outputs\n", .{f.outputs.len});
            return error.TestUnexpectedResult;
        },
    }
}

/// Opens the request `rq` on `s`, and gives it.
pub fn begun(a: Allocator, s: *kit.Setup, rq: *const runner.Request) !*request.Req {
    _ = try s.rn().begin(a, rq);
    return kit.some(*request.Req, s.l.req, "the request");
}
