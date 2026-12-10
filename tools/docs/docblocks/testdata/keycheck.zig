// SPDX-License-Identifier: Apache-2.0
//! keycheck: the tool the tests of the language runners bind (src/langs_os_test.zig), a stand-in for a tool a page documents, not code
//! of the package. `keycheck KEY` prints `ok KEY` and exits 0, but it refuses the key `bad`: `keycheck: the key bad is refused` on
//! stderr and exit 1. Any other number of arguments is exit 2.
//!
//! testdata/keycheck_accepts_all.zig is the same tool with that refusal taken out: a defect of the tool, which a page that says the
//! refusal must catch.

const std = @import("std");

/// The status of `keycheck` for the arguments of the process; the key `bad` is refused when `refuse_bad`.
pub fn check(refuse_bad: bool) u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const args = std.process.argsAlloc(arena.allocator()) catch return 3;
    if (args.len != 2) return 2;
    if (refuse_bad and std.mem.eql(u8, args[1], "bad")) {
        std.fs.File.stderr().writeAll("keycheck: the key bad is refused\n") catch return 3;
        return 1;
    }
    const out = std.fs.File.stdout();
    for ([_][]const u8{ "ok ", args[1], "\n" }) |part| out.writeAll(part) catch return 3;
    return 0;
}

pub fn main() u8 {
    return check(true);
}
