//! A test's `ExternalRunnerTestInfo` read (spec.zig), from targets the target job built (kit_test.zig): the command and environment
//! rendered with their inputs, a tuple's too; the timeout of a label, or the runner's; and each refusal, naming the test.
const std = @import("std");
const spec = @import("spec.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const Read = union(enum) { spec: spec.Spec, refused: []const u8 };

/// What `read` gives for the node `n`, with the runner's timeout `timeout`.
fn readNode(k: *kit.Kit, n: kit.Node, timeout: ?u32) !Read {
    const ev = try spec.evaluator(k.a);
    var r: spec.Refusal = .{};
    const s = spec.read(k.a, ev, n.label, n.testInfo().?, spec.resolverOf(k.resolver), timeout, &r) catch |e| switch (e) {
        error.Refused => return .{ .refused = r.message },
        else => return e,
    };
    return .{ .spec = s };
}

fn refusalOf(k: *kit.Kit, n: kit.Node) ![]const u8 {
    const x = try readNode(k, n, null);
    if (x != .refused) return error.TestUnexpectedResult;
    return x.refused;
}

fn specOf(k: *kit.Kit, n: kit.Node, timeout: ?u32) !spec.Spec {
    const x = try readNode(k, n, timeout);
    if (x == .refused) {
        std.debug.print("refused: {s}\n", .{x.refused});
        return error.TestUnexpectedResult;
    }
    return x.spec;
}

test "spec: a custom test's command and environment are rendered, and its artifacts are the inputs of a run of category test with no output" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const n = k.node("//t:t1");
    const s = try specOf(k, n, null);
    const r = s.record;
    try t.expectEqualStrings("test", r.category);
    try t.expectEqualStrings(n.label, r.identifier.?);
    try t.expectEqual(@as(usize, 0), r.outputs.len);
    const run = r.payload.run;
    try t.expectEqual(@as(usize, 0), run.exe.len);
    try t.expectEqual(@as(usize, 4), run.arguments.len);
    try kit.expectContains(run.arguments[0], "run_tool");
    try t.expectEqualStrings("--case", run.arguments[1]);
    try kit.expectContains(run.arguments[2], "t1.case");
    try t.expectEqualStrings("t/t1.txt", run.arguments[3]);
    try t.expectEqual(@as(usize, 1), run.env.len);
    try t.expectEqualStrings("MODE", run.env[0].key);
    try t.expectEqualStrings("unit", run.env[0].value);
    // The tool and the case file are outputs (of the tool's target and the test's own), the source a source; sorted by path.
    try t.expectEqual(@as(usize, 3), r.inputs.len);
    var sources: usize = 0;
    for (r.inputs) |in| {
        if (in.base == .source) sources += 1;
    }
    try t.expectEqual(@as(usize, 1), sources);
    try t.expectEqual(@as(?u32, null), s.timeout_seconds);
    try t.expectEqual(@as(?u32, null), run.timeout_seconds);
}

test "spec: a test's label timeout=N is its timeout, over the runner's; the runner's is the timeout of a test with none" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try t.expectEqual(@as(?u32, 12), (try specOf(k, try k.odd("plain"), 300)).timeout_seconds);
    try t.expectEqual(@as(?u32, 12), (try specOf(k, try k.odd("plain"), 300)).record.payload.run.timeout_seconds);
    try t.expectEqual(@as(?u32, 300), (try specOf(k, try k.odd("untimed"), 300)).timeout_seconds);
    try t.expectEqual(@as(?u32, 4294967295), (try specOf(k, try k.odd("max"), null)).timeout_seconds);
    try t.expectEqual(@as(?u32, 9), (try specOf(k, k.node("//t:t2"), 1)).timeout_seconds);
}

test "spec: a label timeout= that is not a number of seconds from 1 to 2^32-1, or a second one, is refused, naming the label" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    for ([_][]const u8{ "zero", "word", "plus", "under", "big" }) |name| {
        const n = try k.odd(name);
        const msg = try refusalOf(k, n);
        try kit.expectContains(msg, n.label);
        try kit.expectContains(msg, "is not `timeout=` and a number of seconds from 1 to 4294967295");
    }
    const two = try k.odd("two");
    try t.expectEqualStrings(try std.fmt.allocPrint(k.a, "`{s}`: two labels give its timeout", .{two.label}), try refusalOf(k, two));
}

