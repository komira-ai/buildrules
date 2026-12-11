// SPDX-License-Identifier: Apache-2.0
//! exec.zig, with fake_child as the command: the command line, stdin and environment a call's command gets, byte for byte; nothing of
//! protomcp's own environment but HOME reaching it; the output cap (at it and one byte past it); the time limit with SIGTERM and then
//! SIGKILL; a stop flag; a process left behind holding stdout; a command whose stdin pipe is full; the fixed text of every exit status, exit 9 marked unconfirmed; a
//! signal; output that is not one JSON object; a command that cannot be run or does not read its stdin; the PATH lookup of `--call`;
//! and memory failing at each allocation of a run. No test reads a real clock or waits on time: the runs that reach their time limit
//! read a test clock (`testClock`) that a test moves past the deadline only once the command has said it started, and those runs go on a
//! thread of their own (`Background`) that writes `ended` on the marker when the run returns, so a test waiting for a line never waits
//! for ever.

const std = @import("std");
const exec = @import("exec.zig");
const server = @import("server.zig");
const rpc = @import("rpc.zig");
const K = @import("kit_test.zig");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const t = std.testing;

/// The test clock reads 0 until a test asks it to pass the deadline (`pastDeadline`). Then it reads 0 three times more and the largest
/// value after: one of those reads may be the run's read of its deadline, and the run still goes round its loop at least twice after
/// the command said it started, so what the command did before that (such as closing its stdout) has been seen, and once more with it
/// seen. One run reads it at a time.
var test_reads: std.atomic.Value(u32) = .init(not_asked);
const not_asked = std.math.maxInt(u32);

fn testClock() u64 {
    const left = test_reads.load(.acquire);
    if (left == not_asked) return 0;
    if (left == 0) return std.math.maxInt(u64);
    test_reads.store(left - 1, .release);
    return 0;
}

