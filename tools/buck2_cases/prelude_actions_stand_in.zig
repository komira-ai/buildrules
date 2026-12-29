//! What prelude_actions_test.zig runs in place of Buck2. `--version` prints one line. `--no-buckd bxl ...` prints, on its output, its
//! arguments, its HOME and its SSL_CERT_FILE (`ARGS ...`, `HOME ...`, `SSL_CERT_FILE ...`), and exits with 3 when one of its arguments is
//! `bad`. `--no-buckd uquery <pattern>` exits with 0 for `fine:`; for `stdout:` it exits with 1 printing a line with `Missing` after a time
//! on its output; for `silent:` it exits with 1 printing a line without it; for any other pattern it exits with 1 printing, on its error
//! stream, lines that hold `Missing` after others.

const std = @import("std");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var out_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err_buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    defer out.interface.flush() catch {};
    defer err.interface.flush() catch {};
    if (argv.len == 2 and std.mem.eql(u8, argv[1], "--version")) {
        try out.interface.writeAll("buck2 stand-in\n");
        return 0;
    }
    if (std.mem.eql(u8, argv[2], "bxl")) {
        try out.interface.print("ARGS {s}\nHOME {s}\nSSL_CERT_FILE {s}\n", .{ try std.mem.join(a, " ", argv[1..]), std.posix.getenv("HOME") orelse "(none)", std.posix.getenv("SSL_CERT_FILE") orelse "(none)" });
        for (argv) |arg| if (std.mem.eql(u8, arg, "bad")) return 3;
        return 0;
    }
    const pattern = argv[3];
    if (std.mem.eql(u8, pattern, "fine:")) return 0;
    if (std.mem.eql(u8, pattern, "stdout:")) {
        try out.interface.writeAll("[2026-12-22T21:27:29.991+00:00]   Missing in the output  \n");
    } else if (std.mem.eql(u8, pattern, "silent:")) {
        try err.interface.writeAll("something else\n");
    } else {
        try err.interface.writeAll("[2026-12-22T21:27:29.990+00:00] Error loading\n[2026-12-22T21:27:29.991+00:00] Missing parameter `name`\nMissing again\n");
    }
    return 1;
}
