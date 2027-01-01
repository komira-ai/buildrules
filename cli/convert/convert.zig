//! `buildrules convert [--check] [DIR...]`: the RULES tree of a BUCK tree, for running Buck2 and the build engine side by side.
//!
//! The dialect of a RULES file is Buck2's, so the conversion is a copy: beside each BUCK file below each DIR (the working directory when
//! none is given) it writes RULES, and beside each PACKAGE file RULES.defaults, with the same bytes. A file that uses a construct the engine
//! does not read as Buck2 does (refused.zig) is refused, with the line of each use; so is a BUCK or PACKAGE file that is not a regular file
//! (a symbolic link: the copy would be of a file outside the pair), and a RULES or RULES.defaults that is already there with other bytes
//! (convert does not overwrite a file someone may have edited) or is not a regular file. One refusal and nothing is written: every
//! refusal is printed, then `nothing written`, exit 1. A copy already there with the same bytes is left as it is (`same`).
//!
//! The copies are written after every file has been read and checked, in the order of their paths, each created new (never over a file
//! that appeared since it was checked). When one cannot be written, those written before it in the run are removed again: a run writes
//! every copy or none.
//!
//! `--check` writes nothing. It holds each RULES and RULES.defaults to the file it is the copy of, byte for byte, so that while both
//! systems run the two trees cannot drift apart: a copy that is missing, differs (with the line of the first difference), is not a regular
//! file, or has no BUCK or PACKAGE file beside it is a line each, then `Files: N (same: N, differ: N)`; exit 1 when any differs.

const std = @import("std");
const refused = @import("refused.zig");
const walk = @import("walk.zig");
const Allocator = std.mem.Allocator;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules convert [--check] [DIR...]
    \\
    \\Writes beside each BUCK file below each DIR (the working directory when none is given) a RULES file, and beside each PACKAGE file
    \\a RULES.defaults file, with the same bytes. A file that uses a construct the build engine does not read as Buck2 does is refused
    \\with the line of each use; so is a BUCK or PACKAGE file that is a symbolic link, and a copy already there with other bytes. One
    \\refusal and nothing is written. Prints `wrote PATH` for each copy written, then `Files: N (written: N, same: N)`.
    \\
    \\  --check  write nothing: each RULES and RULES.defaults must equal its BUCK or PACKAGE file byte for byte; prints each copy that is
    \\           missing, differs or has no BUCK or PACKAGE file beside it, then `Files: N (same: N, differ: N)`
    \\
    \\A DIR is a path below the working directory, not a symbolic link. .git, .hg, .jj and buck-out are not entered, nor a symbolic
    \\link to a directory.
    \\Exit codes: 0 ok, 1 refused or differs, 2 usage.
    \\
;

/// How the command lists a directory and reads, writes and removes a file (fs.zig).
pub const Fs = @import("fs.zig").Fs;

pub const Io = struct {
    /// Everything the command allocates; an arena suits it (nothing is freed before the command ends).
    arena: Allocator,
    /// The working directory: the DIRs are below it, and the paths printed are from it.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    fs: Fs = .real,
};

/// The command line read: `--check`, and the DIRs, each as a path from the working directory (`.` for the directory itself).
pub const Args = struct { check: bool, dirs: []const []const u8 };

/// Reads `argv`; a usage error is null with the reason in `why`.
pub fn parseArgs(a: Allocator, argv: []const []const u8, why: *[]const u8) Allocator.Error!?Args {
    var check_only = false;
    var dirs: std.ArrayList([]const u8) = .empty;
    for (argv) |arg| {
        if (std.mem.eql(u8, arg, "--check")) {
            if (check_only) return usage(Args, a, why, "--check given twice", .{});
            check_only = true;
            continue;
        }
        if (std.mem.startsWith(u8, arg, "-")) return usage(Args, a, why, "unknown flag {s}", .{arg});
        try dirs.append(a, try dirPath(a, arg, why) orelse return null);
    }
    if (dirs.items.len == 0) try dirs.append(a, ".");
    return .{ .check = check_only, .dirs = dirs.items };
}

/// `arg` as a path from the working directory with no empty or `.` part (`./a//b/` is `a/b`, `.` and `./` are `.`); an absolute path,
/// an empty one or one with a `..` part, which could leave the working directory, is a usage error.
fn dirPath(a: Allocator, arg: []const u8, why: *[]const u8) Allocator.Error!?[]const u8 {
    if (arg.len == 0) return usage([]const u8, a, why, "a DIR is empty", .{});
    if (arg[0] == '/') return usage([]const u8, a, why, "{s}: a DIR is a path below the working directory, not an absolute path", .{arg});
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, arg, '/');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, "..")) return usage([]const u8, a, why, "{s}: a DIR is a path below the working directory, with no .. part", .{arg});
        if (!std.mem.eql(u8, part, ".")) try parts.append(a, part);
    }
    if (parts.items.len == 0) return ".";
    return try std.mem.join(a, "/", parts.items);
}

