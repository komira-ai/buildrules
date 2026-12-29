//! c_program_plans: a C program (testdata/plans.c), compiled against farmrunner.h and linked with the built libfarmrunner.so by zig's C
//! compiler, calls every graph and plan function of the header, the predicted key's included, on plan_kit.zig's graph in a directory
//! store, under an allocator of its own that counts the blocks left live. Its output is compared with engine/query's answer on the same
//! store.
const std = @import("std");
const kit = @import("plan_kit.zig");
const ck = @import("c_kit.zig");
const t = std.testing;

/// Runs the program on a store holding the graph, and answers its output, which the caller frees.
fn run(store: *kit.Store) ![]u8 {
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);
    const r = try ck.buildAndRun(work.dir, work_path, @embedFile("testdata/plans.c"), &.{store.path});
    defer t.allocator.free(r.stderr);
    if (r.term != .Exited or r.term.Exited != 0) {
        std.debug.print("the program ended with {any}; stderr:\n{s}\nstdout:\n{s}\n", .{ r.term, r.stderr, r.stdout });
        t.allocator.free(r.stdout);
        return error.ProgramFailed;
    }
    return r.stdout;
}

test "result_freed_once_leak_checked_in_c_test: a C program counts no block left by a use that closes its plan, some by one that does not" {
    var store: kit.Store = undefined;
    try store.init(.{});
    defer store.deinit();
    const out = try run(&store);
    defer t.allocator.free(out);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const answer = try kit.zigAnswer(arena.allocator(), store.path, .{ .edits = &.{.{ .path = "lib/base.c" }} });
    const want = try std.mem.concat(arena.allocator(), u8, &.{
        "abi 1\n",
        "trunk 7: 51 NoTrunk graph 0\n",
        "another abi: 11 AbiVersion graph 0\n",
        "null graph: 10, null plan: 10, close 0: 10\n",
        "null edits: 12\n",
        "digest of no manifest: 99\n",
        // The C program's answer is engine/query's.
        answer,
        "wave 9: 16\n",
        "cycle: 52 a dependency cycle among the affected targets leaves no order for `root//cyc:x`, `root//cyc:y`\n",
        "predicted key: 54 NoConfiguredNode `root//lib:base` has no configured node in the graph at trunk 1: the graph records no configured target (its manifest lists no table `configured`), key[0] 0\n",
        "null key: 12\n",
        "left by a use that closes every handle: 0\n",
        "left by a plan not closed: some\n",
        "close it: 0, left: 0, close it again: 10\n",
    });
    try t.expectEqualStrings(want, out);
}
