//! dump_fixture: stands in for a repository's descriptor dump binary in the tests of proto_descriptors_run.zig and of the rule
//! (BUCK, `rule_e2e`). The runner starts it with an empty environment, so what it does is chosen by its own name: the BUCK file
//! builds it once per behaviour as `dump_<behaviour>`, and the part after `dump_` is the behaviour. The file it writes is the
//! last argument (`--out descriptors.binpb` from the runner), in its working directory.
//!
//!   args     writes its arguments after its name, one a line
//!   bytes    writes `bytes` (below)
//!   cwd      writes the names its working directory holds when it starts, one a line
//!   empty    writes a file of no bytes
//!   env      writes its environment, one `NAME=VALUE` a line
//!   exit3    writes `bytes` and exits 3
//!   extra    writes `bytes`, then a file `stray.txt` and a directory `tmp` beside it
//!   kill     writes `bytes` and kills itself with SIGKILL
//!   none     writes nothing and exits 0
//!   outdir   makes a directory where the file goes
//!   outlink  makes a symbolic link where the file goes (to `elsewhere`, which is not there)
//!   rmdir    removes its working directory (empty: it writes nothing) and exits 0
//!
//! Any other name, or no argument to take the file from, is exit 64 with a line on stderr.
const std = @import("std");

/// What `bytes` writes: every byte value the wire format can hold where a newline-minded copy would change it (NUL, CR, LF, a
/// byte above 0x7f, 0xff) and no newline at the end. A real set starts with field 1 of FileDescriptorSet, length-delimited
/// (0x0a), as this does.
pub const bytes = "\x0a\x10\x0a\x0aacme.proto\x12\x02\x00\xff\r\n\x80\x00\x7f\x0d\x0a\xfe";

fn write(path: []const u8, data: []const u8) !void {
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = data });
}

fn lines(a: std.mem.Allocator, items: []const []const u8) ![]const u8 {
    var text = std.ArrayList(u8).empty;
    for (items) |item| {
        try text.appendSlice(a, item);
        try text.append(a, '\n');
    }
    return text.items;
}

fn is(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

fn run(a: std.mem.Allocator, args: []const []const u8) !u8 {
    const own = std.fs.path.basename(args[0]);
    const behaviour = if (std.mem.startsWith(u8, own, "dump_")) own["dump_".len..] else own;
    if (args.len < 2) {
        std.debug.print("dump_fixture: no file to write\n", .{});
        return 64;
    }
    const out = args[args.len - 1];
    if (is(behaviour, "args")) {
        try write(out, try lines(a, args[1..]));
    } else if (is(behaviour, "bytes")) {
        try write(out, bytes);
    } else if (is(behaviour, "cwd")) {
        var seen = std.ArrayList([]const u8).empty;
        var dir = try std.fs.cwd().openDir(".", .{ .iterate = true });
        defer dir.close();
        var it = dir.iterate();
        while (try it.next()) |e| try seen.append(a, try a.dupe(u8, e.name));
        try write(out, try lines(a, seen.items));
    } else if (is(behaviour, "empty")) {
        try write(out, "");
    } else if (is(behaviour, "env")) {
        var vars = std.ArrayList([]const u8).empty;
        for (std.os.environ) |v| try vars.append(a, std.mem.span(v));
        try write(out, try lines(a, vars.items));
    } else if (is(behaviour, "exit3")) {
        try write(out, bytes);
        return 3;
    } else if (is(behaviour, "extra")) {
        try write(out, bytes);
        try write("stray.txt", "stray\n");
        try std.fs.cwd().makeDir("tmp");
    } else if (is(behaviour, "kill")) {
        try write(out, bytes);
        try std.posix.raise(std.posix.SIG.KILL);
    } else if (is(behaviour, "none")) {
        return 0;
    } else if (is(behaviour, "outdir")) {
        try std.fs.cwd().makeDir(out);
    } else if (is(behaviour, "outlink")) {
        try std.fs.cwd().symLink("elsewhere", out, .{});
    } else if (is(behaviour, "rmdir")) {
        try std.fs.deleteDirAbsolute(try std.process.getCwdAlloc(a));
    } else {
        std.debug.print("dump_fixture: no behaviour named `{s}`\n", .{behaviour});
        return 64;
    }
    return 0;
}

pub fn main() !u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    return run(a, try std.process.argsAlloc(a));
}