/// A run of `cmd` on a thread of its own, with an allocator of its own, under the test clock (set back to 0 by `start`); it writes
/// `ended` on the marker's write end once the run returns.
const Background = struct {
    arena: std.heap.ArenaAllocator,
    settings: exec.Settings,
    cmd: []const []const u8,
    marker: posix.fd_t,
    input: []const u8 = "{}\n",
    result: Allocator.Error!exec.Outcome = error.OutOfMemory,
    thread: std.Thread = undefined,

    fn start(self: *Background) !void {
        test_reads.store(not_asked, .release);
        self.settings.clock = testClock;
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn run(self: *Background) void {
        self.result = exec.run(self.arena.allocator(), &self.settings, self.cmd, self.input, &K.never);
        _ = posix.write(self.marker, "ended\n") catch {};
    }

    /// Asks the test clock to pass every deadline and waits for the run: its outcome.
    fn pastDeadline(self: *Background) Allocator.Error!exec.Outcome {
        test_reads.store(3, .release);
        self.thread.join();
        defer self.arena.deinit();
        return self.result;
    }
};

/// The outcome of fake_child's `words` and the marker's fd word, run in the background: the test clock passes the deadline once the
/// command says `started` on the marker; then what is left on the marker after `ended`.
fn atDeadline(a: Allocator, s: exec.Settings, mode: []const u8) !struct { exec.Outcome, []const u8 } {
    return atDeadlineWith(a, s, mode, "{}\n");
}

/// As `atDeadline`, with `input` on the command's stdin.
fn atDeadlineWith(a: Allocator, s: exec.Settings, mode: []const u8, input: []const u8) !struct { exec.Outcome, []const u8 } {
    var m = try K.Marker.open();
    defer m.close();
    var bg: Background = .{ .arena = .init(t.allocator), .settings = s, .cmd = undefined, .marker = m.write_end.?, .input = input };
    bg.cmd = try bg.arena.allocator().dupe([]const u8, &.{ s.exe, mode, try m.word(a) });
    try bg.start();
    const first = m.line(a) catch "";
    const got = try bg.pastDeadline();
    try t.expectEqualStrings("started", first);
    return .{ got, try m.rest(a) };
}

/// Settings with fake_child as the program, `words` before the tool's argv, and limits the tests below change.
fn settings(a: Allocator, words: []const []const u8) !exec.Settings {
    return .{ .exe = try K.fakeChild(a), .exe_args = words, .home = "the-home", .timeout_ms = 30_000, .grace_ms = 100, .max_output_bytes = 1000 };
}

/// The reply of a call of `tool` with `arguments` (JSON text) under `s`.
fn callOf(a: Allocator, s: *const exec.Settings, catalog_bytes: []const u8, tool: []const u8, arguments: []const u8) !server.Reply {
    const cat = try K.load(a, catalog_bytes);
    var e: exec.Exec = .{ .settings = s.* };
    return e.runner().call(a, cat.find(tool).?, try rpc.parseValue(a, arguments), &K.never);
}

/// The outcome of `words` (fake_child's own) with `input` on its stdin.
fn outcome(a: Allocator, s: *const exec.Settings, words: []const []const u8, input: []const u8) !exec.Outcome {
    const cmd = try std.mem.concat(a, []const u8, &.{ &.{s.exe}, words });
    return exec.run(a, s, cmd, input, &K.never);
}

test "child_argv_stdin_environment_equal_expected_bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{ "echo", "--profile=ops" });
    // the command-line form (hostkeeper's hkctl): <words> <service> <method> --request -
    const hk = try callOf(a, &s, K.hostkeeper, "releases_converge", "{\"service\":\"web\",\"hostGroup\":\"a b\"}");
    try t.expectEqualStrings(
        "{\"argv\":[\"--profile=ops\",\"releases\",\"converge\",\"--request\",\"-\"],\"stdin\":\"{\\\"service\\\":\\\"web\\\",\\\"hostGroup\\\":\\\"a b\\\"}\\n\",\"env\":[\"HOME=the-home\"]}",
        hk.text,
    );
    try t.expect(!hk.is_error and !hk.unconfirmed);
    try t.expectEqualStrings("HOME=the-home", hk.structured.?.object.get("env").?.array.items[0].string);
    // the call form (the job scheduler's js): <words> call <package>.<Service>/<Method> --request - --json
    const js = try callOf(a, &s, K.jobs, "jobs_get", "{\"id\":\"j1\"}");
    try t.expectEqualStrings(
        "{\"argv\":[\"--profile=ops\",\"call\",\"example.jobs.v1.Jobs/Get\",\"--request\",\"-\",\"--json\"],\"stdin\":\"{\\\"id\\\":\\\"j1\\\"}\\n\",\"env\":[\"HOME=the-home\"]}",
        js.text,
    );
}

test "the command line: --call, the --call-arg words, the tool's argv, then --request -, and --json for the call form only" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s: exec.Settings = .{ .exe = "/bin/hk", .exe_args = &.{"--x"}, .home = null, .timeout_ms = 1, .max_output_bytes = 1 };
    const cases = [_]struct { []const []const u8, []const []const u8 }{
        .{ &.{ "releases", "converge" }, &.{ "/bin/hk", "--x", "releases", "converge", "--request", "-" } },
        .{ &.{ "call", "p.S/M" }, &.{ "/bin/hk", "--x", "call", "p.S/M", "--request", "-", "--json" } },
        // `call` with other words after it, or as the second word, is not the call form
        .{ &.{ "call", "p.S/M", "x" }, &.{ "/bin/hk", "--x", "call", "p.S/M", "x", "--request", "-" } },
        .{ &.{ "x", "call" }, &.{ "/bin/hk", "--x", "x", "call", "--request", "-" } },
        .{ &.{"call"}, &.{ "/bin/hk", "--x", "call", "--request", "-" } },
    };
    for (cases) |c| {
        var tool = (try K.load(a, K.jobs)).tools[0];
        tool.argv = c[0];
        const got = try exec.argv(a, &s, &tool);
        try t.expectEqual(c[1].len, got.len);
        for (c[1], got) |want, word| try t.expectEqualStrings(want, word);
    }
}

