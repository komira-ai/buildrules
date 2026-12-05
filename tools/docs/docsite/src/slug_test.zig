//! slug.zig: GitHub's rule for the id of a heading, its boundaries, and an allocation that fails.

const std = @import("std");
const slug = @import("slug.zig");
const t = std.testing;

fn expectBase(text: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try slug.base(arena.allocator(), text));
}

test "base: lower case, punctuation out, spaces to -" {
    try expectBase("Run the Tests", "run-the-tests");
    try expectBase("What's new in 0.2?", "whats-new-in-02");
    try expectBase("snake_case and kebab-case", "snake_case-and-kebab-case");
    // Every space is a -, a run of them too, and one at either end.
    try expectBase(" a  b ", "-a--b-");
    // Every ASCII punctuation character but _ and - is taken out; a tab or a line ending is not a space.
    try expectBase("!\"#$%&'()*+,./:;<=>?@[\\]^`{|}~\t\n", "");
    try expectBase("", "");
    try expectBase("ABCXYZ abcxyz 0189", "abcxyz-abcxyz-0189");
}

test "base: bytes of UTF-8 are kept as they are" {
    // Letters outside ASCII stay, and are not made lower case; neither is punctuation outside ASCII taken out.
    try expectBase("Ünïcode Wörds", "Ünïcode-wörds");
    try expectBase("a — b", "a-—-b");
}

test "Slugger: repeats get -1, -2, counted per id before the suffix" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ids = slug.Slugger{};
    const want = [_][]const u8{ "a", "b", "a-1", "a-2", "a-1", "b-1", "", "-1", "a-3" };
    const texts = [_][]const u8{ "A", "B", "A", "a", "A-1", "b", "!", "?", "A" };
    for (texts, want) |text, id| try t.expectEqualStrings(id, try ids.next(a, text));
}

test "every allocation that fails is returned as OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        const a = failing.allocator();
        var ids = slug.Slugger{};
        if (ids.next(a, "A")) |_| {
            if (ids.next(a, "A")) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}
