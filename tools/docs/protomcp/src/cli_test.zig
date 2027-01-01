// SPDX-License-Identifier: Apache-2.0
//! cli.zig: each refusal of the flag grammar and its line, the settings a full command line gives, the exit status and stderr of each
//! outcome of `run` (bad usage, a catalog that cannot be read, a refused catalog, a `--call` that is no program, a session to the end of
//! stdin, with and without --allow-writes), the catalog read beside the executable when `--catalog` is not given (and the refusal when the
//! path of the executable is not known either), a call run through fake_child with the settings of the command line, a ping, a cancel and a
//! call served under every allocation failure, a line over the reader's buffer, and stdin or stdout failing. Each test works in a directory of its own (std.testing.tmpDir).

const std = @import("std");
const cli = @import("cli.zig");
const server = @import("server.zig");
const K = @import("kit_test.zig");
const t = std.testing;

const usage =
    "usage: protomcp serve [--catalog FILE] --call EXE [--call-arg ARG]... [--allow-writes] [--timeout-secs N]\n" ++
    "                      [--max-output-bytes N] [--max-concurrent N]\n";

fn refused(argv: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try cli.parse(arena.allocator(), argv)) {
        .args => return error.NotRefused,
        .refused => |got| try t.expectEqualStrings(why, got),
    }
    try K.everyAllocationFails(parseOnly, .{argv});
}

/// The parse of `argv`, its answer dropped: what `refused` and `parsed` run again under every allocation failure.
fn parseOnly(a: std.mem.Allocator, argv: []const []const u8) !void {
    _ = try cli.parse(a, argv);
}

fn parsed(a: std.mem.Allocator, argv: []const []const u8) !cli.Args {
    try K.everyAllocationFails(parseOnly, .{argv});
    return switch (try cli.parse(a, argv)) {
        .args => |got| got,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.Refused;
        },
    };
}

const base = [_][]const u8{ "protomcp", "serve", "--catalog", "c.json", "--call", "hk" };

test "cli: the verb, unknown flags, a flag twice, a flag without its value, and the required flags" {
    try refused(&.{"protomcp"}, "no verb");
    try refused(&.{ "protomcp", "stdio" }, "unknown verb stdio");
    try refused(&(base ++ [_][]const u8{"--bogus"}), "unknown flag --bogus");
    try refused(&(base ++ [_][]const u8{"catalog"}), "unknown flag catalog");
    try refused(&(base ++ [_][]const u8{ "--catalog", "d.json" }), "--catalog given twice");
    try refused(&(base ++ [_][]const u8{ "--allow-writes", "--allow-writes" }), "--allow-writes given twice");
    try refused(&(base ++ [_][]const u8{"--allow-writes=yes"}), "--allow-writes takes no value");
    try refused(&(base ++ [_][]const u8{"--call-arg"}), "--call-arg needs a value");
    try refused(&(base ++ [_][]const u8{"--call-arg="}), "--call-arg needs a value");
    try refused(&.{ "protomcp", "serve", "--catalog", "c.json" }, "--call is required");
    try refused(&.{ "protomcp", "serve" }, "--call is required");
}

test "cli: the numbers: 1 up to each cap, whole, with no sign" {
    const cases = [_][3][]const u8{
        .{ "--timeout-secs", "0", "--timeout-secs takes a whole number from 1 to 3600" },
        .{ "--timeout-secs", "3601", "--timeout-secs takes a whole number from 1 to 3600" },
        .{ "--timeout-secs", "+5", "--timeout-secs takes a whole number from 1 to 3600" },
        .{ "--timeout-secs", "1.5", "--timeout-secs takes a whole number from 1 to 3600" },
        .{ "--max-output-bytes", "49153", "--max-output-bytes takes a whole number from 1 to 49152" },
        .{ "--max-output-bytes", "-1", "--max-output-bytes takes a whole number from 1 to 49152" },
        .{ "--max-concurrent", "65", "--max-concurrent takes a whole number from 1 to 64" },
        .{ "--max-concurrent", "99999999999", "--max-concurrent takes a whole number from 1 to 64" },
    };
    inline for (cases) |c| try refused(&(base ++ [_][]const u8{ c[0], c[1] }), c[2]);
}

