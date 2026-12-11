//! //tools/docs/fixture_gate:docblocks_fixtures_gated: the gate itself, in the PR check. The built fixture_gate runs on the fixtures of
//! docblocks with the built docblocks and fixture runner, and on every program of tools/docs/README.md (and on itself), and must pass:
//! exit 0 and nothing printed. Its help names its flags; bad usage is exit 2.
//!
//! The programs are the environment variables of the test action named below (`exec_tools` in the BUCK file), and the fixtures and the
//! README are in its writable directory BUILDRULES_TEST_WORK (`data`): how the build rule hands a test its inputs (`zig_test` runs the
//! test binary with no arguments of its own), not settings of the gate, which reads no environment variable.

const std = @import("std");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8 };

/// The docs tools of tools/docs/README.md, each by its name there and the variable that holds its program.
const tools = [_][2][]const u8{
    .{ "cli_reference", "CLI_REFERENCE" },
    .{ "docblocks", "DOCBLOCKS" },
    .{ "docsite", "DOCSITE" },
    .{ "fixture_gate", "FIXTURE_GATE" },
    .{ "protodoc", "PROTODOC" },
    .{ "protomcp", "PROTOMCP" },
    .{ "skillbundle", "SKILLBUNDLE" },
};

fn gate(a: std.mem.Allocator, cwd: []const u8, args: []const []const u8) !Ran {
    const argv = try std.mem.concat(a, []const u8, &.{ &.{try std.process.getEnvVarOwned(a, "FIXTURE_GATE")}, args });
    const got = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd, .max_output_bytes = 1 << 20 });
    try t.expectEqualStrings("", got.stderr);
    return .{ .code = switch (got.term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = got.stdout };
}

fn workDir(a: std.mem.Allocator) ![]const u8 {
    return std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
}

test "the fixtures of docblocks and the docs tools pass the gate" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(a, &.{
        "--fixtures",  "fixtures",
        "--docblocks", try std.process.getEnvVarOwned(a, "DOCBLOCKS"),
        "--runner",    try std.process.getEnvVarOwned(a, "FIXTURE_RUNNER"),
        "--work",      "gate-work",
        "--readme",    "README.md",
    });
    for (tools) |tool| {
        try args.appendSlice(a, &.{ "--tool", try std.fmt.allocPrint(a, "{s}={s}", .{ tool[0], try std.process.getEnvVarOwned(a, tool[1]) }) });
    }
    const got = try gate(a, try workDir(a), args.items);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
}

test "--help is bad usage: exit 2, the flags named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try gate(a, try workDir(a), &.{"--help"});
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expectEqualStrings("fixture_gate: unknown flag --help\nusage: fixture_gate --fixtures DIR --docblocks PROGRAM --runner PROGRAM " ++
        "--work DIR --readme FILE [--tool NAME=PROGRAM]...\n", got.stdout);
}