test "spec: a test of a type other than custom is refused, naming the type (defect: a junit test run as a custom one)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const n = k.node("//t:junit");
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`: its test type is `junit`, and the runner runs only tests of type `custom`", .{n.label}),
        try refusalOf(k, n),
    );
}

test "spec: no command, or a command of no argument, is refused" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    for ([_][]const u8{ "no_command", "empty" }) |name| {
        const n = try k.odd(name);
        try t.expectEqualStrings(try std.fmt.allocPrint(k.a, "`{s}`: its ExternalRunnerTestInfo gives no command", .{n.label}), try refusalOf(k, n));
    }
}

test "spec: a command and labels given as tuples are read as lists" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const n = try k.odd("tuple");
    const s = try specOf(k, n, null);
    const args = s.record.payload.run.arguments;
    try t.expectEqual(@as(usize, 2), args.len);
    try t.expectEqualStrings("run", args[0]);
    try t.expectEqualStrings("o/x.txt", args[1]);
    try t.expectEqual(@as(?u32, 30), s.timeout_seconds);
    const ls = try spec.labelsOf(k.a, n.testInfo().?);
    try t.expectEqual(@as(usize, 2), ls.len);
    try t.expectEqualStrings("x", ls[0]);
}

test "spec: a local resource the runner would have to set up is refused by name; one whose value is None is not" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const n = try k.odd("resource");
    try t.expectEqualStrings(try std.fmt.allocPrint(k.a, "`{s}` needs the local resource `db`, which the runner does not set up", .{n.label}), try refusalOf(k, n));
    _ = try specOf(k, try k.odd("free_resource"), null);
}

test "spec: a test that runs from its cell's root or with paths not relative to the project is refused" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const cell = try k.odd("cell_root");
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`: `run_from_project_root = False`, and the runner runs a test from the project's root with paths relative to it", .{cell.label}),
        try refusalOf(k, cell),
    );
    const rel = try k.odd("relative");
    try kit.expectContains(try refusalOf(k, rel), "`use_project_relative_paths = False`");
}

test "spec: a command line that cannot be rendered is refused with the renderer's message" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const n = try k.odd("parent");
    try t.expectEqualStrings(
        try std.fmt.allocPrint(k.a, "`{s}`: its command cannot be rendered: Path `o/x.txt` does not have 6 parent(s)", .{n.label}),
        try refusalOf(k, n),
    );
}

test "spec: a value of the environment is one argument, its artifacts inputs of the test" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const s = try specOf(k, try k.odd("env_list"), null);
    const env = s.record.payload.run.env;
    try t.expectEqual(@as(usize, 1), env.len);
    try t.expectEqualStrings("A", env[0].key);
    try t.expectEqualStrings("x o/x.txt", env[0].value);
    try t.expectEqual(@as(usize, 1), s.record.inputs.len);
}

test "spec: the resolver places a cell RULES.toml declares at its path, and a name it does not know as itself" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const r = spec.resolverOf(k.resolver);
    try t.expectEqualStrings("", r.cell(r.ctx, "root"));
    try t.expectEqualStrings("nowhere", r.cell(r.ctx, "nowhere"));
}

test "spec: a target that gives no ExternalRunnerTestInfo is not a test" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    try t.expect(k.node("//t:lib").testInfo() == null);
    try t.expect(k.node("//t:all").testInfo() == null);
    try t.expect(k.node("//t:t1").testInfo() != null);
}

test "spec: an allocation that fails while a test is read is out of memory, at each allocation in turn" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const k = try kit.Kit.init(ar.allocator(), &kit.files, null);
    const nodes = [_]kit.Node{ k.node("//t:t1"), try k.odd("env_list"), try k.odd("two"), try k.odd("parent"), k.node("//t:junit") };
    for (nodes) |n| {
        var index: usize = 0;
        while (true) : (index += 1) {
            defer kit.saturateCounters();
            var backing = std.heap.ArenaAllocator.init(t.allocator);
            defer backing.deinit();
            var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
            const a = failing.allocator();
            var r: spec.Refusal = .{};
            const got: anyerror!spec.Spec = blk: {
                const ev = spec.evaluator(a) catch |e| break :blk e;
                break :blk spec.read(a, ev, n.label, n.testInfo().?, spec.resolverOf(k.resolver), null, &r);
            };
            if (got) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |e| {
                if (e == error.Refused and !failing.has_induced_failure) break;
                try t.expectEqual(error.OutOfMemory, e);
                try t.expect(failing.has_induced_failure);
            }
        }
    }
}