test "cli: the settings of a full command line, in either flag form; the defaults when left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const full = try parsed(a, &.{
        "protomcp",           "serve",        "--catalog=cat.json", "--call",             "/opt/hk", "--call-arg", "--profile", "--call-arg=ops",
        "--allow-writes",     "--timeout-secs", "3600",             "--max-output-bytes=1", "--max-concurrent", "64",
    });
    try t.expectEqualStrings("cat.json", full.catalog);
    try t.expectEqualStrings("/opt/hk", full.call);
    try t.expectEqual(@as(usize, 2), full.call_args.len);
    try t.expectEqualStrings("--profile", full.call_args[0]);
    try t.expectEqualStrings("ops", full.call_args[1]);
    try t.expect(full.allow_writes);
    try t.expectEqual(@as(u32, 3600), full.timeout_secs);
    try t.expectEqual(@as(u32, 1), full.max_output_bytes);
    try t.expectEqual(@as(u32, 64), full.max_concurrent);
    // --catalog is optional: left out, the catalog is the one beside the executable (run)
    const beside = try parsed(a, &.{ "protomcp", "serve", "--call", "hk" });
    try t.expectEqualStrings("", beside.catalog);
    try t.expectEqualStrings("hk", beside.call);
    const plain = try parsed(a, &base);
    try t.expect(!plain.allow_writes);
    try t.expectEqual(@as(usize, 0), plain.call_args.len);
    try t.expectEqual(@as(u32, 30), plain.timeout_secs);
    try t.expectEqual(@as(u32, 49152), plain.max_output_bytes);
    try t.expectEqual(@as(u32, 8), plain.max_concurrent);
}

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

/// The environment of the runs below: a HOME, and a PATH of the working directory alone (where `hk`, an empty executable file, is made
/// by the tests that start serving).
const env: cli.Env = .{ .home = "the-home", .path = "." };

/// Makes `hk` in `dir`: an empty file anyone may execute, which `--call hk` finds in the PATH of `env` (no call runs it).
fn makeHk(dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = "hk", .data = "", .flags = .{ .mode = 0o755 } });
}

/// `run` in `dir` with `argv` and `input` on stdin; then again under every allocation failure (no call runs a command in these).
fn runIn(a: std.mem.Allocator, dir: std.fs.Dir, argv: []const []const u8, input: []const u8) !Ran {
    return runWith(a, dir, env, argv, input);
}

/// `runIn` with the environment `e` in place of `env`.
fn runWith(a: std.mem.Allocator, dir: std.fs.Dir, e: cli.Env, argv: []const []const u8, input: []const u8) !Ran {
    var in = std.Io.Reader.fixed(input);
    var out = std.Io.Writer.Allocating.init(a);
    var log = std.Io.Writer.Allocating.init(a);
    const code = try cli.run(t.allocator, dir, argv, e, "0.0-dev", &in, &out.writer, &log.writer);
    try K.everyAllocationFails(runOnly, .{ dir, e, argv, input });
    return .{ .code = code, .stdout = out.written(), .stderr = log.written() };
}

/// `run` with `a` as its allocator and what it writes going to writers of the testing allocator, the answer dropped: what `runIn` runs
/// again under every allocation failure.
fn runOnly(a: std.mem.Allocator, dir: std.fs.Dir, e: cli.Env, argv: []const []const u8, input: []const u8) !void {
    var in = std.Io.Reader.fixed(input);
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var log = std.Io.Writer.Allocating.init(t.allocator);
    defer log.deinit();
    _ = try cli.run(a, dir, argv, e, "0.0-dev", &in, &out.writer, &log.writer);
}

