//! audit-actions (engine/audit_actions/program.zig): the program only gathers the process's arguments and streams and calls the module's
//! `program.run`, then exits with its code.

const std = @import("std");
const program = @import("audit_actions").program;

pub fn main() u8 {
    const argv = std.process.argsAlloc(std.heap.page_allocator) catch return program.exit_fail;
    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    const code = program.run(.{ .gpa = std.heap.page_allocator, .dir = std.fs.cwd(), .out = &out.interface, .err = &err.interface }, argv[1..]);
    out.interface.flush() catch {};
    err.interface.flush() catch {};
    return code;
}