test "no_credential_in_environment" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // this test's own environment holds more than HOME (FAKE_CHILD at least, and the runner's own); none of it reaches the command
    const own = try std.process.getEnvMap(a);
    try t.expect(own.get("FAKE_CHILD") != null);
    var s = try settings(a, &.{"echo"});
    const with_home = try callOf(a, &s, K.hostkeeper, "releases_converge", "{}");
    try t.expectEqualStrings("[\"HOME=the-home\"]", try std.json.Stringify.valueAlloc(a, with_home.structured.?.object.get("env").?, .{}));
    // with no HOME of its own, protomcp gives the command an empty environment
    s.home = null;
    const without = try callOf(a, &s, K.hostkeeper, "releases_converge", "{}");
    try t.expectEqualStrings("[]", try std.json.Stringify.valueAlloc(a, without.structured.?.object.get("env").?, .{}));
}

test "output_over_cap_kills_and_errors" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    // a command that prints without end is killed at the cap, and its reply holds none of its output
    const flood = try outcome(a, &s, &.{"flood"}, "{}\n");
    try t.expect((flood) == .over_cap);
    const r = try exec.reply(a, &s, flood);
    try t.expectEqualStrings("protomcp: the call printed more than 1000 bytes (--max-output-bytes) and was stopped; none of its output is returned, and it may have taken effect", r.text);
    try t.expect(r.is_error and r.structured == null);
    // one JSON object of exactly the cap is a success; one byte more is over the cap, even though it is whole and the command exits 0
    const pad = "x" ** (1000 - "{\"k\":\"\"}".len);
    const at_cap = try outcome(a, &s, &.{ "print", "{\"k\":\"" ++ pad ++ "\"}" }, "{}\n");
    try t.expectEqual(@as(usize, 1000), at_cap.exited.stdout.len);
    try t.expect(!(try exec.reply(a, &s, at_cap)).is_error);
    try t.expect((try outcome(a, &s, &.{ "print", "{\"k\":\"" ++ pad ++ "x\"}" }, "{}\n")) == .over_cap);
}

test "child_never_exits_times_out_and_is_killed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    // a command that ignores SIGTERM gets it, then SIGKILL: its marker reads to the end only once it is gone
    const stubborn = try atDeadline(a, s, "stubborn");
    try t.expect(stubborn[0] == .timed_out);
    try t.expectEqualStrings("TERM\nended\n", stubborn[1]);
    const r = try exec.reply(a, &s, stubborn[0]);
    try t.expectEqualStrings(exec.timed_out_text, r.text);
    try t.expect(r.is_error and !r.unconfirmed);
    // one that SIGTERM ends, well within the grace
    var whole_grace = s;
    whole_grace.grace_ms = exec.default_grace_ms;
    const hang = try atDeadline(a, whole_grace, "hang");
    try t.expect(hang[0] == .timed_out);
    try t.expectEqualStrings("ended\n", hang[1]);
    // one that closed its stdout and lives on: the run waits for it to end, to the time limit
    const shut = try atDeadline(a, whole_grace, "shut");
    try t.expect(shut[0] == .timed_out);
    try t.expectEqualStrings("ended\n", shut[1]);
}

test "a command that reads none of a request larger than its pipe holds runs to the time limit, with its stdin full, and is stopped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `fill` says it started only once its stdin pipe is full, so the run polls a full pipe of a live command (not writable) from then
    // until the deadline, whatever the scheduling
    const big = try a.alloc(u8, 4 << 20);
    @memset(big, ' ');
    const fill = try atDeadlineWith(a, try settings(a, &.{}), "fill", big);
    try t.expect(fill[0] == .timed_out);
    try t.expectEqualStrings("ended\n", fill[1]);
}

test "a command that exits and leaves a process holding its stdout runs to the time limit, and that process is stopped with it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const leave = try atDeadline(a, try settings(a, &.{}), "leave");
    try t.expect(leave[0] == .timed_out);
    try t.expectEqualStrings("ended\n", leave[1]);
}

test "a stop flag set ends the command with SIGTERM and gives cancelled" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    var m = try K.Marker.open();
    defer m.close();
    const stop: server.Stop = .init(true);
    const cmd = [_][]const u8{ s.exe, "hang", try m.word(a) };
    try t.expect((try exec.run(a, &s, &cmd, "{}\n", &stop)) == .cancelled);
    _ = try m.rest(a);
    try t.expectEqualStrings(exec.cancelled_text, (try exec.reply(a, &s, .cancelled)).text);
}

