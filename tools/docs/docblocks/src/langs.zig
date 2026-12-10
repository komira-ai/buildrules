// SPDX-License-Identifier: Apache-2.0
//! The language runners of `docblocks run` (run.zig's runner table): sh and python. Each is an interpreter the caller binds with a flag
//! of its own (`--sh PROGRAM`, `--python PROGRAM`); a language whose flag is not given is not in the table, as before.
//!
//! The interpreter is linked as `lang/<link>` in the work directory, outside PATH, and run through that link: a busybox picks its applet
//! by the name it is run as, so `--sh` may be a busybox, and a block cannot call the interpreter by name unless it is also bound as a
//! tool. Each block runs in its directory (run.zig) with the path of its text as the last argument:
//!
//! | language | runs                          | `no_run` (and a `file=` block) is checked by                                    |
//! |----------|-------------------------------|---------------------------------------------------------------------------------|
//! | `sh`     | `sh -eu FILE`                 | `sh -n FILE`: read, not run                                                     |
//! | `python` | `python3 -I FILE`             | `python3 -I -c <compile_only> FILE`: compiled, not run, and no `.pyc` written   |
//!
//! `-I` is Python's isolated mode: no PYTHON* variable is read, the user's site directory (under HOME, the block's directory) is not
//! added, and neither the working directory nor the script's directory (`text/`, outside the block's directory) is on `sys.path`.
//!
//! The tools a page may call are bound by name (`--tool NAME=PROGRAM`, cli.zig): each is linked as `bin/NAME`, and `bin` is the PATH of
//! every run, so a name that is not bound is not found.

const std = @import("std");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;

/// A language runner.
pub const Lang = struct {
    /// The language of its fences.
    name: []const u8,
    /// The flag of `docblocks run` that binds its interpreter.
    flag: []const u8,
    /// The name its interpreter is linked as, in the work directory's `lang/`, and run through.
    link: []const u8,
    /// The arguments before the path of the block's text when the block runs.
    run: []const []const u8,
    /// The same when the block is checked without running.
    check: []const []const u8,
};

/// The program `python3 -I -c` runs to check a block: it compiles the file named by its first argument, and runs and writes nothing.
pub const compile_only = "import sys; compile(open(sys.argv[1], 'rb').read(), sys.argv[1], 'exec')";

/// Every language runner, sorted by name.
pub const table = [_]Lang{
    .{ .name = "python", .flag = "--python", .link = "python3", .run = &.{"-I"}, .check = &.{ "-I", "-c", compile_only } },
    .{ .name = "sh", .flag = "--sh", .link = "sh", .run = &.{"-eu"}, .check = &.{"-n"} },
};

/// The index in `table` of the language `name`, or null.
pub fn byName(name: []const u8) ?usize {
    for (table, 0..) |l, k| {
        if (std.mem.eql(u8, l.name, name)) return k;
    }
    return null;
}

/// The path of `l`'s interpreter link, relative to the work directory: `lang/<link>`.
pub fn linkPath(alloc: Allocator, l: Lang) Allocator.Error![]const u8 {
    return std.fs.path.join(alloc, &.{ "lang", l.link });
}

/// The row of the runner table for `l`, its interpreter linked in the work directory whose absolute path is `work_path`.
pub fn runner(alloc: Allocator, l: Lang, work_path: []const u8) Allocator.Error!run.Runner {
    const exe: []const []const u8 = &.{try std.fs.path.join(alloc, &.{ work_path, try linkPath(alloc, l) })};
    return .{
        .lang = l.name,
        .run = try std.mem.concat(alloc, []const u8, &.{ exe, l.run }),
        .check = try std.mem.concat(alloc, []const u8, &.{ exe, l.check }),
    };
}

/// The longest name a tool may be bound as.
pub const max_tool_name = 64;

/// A name a tool may be bound as (`--tool NAME=PROGRAM`), a file of `bin/`: 1 to 64 letters, digits, `_`, `-`, `.` and `+`, not
/// starting with `.` or `-`.
pub fn toolNameOk(name: []const u8) bool {
    if (name.len == 0 or name.len > max_tool_name or name[0] == '.' or name[0] == '-') return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_-.+", c) == null) return false;
    }
    return true;
}
