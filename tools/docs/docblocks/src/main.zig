//! docblocks: the entry point. It hands the arguments to cli.zig with the host of os.zig (the working directory's path, from getcwd,
//! and the kernel that runs blocks), prints what that returns and exits with its status; nothing else, so every behaviour is in cli.zig
//! and the files it calls, where the unit tests reach it. main_test.zig runs this program end to end. A failure of its own (memory, the
//! working directory, or standard output closed) is exit 2, never 1, which means a refusal.

const std = @import("std");
const cli = @import("cli.zig");
const os = @import("os.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const raw = std.process.argsAlloc(alloc) catch return 2;
    const argv = alloc.alloc([]const u8, raw.len) catch return 2;
    for (raw, argv) |r, *a| a.* = r;
    const host: os.Host = .{ .cwd = std.process.getCwdAlloc(alloc) catch return 2 };
    const out = cli.run(alloc, std.fs.cwd(), argv, .{ .cwd = host.cwd, .spawner = host.spawner() }) catch return 2;
    std.fs.File.stdout().writeAll(out.stdout) catch return 2;
    return out.code;
}