/// A writer that holds what fits in `buffer` and fails when it has to pass anything on: a write past the buffer, or a flush of what
/// the buffer holds.
fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .vtable = &.{ .drain = failDrain }, .buffer = buffer };
}

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// The stdio loop over `file` in `dir`, read through a 64-byte buffer, by a server built with `a`: its long-line answer run under every
/// allocation failure.
fn serveFile(a: std.mem.Allocator, dir: std.fs.Dir, file: []const u8) !void {
    var f = try dir.openFile(file, .{});
    defer f.close();
    var buf: [64]u8 = undefined;
    var reader = f.reader(&buf);
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    var out = std.Io.Writer.Allocating.init(t.allocator);
    defer out.deinit();
    var log = std.Io.Writer.Allocating.init(t.allocator);
    defer log.deinit();
    cli.serve(a, &srv, &reader.interface, &out.writer, &log.writer, 1) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.Unexpected,
    };
}

test "cli: run: bad usage is exit 2 with the usage; a catalog that cannot be read is exit 2; a refused one exit 1; stdout stays empty" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "other.json", .data = "{\"schema\": 2, \"server\": \"hostkeeper\", \"tools\": []}" });
    const usage_run = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--bogus" }, "");
    try t.expectEqual(@as(u8, 2), usage_run.code);
    try t.expectEqualStrings("protomcp: unknown flag --bogus\n" ++ usage, usage_run.stderr);
    try t.expectEqualStrings("", usage_run.stdout);
    const missing = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--catalog", "missing.json", "--call", "hk" }, "");
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("protomcp: cannot read the catalog missing.json (FileNotFound)\n", missing.stderr);
    const other = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--catalog", "other.json", "--call", "hk" }, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n");
    try t.expectEqual(@as(u8, 1), other.code);
    try t.expectEqualStrings("protomcp: other.json: schema 2: this protomcp reads schema 1 only\n", other.stderr);
    try t.expectEqualStrings("", other.stdout);
    // a --call that is no executable file, looked up in PATH or taken as a path, is bad usage: exit 2 before anything is served
    try tmp.dir.writeFile(.{ .sub_path = "hk.json", .data = K.hostkeeper });
    try tmp.dir.writeFile(.{ .sub_path = "data", .data = "", .flags = .{ .mode = 0o644 } });
    const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n";
    const bare = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--catalog", "hk.json", "--call", "hk" }, ping);
    try t.expectEqual(@as(u8, 2), bare.code);
    try t.expectEqualStrings("protomcp: --call hk: no executable file of that name in PATH\n", bare.stderr);
    try t.expectEqualStrings("", bare.stdout);
    const path = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--catalog", "hk.json", "--call", "./data" }, ping);
    try t.expectEqual(@as(u8, 2), path.code);
    try t.expectEqualStrings("protomcp: --call ./data: no executable file of that name\n", path.stderr);
}

test "cli: run without --catalog reads the file named for the executable (its path and .catalog.json), and --catalog beats it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "site-mcp.catalog.json", .data = K.guided });
    try tmp.dir.writeFile(.{ .sub_path = "hk.json", .data = K.hostkeeper });
    try makeHk(tmp.dir);
    const absolute = try std.fmt.allocPrint(a, "{s}/site-mcp", .{try tmp.dir.realpathAlloc(a, ".")});
    const init = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n";
    const beside = [_][]const u8{ "protomcp", "serve", "--call", "hk" };
    // the path of the executable, absolute as the system gives it or relative to the working directory
    for ([_][]const u8{ absolute, "site-mcp" }) |exe_path| {
        const got = try runWith(a, tmp.dir, .{ .home = "the-home", .path = ".", .exe_path = exe_path }, &beside, init);
        try t.expectEqual(@as(u8, 0), got.code);
        try t.expectEqualStrings(
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"guided\",\"version\":\"0.0-dev\"},\"instructions\":\"Start with get_weather and pass a city name.\\nset_units changes every later reply.\"}}\n",
            got.stdout,
        );
        try t.expectEqualStrings("protomcp: serving guided: 1 of 1 tools listed, write tools left out (no --allow-writes)\n", got.stderr);
    }
    // --catalog names the catalog, whatever sits beside the executable
    const flagged = try runWith(a, tmp.dir, .{ .home = "the-home", .path = ".", .exe_path = "site-mcp" }, &.{ "protomcp", "serve", "--catalog", "hk.json", "--call", "hk" }, "");
    try t.expectEqual(@as(u8, 0), flagged.code);
    try t.expectEqualStrings("protomcp: serving hostkeeper: 1 of 2 tools listed, write tools left out (no --allow-writes)\n", flagged.stderr);
}

