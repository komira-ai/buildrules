// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/protomcp:protomcp_driver: the built program end to end, as a client starts it: lines on its stdin, replies read from
//! its stdout, its log from stderr, and an environment of its own: HOME, a PATH holding fake_child (the command its calls run, found
//! by name), and a token variable that must reach no command and no output. The programs are the environment variables PROTOMCP and
//! FAKE_CHILD of the test action (`exec_tools` in the BUCK file); the catalogs are written from the fixtures into the writable
//! directory BUILDRULES_TEST_WORK.
//!
//! One test copies the built program beside a catalog written for it (`site-mcp` and `site-mcp.catalog.json`, in a directory of its own
//! under that work directory) and starts the copy with no `--catalog`: the catalog it reads is the one named for its own path.
//!
//! The three variables are how the build rule hands a test its inputs, not settings of the tool: `zig_test` (rules/zig/zig.bzl) gives a
//! built program only as `exec_tools` and the writable directory only as BUILDRULES_TEST_WORK. protomcp itself reads no setting from
//! its environment: every setting it takes is a flag.

const std = @import("std");
const K = @import("kit_test.zig");
const t = std.testing;

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

/// A value of a variable of protomcp's environment that no command and no line of output may hold.
const token = "token-value-only-protomcp-holds";

/// The name `--call` gives fake_child, found in the PATH protomcp is started with.
fn fakeName(a: std.mem.Allocator) ![]const u8 {
    return std.fs.path.basename(try std.process.getEnvVarOwned(a, "FAKE_CHILD"));
}

fn protomcp(a: std.mem.Allocator, args: []const []const u8, input: []const u8) !Ran {
    return protomcpAt(a, try std.process.getEnvVarOwned(a, "PROTOMCP"), args, input);
}

/// The program at `exe` run with `args` and `input` on its stdin.
fn protomcpAt(a: std.mem.Allocator, exe: []const u8, args: []const []const u8, input: []const u8) !Ran {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    var dir = try std.fs.cwd().openDir(work, .{});
    defer dir.close();
    try dir.writeFile(.{ .sub_path = "weather.json", .data = K.weather });
    try dir.writeFile(.{ .sub_path = "other.json", .data = "{\"schema\": 2, \"server\": \"ExampleServer\", \"tools\": []}" });
    const head = [_][]const u8{exe};
    var child = std.process.Child.init(try std.mem.concat(a, []const u8, &.{ &head, args }), a);
    child.cwd = work;
    var env = std.process.EnvMap.init(a);
    try env.put("HOME", "the-home");
    try env.put("PATH", std.fs.path.dirname(try std.process.getEnvVarOwned(a, "FAKE_CHILD")).?);
    try env.put("HK_TOKEN", token);
    child.env_map = &env;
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
    const got = try protomcp(a, &.{ "serve", "--catalog", "weather.json", "--call", try fakeName(a), "--call-arg", "echo", "--max-concurrent", "1" }, input);
    // the call's reply comes when its command ends, after the replies of the lines read meanwhile
    const said = "{\"argv\":[\"weather\",\"get\",\"--request\",\"-\"],\"stdin\":\"{\\\"location\\\":\\\"New York\\\"}\\n\",\"env\":[\"HOME=the-home\"]}";
    const call = try std.mem.concat(a, u8, &.{
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":",
        try std.json.Stringify.valueAlloc(a, said, .{}),
        "}],\"structuredContent\":" ++ said ++ ",\"isError\":false}}\n",
    });
    const others =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"tools\":[{\"name\":\"get_weather\",\"description\":\"Get current weather information for a location\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"location\":{\"type\":\"string\",\"description\":\"City name or zip code\"}},\"required\":[\"location\"]}}]}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"argument location: expected string, got number\"}],\"isError\":true}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":4,\"error\":{\"code\":-32602,\"message\":\"Tool set_units changes state, and this server was started without --allow-writes\"}}\n";
    // the line of id 3 is somewhere among the others, which keep their order
    const at = std.mem.indexOf(u8, got.stdout, call) orelse return error.NoCallReply;
    try t.expectEqualStrings(others, try std.mem.concat(a, u8, &.{ got.stdout[0..at], got.stdout[at + call.len ..] }));
    try t.expect(std.mem.indexOf(u8, got.stdout, token) == null);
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

test "no_credential_in_environment of the built program: the command gets HOME alone, never the token protomcp was started with" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"get_weather\",\"arguments\":{\"location\":\"Oslo\"}}}\n";
    const got = try protomcp(a, &.{ "serve", "--catalog", "weather.json", "--call", try fakeName(a), "--call-arg", "echo" }, input);
    try t.expectEqual(@as(u8, 0), got.code);
    const result = (try std.json.parseFromSliceLeaky(std.json.Value, a, got.stdout, .{})).object.get("result").?.object;
    const env = result.get("structuredContent").?.object.get("env").?.array.items;
    try t.expectEqual(@as(usize, 1), env.len);
    try t.expectEqualStrings("HOME=the-home", env[0].string);
    try t.expect(std.mem.indexOf(u8, got.stdout, token) == null);
    try t.expect(std.mem.indexOf(u8, got.stderr, token) == null);
}

