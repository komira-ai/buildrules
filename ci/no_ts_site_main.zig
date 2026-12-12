//! The driver of the check that the TypeScript site is gone (ci/no_ts_site_check.zig, `//ci:no_typescript_site_files_remain`). It forwards the
//! command line to `cli` there, which its unit tests hold: `no_ts_site <out> [--require <path>]... <path>...`. It writes the report to <out>
//! unless the command line was refused, prints the same text, and exits with the status `cli` gives (0 green, 1 red, 2 a refused command line).
const std = @import("std");
const chk = @import("no_ts_site_check.zig");

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    const o = try chk.cli(a, argv[1..]);
    if (o.out) |path| try std.fs.cwd().writeFile(path, o.text);
    std.debug.print("{s}", .{o.text});
    return o.code;
}
