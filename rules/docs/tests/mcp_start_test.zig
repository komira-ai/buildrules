//! The program the docs_site macro writes beside its catalog (rules/docs/tests/fixture_mcp, `docs_mcp`), started as a client starts it. The
//! program and the catalog are given as the paths MCP_BIN and MCP_CATALOG, and copied into a directory of the test's own as `site-mcp` and
//! `site-mcp.catalog.json`: the pair a release or a site ships, in a directory the build does not know. The program is started there as
//! `site-mcp serve --call site-mcp` with no --catalog, the session is sent on its stdin and stdin is closed, and the replies are read from
//! its stdout: `initialize` carries the instructions the catalog holds, and `tools/list` lists the tool of the fixture. The same source
//! runs on linux x86_64 (//rules/docs/tests:mcp_start) and, built for macOS, on a farm's Mac (:mcp_start_macos, with MCP_BIN the macOS
//! build of protomcp). No part of it waits for a time.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn envPath(a: Allocator, name: []const u8) ![]const u8 {
    return std.process.getEnvVarOwned(a, name);
}

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

/// Copies the program and its catalog into `dir` as `site-mcp` and `site-mcp.catalog.json`, starts the copy with `serve --call` itself and
/// no --catalog, writes `input` to its stdin and closes it, and collects what it wrote and how it ended.
fn serve(a: Allocator, dir: std.fs.Dir, input: []const u8) !Ran {
    try std.fs.cwd().copyFile(try envPath(a, "MCP_BIN"), dir, "site-mcp", .{});
    try std.fs.cwd().copyFile(try envPath(a, "MCP_CATALOG"), dir, "site-mcp.catalog.json", .{});
    const exe = try dir.realpathAlloc(a, "site-mcp");
    var child = std.process.Child.init(&.{ exe, "serve", "--call", exe }, a);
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

test "mcp_start: the copy of the program beside its catalog answers initialize with the instructions and tools/list with the tool of the fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const input =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{}}\n";
    const got = try serve(a, tmp.dir, input);
    try t.expectEqualStrings("protomcp: serving demo-server: 1 of 1 tools listed, write tools left out (no --allow-writes)\n", got.stderr);
    try t.expectEqual(@as(u8, 0), got.code);

    // The instructions of the reply are those of the catalog file: the text of the instructions page of the fixture.
    const catalog = try std.json.parseFromSliceLeaky(std.json.Value, a, try tmp.dir.readFileAlloc(a, "site-mcp.catalog.json", 1 << 20), .{});
    const instructions = catalog.object.get("instructions").?.string;
    try t.expect(std.mem.startsWith(u8, instructions, "# The demo server\n"));

    // Two replies, one for each request that has an id; the notification has none.
    var lines = std.mem.splitScalar(u8, got.stdout, '\n');
    const first = try std.json.parseFromSliceLeaky(std.json.Value, a, lines.next().?, .{});
    try t.expectEqual(@as(i64, 1), first.object.get("id").?.integer);
    const init = first.object.get("result").?.object;
    try t.expectEqualStrings("2025-11-25", init.get("protocolVersion").?.string);
    try t.expectEqualStrings("demo-server", init.get("serverInfo").?.object.get("name").?.string);
    try t.expectEqualStrings(instructions, init.get("instructions").?.string);

    const second = try std.json.parseFromSliceLeaky(std.json.Value, a, lines.next().?, .{});
    try t.expectEqual(@as(i64, 2), second.object.get("id").?.integer);
    const tools = second.object.get("result").?.object.get("tools").?.array.items;
    try t.expectEqual(@as(usize, 1), tools.len);
    try t.expectEqualStrings("greeter_greet", tools[0].object.get("name").?.string);
    try t.expectEqualStrings("Greets the name it is given. Changes nothing.", tools[0].object.get("description").?.string);
    try t.expectEqualStrings("", lines.rest());
}