test "cli: run without --catalog and without the path of the executable is bad usage; a default catalog that cannot be read or is refused is named by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "old-mcp.catalog.json", .data = "{\"schema\": 2, \"server\": \"s\", \"tools\": []}" });
    try tmp.dir.writeFile(.{ .sub_path = "bad-mcp.catalog.json", .data = "{\"schema\": 1, \"server\": \"s\", \"instructions\": \"\", \"tools\": []}" });
    try makeHk(tmp.dir);
    const serve_hk = [_][]const u8{ "protomcp", "serve", "--call", "hk" };
    const unknown = try runWith(a, tmp.dir, .{ .home = "the-home", .path = "." }, &serve_hk, "");
    try t.expectEqual(@as(u8, 2), unknown.code);
    try t.expectEqualStrings("protomcp: --catalog is required: the path of this executable is not known\n" ++ usage, unknown.stderr);
    try t.expectEqualStrings("", unknown.stdout);
    // --call is still checked first
    const no_call = try runWith(a, tmp.dir, .{}, &.{ "protomcp", "serve" }, "");
    try t.expectEqualStrings("protomcp: --call is required\n" ++ usage, no_call.stderr);
    const missing = try runWith(a, tmp.dir, .{ .path = ".", .exe_path = "no/dir/site-mcp" }, &serve_hk, "");
    try t.expectEqual(@as(u8, 2), missing.code);
    try t.expectEqualStrings("protomcp: cannot read the catalog no/dir/site-mcp.catalog.json (FileNotFound)\n", missing.stderr);
    try t.expectEqualStrings("", missing.stdout);
    const old = try runWith(a, tmp.dir, .{ .path = ".", .exe_path = "old-mcp" }, &serve_hk, "");
    try t.expectEqual(@as(u8, 1), old.code);
    try t.expectEqualStrings("protomcp: old-mcp.catalog.json: schema 2: this protomcp reads schema 1 only\n", old.stderr);
    const bad = try runWith(a, tmp.dir, .{ .path = ".", .exe_path = "bad-mcp" }, &serve_hk, "");
    try t.expectEqual(@as(u8, 1), bad.code);
    try t.expectEqualStrings("protomcp: bad-mcp.catalog.json: instructions: not a string of 1 to 4096 bytes\n", bad.stderr);
    try t.expectEqualStrings("", bad.stdout);
}

test "cli: run serves stdin to its end: the start line, a call run through --call with its --call-arg and HOME, and exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "hk.json", .data = K.hostkeeper });
    try makeHk(tmp.dir);
    const input =
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"releases_converge\",\"arguments\":{\"service\":\"s\"}}}\n" ++
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}";
    var in = std.Io.Reader.fixed(input);
    var out = std.Io.Writer.Allocating.init(a);
    var log = std.Io.Writer.Allocating.init(a);
    const argv = [_][]const u8{ "protomcp", "serve", "--catalog", "hk.json", "--call", try K.fakeChild(a), "--call-arg", "echo", "--max-concurrent", "1" };
    try t.expectEqual(@as(u8, 0), try cli.run(t.allocator, tmp.dir, &argv, env, "0.0-dev", &in, &out.writer, &log.writer));
    const said = "{\"argv\":[\"releases\",\"converge\",\"--request\",\"-\"],\"stdin\":\"{\\\"service\\\":\\\"s\\\"}\\n\",\"env\":[\"HOME=the-home\"]}";
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"hostkeeper\",\"version\":\"0.0-dev\"}}}\n",
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"content\":[{\"type\":\"text\",\"text\":",
        try std.json.Stringify.valueAlloc(a, said, .{}),
        "}],\"structuredContent\":" ++ said ++ ",\"isError\":false}}\n",
    }), out.written());
    try t.expectEqualStrings(
        "protomcp: serving hostkeeper: 1 of 2 tools listed, write tools left out (no --allow-writes)\n" ++
            "protomcp: the notification notifications/progress, passed over\n",
        log.written(),
    );
    const on = try runIn(a, tmp.dir, &.{ "protomcp", "serve", "--catalog", "hk.json", "--call", "hk", "--allow-writes" }, "");
    try t.expectEqual(@as(u8, 0), on.code);
    try t.expectEqualStrings("protomcp: serving hostkeeper: 2 of 2 tools listed, write tools served (--allow-writes)\n", on.stderr);
    try t.expectEqualStrings("", on.stdout);
}

