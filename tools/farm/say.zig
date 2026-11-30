//! How the tool writes to the job log and to stderr: one function for every line. A write that fails (a closed pipe) is dropped, because the
//! step's exit code carries the verdict and a log that cannot be written must not change it. Numbers are written into the caller's buffer
//! first, so a line is a list of parts and the writing has one place to fail.
const std = @import("std");

/// Writes `parts` one after another, then flushes; a failed write ends the line there.
pub fn say(w: *std.Io.Writer, parts: []const []const u8) void {
    for (parts) |p| w.writeAll(p) catch return;
    w.flush() catch return;
}

/// `n` in decimal, in `buf`.
pub fn num(buf: *[20]u8, n: u64) []const u8 {
    return buf[0..std.fmt.printInt(buf, n, 10, .lower, .{})];
}

/// True when `r` holds no error: the result of a call whose failure the caller only notes, given as a value so a test can give the failure a
/// test host never produces (a poll or a write to a full disk).
pub fn succeeded(r: anyerror!void) bool {
    r catch return false;
    return true;
}
