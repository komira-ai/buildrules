// SPDX-License-Identifier: Apache-2.0
//! The command line of protomcp (main.zig) and its stdio loop.
//!
//!     protomcp serve [--catalog FILE] --call EXE [--call-arg ARG]... [--allow-writes] [--timeout-secs N] [--max-output-bytes N]
//!                    [--max-concurrent N]
//!
//! `serve` reads the catalog FILE (catalog.zig) and checks it whole, then answers MCP on stdin and stdout (server.zig) until stdin
//! ends: each line read is a message, each reply one line on stdout, and nothing else is ever written there. What it logs goes to stderr:
//! one line at the start (the server, how many tools it lists, whether write tools are served) and one for each line it passes over.
//! `--allow-writes` lists and calls the catalog's write tools; without it they are neither listed nor called.
//!
//! Without `--catalog`, the catalog is the file beside this executable named for it: the path of the executable (`Env.exe_path`, which
//! main.zig takes from the system, not from the environment) with `.catalog.json` appended, so `site-mcp` reads `site-mcp.catalog.json`
//! in its own directory. The system gives the path with symbolic links resolved, so a link to the executable finds the catalog beside
//! the file it points to, not beside the link. When the path of the executable is not known either, `--catalog` is required (bad usage, exit 2).
//!
//! `--call` is the program a call runs (exec.zig: looked up in PATH when it holds no `/`), `--call-arg` a word put before the tool's own
//! words (repeatable, in order), `--timeout-secs` how long a call may take (1 to 3600, default 30), `--max-output-bytes` the most a
//! call may print on stdout (1 to 49152, default 49152, under the 50,000 characters past which Claude Code saves a tool's output to a
//! file), and `--max-concurrent` how many calls may run at once (1 to 64, default 8; more wait their turn, calls.zig).
//!
//! A flag is `--name value` or `--name=value`; `--allow-writes` takes no value. Every flag but `--call-arg` is given at most once, and
//! no value is empty. No setting is read from the environment: every setting is a flag. The environment gives two things that are not
//! settings (`Env`, read by main.zig): the HOME a call's command gets, and the PATH a `--call` without a `/` is looked up in (none: no
//! directory). The path of the executable (`Env.exe_path`) is not a setting either: it is where the default catalog is.
//!
//! When stdin ends, the calls already read are answered (or end at their time limit) before `serve` returns; when it fails, they are
//! stopped and not answered.
//!
//! Exit status: 0 when stdin ends; 1 when the catalog is refused; 2 on bad usage, a catalog that cannot be read, a `--call` that is no
//! program, or stdin or stdout failing. Every refusal is one line on stderr, `protomcp: ...`.

const std = @import("std");
const catalog = @import("catalog.zig");
const server = @import("server.zig");
const exec = @import("exec.zig");
const calls = @import("calls.zig");
const Allocator = std.mem.Allocator;

/// The largest catalog read.
pub const max_catalog_bytes: usize = 64 << 20;

/// The longest line read; a longer one is answered with -32600 and passed over to its end.
pub const max_line_bytes: usize = 4 << 20;

pub const default_timeout_secs: u32 = 30;
pub const max_timeout_secs: u32 = 3600;
pub const default_max_output_bytes: u32 = 49152;
pub const default_max_concurrent: u32 = 8;
pub const max_concurrent_cap: u32 = 64;

const USAGE = "usage: protomcp serve [--catalog FILE] --call EXE [--call-arg ARG]... [--allow-writes] [--timeout-secs N]\n" ++
    "                      [--max-output-bytes N] [--max-concurrent N]";

/// The settings of `serve`.
pub const Args = struct {
    /// `--catalog`; empty when it was not given (`run` then reads the catalog beside the executable).
    catalog: []const u8 = "",
    call: []const u8 = "",
    call_args: []const []const u8 = &.{},
    allow_writes: bool = false,
    timeout_secs: u32 = default_timeout_secs,
    max_output_bytes: u32 = default_max_output_bytes,
    max_concurrent: u32 = default_max_concurrent,
};

/// The settings, or why the command line is refused (the line without `protomcp: `).
pub const Parsed = union(enum) { args: Args, refused: []const u8 };

/// The flags that take a value; `--allow-writes` takes none.
const Name = enum { catalog, call, @"call-arg", @"timeout-secs", @"max-output-bytes", @"max-concurrent" };