test "cli: a line longer than the reader's buffer is answered with -32600 and passed over to its end, with or without a newline after it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}";
    const long = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\",\"params\":{\"pad\":\"" ++ "x" ** 200 ++ "\"}}";
    try tmp.dir.writeFile(.{ .sub_path = "in.txt", .data = ping ++ "\n" ++ long ++ "\n" ++ ping ++ "\n" ++ long });
    var file = try tmp.dir.openFile("in.txt", .{});
    defer file.close();
    var buf: [64]u8 = undefined;
    var reader = file.reader(&buf);
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    var out = std.Io.Writer.Allocating.init(a);
    var log = std.Io.Writer.Allocating.init(a);
    try cli.serve(a, &srv, &reader.interface, &out.writer, &log.writer, 1);
    const too_long = "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"Invalid Request: a line over 64 bytes\"}}\n";
    const pong = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n";
    try t.expectEqualStrings(pong ++ too_long ++ pong ++ too_long, out.written());
    const passed = "protomcp: a line too long to read, passed over to its end\n";
    try t.expectEqualStrings(passed ++ passed, log.written());
    try K.everyAllocationFails(serveFile, .{ tmp.dir, "in.txt" });
}

test "cli: stdin that cannot be read, and stdout or stderr that cannot be written, end the loop with the error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
    // a directory opened as a file: every read of it fails
    var dir_file = try tmp.dir.openFile(".", .{});
    defer dir_file.close();
    var buf: [64]u8 = undefined;
    var reader = dir_file.reader(&buf);
    var sink = std.Io.Writer.Allocating.init(a);
    try t.expectError(error.ReadFailed, cli.serve(a, &srv, &reader.interface, &sink.writer, &sink.writer, 1));
    var small: [8]u8 = undefined;
    var full = std.Io.Writer.fixed(&small);
    var in = std.Io.Reader.fixed("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n");
    try t.expectError(error.WriteFailed, cli.serve(a, &srv, &in, &full, &sink.writer, 1));
    var log_small: [8]u8 = undefined;
    var log_full = std.Io.Writer.fixed(&log_small);
    var blank = std.Io.Reader.fixed("\n");
    try t.expectError(error.WriteFailed, cli.serve(a, &srv, &blank, &sink.writer, &log_full, 1));
    var none = std.Io.Reader.fixed("");
    try t.expectError(error.WriteFailed, cli.run(a, tmp.dir, &.{"protomcp"}, env, "0.0-dev", &none, &sink.writer, &log_full));
}

const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"" ++ server.modern_revision ++ "\",\"io.modelcontextprotocol/clientCapabilities\":{}}";

