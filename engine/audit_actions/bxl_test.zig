//! bxl.zig: the script over the targets it is given, each a JSON string of its list, between the script's fixed head and body.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bxl = @import("bxl.zig");
const sweep = @import("kit_test.zig").sweep;
const t = std.testing;

fn writesTargets(a: Allocator) !void {
    const s = try bxl.script(a, &.{ .{ .label = "root//pkg:t" }, .{ .label = "root//a \"b\":c", .platform = "root//p:\"q\"" } });
    try t.expect(std.mem.startsWith(u8, s, "# Buck2's actions of the targets below"));
    try t.expect(std.mem.indexOf(u8, s, "\nTARGETS = [\n    (\"root//pkg:t\", None),\n    (\"root//a \\\"b\\\":c\", \"root//p:\\\"q\\\"\"),\n]\n") != null);
    // What each action's lines are made of, in the order listing.zig reads them.
    for ([_][]const u8{ "\"target \"", "\"failed \"", "\"action \"", "\"attr \"", "\"owner \"", "\"output \"", "\"input \"", "\"end\"" }) |word| {
        try t.expect(std.mem.indexOf(u8, s, word) != null);
    }
    try t.expect(std.mem.indexOf(u8, s, "ctx.aquery().deps([action], 1)") != null);
    try t.expect(std.mem.indexOf(u8, s, "output.short_path if owner else get_path_without_materialization(output, ctx)") != null);
    try t.expect(std.mem.indexOf(u8, s, "ctx.configured_targets([label], target_platform = platform)") != null);
    try t.expect(std.mem.endsWith(u8, s, "main = bxl_main(impl = _impl, cli_args = {})\n"));
    const every = try bxl.script(a, &.{bxl.every_target});
    try t.expect(std.mem.indexOf(u8, every, "TARGETS = [\n    (\"//...\", None),\n]\n") != null);
}

test "bxl: the script lists its targets and their platforms as JSON strings, and prints each action's attributes, owner, outputs and inputs" {
    try sweep(writesTargets);
}