fn refused(a: Allocator, comptime fmt: []const u8, fmt_args: anytype) Allocator.Error!Parsed {
    return .{ .refused = try std.fmt.allocPrint(a, fmt, fmt_args) };
}

/// A whole number from 1 to `max`, or null.
fn bounded(text: []const u8, max: u32) ?u32 {
    if (std.mem.startsWith(u8, text, "+")) return null;
    const n = std.fmt.parseInt(u32, text, 10) catch return null;
    return if (n >= 1 and n <= max) n else null;
}

/// The settings of `argv` (argv[0] the program, argv[1] the verb), or why they are refused.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    if (argv.len < 2) return refused(a, "no verb", .{});
    if (!std.mem.eql(u8, argv[1], "serve")) return refused(a, "unknown verb {s}", .{argv[1]});
    var out: Args = .{};
    var call_args: std.ArrayList([]const u8) = .empty;
    var seen = std.EnumSet(Name).initEmpty();
    var allow_writes_seen = false;
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        var flag = arg;
        var inline_value: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, arg, '=')) |eq| {
            flag = arg[0..eq];
            inline_value = arg[eq + 1 ..];
        }
        if (std.mem.eql(u8, flag, "--allow-writes")) {
            if (allow_writes_seen) return refused(a, "--allow-writes given twice", .{});
            if (inline_value != null) return refused(a, "--allow-writes takes no value", .{});
            allow_writes_seen = true;
            out.allow_writes = true;
            continue;
        }
        const name = (if (std.mem.startsWith(u8, flag, "--")) std.meta.stringToEnum(Name, flag[2..]) else null) orelse
            return refused(a, "unknown flag {s}", .{flag});
        if (seen.contains(name) and name != .@"call-arg") return refused(a, "{s} given twice", .{flag});
        seen.insert(name);
        const value = inline_value orelse next: {
            if (i + 1 == argv.len) return refused(a, "{s} needs a value", .{flag});
            i += 1;
            break :next argv[i];
        };
        if (value.len == 0) return refused(a, "{s} needs a value", .{flag});
        switch (name) {
            .catalog => out.catalog = value,
            .call => out.call = value,
            .@"call-arg" => try call_args.append(a, value),
            .@"timeout-secs" => out.timeout_secs = bounded(value, max_timeout_secs) orelse
                return refused(a, "--timeout-secs takes a whole number from 1 to {d}", .{max_timeout_secs}),
            .@"max-output-bytes" => out.max_output_bytes = bounded(value, default_max_output_bytes) orelse
                return refused(a, "--max-output-bytes takes a whole number from 1 to {d}", .{default_max_output_bytes}),
            .@"max-concurrent" => out.max_concurrent = bounded(value, max_concurrent_cap) orelse
                return refused(a, "--max-concurrent takes a whole number from 1 to {d}", .{max_concurrent_cap}),
        }
    }
    if (out.call.len == 0) return refused(a, "--call is required", .{});
    out.call_args = call_args.items;
    return .{ .args = out };
}

/// What `serve` and `run` end with when they cannot go on: memory, stdin, stdout or stderr failing, or a thread not starting.
pub const Error = calls.Error || error{ReadFailed};

/// What protomcp takes from its surroundings that is not a setting: the HOME a call's command gets (none when null), the PATH a
/// `--call` without a `/` is looked up in, and the path of the running executable (null when it is not known), beside which the
/// default catalog is. Only the first two are variables of the environment.
pub const Env = struct { home: ?[]const u8 = null, path: ?[]const u8 = null, exe_path: ?[]const u8 = null };

/// What follows the path of the executable to make the path of the catalog read when `--catalog` is not given.
pub const catalog_suffix = ".catalog.json";

/// Answers each line of `in` until it ends: replies to `out`, logs to `log`, each line written and flushed as it is answered; calls go
/// to `srv`'s runner, at most `max_concurrent` at once (calls.zig), and are answered before it returns. `gpa` need not be safe to share
/// between threads: the loop and the calls' threads reach it through one lock.
pub fn serve(gpa: Allocator, srv: *server.Server, in: *std.Io.Reader, out: *std.Io.Writer, log: *std.Io.Writer, max_concurrent: u32) Error!void {
    var safe: std.heap.ThreadSafeAllocator = .{ .child_allocator = gpa };
    const shared = safe.allocator();
    var pool: calls.Pool = undefined;
    try pool.start(shared, srv.runner, out, max_concurrent);
    const looped = loop(shared, srv, &pool, in, log);
    // a loop that failed leaves its calls unanswered: they are stopped, and its error is the one returned
    if (looped) |_| {} else |_| pool.stopAll();
    const finished = pool.finish();
    try looped;
    return finished;
}

