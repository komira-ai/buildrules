//! edits.zig: which paths an edit of some files can have altered the reading of.

const std = @import("std");
const Allocator = std.mem.Allocator;
const edits = @import("edits.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

test "edits: a path is affected when it is edited, a directory above an edited path, or below an edited path, and no other is" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try edits.Edits.init(a, &.{ "p/q/r.c", "top.c" });
    // Edited.
    try t.expect(set.affects("p/q/r.c"));
    try t.expect(set.affects("top.c"));
    // Above an edited path, the root among them: a listing of it holds the entry that was made, changed or removed.
    try t.expect(set.affects(""));
    try t.expect(set.affects("p"));
    try t.expect(set.affects("p/q"));
    // Below an edited path: a read of what the edit replaced by a file or a directory.
    try t.expect(set.affects("top.c/x"));
    try t.expect(set.affects("p/q/r.c/deeper/x"));
    // Beside an edited path, or named like one: read as before.
    try t.expect(!set.affects("p/q/s.c"));
    try t.expect(!set.affects("p/qq"));
    try t.expect(!set.affects("p/q/r.cc"));
    try t.expect(!set.affects("top.cc"));
    try t.expect(!set.affects("other"));
    try t.expect(!set.affects("other/p/q"));
}

test "edits: with no edit nothing is affected, the root included, and an edited file of the root has only the root above it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try edits.Edits.init(a, &.{});
    try t.expect(!none.affects(""));
    try t.expect(!none.affects("p"));
    try t.expect(!none.affects("p/BUCK"));
    const root = try edits.Edits.init(a, &.{"BUCK"});
    try t.expect(root.affects(""));
    try t.expect(root.affects("BUCK"));
    try t.expect(!root.affects("p"));
    try t.expect(!root.affects("p/BUCK"));
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        // A path deep enough that the set of the directories above it grows.
        const set = try edits.Edits.init(a, &.{ "a/b/c/d/e/f/g/h/i/j/k/l/m/n/x.c", "y.c" });
        if (refused) return;
        try t.expect(set.affects("a/b/c/d/e/f/g/h/i/j/k/l/m"));
        try t.expect(set.affects("a/b/c/d/e/f/g/h/i/j/k/l/m/n/x.c/z"));
        try t.expect(!set.affects("a/b/c/d/e/f/g/h/i/j/k/l/o"));
    }
};

test "edits: with each allocation refused in turn, the set runs out of memory or is made" {
    try kit.sweep({}, Swept.run);
}
