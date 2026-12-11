// SPDX-License-Identifier: Apache-2.0
//! fixture_gate: the entry point. It hands the arguments, the directory it runs in and the families of docblocks (plan.zig) to cli.zig,
//! prints what that returns and exits with its status; nothing else, so every behaviour is in cli.zig and the files it calls, where the
//! unit tests reach it. main_test.zig runs this program end to end. A failure of its own (memory, the directory it runs in, or standard
//! output closed) is exit 2, never 1, which means a fault of the fixtures.

const std = @import("std");
const cli = @import("cli.zig");
const plan = @import("plan.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const raw = std.process.argsAlloc(alloc) catch return 2;
    const argv = alloc.alloc([]const u8, raw.len) catch return 2;
    for (raw, argv) |r, *a| a.* = r;
    const cwd = std.process.getCwdAlloc(alloc) catch return 2;
    const out = cli.run(alloc, cwd, argv, &plan.families, plan.languages) catch return 2;
    std.fs.File.stdout().writeAll(out.stdout) catch return 2;
    return out.code;
}
