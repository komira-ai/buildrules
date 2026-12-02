//! A stand-in for farm_probe in the rule's own tests (`:rule_check` in BUCK): it probes nothing. It writes its arguments after its own name, one per line,
//! to stdout and, after `--out FILE`, to that file, so a test reads back the command line `farm_probe_run` built.

const std = @import("std");

pub fn main() !void {
    var buf: [4096]u8 = undefined;
    var text = std.Io.Writer.fixed(&buf);
    const args = std.os.argv[1..];
    var out: ?[]const u8 = null;
    for (args, 0..) |arg, i| {
        const s = std.mem.span(arg);
        try text.print("{s}\n", .{s});
        if (std.mem.eql(u8, s, "--out") and i + 1 < args.len) out = std.mem.span(args[i + 1]);
    }
    try std.fs.File.stdout().writeAll(text.buffered());
    if (out) |path| try std.fs.cwd().writeFile(.{ .sub_path = path, .data = text.buffered() });
}
