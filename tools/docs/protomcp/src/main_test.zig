// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/protomcp:protomcp_driver: the built program end to end, as a client starts it: lines on its stdin, replies read from
//! its stdout, its log from stderr. The program is the environment variable PROTOMCP of the test action (`exec_tools` in the BUCK
//! file); the catalogs are written from the fixtures into the writable directory BUILDRULES_TEST_WORK.
//!
//! The two variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a
//! built program only as `exec_tools` and the writable directory only as BUILDRULES_TEST_WORK. protomcp itself reads no environment
//! variable: every setting it takes is a flag.

const std = @import("std");
const K = @import("kit_test.zig");
const cli = @import("cli.zig");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

fn protomcp(a: std.mem.Allocator, args: []const []const u8, input: []const u8) !Ran {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    var dir = try std.fs.cwd().openDir(work, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "weather.json", .data = K.weather });
    try dir.writeFile(.{ .sub_path = "other.json", .data = "{\"schema\": 2, \"server\": \"ExampleServer\", \"tools\": []}" });
    const head = [_][]const u8{try std.process.getEnvVarOwned(a, "PROTOMCP")};
    var child = std.process.Child.init(try std.mem.concat(a, []const u8, &.{ &head, args }), a);
    child.cwd = work;
    child.stdin_behavior = .Pipe;
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Pipe;
    try child.spawn();
    try child.stdin.?.writeAll(input);
    child.stdin.?.close();
    child.stdin = null;
    var out: std.ArrayList(u8) = .empty;
    var err: std.ArrayList(u8) = .empty;
    try child.collectOutput(a, &out, &err, 1 << 20);
    const term = try child.wait();
    return .{ .code = switch (term) {
        .Exited => |c| c,
        else => return error.NotExited,
    }, .stdout = out.items, .stderr = err.items };
}

const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";

test "the built program answers each line of its stdin on its stdout, logs on stderr, and exits 0 when stdin ends" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"get_weather\",\"arguments\":{\"location\":7}}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"get_weather\",\"arguments\":{\"location\":\"New York\"}}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"set_units\",\"arguments\":{}}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n";
    const got = try protomcp(a, &.{ "serve", "--catalog", "weather.json", "--call", "weather" }, input);
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"tools\":[{\"name\":\"get_weather\",\"description\":\"Get current weather information for a location\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"location\":{\"type\":\"string\",\"description\":\"City name or zip code\"}},\"required\":[\"location\"]}}]}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"argument location: expected string, got number\"}],\"isError\":true}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"" ++ cli.not_run_text ++ "\"}],\"isError\":true}}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32602,\"message\":\"Tool set_units changes state, and this server was started without --allow-writes\"}}\n",
        got.stdout,
    );
    try t.expectEqualStrings("protomcp: serving ExampleServer: 1 of 2 tools listed, write tools left out (no --allow-writes)\n", got.stderr);
    try t.expectEqual(@as(u8, 0), got.code);
}

test "catalog_other_schema_refused by the built program: exit 1, one line on stderr, nothing on stdout" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // nothing on stdin: the program ends before it reads it, and a write to its closed pipe would race that end
    const got = try protomcp(a, &.{ "serve", "--catalog", "other.json", "--call", "weather" }, "");
    try t.expectEqualStrings("protomcp: other.json: schema 2: this protomcp reads schema 1 only\n", got.stderr);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 1), got.code);
}

test "an unknown flag is exit 2 with the usage on stderr" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try protomcp(a, &.{ "serve", "--bogus" }, "");
    try t.expect(std.mem.startsWith(u8, got.stderr, "protomcp: unknown flag --bogus\nusage: protomcp serve "));
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 2), got.code);
}
