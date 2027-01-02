//! docs/action-differences.md, read as `audit-actions --listed` reads it, and engine/audit_actions/action_sample.txt, read as `--sample` reads it: the
//! page's rows each with a reason, none listed twice (the second could never be matched: the command would call it stale); the sample's
//! targets each a label of the root cell, each once.

const std = @import("std");
const listed = @import("listed.zig");
const command = @import("command.zig");
const t = std.testing;

fn read(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const dir = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ dir, name }), 1 << 20);
}

test "audit_actions page: docs/action-differences.md reads as rows, each with a reason, none listed twice" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try read(a, "action-differences.md");
    var why: []const u8 = "";
    const rows = listed.parse(a, "docs/action-differences.md", page, &why) catch |e| {
        std.debug.print("{s}\n", .{why});
        return e;
    };
    // The page has its table, whose header row is the first line that starts `| field |`.
    try t.expect(std.mem.indexOf(u8, page, "\n| field | target | action | reason |\n|---|") != null);
    for (rows) |r| try t.expect(r.reason.len != 0);
}

test "audit_actions page: engine/audit_actions/action_sample.txt reads as the sample, each target a label of the cell buildrules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try read(a, "action_sample.txt");
    var why: []const u8 = "";
    const sample = command.parseSample(a, .{ .name = "engine/audit_actions/action_sample.txt", .text = text }, &why) catch |e| {
        std.debug.print("{s}\n", .{why});
        return e;
    };
    for (sample) |s| try t.expect(std.mem.startsWith(u8, s.label, "buildrules//"));
}
