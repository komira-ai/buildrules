// SPDX-License-Identifier: Apache-2.0
//! launch: the stand-in the tests of the language runners (src/langs_os_test.zig) bind as `--rustc` and `--node`, not code of the
//! package. The pinned rustc links only through its launcher (rules/rust/rustc_launch.zig), which takes the sysroot and the zig before
//! rustc's arguments, and the pinned node loads the C++ runtime of the pinned conda packages through LD_LIBRARY_PATH, which the runner
//! contract does not pass: a flag of `docblocks run` names one program, so a test binds a copy of this one, which adds both.
//!
//! It reads `<its own path>.cfg`, its own path being the file the kernel ran (/proc/self/exe, so a copy of it, not a link to it, has a
//! file of its own), one line each:
//!
//!     arg VALUE           an argument before the arguments it was given, in order; the first is the program run
//!     env NAME=VALUE      a variable added to the environment it was given
//!
//! and runs the program in its place (execve). A file it cannot read, a line of neither form, or no `arg` is `launch: <why>` on stderr
//! and exit 2.

const std = @import("std");

fn fail(why: []const u8) u8 {
    std.fs.File.stderr().writeAll(why) catch {};
    return 2;
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return fail("launch: out of memory\n");
    const self = std.fs.selfExePathAlloc(a) catch return fail("launch: cannot read /proc/self/exe\n");
    const cfg_path = std.fmt.allocPrint(a, "{s}.cfg", .{self}) catch return fail("launch: out of memory\n");
    const cfg = std.fs.cwd().readFileAlloc(a, cfg_path, 1 << 16) catch return fail("launch: cannot read its .cfg\n");
    var argv: std.ArrayList([]const u8) = .empty;
    var env = std.process.getEnvMap(a) catch return fail("launch: out of memory\n");
    var lines = std.mem.splitScalar(u8, cfg, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "arg ")) {
            argv.append(a, line[4..]) catch return fail("launch: out of memory\n");
        } else if (std.mem.startsWith(u8, line, "env ") and std.mem.indexOfScalar(u8, line, '=') != null) {
            const eq = std.mem.indexOfScalar(u8, line, '=').?;
            env.put(line[4..eq], line[eq + 1 ..]) catch return fail("launch: out of memory\n");
        } else return fail("launch: a line of its .cfg is neither `arg VALUE` nor `env NAME=VALUE`\n");
    }
    if (argv.items.len == 0) return fail("launch: its .cfg names no program\n");
    argv.appendSlice(a, args[1..]) catch return fail("launch: out of memory\n");
    const e = std.process.execve(a, argv.items, &env);
    std.fs.File.stderr().writeAll(std.fmt.allocPrint(a, "launch: cannot run {s}: {s}\n", .{ argv.items[0], @errorName(e) }) catch "launch: cannot run\n") catch {};
    return 2;
}