/// The lines of the session the tests below serve, in the modern era (no state between runs; ping is not one of its methods).
const ping_line = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\",\"params\":{" ++ meta ++ "}}\n";
const cancel_line = "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":7}}\n";
const call_line = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{" ++ meta ++ ",\"name\":\"releases_converge\",\"arguments\":{\"service\":\"web\"}}}\n";

/// A ping, a cancel that matches no call, and a call, the call last. So the stdin loop makes every allocation of its own before it queues
/// the call: after the call's queue entry is in (under the pool's lock, which the call's thread takes the call under), the loop reads the
/// end of stdin and allocates nothing, and the call's thread makes the rest. Under the sweep below each allocation therefore has the same
/// place in the order in every run, and the same allocation fails for each index: the cancel's own (calls.zig `cancel`, the error return
/// of `try pool.cancel` in cli.zig's loop) and each allocation of the call's thread are failed every time, whatever the scheduling.
const ping_cancel_call = ping_line ++ cancel_line ++ call_line;

/// The reply lines of `ping_cancel_call`: the ping's first, written by the loop before the call is queued, then the call's.
const ping_reply = "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32601,\"message\":\"Method not found: ping\"}}\n";
const call_reply = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"{\\\"desired\\\":\\\"1.2\\\"}\"}],\"structuredContent\":{\"desired\":\"1.2\"},\"isError\":false}}\n";

/// What `serve` of `input` by a copy of `srv` whose calls go to a fake of its own, with `a` as its allocator, returned, the replies it
/// wrote (made with the testing allocator, the caller's to free), and how many bytes of `input` the loop had not read when it ended.
const Served = struct { result: cli.Error!void, out: []u8, unread: usize };

fn serveInput(a: std.mem.Allocator, srv: server.Server, input: []const u8) !Served {
    var copy = srv;
    var fake: K.Fake = .{};
    copy.runner = fake.runner();
    var in = std.Io.Reader.fixed(input);
    var out = std.Io.Writer.Allocating.init(t.allocator);
    errdefer out.deinit();
    var log = std.Io.Writer.Allocating.init(t.allocator);
    defer log.deinit();
    const result = cli.serve(a, &copy, &in, &out.writer, &log.writer, 1);
    return .{ .result = result, .out = try out.toOwnedSlice(), .unread = in.bufferedLen() };
}

/// `serve` of `ping_cancel_call`, its replies dropped: what a test runs again under every allocation failure.
fn serveDropped(a: std.mem.Allocator, srv: server.Server) !void {
    const got = try serveInput(a, srv, ping_cancel_call);
    t.allocator.free(got.out);
    try got.result;
}

/// How many allocations `serve` of `input` makes when none fails.
fn allocationsOf(srv: server.Server, input: []const u8) !usize {
    var counting = t.FailingAllocator.init(t.allocator, .{});
    const got = try serveInput(counting.allocator(), srv, input);
    t.allocator.free(got.out);
    try got.result;
    return counting.alloc_index;
}

/// `serve` of `ping_cancel_call` with allocation `n` failing, and every allocation after it (std.testing.FailingAllocator).
fn serveFailingAt(srv: server.Server, n: usize) !Served {
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = n });
    return serveInput(failing.allocator(), srv, ping_cancel_call);
}

test "cli: serve answers a ping, passes over a cancel of no call, and answers a call; memory failing at any allocation of it is error.OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    const srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    const got = try serveInput(t.allocator, srv, ping_cancel_call);
    defer t.allocator.free(got.out);
    try got.result;
    // ping is not a method of the modern era; its reply comes first, as the loop writes it before it reads the call
    try t.expectEqualStrings(ping_reply ++ call_reply, got.out);
    try t.expectEqual(@as(usize, 0), got.unread);
    try K.everyAllocationFailsThreaded(serveDropped, .{srv});
}

test "cli: memory failing at the cancel's own allocation ends serve with OutOfMemory after the ping's reply, and the call is never queued" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    const srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    // the session up to the cancel makes the same allocations as the whole one up to there (the lines after it are not read yet), and
    // its last is made by the cancel itself, for the key its id is matched by (calls.zig `cancel`)
    const before_call = try allocationsOf(srv, ping_line ++ cancel_line);
    const got = try serveFailingAt(srv, before_call - 1);
    defer t.allocator.free(got.out);
    try t.expectError(error.OutOfMemory, got.result);
    try t.expectEqualStrings(ping_reply, got.out);
    // the loop ended at the cancel: the call's line was never read
    try t.expectEqual(call_line.len, got.unread);
}

