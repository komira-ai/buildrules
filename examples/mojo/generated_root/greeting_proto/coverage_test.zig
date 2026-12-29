//! `:coverage` of a library that is wholly a generator's output (examples/mojo/generated_root/greeting_proto): the library has no source of its own, so nothing
//! is counted. Every row of `coverage.txt` is `(not counted)` and both totals are 0/0; the test's own source is listed and not counted, which an empty
//! `--expect` alone would have counted as the library's figure. The branch rows name the generated sources at their path in the library's root, the
//! directory the classifier read them in. The file is the zig_test's `data` (under BUILDRULES_TEST_WORK), the real output of the package.

const std = @import("std");
const t = std.testing;

const lib_dir = "examples/mojo/generated_root/greeting_proto/generated/greeting_proto/";

fn coverage(a: std.mem.Allocator) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ w, "coverage.txt" });
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20);
}

test "a library that is wholly generated counts nothing: every row is not counted and both totals are 0/0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try coverage(a);
    var rows: usize = 0;
    var totals: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.eql(u8, line, "total 0/0 0%") or std.mem.eql(u8, line, "branches total 0/0 0%")) {
            totals += 1;
            continue;
        }
        if (!std.mem.endsWith(u8, line, " (not counted)")) {
            std.debug.print("counted: {s}\n", .{line});
            return error.CountedRow;
        }
        rows += 1;
    }
    try t.expectEqual(@as(usize, 2), totals);
    try t.expect(rows > 0);
}

test "the test's own source is listed and not counted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try coverage(a);
    try t.expect(std.mem.indexOf(u8, text, "examples/mojo/generated_root/greeting_proto/tests/test_greeting_proto.mojo ") != null);
}

test "the branch rows name the generated sources in the library's root, where the classifier read them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try coverage(a);
    try t.expect(std.mem.indexOf(u8, text, "branches " ++ lib_dir ++ "text.mojo 0/0 0% (not counted)\n") != null);
}
