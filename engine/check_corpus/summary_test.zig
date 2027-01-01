//! summary.zig: the summary of a comparison, by its exact text: a row per difference and per stale row with the repository, the package,
//! the target, the kind, the attribute, the two texts and the status; `No differences.` when there is none; the line of a run that
//! compared no node; a writer that fails or an allocation refused is said by its error.

const std = @import("std");
const Allocator = std.mem.Allocator;
const summary = @import("summary.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const counts = "packages 2, nodes 3, differences 2 (listed 1, unlisted 1, stale 1)";

/// A row of each status and of each kind that names a package or none: an attribute, a missing node, a package, and a stale extra node.
const rows = [_]summary.Row{
    .{ .difference = .{ .kind = .attribute, .node = "root//pkg:a", .attribute = "out", .buck2 = "\"x\"", .engine = "\"y\"" }, .status = .unlisted },
    .{ .difference = .{ .kind = .missing_node, .node = "root//pkg:b", .buck2 = "present", .engine = "absent" }, .status = .listed },
    .{ .difference = .{ .kind = .package, .node = "root//bad", .buck2 = "1 targets", .engine = "a | b" }, .status = .unlisted },
    .{ .difference = .{ .kind = .extra_node, .node = "root//:q", .buck2 = "absent", .engine = "present" }, .status = .stale },
};

const want =
    \\### Target nodes of `owner/repo`: the build engine against Buck2
    \\
    \\packages 2, nodes 3, differences 2 (listed 1, unlisted 1, stale 1)
    \\
    \\| repo | package | node | kind | attribute | Buck2 | engine | status |
    \\|---|---|---|---|---|---|---|---|
    \\| `owner/repo` | `root//pkg` | `root//pkg:a` | attribute | `out` | `"x"` | `"y"` | unlisted |
    \\| `owner/repo` | `root//pkg` | `root//pkg:b` | missing node |  | `present` | `absent` | listed |
    \\| `owner/repo` | `root//bad` | `root//bad` | package |  | `1 targets` | `a \| b` | unlisted |
    \\| `owner/repo` | `root//` | `root//:q` | extra node |  | `absent` | `present` | stale |
    \\
    \\
;

test "check_corpus summary: each difference and each stale row is a row with the repository, the package, the target, the kind and the attribute" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try summary.write(arena.allocator(), &out.writer, "owner/repo", counts, false, &rows);
    try t.expectEqualStrings(want, out.written());
}

test "check_corpus summary: with no difference the counts are followed by `No differences.` and no table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try summary.write(arena.allocator(), &out.writer, "a`b", "packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)", false, &.{});
    try t.expectEqualStrings("### Target nodes of ``a`b``: the build engine against Buck2\n\npackages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n\nNo differences.\n\n", out.written());
}

test "check_corpus summary: a run that compared no node and fails for it says so after the counts, with rows or without" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none_counts = "packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)";
    var out: std.Io.Writer.Allocating = .init(a);
    try summary.write(a, &out.writer, "owner/repo", none_counts, true, &.{});
    try t.expectEqualStrings(
        \\### Target nodes of `owner/repo`: the build engine against Buck2
        \\
        \\packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)
        \\
        \\**Failed: no node was compared.** Buck2's output names no target; give `--allow-empty` when the checkout is meant to have none.
        \\
        \\No differences.
        \\
        \\
    , out.written());
    // A package the engine failed, whose targets Buck2 did not print either, is a row after the line.
    const failed = [_]summary.Row{.{ .difference = .{ .kind = .package, .node = "root//bad", .buck2 = "0 targets", .engine = "boom" }, .status = .unlisted }};
    var with_row: std.Io.Writer.Allocating = .init(a);
    try summary.write(a, &with_row.writer, "owner/repo", "packages 1, nodes 0, differences 1 (listed 0, unlisted 1, stale 0)", true, &failed);
    try t.expectEqualStrings(
        \\### Target nodes of `owner/repo`: the build engine against Buck2
        \\
        \\packages 1, nodes 0, differences 1 (listed 0, unlisted 1, stale 0)
        \\
        \\**Failed: no node was compared.** Buck2's output names no target; give `--allow-empty` when the checkout is meant to have none.
        \\
        \\| repo | package | node | kind | attribute | Buck2 | engine | status |
        \\|---|---|---|---|---|---|---|---|
        \\| `owner/repo` | `root//bad` | `root//bad` | package |  | `0 targets` | `boom` | unlisted |
        \\
        \\
    , with_row.written());
}

test "check_corpus summary: a writer that fails at any byte is said by WriteFailed, with rows or without, with the no-node line or without" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none_counts = "packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)";
    const shapes = [_]struct { counts: []const u8, no_node: bool, rows: []const summary.Row }{
        .{ .counts = counts, .no_node = false, .rows = &rows },
        .{ .counts = none_counts, .no_node = false, .rows = &.{} },
        .{ .counts = none_counts, .no_node = true, .rows = &.{} },
        .{ .counts = counts, .no_node = true, .rows = &rows },
    };
    for (shapes) |x| {
        var whole: std.Io.Writer.Allocating = .init(a);
        try summary.write(a, &whole.writer, "r", x.counts, x.no_node, x.rows);
        // A buffer of each size up to the whole summary's: the write that does not fit fails, and a buffer that holds it all fails at the flush.
        var n: usize = 0;
        while (n <= whole.written().len) : (n += 1) {
            const buf = try a.alloc(u8, n);
            var w = kit.failingWriter(buf);
            try t.expectError(error.WriteFailed, summary.write(a, &w, "r", x.counts, x.no_node, x.rows));
        }
    }
}

const Swept = struct {
    fn run(_: void, a: Allocator, refused: bool) !void {
        var out: std.Io.Writer.Allocating = .init(a);
        try summary.write(a, &out.writer, "owner/repo", counts, false, &rows);
        if (!refused) try t.expectEqualStrings(want, out.written());
    }
};

test "check_corpus summary: with each allocation refused in turn, the summary runs out of memory or is written whole" {
    try kit.sweep({}, Swept.run);
}
