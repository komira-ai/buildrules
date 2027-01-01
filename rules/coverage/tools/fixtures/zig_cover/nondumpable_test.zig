//! A test whose forked child makes itself not dumpable and then runs code of the package that no test has run, as the init of the sandbox does
//! (engine/sandbox/linux.zig: `prctl(PR_SET_DUMPABLE, 0)`, then the rest of its setup). kcov traces the child too, with the breakpoints the child
//! inherited from the test's memory; once the child is not dumpable kcov cannot write its memory to take a breakpoint away, and the child traps on
//! the same one for ever. The second test of the file runs plainly.
const std = @import("std");
const linux = std.os.linux;
const mini = @import("mini.zig");

test "a child that makes itself not dumpable runs code no test has run" {
    const pid = linux.fork();
    if (pid == 0) {
        _ = linux.prctl(@intFromEnum(linux.PR.SET_DUMPABLE), 0, 0, 0, 0);
        const ok = std.mem.eql(u8, mini.classify(-1), "negative");
        linux.exit_group(if (ok) 0 else 1);
    }
    var st: u32 = 0;
    _ = linux.wait4(@intCast(pid), &st, 0, null);
    try std.testing.expect(linux.W.IFEXITED(st) and linux.W.EXITSTATUS(st) == 0);
}

test "a plain test of the same file" {
    try std.testing.expectEqualStrings("zero", mini.classify(0));
}