test "a --call the built program cannot find in its PATH is exit 2, before anything is served" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try protomcp(a, &.{ "serve", "--catalog", "weather.json", "--call", "no-such-program" }, "");
    try t.expectEqualStrings("protomcp: --call no-such-program: no executable file of that name in PATH\n", got.stderr);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 2), got.code);
}

/// A fresh directory `name` under the work directory holding a copy of the built program as `site-mcp`; the absolute path of the copy.
fn copyBeside(a: std.mem.Allocator, name: []const u8) !struct { dir: std.fs.Dir, exe: []const u8 } {
    const work = try std.fs.cwd().realpathAlloc(a, try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"));
    var work_dir = try std.fs.cwd().openDir(work, .{});
    defer work_dir.close();
    try work_dir.makePath(name);
    var dir = try work_dir.openDir(name, .{});
    errdefer dir.close();
    try std.fs.cwd().copyFile(try std.process.getEnvVarOwned(a, "PROTOMCP"), dir, "site-mcp", .{});
    return .{ .dir = dir, .exe = try std.fs.path.join(a, &.{ work, name, "site-mcp" }) };
}

test "a copy of the built program named site-mcp reads site-mcp.catalog.json beside it when given no --catalog" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var site = try copyBeside(a, "beside");
    defer site.dir.close();
    try site.dir.writeFile(.{ .sub_path = "site-mcp.catalog.json", .data = K.guided });
    const input =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\",\"params\":{" ++ meta ++ "}}\n";
    // --call is the copy itself: an executable file that exists; the session runs no call
    const got = try protomcpAt(a, site.exe, &.{ "serve", "--call", site.exe }, input);
    // the version of serverInfo is the one this build was stamped with: the first reply is held by its head and its tail
    var lines = std.mem.splitScalar(u8, got.stdout, '\n');
    const first = lines.next().?;
    try t.expect(std.mem.startsWith(u8, first, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"guided\",\"version\":\""));
    try t.expect(std.mem.endsWith(u8, first, "\"},\"instructions\":\"Start with get_weather and pass a city name.\\nset_units changes every later reply.\"}}"));
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"resultType\":\"complete\",\"tools\":[{\"name\":\"get_weather\",\"description\":\"Get current weather information for a location\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"location\":{\"type\":\"string\"}},\"required\":[\"location\"]}}]}}",
        lines.next().?,
    );
    try t.expectEqualStrings("", lines.rest());
    try t.expectEqualStrings("protomcp: serving guided: 1 of 1 tools listed, write tools left out (no --allow-writes)\n", got.stderr);
    try t.expectEqual(@as(u8, 0), got.code);
}

test "a copy of the built program with no catalog beside it and no --catalog is exit 2, naming the path it tried" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var site = try copyBeside(a, "alone");
    defer site.dir.close();
    site.dir.deleteFile("site-mcp.catalog.json") catch |e| switch (e) {
        error.FileNotFound => {},
        else => return e,
    };
    const got = try protomcpAt(a, site.exe, &.{ "serve", "--call", site.exe }, "");
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "protomcp: cannot read the catalog {s}.catalog.json (FileNotFound)\n", .{site.exe}), got.stderr);
    try t.expectEqualStrings("", got.stdout);
    try t.expectEqual(@as(u8, 2), got.code);
}