/// Null, a usage error, with its reason in `why`.
fn usage(comptime T: type, a: Allocator, why: *[]const u8, comptime fmt: []const u8, values: anytype) Allocator.Error!?T {
    why.* = try std.fmt.allocPrint(a, fmt, values);
    return null;
}

pub fn run(io: Io, argv: []const []const u8) u8 {
    return runOrOom(io, argv) catch {
        io.err.writeAll("buildrules: convert: out of memory\n") catch {};
        return exit_fail;
    };
}

fn runOrOom(io: Io, argv: []const []const u8) Allocator.Error!u8 {
    var why: []const u8 = "";
    const args = try parseArgs(io.arena, argv, &why) orelse {
        try say(io, "{s}", .{why});
        io.err.writeAll(usage_text) catch {};
        return exit_usage;
    };
    const found = try walk.find(io.arena, io.fs, io.dir, args.dirs);
    for (found.failures) |f| try say(io, "{s}: {s}", .{ f.path, f.message });
    if (args.check) return check(io, found);
    return convert(io, found);
}

/// A Buck2 file (BUCK, PACKAGE) and its copy (RULES, RULES.defaults), by their paths, either of them there or not.
const Pair = struct { buck2: []const u8, rules: []const u8 };

/// What a refused file is, as a refusal or a line of `--check` says it, for a kind that is not a regular file.
fn notRegular(kind: std.fs.File.Kind) []const u8 {
    return if (kind == .sym_link) "is a symbolic link, not a regular file" else "is not a regular file";
}

const Refusal = struct { path: []const u8, line: ?usize = null, message: []const u8 };

/// A copy to write; `left` is why it could not be removed again when a later copy could not be written.
const Write = struct { path: []const u8, bytes: []const u8, left: ?anyerror = null };

fn convert(io: Io, found: walk.Walked) Allocator.Error!u8 {
    const a = io.arena;
    var refusals: std.ArrayList(Refusal) = .empty;
    var writes: std.ArrayList(Write) = .empty;
    var same: usize = 0;
    var files: usize = 0;
    for (found.found) |f| {
        if (!f.buck2) continue;
        const pair: Pair = .{ .buck2 = f.path, .rules = f.other };
        files += 1;
        if (f.kind != .file) {
            try refusals.append(a, .{ .path = f.path, .message = notRegular(f.kind) });
            continue;
        }
        const bytes = try readOrRefuse(io, f.path, &refusals) orelse continue;
        switch (try refused.scan(a, bytes)) {
            .not_starlark => |n| try refusals.append(a, .{ .path = f.path, .line = n.line, .message = try std.fmt.allocPrint(a, "is not Starlark: {s}", .{n.message}) }),
            .uses => |uses| for (uses) |u| try refusals.append(a, .{ .path = f.path, .line = u.line, .message = try std.fmt.allocPrint(a, "`{s}`: {s}", .{ u.name, u.why }) }),
        }
        const kind = found.kindOf(pair.rules) orelse {
            try writes.append(a, .{ .path = pair.rules, .bytes = bytes });
            continue;
        };
        if (kind != .file) {
            try refusals.append(a, .{ .path = pair.rules, .message = notRegular(kind) });
            continue;
        }
        const there = try readOrRefuse(io, pair.rules, &refusals) orelse continue;
        if (std.mem.eql(u8, there, bytes)) {
            same += 1;
            continue;
        }
        try refusals.append(a, .{ .path = pair.rules, .message = try std.fmt.allocPrint(a, "is already there and differs from {s} from line {d}: convert does not overwrite it", .{ f.path, firstDifferentLine(there, bytes) }) });
    }
    if (refusals.items.len > 0 or found.failures.len > 0) {
        for (refusals.items) |r| {
            if (r.line) |line| try say(io, "{s}:{d}: {s}", .{ r.path, line, r.message }) else try say(io, "{s}: {s}", .{ r.path, r.message });
        }
        try say(io, "nothing written", .{});
        return exit_fail;
    }
    for (writes.items, 0..) |w, i| {
        io.fs.write(io.fs.ctx, io.dir, w.path, w.bytes) catch |e| {
            // Every copy this run wrote is removed before anything is said, so that a message that cannot be made stops no removal.
            for (writes.items[0..i]) |*done| io.fs.remove(io.fs.ctx, io.dir, done.path) catch |re| {
                done.left = re;
            };
            try say(io, "cannot write {s}: {s}", .{ w.path, @errorName(e) });
            var left: usize = 0;
            for (writes.items[0..i]) |done| if (done.left) |re| {
                try say(io, "cannot remove {s}, written by this run: {s}", .{ done.path, @errorName(re) });
                left += 1;
            };
            if (left == 0) try say(io, "nothing written", .{}) else try say(io, "{d} of the copies written are still there", .{left});
            return exit_fail;
        };
    }
    for (writes.items) |w| io.out.print("wrote {s}\n", .{w.path}) catch {};
    io.out.print("Files: {d} (written: {d}, same: {d})\n", .{ files, writes.items.len, same }) catch {};
    return exit_ok;
}

