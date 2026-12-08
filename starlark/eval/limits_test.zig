//! The limits of an evaluation (interp.zig, `Limits`): the step limit and the memory limit stop it with an error of their own, which no
//! Starlark code can catch; calls nest at most `max_depth` deep.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

test "the step limit stops a long for loop, at exactly the step past the limit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const loop = "for i in range(1000000000):\n    pass";
    const r = try kit.run(a, loop, .{ .limits = .{ .max_steps = 1000 }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), r.err);
    try t.expectEqualStrings("error: evaluation stopped: the step limit (1000) was exceeded\n", r.rendered);
    try t.expectEqual(@as(u64, 1001), r.steps);
}

test "all and any count a step for each item they take, so the step limit stops them on a long iterable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A range gives its items without allocating, so only the step limit stops `all` on a long one; `any` stops at the first true item, so
    // its long iterable is a list of false ones.
    for ([_][]const u8{ "all(range(1, 1 << 62))", "any([0] * 5000)" }) |src| {
        const r = try kit.run(a, src, .{ .limits = .{ .max_steps = 1000 }, .sweep = false });
        try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), r.err);
        try t.expectEqual(@as(u64, 1001), r.steps);
    }
}

test "steps count statements, loop and comprehension iterations and calls; each limit below the count stops the program" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\def f(x):
        \\    return x
        \\y = [f(i) for i in range(2)]
        \\for z in y:
        \\    pass
    ;
    const full = try kit.run(a, src, .{ .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, null), full.err);
    // The def, the assignment, the call of range, 2 iterations, 2 calls of f (each the call and its return), the for, 2 iterations and
    // 2 passes.
    try t.expectEqual(@as(u64, 14), full.steps);
    for (0..full.steps) |max| {
        const r = try kit.run(a, src, .{ .limits = .{ .max_steps = max }, .sweep = false });
        try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), r.err);
    }
    const enough = try kit.run(a, src, .{ .limits = .{ .max_steps = full.steps }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, null), enough.err);
}

test "a step or memory limit cannot be caught: it stops the program even inside assert_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = "def f():\n    for i in range(100):\n        x = [i] * 100\nassert_fails(f, \"\")";
    const steps = try kit.run(a, src, .{ .limits = .{ .max_steps = 10 }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, error.StepLimit), steps.err);
    const memory = try kit.run(a, src, .{ .limits = .{ .max_bytes = 20000 }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, error.MemoryLimit), memory.err);
    try t.expectEqualStrings("error: evaluation stopped: the memory limit (20000 bytes) was exceeded\n", memory.rendered);
}

test "the memory limit stops a program that keeps what it makes, and not one that lets it go" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const growing = "x = []\nfor i in range(100000):\n    x.append([i])";
    const r = try kit.run(a, growing, .{ .limits = .{ .max_bytes = 1 << 20 }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, error.MemoryLimit), r.err);
    // The frames of calls are given back when they return: a million calls hold no more than one.
    const calls = "def f(a, b, c):\n    return a\nfor i in range(100000):\n    f(1, 2, 3)";
    const ok = try kit.run(a, calls, .{ .limits = .{ .max_bytes = 1 << 16 }, .sweep = false });
    try t.expectEqual(@as(?kit.eval.interp.Error, null), ok.err);
}

test "an allocation the machine refuses is out of memory, not the memory limit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = fail_index });
        const r = try kit.run(a, "x = [1]\nx.append(2)\ny = {1: [x]}", .{ .backing = failing.allocator(), .sweep = false });
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(?kit.eval.interp.Error, null), r.err);
            break;
        }
        try t.expectEqual(@as(?kit.eval.interp.Error, error.OutOfMemory), r.err);
        try t.expectEqualStrings("error: out of memory\n", r.rendered);
    }
}

test "calls nest at most max_depth deep: past it a call fails, and can be caught" {
    try kit.expectError("def f(n):\n    return f(n + 1)\nf(0)", "Starlark call stack overflow");
    try kit.expectErrorWith("def f(n):\n    return 0 if n == 0 else f(n - 1)\nf(10)", "Starlark call stack overflow", .{ .limits = .{ .max_depth = 10 } });
    try kit.expectRunsWith("def f(n):\n    return 0 if n == 0 else f(n - 1)\nf(9)", .{ .limits = .{ .max_depth = 10 } });
}
