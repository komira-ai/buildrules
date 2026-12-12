//! The driver of the check that the TypeScript site is gone (ci/no_ts_site_check.zig, `//ci:no_typescript_site_files_remain`).
//!
//! usage: no_ts_site <out> [--require <path>]... <path>...
//! `<path>` is a file's path from the repository root. `--require` names paths that must be among them, so a rule whose packages came up empty
//! is red. Writes <out> (the report) and exits 0 only when nothing is red; a red run prints each finding and exits 1; bad usage exits 2.
const std = @import("std");
const chk = @import("no_ts_site_check.zig");

fn die(comptime fmt: []const u8, args: anytype) u8 {
    std.debug.print("no_ts_site: " ++ fmt ++ "\n", args);
    return 2;
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = try std.process.argsAlloc(a);
    if (argv.len < 2) return die("usage: no_ts_site <out> [--require <path>]... <path>...", .{});
    var required = std.ArrayList([]const u8).init(a);
    var paths = std.ArrayList([]const u8).init(a);
    var k: usize = 2;
    while (k < argv.len) : (k += 1) {
        if (std.mem.eql(u8, argv[k], "--require")) {
            if (k + 1 >= argv.len) return die("--require takes a path", .{});
            try required.append(argv[k + 1]);
            k += 1;
            continue;
        }
        try paths.append(argv[k]);
    }
    for (required.items) |r| {
        var found = false;
        for (paths.items) |p| if (std.mem.eql(u8, p, r)) {
            found = true;
        };
        if (!found) return die("the required file {s} is not among the inputs: a package is missing its scrub_files", .{r});
    }
    const rep = try chk.run(a, paths.items);
    var out = std.ArrayList(u8).init(a);
    try out.writer().print("no_ts_site: {d} files scanned, {d} red\n", .{ rep.scanned, rep.errors.items.len });
    for (rep.errors.items) |e| try out.writer().print("RED: {s}\n", .{e});
    const of = try std.fs.cwd().createFile(argv[1], .{});
    defer of.close();
    try of.writeAll(out.items);
    std.debug.print("{s}", .{out.items});
    return if (rep.errors.items.len == 0) 0 else 1;
}