/// The bytes of `path`, or null with a refusal when they cannot be read.
fn readOrRefuse(io: Io, path: []const u8, refusals: *std.ArrayList(Refusal)) Allocator.Error!?[]const u8 {
    return io.fs.read(io.fs.ctx, io.arena, io.dir, path) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        try refusals.append(io.arena, .{ .path = path, .message = try std.fmt.allocPrint(io.arena, "cannot be read: {s}", .{@errorName(e)}) });
        return null;
    };
}

fn check(io: Io, found: walk.Walked) Allocator.Error!u8 {
    var lines: std.ArrayList(Refusal) = .empty;
    var same: usize = 0;
    var files: usize = 0;
    for (found.found) |f| {
        // Each pair is looked at once, from its copy; a Buck2 file is looked at alone only when it has no copy.
        if (f.buck2 and found.kindOf(f.other) != null) continue;
        const pair: Pair = if (f.buck2) .{ .buck2 = f.path, .rules = f.other } else .{ .buck2 = f.other, .rules = f.path };
        files += 1;
        const before = lines.items.len;
        try checkPair(io, found, pair, &lines);
        if (lines.items.len == before) same += 1;
    }
    for (lines.items) |r| io.out.print("{s}: {s}\n", .{ r.path, r.message }) catch {};
    io.out.print("Files: {d} (same: {d}, differ: {d})\n", .{ files, same, files - same }) catch {};
    return if (same == files and found.failures.len == 0) exit_ok else exit_fail;
}

/// Adds to `lines` what keeps the copy `pair.rules` from being its Buck2 file byte for byte; nothing when it is.
fn checkPair(io: Io, found: walk.Walked, pair: Pair, lines: *std.ArrayList(Refusal)) Allocator.Error!void {
    const a = io.arena;
    const rules_kind = found.kindOf(pair.rules) orelse
        return lines.append(a, .{ .path = pair.rules, .message = try std.fmt.allocPrint(a, "is missing: {s} has no copy", .{pair.buck2}) });
    const buck2_kind = found.kindOf(pair.buck2) orelse
        return lines.append(a, .{ .path = pair.rules, .message = try std.fmt.allocPrint(a, "has no {s} beside it", .{std.fs.path.basename(pair.buck2)}) });
    if (rules_kind != .file) return lines.append(a, .{ .path = pair.rules, .message = notRegular(rules_kind) });
    if (buck2_kind != .file) return lines.append(a, .{ .path = pair.buck2, .message = notRegular(buck2_kind) });
    const rules_bytes = try readOrRefuse(io, pair.rules, lines) orelse return;
    const buck2_bytes = try readOrRefuse(io, pair.buck2, lines) orelse return;
    if (std.mem.eql(u8, rules_bytes, buck2_bytes)) return;
    try lines.append(a, .{ .path = pair.rules, .message = try std.fmt.allocPrint(a, "differs from {s} from line {d}", .{ pair.buck2, firstDifferentLine(rules_bytes, buck2_bytes) }) });
}

/// The line (from 1) of the first byte at which `x` and `y` differ, which they do; when one is the start of the other, the line after
/// the shorter one's end.
pub fn firstDifferentLine(x: []const u8, y: []const u8) usize {
    const n = @min(x.len, y.len);
    return refused.lineAt(x, std.mem.indexOfDiff(u8, x[0..n], y[0..n]) orelse n);
}

/// Writes a line to standard error, made first and written in one piece (a stream that cannot be written is not a failure of the command).
fn say(io: Io, comptime fmt: []const u8, values: anytype) Allocator.Error!void {
    const line = try std.fmt.allocPrint(io.arena, "buildrules: convert: " ++ fmt ++ "\n", values);
    io.err.writeAll(line) catch {};
}
