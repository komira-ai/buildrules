//! The programs of the harness's sandboxes (`entry`): the few commands the actions of Buck2's test data run that the harness can stand
//! in for, run over a file system the caller gives (`Fs`). Buck2 runs an action's command on the host, which has every program of the
//! machine; the engine's sandbox has only the action's declared inputs and no program at all. The harness gives both its sandboxes this
//! one program: the fake sandbox (sandboxes.zig) runs `entry` in-process over its files in memory, and the Linux sandbox
//! (tools/buck2_cases) runs it as a static executable, `/toolbox`, over the sandbox's real files.
//!
//! A run is `toolbox [--input PATH]... [--link PATH TEXT]... [--dir PATH]... -- PROGRAM ARGS...`, in the action's working directory,
//! the project's root:
//!
//! 1. Each `--input PATH` is made a symbolic link at PATH to `/i/PATH`, where the sandbox put the declared input; each `--link PATH TEXT`
//!    a symbolic link at PATH with the text TEXT (an input that is itself a link); each `--dir PATH` a directory, with every directory
//!    leading to it (the directory of each declared output, which Buck2 makes before it runs a command). The directories leading to a
//!    link are made too. Nothing else of the machine is laid out: a file no flag names is not there.
//! 2. PROGRAM runs with ARGS:
//!    - `true` exits 0, `false` 1;
//!    - `cp SRC DST` copies the file SRC (following links) to the file DST, with SRC's permission bits, and exits 0; a SRC that is not
//!      there is `cp: cannot stat 'SRC': No such file or directory` and exit 1, as GNU cp says it; an option or another number of
//!      operands is refused (exit 1), naming what `cp` here takes;
//!    - any other program is `PROGRAM: not a program of the sandbox (it has cp, false and true)` and exit 127, the status of a shell
//!      that cannot find a command.
//! 3. The links of step 1 are removed, so that no declared input is read back as an output. The directories of step 1 stay: a directory
//!    output at or above one of them is there whether or not the program made it.
//!
//! The command line of the launcher is refused (exit 125, the reason on stderr) when it has no `--`, no PROGRAM, a flag it does not
//! know or a flag without its value. A file system error is the error's name on stderr and exit 126.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The directory where the sandbox puts the declared inputs, each at its path below it.
pub const inputs_dir = "/i";

/// A program's status when the launcher refused its command line.
pub const exit_usage: u8 = 125;
/// A program's status when the file system failed it.
pub const exit_fs: u8 = 126;
/// A program's status when the sandbox has no such program.
pub const exit_unknown: u8 = 127;

/// A file read: its bytes and permission bits.
pub const File = struct { bytes: []const u8, mode: u12 };

/// The file system a run sees, its paths relative to the working directory or absolute. Every error but `error.OutOfMemory` and
/// `error.NotFound` (from `read`: no such file) is the file system's, written by its name.
pub const Fs = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// The file at `path`, links followed; `error.NotFound` when there is none.
        read: *const fn (ctx: *anyopaque, a: Allocator, path: []const u8) anyerror!File,
        /// Writes the file `path` (its directory there already), replacing one.
        write: *const fn (ctx: *anyopaque, path: []const u8, f: File) anyerror!void,
        /// Makes the directory `path` and every directory leading to it; one that is there is kept.
        makePath: *const fn (ctx: *anyopaque, path: []const u8) anyerror!void,
        /// Makes a symbolic link at `path` (its directory there already) with the text `text`.
        symlink: *const fn (ctx: *anyopaque, path: []const u8, text: []const u8) anyerror!void,
        /// Removes the link `path` (never what it leads to).
        unlink: *const fn (ctx: *anyopaque, path: []const u8) anyerror!void,
    };
};

/// What a run gave.
pub const Ran = struct { code: u8, stdout: []const u8 = "", stderr: []const u8 = "" };

/// The links step 1 of the file comment makes: each path and its text.
const Link = struct { path: []const u8, text: []const u8 };

