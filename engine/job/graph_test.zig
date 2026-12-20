//! A graph of actions through the executor and a local store (graphstore's `DirStore` over a scratch directory): a second build runs no
//! process, and an object the store lost turns a hit into a run that stores it again.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const size = 20;

/// Builds a graph of `size` actions in `s`, each in order, running each `run` in `f`. Action `i` writes `out/<i>`: every fifth (4, 9, ...)
/// is a `write`, action 7 a `run` whose output is a directory, the others `run`s with a file output. Each action after the first reads
/// the outputs of actions `i - 1` and `i / 2` (once when they are one action), so a change anywhere reaches every action after it.
fn build(a: Allocator, s: graph.ObjectStore, f: *kit.Fake) ![size]executor.Outcome {
    var done: [size]executor.Outcome = undefined;
    var outs: [size]ac.Output = undefined;
    for (0..size) |i| {
        const path = try std.fmt.allocPrint(a, "out/{d}", .{i});
        var inputs: std.ArrayList(executor.Input) = .empty;
        if (i > 0) try inputs.append(a, kit.inputOf(outs[i - 1]));
        if (i > 1 and i / 2 != i - 1) try inputs.append(a, kit.inputOf(outs[i / 2]));
        const r = if (i % 5 == 4)
            try kit.kindRecord(a, .{ .write = .{ .content = try std.fmt.allocPrint(a, "written {d}", .{i}) } }, 0, &.{kit.out(path, .file)})
        else
            try kit.runRecord(a, "compile", path, try a.dupe([]const u8, &.{ "/bin/tool", path }), inputs.items.len, &.{kit.out(path, if (i == 7) .directory else .file)});
        const act: executor.Action = .{ .record = r, .inputs = if (i % 5 == 4) &.{} else inputs.items };
        var failure: executor.Failure = .{};
        done[i] = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
        const got = switch (done[i]) {
            .hit => |h| h.outputs,
            .ran => |x| x.outputs,
            .failed => return error.TestUnexpectedResult,
        };
        try t.expectEqual(@as(usize, 1), got.len);
        outs[i] = got[0];
    }
    return done;
}

fn outputsOf(o: executor.Outcome) []const ac.Output {
    return switch (o) {
        .hit => |h| h.outputs,
        .ran => |x| x.outputs,
        .failed => &.{},
    };
}

test "graph: a second build of a graph of 20 actions runs no process (defect: the cache ignored)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir = graph.DirStore.init(a, tmp.dir);
    const s = dir.store();

    var first: kit.Fake = .{ .behave = kit.echo };
    const one = try build(a, s, &first);
    // Twenty actions, four of them writes, which run in-process.
    try t.expectEqual(@as(usize, 16), first.runs);
    for (one) |o| try t.expect(o == .ran);
    try t.expect(outputsOf(one[7])[0].what == .directory);

    var second: kit.Fake = .{ .behave = kit.echo };
    const two = try build(a, s, &second);
    try t.expectEqual(@as(usize, 0), second.runs);
    for (one, two) |x, y| {
        try t.expect(y == .hit);
        try t.expect(y.hit.namespace == .shared);
        try t.expectEqualDeep(outputsOf(x), outputsOf(y));
    }
}

/// One `run` with a file output `out/a.o` and a directory output `out/d`.
fn oneAction(a: Allocator) !executor.Action {
    return .{
        .record = try kit.runRecord(a, "cc", "a.o", try a.dupe([]const u8, &.{ "/bin/cc", "a.c" }), 0, &.{ kit.out("out/a.o", .file), kit.out("out/d", .directory) }),
        .inputs = &.{},
    };
}

test "graph: a stored output's blob gone turns the hit into a run that stores it again (defect: a hit taken without its bytes)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir = graph.DirStore.init(a, tmp.dir);
    const s = dir.store();
    var f: kit.Fake = .{ .behave = kit.echo };
    const act = try oneAction(a);
    var failure: executor.Failure = .{};

    const first = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    try t.expect(first == .ran);
    const blob = first.ran.outputs[0].what.file.blob;
    try t.expectEqualStrings("out/a.o", first.ran.outputs[0].path);
    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .hit);
    try t.expectEqual(@as(usize, 1), f.runs);

    const object = ac.blobKey(blob.sha256);
    try tmp.dir.deleteFile(&object);
    try t.expect(try records.get_blob(a, s, blob) == null);
    const again = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    try t.expect(again == .ran);
    // The record was already there: it stays, and the run stored its bytes again.
    try t.expectEqual(records.Put.existed, again.ran.put);
    try t.expectEqual(@as(usize, 2), f.runs);
    try t.expect(try records.get_blob(a, s, blob) != null);
    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .hit);
    try t.expectEqual(@as(usize, 2), f.runs);
}

test "graph: a directory output's folder record gone turns the hit into a run (defect: a hit taken without its tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var dir = graph.DirStore.init(a, tmp.dir);
    const s = dir.store();
    var f: kit.Fake = .{ .behave = kit.echo };
    const act = try oneAction(a);
    var failure: executor.Failure = .{};

    const first = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    const tree = first.ran.outputs[1].what.directory;
    const object = store.tstr.keyOf(tree);
    try tmp.dir.deleteFile(&object);
    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .ran);
    try t.expectEqual(@as(usize, 2), f.runs);
    try tmp.dir.access(&object, .{});
}