test "exit_code_map_table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    const fixed = [_]struct { u8, []const u8 }{
        .{ 1, "protomcp: the call failed (exit status 1): the server could not be reached, failed, or answered with an error the command gives no status of its own" },
        .{ 2, "protomcp: the request was refused (exit status 2): the command or the server found the request wrong; check the arguments against the tool's input schema" },
        .{ 3, "protomcp: the call was refused (exit status 3): the caller may not make it, or the server refused it" },
        .{ 4, "protomcp: the request was refused (exit status 4): the server found the request itself invalid" },
        .{ 9, "protomcp: the call is unconfirmed (exit status 9): the request was sent and no answer was read, so it may have taken effect; read the state before calling again" },
    };
    try t.expectEqual(fixed.len, exec.status_texts.len);
    // every status from 1 to 255: the row of the table, or the text of any other status; always an error, never the command's output
    for (1..256) |n| {
        const code: u8 = @intCast(n);
        const r = try exec.reply(a, &s, .{ .exited = .{ .code = code, .stdout = "{\"secret\":\"x\"}" } });
        try t.expect(r.is_error and r.structured == null);
        var want: []const u8 = try std.fmt.allocPrint(a, "protomcp: the call failed (exit status {d})", .{code});
        for (fixed) |row| if (row[0] == code) {
            want = row[1];
        };
        try t.expectEqualStrings(want, r.text);
    }
    // through a command's own exit, one status of the table and one outside it
    for ([_]u8{ 2, 77 }) |code| {
        const got = try outcome(a, &s, &.{ "exit", try std.fmt.allocPrint(a, "{d}", .{code}) }, "{}\n");
        try t.expectEqual(code, got.exited.code);
        try t.expectEqualStrings(try exec.statusText(a, code), (try exec.reply(a, &s, got)).text);
    }
}

test "exit_9_marks_unconfirmed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{ "exit", "9" });
    const r = try callOf(a, &s, K.jobs, "jobs_get", "{\"id\":\"j1\"}");
    try t.expect(r.is_error and r.unconfirmed);
    try t.expectEqualStrings(exec.status_texts[4][1], r.text);
    try t.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"" ++ exec.status_texts[4][1] ++ "\"}],\"isError\":true,\"unconfirmed\":true}}",
        try server.callResult(a, .{ .integer = 7 }, false, r),
    );
    // no other status, and no other outcome, is unconfirmed
    for (0..256) |n| {
        const other = try exec.reply(a, &s, .{ .exited = .{ .code = @intCast(n), .stdout = "{}" } });
        try t.expectEqual(n == 9, other.unconfirmed);
    }
    for ([_]exec.Outcome{ .timed_out, .over_cap, .cancelled, .{ .signaled = 9 }, .{ .not_started = "FileNotFound" } }) |o| {
        try t.expect(!(try exec.reply(a, &s, o)).unconfirmed);
    }
}

test "a signal that ends the command is an error naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    const got = try outcome(a, &s, &.{"signal"}, "{}\n");
    try t.expectEqual(@as(u32, 9), got.signaled);
    const r = try exec.reply(a, &s, got);
    try t.expectEqualStrings("protomcp: the command was ended by signal 9; the call may have taken effect", r.text);
    try t.expect(r.is_error);
}

test "exit 0 is a success only with one JSON object: its text as printed without the white space around it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settings(a, &.{});
    const ok = try exec.reply(a, &s, try outcome(a, &s, &.{ "print", " \r\n{\"n\": 18446744073709551615, \"s\": \"\\u00e9\"}\n\n" }, "{}\n"));
    try t.expectEqualStrings("{\"n\": 18446744073709551615, \"s\": \"\\u00e9\"}", ok.text);
    try t.expectEqualStrings("18446744073709551615", ok.structured.?.object.get("n").?.number_string);
    try t.expect(!ok.is_error);
    for ([_][]const u8{ "", "not json", "[1]", "\"text\"", "{} {}", "{\"a\":" }) |printed| {
        const r = try exec.reply(a, &s, try outcome(a, &s, &.{ "print", printed }, "{}\n"));
        try t.expectEqualStrings(exec.not_json_text, r.text);
        try t.expect(r.is_error and r.structured == null);
    }
}