/// Runs the launcher's command line `argv` (without the program's own name) over `fs` (the file comment). Made in `a`.
pub fn entry(a: Allocator, fs: Fs, argv: []const []const u8) Allocator.Error!Ran {
    var links: std.ArrayList(Link) = .empty;
    var dirs: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    const program = while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--")) break argv[i + 1 ..];
        const values: usize = if (std.mem.eql(u8, arg, "--link")) 2 else if (std.mem.eql(u8, arg, "--input") or std.mem.eql(u8, arg, "--dir")) 1 else {
            return usage(a, "unknown flag `{s}`", .{arg});
        };
        if (i + values >= argv.len) return usage(a, "no value for `{s}`", .{arg});
        const path = argv[i + 1];
        if (values == 2) {
            try links.append(a, .{ .path = path, .text = argv[i + 2] });
        } else if (std.mem.eql(u8, arg, "--dir")) {
            try dirs.append(a, path);
        } else {
            try links.append(a, .{ .path = path, .text = try std.mem.concat(a, u8, &.{ inputs_dir, "/", path }) });
        }
        i += values;
    } else return usage(a, "no `--` before the program", .{});
    if (program.len == 0) return usage(a, "no program after `--`", .{});

    for (dirs.items) |d| fs.vtable.makePath(fs.ctx, d) catch |e| return failed(a, e);
    for (links.items, 0..) |l, k| {
        if (dirOf(l.path)) |d| fs.vtable.makePath(fs.ctx, d) catch |e| return undo(a, fs, links.items[0..k], try failed(a, e));
        fs.vtable.symlink(fs.ctx, l.path, l.text) catch |e| return undo(a, fs, links.items[0..k], try failed(a, e));
    }
    return undo(a, fs, links.items, try runProgram(a, fs, program));
}

/// Removes the links `made`, and answers `ran` (or the first failure of a removal).
/// The directory of the relative path `p`, the part before its last `/`; null for a path with no `/`. The paths of the launcher's
/// arguments and of an action's outputs are relative, so this is all their parent needs.
pub fn dirOf(p: []const u8) ?[]const u8 {
    return p[0 .. std.mem.lastIndexOfScalar(u8, p, '/') orelse return null];
}

fn undo(a: Allocator, fs: Fs, made: []const Link, ran: Ran) Allocator.Error!Ran {
    var out = ran;
    for (made) |l| fs.vtable.unlink(fs.ctx, l.path) catch |e| {
        if (out.code != exit_fs) out = try failed(a, e);
    };
    return out;
}

fn usage(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Ran {
    return .{ .code = exit_usage, .stderr = try std.fmt.allocPrint(a, "toolbox: " ++ fmt ++ "\nusage: toolbox [--input PATH]... [--link PATH TEXT]... [--dir PATH]... -- PROGRAM ARGS...\n", args) };
}

fn failed(a: Allocator, e: anyerror) Allocator.Error!Ran {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return .{ .code = exit_fs, .stderr = try std.fmt.allocPrint(a, "toolbox: {s}\n", .{@errorName(e)}) };
}

/// Runs the program `argv[0]` with its arguments (step 2 of the file comment).
fn runProgram(a: Allocator, fs: Fs, argv: []const []const u8) Allocator.Error!Ran {
    const name = argv[0];
    if (std.mem.eql(u8, name, "true")) return .{ .code = 0 };
    if (std.mem.eql(u8, name, "false")) return .{ .code = 1 };
    if (std.mem.eql(u8, name, "cp")) return cp(a, fs, argv[1..]);
    return .{ .code = exit_unknown, .stderr = try std.fmt.allocPrint(a, "{s}: not a program of the sandbox (it has cp, false and true)\n", .{name}) };
}

fn cp(a: Allocator, fs: Fs, args: []const []const u8) Allocator.Error!Ran {
    for (args) |x| {
        if (std.mem.startsWith(u8, x, "-")) return .{ .code = 1, .stderr = try std.fmt.allocPrint(a, "cp: the option `{s}` is not taken: cp here copies one file, `cp SRC DST`\n", .{x}) };
    }
    if (args.len != 2) return .{ .code = 1, .stderr = try std.fmt.allocPrint(a, "cp: {d} operands, not 2: cp here copies one file, `cp SRC DST`\n", .{args.len}) };
    const f = fs.vtable.read(fs.ctx, a, args[0]) catch |e| {
        if (e == error.NotFound) return .{ .code = 1, .stderr = try std.fmt.allocPrint(a, "cp: cannot stat '{s}': No such file or directory\n", .{args[0]}) };
        return failed(a, e);
    };
    fs.vtable.write(fs.ctx, args[1], f) catch |e| return failed(a, e);
    return .{ .code = 0 };
}
