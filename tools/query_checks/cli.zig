//! query_checks (README.md): the programs that read a query's output and print what the CI step of the script they replace reads, and the
//! side-by-side check of the two.
//!
//!   query_checks blackbox-candidate --state absent|given QUERY_JSON
//!   query_checks mojo-versions QUERY_JSON
//!   query_checks side-by-side --exclusions FILE NAME OLD NEW [NAME OLD NEW]...
//!
//! A check reads QUERY_JSON, the output of `buildrules uquery ... --json --output-attribute REGEX` (nodes.zig), and prints its line to
//! stdout when all holds (exit 0), or its problems to stderr (exit 1). `side-by-side` compares each named pair of outputs, the script's
//! (OLD) and the program's (NEW), under the exclusions list FILE (side_by_side.zig), and exits 1 on a difference it does not name. A file
//! that cannot be read, or that is not what the command reads, exits 1; a command line that is not one of these exits 2.

const std = @import("std");
const Allocator = std.mem.Allocator;
const nodes = @import("nodes.zig");
const blackbox_candidate = @import("blackbox_candidate.zig");
const mojo_versions = @import("mojo_versions.zig");
const side_by_side = @import("side_by_side.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

/// The most a file read here may hold.
pub const max_file = 1 << 30;

pub const usage_text =
    \\usage: query_checks blackbox-candidate --state absent|given QUERY_JSON
    \\       query_checks mojo-versions QUERY_JSON
    \\       query_checks side-by-side --exclusions FILE NAME OLD NEW [NAME OLD NEW]...
    \\
;

/// What `run` is given: where a relative path is read from (`main` passes the process's working directory, the tests a temporary one), and
/// the two streams.
pub const Io = struct {
    a: Allocator,
    cwd: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
};

const Error = Allocator.Error || std.Io.Writer.Error;

/// The command line after the program's name; the exit status.
pub fn run(io: Io, args: []const []const u8) u8 {
    const status = dispatch(io, args) catch |e| {
        if (e == error.OutOfMemory) io.err.writeAll("query_checks: out of memory\n") catch {};
        return exit_fail;
    };
    io.out.flush() catch return exit_fail;
    io.err.flush() catch return exit_fail;
    return status;
}

fn usage(io: Io, comptime fmt: []const u8, args: anytype) Error!u8 {
    try io.err.print("query_checks: " ++ fmt ++ "\n" ++ usage_text, args);
    return exit_usage;
}

fn dispatch(io: Io, args: []const []const u8) Error!u8 {
    if (args.len == 0) return usage(io, "no command", .{});
    const verb = args[0];
    const rest = args[1..];
    if (std.mem.eql(u8, verb, "blackbox-candidate")) {
        if (rest.len != 3 or !std.mem.eql(u8, rest[0], "--state")) return usage(io, "blackbox-candidate takes --state STATE and one file", .{});
        const state = std.meta.stringToEnum(blackbox_candidate.State, rest[1]) orelse return usage(io, "--state is absent or given, not {s}", .{rest[1]});
        const n = try readNodes(io, rest[2]) orelse return exit_fail;
        const found = try blackbox_candidate.problems(io.a, n, state);
        if (found.len == 0) return ok(io, try blackbox_candidate.okLine(io.a, state));
        return failed(io, try std.fmt.allocPrint(io.a, "blackbox-candidate ({s})", .{@tagName(state)}), found);
    }
    if (std.mem.eql(u8, verb, "mojo-versions")) {
        if (rest.len != 1) return usage(io, "mojo-versions takes one file", .{});
        const n = try readNodes(io, rest[0]) orelse return exit_fail;
        const found = try mojo_versions.problems(io.a, n);
        if (found.len == 0) return ok(io, mojo_versions.ok_line);
        return failed(io, "mojo-versions", found);
    }
    if (std.mem.eql(u8, verb, "side-by-side")) {
        if (rest.len < 5 or !std.mem.eql(u8, rest[0], "--exclusions") or (rest.len - 2) % 3 != 0) return usage(io, "side-by-side takes --exclusions FILE and one or more NAME OLD NEW", .{});
        const text = try readFile(io, rest[1]) orelse return exit_fail;
        const exclusions = switch (try side_by_side.parseExclusions(io.a, text)) {
            .ok => |list| list,
            .bad => |why| {
                try io.err.print("query_checks: {s}: {s}\n", .{ rest[1], why });
                return exit_fail;
            },
        };
        const triples = rest[2..];
        const pairs = try io.a.alloc(side_by_side.Pair, triples.len / 3);
        for (pairs, 0..) |*p, k| {
            const name = triples[3 * k];
            p.* = .{
                .name = name,
                .old = try readFile(io, triples[3 * k + 1]) orelse return exit_fail,
                .new = try readFile(io, triples[3 * k + 2]) orelse return exit_fail,
            };
        }
        return if (try side_by_side.compare(io.a, pairs, exclusions, io.out)) exit_ok else exit_fail;
    }
    return usage(io, "unknown command {s}", .{verb});
}

fn ok(io: Io, line: []const u8) Error!u8 {
    try io.out.writeAll(line);
    return exit_ok;
}

fn failed(io: Io, what: []const u8, found: []const []const u8) Error!u8 {
    try io.err.print("query_checks {s}: {d} problem(s):\n", .{ what, found.len });
    for (found) |p| try io.err.print("  {s}\n", .{p});
    return exit_fail;
}

/// The bytes of the file `path`, or null with the reason said.
fn readFile(io: Io, path: []const u8) Error!?[]const u8 {
    return io.cwd.readFileAlloc(io.a, path, max_file) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try io.err.print("query_checks: cannot read {s}: {s}\n", .{ path, @errorName(e) });
            return null;
        },
    };
}

/// The query output in the file `path`, or null with the reason said.
fn readNodes(io: Io, path: []const u8) Error!?nodes.Nodes {
    const text = try readFile(io, path) orelse return null;
    if (try nodes.Nodes.parse(io.a, text)) |n| return n;
    try io.err.print("query_checks: {s} is not the output of a query with attributes (a JSON object from each label to its attributes)\n", .{path});
    return null;
}
