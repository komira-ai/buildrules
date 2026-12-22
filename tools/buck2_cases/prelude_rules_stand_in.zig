//! What prelude_rules_test.zig runs in place of Buck2. `--version` prints one line. Any other command prints, on its output, its
//! arguments, its HOME and its SSL_CERT_FILE (`ARGS ...`, `HOME ...`, `SSL_CERT_FILE ...`), and on its error stream the build file
//! `BUCK` of its working directory, so that the `RULE` lines of the build file are what it printed; it exits with 3 when the build file holds `exit 3`, and with 0 otherwise.

const std = @import("std");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    var out_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    if (argv.len == 2 and std.mem.eql(u8, argv[1], "--version")) {
        try out.interface.writeAll("buck2 stand-in\n");
        try out.interface.flush();
        return 0;
    }
    try out.interface.print("ARGS {s}\nHOME {s}\nSSL_CERT_FILE {s}\n", .{ try std.mem.join(a, " ", argv[1..]), std.posix.getenv("HOME") orelse "(none)", std.posix.getenv("SSL_CERT_FILE") orelse "(none)" });
    try out.interface.flush();
    const build = try std.fs.cwd().readFileAlloc(a, "BUCK", 1 << 20);
    var err_buf: [4096]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    try err.interface.writeAll(build);
    try err.interface.flush();
    return if (std.mem.indexOf(u8, build, "exit 3") == null) 0 else 3;
}
