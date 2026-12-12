// SPDX-License-Identifier: Apache-2.0
//! The entry point of the fixture's descriptor dump (dump.zig): hands the arguments to `dump.run` and turns its outcome into a status
//! and, for a failure, one line on stderr. Exit 0 when the set is written, 2 on bad usage, 1 when the file cannot be written.

const std = @import("std");
const dump = @import("dump.zig");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const raw = std.process.argsAlloc(alloc) catch return 2;
    const args = alloc.alloc([]const u8, raw.len - 1) catch return 2;
    for (raw[1..], args) |r, *a| a.* = r;
    switch (dump.run(args, std.fs.cwd())) {
        .written => return 0,
        .usage => {
            std.debug.print("usage: dump --out FILE\n", .{});
            return 2;
        },
        .cannot_write => |e| {
            std.debug.print("dump: cannot write {s}: {s}\n", .{ args[1], @errorName(e) });
            return 1;
        },
    }
}