test "a command that cannot be run, and one that exits without reading a request larger than a pipe holds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var s = try settings(a, &.{});
    s.exe = try std.fs.path.join(a, &.{ try tmp.dir.realpathAlloc(a, "."), "missing" });
    const missing = try exec.run(a, &s, &.{s.exe}, "{}\n", &K.never);
    try t.expectEqualStrings("FileNotFound", missing.not_started);
    try t.expectEqualStrings("protomcp: the command could not be run (FileNotFound)", (try exec.reply(a, &s, missing)).text);
    // the command ends at once; the rest of the request cannot be written, and the call goes on to its exit
    s = try settings(a, &.{});
    const big = try a.alloc(u8, 1 << 20);
    @memset(big, ' ');
    try t.expectEqual(@as(u8, 4), (try outcome(a, &s, &.{ "exit", "4" }, big)).exited.code);
}

test "--call without a / is looked up in PATH: the first executable file of that name; with a / it is taken as it is, if executable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("one/prog");
    try tmp.dir.makePath("two");
    try tmp.dir.makePath("three");
    try tmp.dir.writeFile(.{ .sub_path = "two/prog", .data = "", .flags = .{ .mode = 0o644 } });
    try tmp.dir.writeFile(.{ .sub_path = "three/prog", .data = "", .flags = .{ .mode = 0o755 } });
    try tmp.dir.writeFile(.{ .sub_path = "prog", .data = "", .flags = .{ .mode = 0o755 } });
    // a directory and a file no one may execute are passed over
    try t.expectEqualStrings("three/prog", (try exec.find(a, tmp.dir, "prog", "missing:one:two:three:")).?);
    // an empty entry is the working directory
    try t.expectEqualStrings("./prog", (try exec.find(a, tmp.dir, "prog", "one::three")).?);
    try t.expect(try exec.find(a, tmp.dir, "prog", "one:two") == null);
    // no PATH at all is no directory, not the working directory
    try t.expect(try exec.find(a, tmp.dir, "prog", null) == null);
    try t.expect(try exec.find(a, tmp.dir, "absent", "three") == null);
    try t.expectEqualStrings("three/prog", (try exec.find(a, tmp.dir, "three/prog", "")).?);
    try t.expect(try exec.find(a, tmp.dir, "two/prog", "three") == null);
    try t.expect(try exec.find(a, tmp.dir, "one/prog", "three") == null);
}

/// One call of `echo` with `a` as its allocator, the reply dropped.
fn echoOnce(a: Allocator, exe: []const u8) !void {
    const s: exec.Settings = .{ .exe = exe, .exe_args = &.{"echo"}, .home = "h", .timeout_ms = 30_000, .max_output_bytes = 1000 };
    _ = try callOf(a, &s, K.hostkeeper, "releases_converge", "{\"service\":\"web\"}");
}

fn findOnly(a: Allocator, dir: std.fs.Dir) !void {
    _ = try exec.find(a, dir, "prog", "a:b:.");
}

fn replyOnly(a: Allocator) !void {
    const s: exec.Settings = .{ .exe = "x", .home = null, .timeout_ms = 1, .max_output_bytes = 1 };
    for ([_]exec.Outcome{ .{ .exited = .{ .code = 0, .stdout = "{\"a\":[1]}" } }, .{ .exited = .{ .code = 70, .stdout = "" } }, .{ .signaled = 1 }, .over_cap, .{ .not_started = "X" } }) |o| {
        _ = try exec.reply(a, &s, o);
    }
}

test "memory failing at any allocation of a call, a lookup or a reply is error.OutOfMemory, and the command is waited for" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try K.everyAllocationFails(echoOnce, .{try K.fakeChild(a)});
    try K.everyAllocationFails(findOnly, .{tmp.dir});
    try K.everyAllocationFails(replyOnly, .{});
}