fn loop(gpa: Allocator, srv: *server.Server, pool: *calls.Pool, in: *std.Io.Reader, log: *std.Io.Writer) Error!void {
    while (true) {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const answer: server.Answer = if (in.takeDelimiter('\n')) |line| blk: {
            break :blk try srv.handle(a, line orelse return);
        } else |e| switch (e) {
            error.ReadFailed => return error.ReadFailed,
            error.StreamTooLong => blk: {
                _ = in.discardDelimiterInclusive('\n') catch |d| switch (d) {
                    error.ReadFailed => return error.ReadFailed,
                    error.EndOfStream => {},
                };
                break :blk try server.tooLong(a, in.buffer.len);
            },
        };
        if (answer.reply) |r| try pool.write(r);
        if (answer.call) |c| try pool.submit(c);
        if (answer.cancel) |id| try pool.cancel(id);
        if (answer.log) |l| try say(log, "{s}", .{l});
    }
}

fn say(log: *std.Io.Writer, comptime fmt: []const u8, fmt_args: anytype) error{WriteFailed}!void {
    try log.print(fmt ++ "\n", fmt_args);
    try log.flush();
}

/// Runs `argv` with the catalog path (`--catalog`, else `env.exe_path` and `catalog_suffix`) and `--call` read relative to `cwd` (the working directory: a call's command runs in it), `env`
/// from the environment, MCP on `in` and `out`, and logs and refusals on `log`; the exit status.
pub fn run(gpa: Allocator, cwd: std.fs.Dir, argv: []const []const u8, env: Env, version: []const u8, in: *std.Io.Reader, out: *std.Io.Writer, log: *std.Io.Writer) Error!u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const args = switch (try parse(a, argv)) {
        .args => |got| got,
        .refused => |why| {
            try say(log, "protomcp: {s}\n" ++ USAGE, .{why});
            return 2;
        },
    };
    const catalog_path = if (args.catalog.len > 0) args.catalog else if (env.exe_path) |exe_path|
        try std.mem.concat(a, u8, &.{ exe_path, catalog_suffix })
    else {
        try say(log, "protomcp: --catalog is required: the path of this executable is not known\n" ++ USAGE, .{});
        return 2;
    };
    const bytes = cwd.readFileAlloc(a, catalog_path, max_catalog_bytes) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try say(log, "protomcp: cannot read the catalog {s} ({s})", .{ catalog_path, @errorName(e) });
            return 2;
        },
    };
    const cat = switch (try catalog.load(a, bytes)) {
        .catalog => |c| c,
        .refused => |why| {
            try say(log, "protomcp: {s}: {s}", .{ catalog_path, why });
            return 1;
        },
    };
    const exe = try exec.find(a, cwd, args.call, env.path) orelse {
        const where = if (std.mem.indexOfScalar(u8, args.call, '/') == null) " in PATH" else "";
        try say(log, "protomcp: --call {s}: no executable file of that name{s}", .{ args.call, where });
        return 2;
    };
    var runner: exec.Exec = .{ .settings = .{
        .exe = exe,
        .exe_args = args.call_args,
        .home = env.home,
        .timeout_ms = @as(u64, args.timeout_secs) *| std.time.ms_per_s,
        .max_output_bytes = args.max_output_bytes,
    } };
    var srv: server.Server = .{ .cat = cat, .config = .{ .allow_writes = args.allow_writes, .version = version }, .runner = runner.runner() };
    var listed: usize = 0;
    for (cat.tools) |*tool| {
        if (srv.serves(tool)) listed += 1;
    }
    try say(log, "protomcp: serving {s}: {d} of {d} tools listed, write tools {s}", .{
        cat.server, listed, cat.tools.len, if (args.allow_writes) "served (--allow-writes)" else "left out (no --allow-writes)",
    });
    try serve(gpa, &srv, in, out, log, args.max_concurrent);
    return 0;
}
