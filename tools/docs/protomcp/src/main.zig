// SPDX-License-Identifier: Apache-2.0
//! protomcp: the entry point. It hands the arguments, stdin, stdout and stderr to cli.zig and exits with the status that returns;
//! nothing else, so every behaviour is in cli.zig and the files it calls, where the unit tests reach it. main_test.zig runs this
//! program end to end. A failure of its own (memory, or stdin or stdout failing) is exit 2, never 1, which means a refused catalog.
//! The version its `serverInfo` names is buildrules' own (the module `buildrules_version`, cli/version.bzl): protomcp ships with
//! buildrules.
//!
//! It reads two variables of its environment, neither of them a setting: HOME, the one variable a call's command gets, and PATH, where
//! a `--call` without a `/` is looked up (cli.Env). Nothing else of its environment reaches a command. It also asks the system for the
//! path of its own executable (std.fs.selfExePathAlloc, not a variable and not a setting), beside which `serve` reads its catalog,
//! `<that path>.catalog.json`, when it is not given `--catalog` (cli.zig); when the system does not say, the path is not known.

const std = @import("std");
const cli = @import("cli.zig");
const version = @import("buildrules_version");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = std.process.argsAlloc(a) catch return 2;
    const argv = a.alloc([]const u8, raw.len) catch return 2;
    for (raw, argv) |r, *x| x.* = r;
    const in_buf = a.alloc(u8, cli.max_line_bytes) catch return 2;
    var out_buf: [4096]u8 = undefined;
    var log_buf: [4096]u8 = undefined;
    var in = std.fs.File.stdin().reader(in_buf);
    var out = std.fs.File.stdout().writer(&out_buf);
    var log = std.fs.File.stderr().writer(&log_buf);
    const exe_path: ?[]const u8 = std.fs.selfExePathAlloc(a) catch null;
    const env: cli.Env = .{ .home = std.posix.getenv("HOME"), .path = std.posix.getenv("PATH"), .exe_path = exe_path };
    return cli.run(std.heap.page_allocator, std.fs.cwd(), argv, env, version.release, &in.interface, &out.interface, &log.interface) catch 2;
}