test "cli: memory failing at the last allocation of the call's thread ends serve with OutOfMemory once stdin is read to its end, with no reply for the call" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var fake: K.Fake = .{};
    const srv = try K.serverOf(arena.allocator(), K.hostkeeper, false, &fake);
    // the loop allocates nothing once the call is queued, and the call's thread allocates at least once (the arena it parses the call
    // in), so the last allocation of the session is the call's thread's and every allocation of the loop comes before it
    const all = try allocationsOf(srv, ping_cancel_call);
    const got = try serveFailingAt(srv, all - 1);
    defer t.allocator.free(got.out);
    try t.expectError(error.OutOfMemory, got.result);
    try t.expectEqualStrings(ping_reply, got.out);
    // the loop read stdin to its end: the error is the one the call's thread kept, which finish returned
    try t.expectEqual(@as(usize, 0), got.unread);
}

test "cli: a reply or a log line that cannot be written or flushed ends run with WriteFailed, at each line run writes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "hk.json", .data = K.hostkeeper });
    try tmp.dir.writeFile(.{ .sub_path = "other.json", .data = "{\"schema\": 2}" });
    try makeHk(tmp.dir);
    const ping = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n";
    const pong_len = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}".len;
    const serve_hk = [_][]const u8{ "protomcp", "serve", "--catalog", "hk.json", "--call", "hk" };
    // stderr: each line run writes (the usage, a catalog not read, a catalog refused, a --call that is no program, the start line),
    // failing as it is written (no buffer) and as it is flushed (a buffer it fits in)
    const outcomes = [_][]const []const u8{
        &.{"protomcp"},
        &.{ "protomcp", "serve", "--catalog", "missing.json", "--call", "hk" },
        &.{ "protomcp", "serve", "--catalog", "other.json", "--call", "hk" },
        &.{ "protomcp", "serve", "--catalog", "hk.json", "--call", "absent" },
        &serve_hk,
    };
    // the refusal of a missing path of the executable is one more line of the same kind
    for ([_]usize{ 0, 4096 }) |size| {
        const buf = try a.alloc(u8, size);
        var log = failingWriter(buf);
        var sink = std.Io.Writer.Allocating.init(a);
        var in = std.Io.Reader.fixed("");
        try t.expectError(error.WriteFailed, cli.run(a, tmp.dir, &.{ "protomcp", "serve", "--call", "hk" }, .{ .path = "." }, "0.0-dev", &in, &sink.writer, &log));
    }
    for (outcomes) |argv| {
        for ([_]usize{ 0, 4096 }) |size| {
            const buf = try a.alloc(u8, size);
            var log = failingWriter(buf);
            var sink = std.Io.Writer.Allocating.init(a);
            var in = std.Io.Reader.fixed("");
            try t.expectError(error.WriteFailed, cli.run(a, tmp.dir, argv, env, "0.0-dev", &in, &sink.writer, &log));
        }
    }
    // stderr in the loop: the log line of a line passed over, failing as it is flushed
    {
        var buf: [4096]u8 = undefined;
        var log = failingWriter(&buf);
        var sink = std.Io.Writer.Allocating.init(a);
        var in = std.Io.Reader.fixed("\n");
        var fake: K.Fake = .{};
        var srv = try K.serverOf(a, K.hostkeeper, false, &fake);
        try t.expectError(error.WriteFailed, cli.serve(a, &srv, &in, &sink.writer, &log, 1));
    }
    // stdout: the reply failing as it is written, as its newline is written (a buffer the reply alone fills), and as it is flushed
    for ([_]usize{ 0, pong_len, 4096 }) |size| {
        const buf = try a.alloc(u8, size);
        var out = failingWriter(buf);
        var log = std.Io.Writer.Allocating.init(a);
        var in = std.Io.Reader.fixed(ping);
        try t.expectError(error.WriteFailed, cli.run(a, tmp.dir, &serve_hk, env, "0.0-dev", &in, &out, &log.writer));
    }
}
