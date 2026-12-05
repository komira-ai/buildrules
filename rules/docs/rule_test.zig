//! The rule end to end (BUCK, `rule_e2e`): `proto_descriptors` targets built by buck2 over the fixture dump binary (dump_fixture.zig),
//! each handed to the test as `<BEHAVIOUR>_SET`, the path of the target's default output. What the dump saw and wrote is read back.
const std = @import("std");
const fixture = @import("dump_fixture.zig");
const t = std.testing;

/// The bytes of the `proto_descriptors` target built over `dump_<behaviour>`, after checking the target's file is descriptors.binpb.
fn set(a: std.mem.Allocator, variable: []const u8) ![]const u8 {
    const path = try std.process.getEnvVarOwned(a, variable);
    try t.expectEqualStrings("descriptors.binpb", std.fs.path.basename(path));
    return std.fs.cwd().readFileAlloc(a, path, 1 << 20);
}

test "rule_runs_with_empty_environment, through buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("", try set(arena.allocator(), "ENV_SET"));
}

test "rule_runs_in_an_empty_directory, through buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("", try set(arena.allocator(), "CWD_SET"));
}

test "rule_passes_only_the_out_flag, through buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("--out\ndescriptors.binpb\n", try set(arena.allocator(), "ARGS_SET"));
}

test "rule_output_is_exactly_what_dump_wrote, through buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(fixture.bytes, try set(arena.allocator(), "BYTES_SET"));
}

test "rule_keeps_a_descriptor_set_of_no_bytes, through buck2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("", try set(arena.allocator(), "EMPTY_SET"));
}
