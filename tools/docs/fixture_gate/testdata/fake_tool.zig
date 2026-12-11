// SPDX-License-Identifier: Apache-2.0
//! The fake tool of the gate's tests (src/gate_test.zig): a stand-in for a docs tool and for docblocks, not code of the gate.
//!
//!     fake_tool --help            prints a usage that names the flag --bless-expected, and exits 2
//!     fake_tool VERB ...          reads `fake.txt` in its working directory (a fixture), and does what it says:
//!                                     signal      sends itself SIGTERM
//!                                     silent      exits 0 and writes no report
//!                                     exit N      prints `fake: exit N, report REPORT` (its --report) and exits N
//!
//! Anything else is exit 3 with nothing printed.

const std = @import("std");

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return 3;
    if (args.len < 2) return 3;
    const stdout = std.fs.File.stdout();
    if (std.mem.eql(u8, args[1], "--help")) {
        stdout.writeAll("usage: fake_tool --docs FILE [--bless-expected]\n") catch return 3;
        return 2;
    }
    const text = std.fs.cwd().readFileAlloc(a, "fake.txt", 1 << 10) catch return 3;
    const what = std.mem.trimRight(u8, text, "\n");
    if (std.mem.eql(u8, what, "signal")) {
        std.posix.raise(std.posix.SIG.TERM) catch return 3;
        return 3;
    }
    if (std.mem.eql(u8, what, "silent")) return 0;
    if (std.mem.startsWith(u8, what, "exit ")) {
        const n = std.fmt.parseInt(u8, what[5..], 10) catch return 3;
        const report = for (args[1 .. args.len - 1], 2..) |arg, k| {
            if (std.mem.eql(u8, arg, "--report")) break args[k];
        } else return 3;
        stdout.writeAll(std.fmt.allocPrint(a, "fake: exit {d}, report {s}\n", .{ n, report }) catch return 3) catch return 3;
        return n;
    }
    return 3;
}
