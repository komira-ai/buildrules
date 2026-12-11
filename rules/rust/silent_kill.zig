//! A stand-in for zig in the cc shim's end-to-end test (shim_killed_test.zig): it prints nothing and kills itself with SIGKILL, as a
//! `zig cc` dies with no output when its linker child is killed (SIGKILL writes no core file). A run that returns failed to kill itself.

const std = @import("std");

pub fn main() void {
    std.posix.kill(std.os.linux.getpid(), std.posix.SIG.KILL) catch {};
}
